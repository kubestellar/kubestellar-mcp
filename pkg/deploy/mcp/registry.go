package mcp

import "github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/tooldef"

// toolDefs returns every registered tool definition in the exact order
// clients should see them via tools/list. The order follows the domain
// grouping (app, deploy, gitops, helm, kubectl, kustomize, labels) so
// tools/list output stays byte-identical to the pre-refactor flat package.
// Use this slice (not map iteration) whenever tool order matters.
//
// The registry is built once per server (kubestellar-mcp#1643): the
// pre-#1643 behavior rebuilt it on every tools/call and every alias
// resolution - 23 ToolDefs and 79 nested schema map literals reconstructed
// per dispatch, plus a fresh helm.Server/gitops.Server per call, doubled
// for alias calls via findToolDef's recursion. The defs are pure wiring
// over the server's factories (each handler reads the factory at
// invocation time), so caching them cannot pin a stale collaborator.
//
// Every sub-package returns []tooldef.ToolDef directly, so no per-domain
// conversion happens here; the *ToolDefs methods in the *_adapter.go files
// are pure wiring that bind each domain's dependencies to this *Server.
func (s *Server) toolDefs() []tooldef.ToolDef {
	s.toolDefsOnce.Do(func() {
		var defs []tooldef.ToolDef
		defs = append(defs, s.appToolDefs()...)
		defs = append(defs, s.deployToolDefs()...)
		defs = append(defs, s.gitopsToolDefs()...)
		defs = append(defs, s.helmToolDefs()...)
		defs = append(defs, s.kubectlToolDefs()...)
		defs = append(defs, s.kustomizeToolDefs()...)
		defs = append(defs, s.labelToolDefs()...)
		s.cachedToolDefs = defs
	})
	return s.cachedToolDefs
}

// findToolDef looks up a tool definition by name for dispatch in
// handleToolCall. A name registered as a deprecated alias resolves to its
// replacement's definition (the v1.0 deprecation cycle,
// kubestellar-mcp#1469).
func (s *Server) findToolDef(name string) (tooldef.ToolDef, bool) {
	for _, d := range s.toolDefs() {
		if d.Name == name {
			return d, true
		}
	}
	for _, alias := range s.deprecatedAliases {
		if alias.OldName == name {
			return s.findToolDef(alias.NewName)
		}
	}
	return tooldef.ToolDef{}, false
}

// findDeprecatedAlias returns the deprecated-alias record registered under
// name, and whether one exists. Dispatch uses it through the shared
// tools/call skeleton's Alias hook (rpcloop.ToolsCall, kubestellar-mcp
// #1643), so the record/log leg is the same code the ops server runs.
func (s *Server) findDeprecatedAlias(name string) (deprecatedAlias, bool) {
	for _, alias := range s.deprecatedAliases {
		if alias.OldName == name {
			return alias, true
		}
	}
	return deprecatedAlias{}, false
}

// RegisterDeprecatedTool registers oldName as a deprecated alias of the
// tool newName on this server, per the deprecation policy in
// docs/ARCHITECTURE.md (kubestellar-mcp#1469): the old name keeps
// dispatching to the replacement's handler and stays in tools/list
// (marked deprecated) until the removal version, while each call through
// it records the mcpserver_deprecated_tool_calls_total counter and emits
// a structured deprecation log line. Panics if newName is not a registered
// tool, so a typo'd migration target fails at registration rather than at
// the first client call, and panics if oldName is already registered -
// the same duplicate-registration contract the ops server's
// handlers.Registry.RegisterDeprecated carries, where a duplicate would
// otherwise silently shadow one entry (kubestellar-mcp#1643 unified the
// two contracts; the pre-#1643 map assignment here silently overwrote).
func (s *Server) RegisterDeprecatedTool(oldName, newName, sinceVersion, removalVersion string) {
	if _, ok := s.findToolDef(newName); !ok {
		panic("mcp: RegisterDeprecatedTool(" + oldName + ", " + newName + "): " + newName + " is not a registered tool")
	}
	if _, ok := s.findDeprecatedAlias(oldName); ok {
		panic("mcp: deprecated alias " + oldName + " registered twice")
	}
	s.deprecatedAliases = append(s.deprecatedAliases, deprecatedAlias{
		OldName:        oldName,
		NewName:        newName,
		SinceVersion:   sinceVersion,
		RemovalVersion: removalVersion,
	})
}
