package handlers

import (
	"context"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// ToolHandler executes a tool against the injected Deps and returns
// (result, isError, errKind).
//
// errKind is the handler's classification of its own failure into the closed
// metrics.ErrorKind enum (issue #1609, the ops half of the #748/#859
// lineage): it must be "" for successful calls and may stay "" for a failed
// call whose cause the handler cannot classify, in which case the dispatch
// site's own context-based classification (timeout) and, failing that, the
// "unknown" normalization in metrics.RecordToolCall apply. A handler that
// holds a typed error at its failure point should classify it with
// metrics.ClassifyError rather than hand-picking a kind, so the mapping stays
// in one place; hand-set kinds are for arms where the classification is the
// point (e.g. the forbidden/unauthorized arms in the RBAC tools).
type ToolHandler func(ctx context.Context, deps *Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind)

// ToolDef co-locates a tool's schema with its handler implementation.
type ToolDef struct {
	Schema  protocol.Tool
	Handler ToolHandler
}

// Registry is an ordered collection of tool definitions. Domain packages
// register into it; the protocol server lists and dispatches from it.
// Deprecated aliases for renamed tools (the v1.0 deprecation cycle,
// kubestellar-mcp#1469) live alongside the defs, resolved by Find and
// reported by Alias/Aliases.
type Registry struct {
	defs    []ToolDef
	aliases []DeprecatedAlias
}

// NewRegistry returns an empty Registry.
func NewRegistry() *Registry {
	return &Registry{}
}

// Register appends a tool definition in registration order.
func (r *Registry) Register(schema protocol.Tool, handler ToolHandler) {
	r.defs = append(r.defs, ToolDef{Schema: schema, Handler: handler})
}

// Defs returns a copy of all registered tool definitions.
func (r *Registry) Defs() []ToolDef {
	out := make([]ToolDef, len(r.defs))
	copy(out, r.defs)
	return out
}

// Tools returns all registered tool schemas.
func (r *Registry) Tools() []protocol.Tool {
	tools := make([]protocol.Tool, len(r.defs))
	for i, td := range r.defs {
		tools[i] = td.Schema
	}
	return tools
}

// Find looks up a handler by tool name. It returns nil if not found.
// A name registered as a deprecated alias resolves through Find too, so
// dispatch needs no separate call path; use Alias to learn whether a
// resolved name was deprecated.
func (r *Registry) Find(name string) ToolHandler {
	for _, td := range r.defs {
		if td.Schema.Name == name {
			return td.Handler
		}
	}
	for _, a := range r.aliases {
		if a.OldName == name {
			return a.Handler
		}
	}
	return nil
}

// DeprecatedAlias is the registry record for a renamed tool's old name: it
// resolves to the tool's handler so existing clients keep working, while
// carrying the metadata an operator needs to see the sunset coming (the
// v1.0 "breaking changes only via deprecation cycle" contract,
// kubestellar-mcp#1469). Handler is captured at registration rather than
// looked up lazily, so an alias registered before its target (or whose
// target is later re-registered in a test) always dispatches the handler
// the registering site bound - matching how Register binds its own schema
// and handler in one call.
type DeprecatedAlias struct {
	OldName string
	// NewName is the tool's current name, shown in the deprecation notice
	// and the tools/list description so a client can migrate.
	NewName string
	// SinceVersion is the release the rename (and this alias) landed in.
	SinceVersion string
	// RemovalVersion is the release the old name stops resolving in; the
	// policy in docs/ARCHITECTURE.md pins it two minor releases out.
	RemovalVersion string
	// Handler is the aliased tool's handler, executed for the old name.
	Handler ToolHandler
}

// RegisterDeprecated registers oldName as a deprecated alias of the tool
// whose handler is supplied, per the deprecation policy in
// docs/ARCHITECTURE.md. The alias resolves in Find immediately and is
// listed by Aliases; registering the same old name twice panics, matching
// how a duplicated tool name would otherwise silently shadow one entry.
func (r *Registry) RegisterDeprecated(oldName, newName, sinceVersion, removalVersion string, handler ToolHandler) {
	for _, a := range r.aliases {
		if a.OldName == oldName {
			panic("handlers: deprecated alias " + oldName + " registered twice")
		}
	}
	r.aliases = append(r.aliases, DeprecatedAlias{
		OldName:        oldName,
		NewName:        newName,
		SinceVersion:   sinceVersion,
		RemovalVersion: removalVersion,
		Handler:        handler,
	})
}

// Aliases returns a copy of all registered deprecated aliases.
func (r *Registry) Aliases() []DeprecatedAlias {
	out := make([]DeprecatedAlias, len(r.aliases))
	copy(out, r.aliases)
	return out
}

// Alias returns the deprecated-alias record for name, and whether one
// exists. Dispatch sites use it after Find resolves a handler, so a call
// through an old name can emit its deprecation notice and metric.
func (r *Registry) Alias(name string) (DeprecatedAlias, bool) {
	for _, a := range r.aliases {
		if a.OldName == name {
			return a, true
		}
	}
	return DeprecatedAlias{}, false
}
