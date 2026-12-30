package mcp

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"sync"
	"time"

	"k8s.io/client-go/rest"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/tooldef"
	"github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/rpcloop"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

const (
	ServerName = "kubestellar-deploy"
)

// ServerVersion is reported in the MCP initialize handshake under
// serverInfo.version. It shadows internal/version.Version so the handshake and
// the CLI --version flag stay in lock-step; internal/version.Version is
// populated at build time by ldflags (see Makefile). Declared as a var rather
// than a const because version.Version is itself a var.
var ServerVersion = version.Version

type manifestSyncer interface {
	Sync(ctx context.Context, manifests []gitops.Manifest, clusterName string, opts gitops.SyncOptions) (*gitops.SyncSummary, error)
}

type driftDetector interface {
	DetectDrift(ctx context.Context, manifests []gitops.Manifest, clusterName string) ([]gitops.DriftResult, error)
}

// Server implements the MCP server for kubestellar-deploy
type Server struct {
	manager  *multicluster.ClientManager
	executor *multicluster.Executor
	selector *multicluster.Selector
	// newManifestReader is a factory for creating manifest readers.
	// Tests can override this to allow file:// URLs for local test repos.
	newManifestReader func() *gitops.ManifestReader
	// newManifestSyncer is a factory for creating manifest syncers.
	// Tests can override this to avoid talking to a real API server.
	newManifestSyncer func(*rest.Config) (manifestSyncer, error)
	// newDriftDetector is a factory for creating drift detectors.
	// Tests can override this to avoid talking to a real API server.
	newDriftDetector func(*rest.Config) (driftDetector, error)
	// writeMu serializes every write to stdout via Loop.SetWriteMutex in
	// Run, guarding the shared rpcloop.Loop's writes. Previously this
	// server had no write-safety guarantee at all here; see
	// kubestellar-mcp#1017/#1018.
	writeMu sync.Mutex
	// discoveryTimer measures SLO 2 (Cluster Discovery Latency, docs/slo.md)
	// from this server's handleInitialize to its first handleListTools.
	discoveryTimer rpcloop.DiscoveryTimer
	// deprecatedAliases holds this server's deprecated tool-name aliases
	// (the v1.0 deprecation cycle, kubestellar-mcp#1469): an old tool name
	// resolving to its replacement's definition. An ordered slice, not a
	// map, since #1643: Go map iteration order is randomized per
	// response, which broke tools/list output determinism for the alias
	// entries and diverged from the ops server's registration-order
	// listing. Mutated only by RegisterDeprecatedTool before the server
	// starts serving; read-only during dispatch.
	deprecatedAliases []deprecatedAlias
	// toolDefsOnce guards cachedToolDefs: the registry is built once per
	// server (kubestellar-mcp#1643), retiring the per-call rebuild that
	// reconstructed 23 ToolDefs and 79 nested schema map literals (plus a
	// fresh helm.Server/gitops.Server) on every tools/call and every
	// alias resolution, doubled for alias calls via findToolDef's
	// recursion. The defs are pure wiring over s's factories (each
	// handler reads the factory at invocation time), so building them
	// once cannot pin a stale collaborator.
	toolDefsOnce   sync.Once
	cachedToolDefs []tooldef.ToolDef
}

// deprecatedAlias is the deploy server's record for a renamed tool's old
// name, mirroring handlers.DeprecatedAlias on the ops side: the alias
// resolves in findToolDef so existing clients keep working, while the
// metadata feeds the deprecation notice, the
// mcpserver_deprecated_tool_calls_total counter, and the structured log
// line emitted per call through the old name.
type deprecatedAlias struct {
	OldName        string
	NewName        string
	SinceVersion   string
	RemovalVersion string
}

// NewServer creates a new MCP server
func NewServer() (*Server, error) {
	manager, err := multicluster.NewClientManager("")
	if err != nil {
		return nil, fmt.Errorf("failed to create client manager: %w", err)
	}

	executor := multicluster.NewExecutor(manager)
	selector := multicluster.NewSelector(executor)

	return &Server{
		manager:           manager,
		executor:          executor,
		selector:          selector,
		newManifestReader: gitops.NewManifestReader,
		newManifestSyncer: func(config *rest.Config) (manifestSyncer, error) {
			return gitops.NewSyncer(config)
		},
		newDriftDetector: func(config *rest.Config) (driftDetector, error) {
			return gitops.NewDriftDetector(config)
		},
	}, nil
}

// getManifestReader returns a manifest reader using the configured factory.
func (s *Server) getManifestReader() *gitops.ManifestReader {
	if s.newManifestReader != nil {
		return s.newManifestReader()
	}
	return gitops.NewManifestReader()
}

// discoverClusterNames returns the names of every cluster the manager knows
// about: the names-native discovery half of fanout.Deps
// (kubestellar-mcp#1635). The []ClusterInfo → names projection is the
// shared fanout.NamesFrom helper (kubestellar-mcp#1893): the extracted
// domain adapters cannot call this method (they take narrow ClusterAccess
// interfaces, not *Server), so each one's DiscoverClusterNames is a
// one-line call to the same helper rather than a re-derived loop.
func (s *Server) discoverClusterNames() ([]string, error) {
	clusters, err := s.manager.DiscoverClusters()
	if err != nil {
		return nil, err
	}
	return fanout.NamesFrom(clusters), nil
}

func (s *Server) getManifestSyncer(config *rest.Config) (manifestSyncer, error) {
	if s.newManifestSyncer != nil {
		return s.newManifestSyncer(config)
	}
	return gitops.NewSyncer(config)
}

// getDriftDetector returns a drift detector using the configured factory.
func (s *Server) getDriftDetector(config *rest.Config) (driftDetector, error) {
	if s.newDriftDetector != nil {
		return s.newDriftDetector(config)
	}
	return gitops.NewDriftDetector(config)
}

// RunMCPServer starts the MCP server on stdin/stdout, cancellable via ctx.
// Cancellation on ctx propagates through the rpcloop.Loop into every
// in-flight tool handler; passing context.Background() preserves the
// previous "runs until stdin EOF" behaviour verbatim.
func RunMCPServer(ctx context.Context) error {
	server, err := NewServer()
	if err != nil {
		return err
	}
	return server.Run(ctx)
}

// Run starts the server loop. The stdio transport (newline-delimited
// JSON-RPC framing up to rpcloop.DefaultMaxFrameSize, EOF-as-clean-shutdown)
// is owned by pkg/mcp/rpcloop, shared with the sibling kubestellar-mcp
// server's dispatch loop (see kubestellar-mcp#1017/#1018). os.Stdin/os.Stdout
// are read at call time (not cached on Server) so tests that swap them
// before calling Run continue to work unchanged. The ctx passed in flows
// through the loop into handleRequest → rpcloop.Dispatch → the ToolsCall
// handler chain so a SIGINT/SIGTERM or per-caller deadline can actually
// unblock an in-flight tool handler (kubestellar-mcp#1077).
func (s *Server) Run(ctx context.Context) error {
	loop := rpcloop.NewLoop(os.Stdin, os.Stdout)
	loop.SetWriteMutex(&s.writeMu)
	return loop.Run(ctx, func(ctx context.Context, req *protocol.Request) *protocol.Response {
		return s.handleRequest(ctx, req)
	})
}

// handleRequest processes an MCP request and returns a response. The method
// table (lifecycle notifications, ping, unknown-method errors) is shared with
// the kubestellar-ops server via rpcloop.Dispatch (see kubestellar-mcp#1017);
// this server supplies only its initialize, tools/list and tools/call
// handlers. ctx is threaded from Run's loop callback into Dispatch so
// cancellation reaches handleToolCall's InstrumentToolCall (kubestellar-mcp#1077).
func (s *Server) handleRequest(ctx context.Context, req *protocol.Request) *protocol.Response {
	return rpcloop.Dispatch(ctx, req, rpcloop.Methods{
		Initialize: func(_ context.Context, req *protocol.Request) *protocol.Response {
			s.discoveryTimer.Initialize()
			return s.handleInitialize(req)
		},
		ToolsList: func(_ context.Context, req *protocol.Request) *protocol.Response {
			resp := s.handleListTools(req)
			s.discoveryTimer.ToolsList()
			return resp
		},
		ToolsCall: s.handleToolCall,
	})
}

// handleInitialize handles the initialize request
func (s *Server) handleInitialize(req *protocol.Request) *protocol.Response {
	return protocol.NewResult(req.ID, map[string]interface{}{
		"protocolVersion": "2024-11-05",
		"serverInfo": map[string]string{
			"name":    ServerName,
			"version": ServerVersion,
		},
		"capabilities": map[string]interface{}{
			"tools": map[string]interface{}{},
		},
	})
}

// handleListTools returns the list of available tools. Each tool's schema is
// contributed by its domain sub-package's Tools(...) constructor via the
// <domain>_adapter.go wiring (see registry.go); this loop just projects those
// definitions into the MCP tools/list response shape, preserving registration
// order. Deprecated aliases are appended after them in registration order
// (the slice, not map iteration, since #1643 - Go map order is randomized
// per response, which broke the registry's own tools/list determinism the
// moment the first real alias landed), each carrying its deprecation notice
// (kubestellar-mcp#1469).
func (s *Server) handleListTools(req *protocol.Request) *protocol.Response {
	defs := s.toolDefs()
	tools := make([]map[string]interface{}, 0, len(defs)+len(s.deprecatedAliases))
	for _, d := range defs {
		tools = append(tools, map[string]interface{}{
			"name":        d.Name,
			"description": d.Description,
			"inputSchema": d.InputSchema,
		})
	}
	// Deprecated aliases stay listed (with their notice) until their
	// removal version, so existing clients keep discovering the old
	// names. The alias inputSchema is the bare `{"type":"object"}` shape
	// the ops server's registeredTools emits (kubestellar-mcp#1643
	// unified the two: the pre-#1643 deploy mirror emitted
	// `{"type":"object","properties":{}}`, a wire-visible divergence of
	// the #1495/bcdb828 alias-schema class).
	for _, alias := range s.deprecatedAliases {
		tools = append(tools, map[string]interface{}{
			"name": alias.OldName,
			"description": fmt.Sprintf("DEPRECATED since %s, removal planned for %s: use %q instead. ",
				alias.SinceVersion, alias.RemovalVersion, alias.NewName) +
				"Deprecated alias kept for the v1.0 deprecation cycle (docs/ARCHITECTURE.md); calls through it are counted in mcpserver_deprecated_tool_calls_total.",
			"inputSchema": map[string]interface{}{
				"type": "object",
			},
		})
	}

	return protocol.NewResult(req.ID, map[string]interface{}{
		"tools": tools,
	})
}

// toolCallParams is the deploy server's decoded "tools/call" params
// shape: arguments stay raw JSON (each domain handler unmarshals its own
// argument struct), unlike the ops server's map-decoded shape - the
// difference the shared skeleton's Decode hook exists to absorb
// (kubestellar-mcp#1643 keeps each server's params contract its own).
type toolCallParams struct {
	Name      string          `json:"name"`
	Arguments json.RawMessage `json:"arguments"`
}

// toolCallReply carries a completed deploy-server dispatch's handler
// result to Reply: the raw result value plus the handler's Go error (nil
// on the in-band success path - per-cluster failures arrive as result
// content, not errors).
type toolCallReply struct {
	result interface{}
	err    error
}

// handleToolCall runs the shared tools/call skeleton
// (rpcloop.ToolsCall, kubestellar-mcp#1643): the params-decode failure
// reply, the InstrumentToolCall wrap, the unknown-tool reply code and the
// deprecated-alias record/log leg all live once in pkg/mcp/rpcloop, so
// this server and the sibling kubestellar-ops server cannot drift on
// them again. The unknown-tool reply is the skeleton's single -32602 for
// both binaries; until #1643 this server replied -32601 for the same
// condition, a wire-visible divergence the runbook documented as a
// quirk. This server supplies only its decode (arguments as raw JSON),
// its registry lookup and handler invocation, and its content-block
// reply shaping.
func (s *Server) handleToolCall(ctx context.Context, req *protocol.Request) *protocol.Response {
	return rpcloop.ToolsCall(ctx, req, rpcloop.ToolsCallMethods{
		Decode: func(raw json.RawMessage) (string, string, interface{}, error) {
			var params toolCallParams
			if err := json.Unmarshal(raw, &params); err != nil {
				return "", "", nil, err
			}
			// No per-request cluster scoping is available at this
			// dispatch point, so cluster is left empty and normalized
			// to the bounded "none" label by metrics.RecordToolCall.
			return params.Name, "", params, nil
		},
		Alias: func(name string) (rpcloop.ToolAlias, bool) {
			if alias, ok := s.findDeprecatedAlias(name); ok {
				return rpcloop.ToolAlias{
					OldName:        alias.OldName,
					NewName:        alias.NewName,
					SinceVersion:   alias.SinceVersion,
					RemovalVersion: alias.RemovalVersion,
				}, true
			}
			return rpcloop.ToolAlias{}, false
		},
		LookupAndInvoke: func(ctx context.Context, params interface{}) (interface{}, rpcloop.ToolCallOutcome) {
			callParams, _ := params.(toolCallParams)
			def, ok := s.findToolDef(callParams.Name)
			if !ok {
				return nil, rpcloop.ToolCallOutcome{Found: false}
			}
			start := time.Now()
			result, err := def.Handler(ctx, callParams.Arguments)
			errKind := metrics.ErrorKind("")
			if err != nil {
				errKind = metrics.ClassifyError(err)
			}
			return toolCallReply{result: result, err: err}, rpcloop.ToolCallOutcome{
				Found:    true,
				IsError:  err != nil,
				ErrKind:  errKind,
				Duration: time.Since(start),
			}
		},
		Reply: func(req *protocol.Request, reply interface{}, outcome rpcloop.ToolCallOutcome) *protocol.Response {
			r, _ := reply.(toolCallReply)
			if r.err != nil {
				return protocol.NewResult(req.ID, map[string]interface{}{
					"content": []map[string]interface{}{
						{
							"type": "text",
							"text": fmt.Sprintf("Error: %v", r.err),
						},
					},
					"isError": true,
				})
			}

			// Format result as MCP content
			resultJSON, _ := json.MarshalIndent(r.result, "", "  ")
			return protocol.NewResult(req.ID, map[string]interface{}{
				"content": []map[string]interface{}{
					{
						"type": "text",
						"text": string(resultJSON),
					},
				},
			})
		},
	})
}
