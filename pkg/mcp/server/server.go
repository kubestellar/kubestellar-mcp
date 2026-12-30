// Package server implements the kubestellar-ops MCP server: the JSON-RPC
// handshake and tool-registry wiring that expose the cluster, drift, policy,
// RBAC, and workload tools over the Model Context Protocol.
package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"sync"
	"time"

	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	"github.com/kubestellar/kubestellar-mcp/pkg/cluster"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/rpcloop"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

const (
	ServerName = "kubestellar-ops"
	MCPVersion = protocol.MCPVersion
)

// ServerVersion is reported in the MCP initialize handshake under
// serverInfo.version. It shadows internal/version.Version so the handshake and
// the CLI --version flag stay in lock-step; internal/version.Version is
// populated at build time by ldflags (see Makefile). Declared as a var rather
// than a const because version.Version is itself a var.
var ServerVersion = version.Version

// Type aliases so tool registry files continue to compile unchanged.
type (
	Request          = protocol.Request
	Response         = protocol.Response
	Error            = protocol.Error
	ServerInfo       = protocol.ServerInfo
	InitializeResult = protocol.InitializeResult
	Capabilities     = protocol.Capabilities
	ToolsCapability  = protocol.ToolsCapability
	Tool             = protocol.Tool
	InputSchema      = protocol.InputSchema
	Property         = protocol.Property
	Items            = protocol.Items
	ToolsListResult  = protocol.ToolsListResult
	CallToolParams   = protocol.CallToolParams
	CallToolResult   = protocol.CallToolResult
	ContentBlock     = protocol.ContentBlock
)

// Server implements an MCP server over stdio. It owns the protocol boundary
// (reader/writer/mutex) plus the injectable factories that are handed to tool
// handlers as a *handlers.Deps; handlers never see *Server itself.
type Server struct {
	kubeconfig    string
	discoverer    handlers.Discoverer
	clientFactory func(clusterName string) (kubernetes.Interface, error)
	// restConfigFactory is an injectable factory for REST configs.
	// When nil, Deps.GetRESTConfigForCluster falls back to loading kubeconfig.
	restConfigFactory func(clusterName string) (*rest.Config, error)
	// dynamicClientFactory is an injectable factory for dynamic clients.
	// When nil, Deps.GetDynamicClientForCluster falls back to building a
	// real client from kubeconfig. Tests set this to inject a fake.
	dynamicClientFactory  func(clusterName string) (dynamic.Interface, error)
	manifestReaderFactory func() handlers.ManifestReader
	driftDetectorFactory  func(config *rest.Config) (handlers.DriftDetector, error)
	// reader is the raw request stream; framing (newline-delimited frames
	// bounded by rpcloop.DefaultMaxFrameSize) is owned by pkg/mcp/rpcloop
	// rather than by this package's own buffered reader. It was previously
	// an uncapped bufio.Reader.ReadBytes('\n') read - see
	// kubestellar-mcp#1017.
	reader io.Reader
	writer io.Writer
	// mu serializes every write to writer, including the shared rpcloop
	// Loop's own writes (Run hands it to Loop.SetWriteMutex), so read-loop
	// responses and direct send calls share one serialization domain.
	mu sync.Mutex
	// discoveryTimer measures SLO 2 (Cluster Discovery Latency, docs/slo.md)
	// from this server's handleInitialize to its first handleToolsList.
	discoveryTimer rpcloop.DiscoveryTimer
}

// deps projects the server's injectable dependencies into the *handlers.Deps
// that tool handlers receive. It is built per call so that factories set on
// the Server after construction (as tests do) are always observed.
func (s *Server) deps() *handlers.Deps {
	return &handlers.Deps{
		Kubeconfig:            s.kubeconfig,
		Discoverer:            s.discoverer,
		ClientFactory:         s.clientFactory,
		DynamicClientFactory:  s.dynamicClientFactory,
		RESTConfigFactory:     s.restConfigFactory,
		ManifestReaderFactory: s.manifestReaderFactory,
		DriftDetectorFactory:  s.driftDetectorFactory,
	}
}

// NewServer creates a new MCP server
func NewServer(kubeconfig string) *Server {
	return &Server{
		kubeconfig: kubeconfig,
		discoverer: cluster.NewDiscoverer(kubeconfig),
		reader:     os.Stdin,
		writer:     os.Stdout,
	}
}

// SetTransport replaces the stdio transport this server reads requests from
// and writes responses to. The default is os.Stdin/os.Stdout as constructed
// by NewServer; the in-process integration suite (test/integration,
// kubestellar-mcp#1679) points it at an in-memory pipe pair so the real
// server composition - rpcloop framing, the shared method table, the real
// envtest-backed tool handlers - runs end-to-end in one process without
// owning the process's stdin/stdout. In-package unit tests set the same
// unexported fields directly; this method is that seam for callers outside
// the package. Call it before Run.
func (s *Server) SetTransport(r io.Reader, w io.Writer) {
	s.reader = r
	s.writer = w
}

// Run starts the MCP server. The stdio transport - newline-delimited
// JSON-RPC framing bounded by rpcloop.DefaultMaxFrameSize, parse-error
// replies, context cancellation and EOF-as-clean-shutdown - is owned by
// pkg/mcp/rpcloop, shared with the sibling kubestellar-deploy server (see
// kubestellar-mcp#1017). Handlers keep writing their responses through
// s.send, and the Loop writes its own parse-error replies under the same
// s.mu, so all output to s.writer stays serialized on one mutex.
func (s *Server) Run(ctx context.Context) error {
	s.registerDiscoveredClusters()

	loop := rpcloop.NewLoop(s.reader, s.writer)
	loop.SetWriteMutex(&s.mu)

	err := loop.Run(ctx, func(ctx context.Context, req *protocol.Request) *protocol.Response {
		s.handleRequest(ctx, req)
		// Responses are written by s.send from within handleRequest, so
		// the Loop itself has nothing left to write for this request.
		return nil
	})

	switch {
	case err == nil:
		return nil
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return err
	default:
		// Preserves this server's pre-existing read-failure wrapping.
		return fmt.Errorf("failed to read request: %w", err)
	}
}

// handleRequest routes req through the method table shared with the
// kubestellar-deploy server (rpcloop.Dispatch, see kubestellar-mcp#1017).
// This server's own method handlers reply directly via s.send and so hand
// Dispatch a nil response; only Dispatch's shared arms (ping, unknown
// method) produce a response that is written here.
func (s *Server) handleRequest(ctx context.Context, req *Request) {
	resp := rpcloop.Dispatch(ctx, req, rpcloop.Methods{
		Initialize: func(_ context.Context, req *Request) *Response {
			s.discoveryTimer.Initialize()
			s.handleInitialize(req)
			return nil
		},
		ToolsList: func(_ context.Context, req *Request) *Response {
			s.handleToolsList(req)
			s.discoveryTimer.ToolsList()
			return nil
		},
		ToolsCall: func(ctx context.Context, req *Request) *Response {
			s.handleToolsCall(ctx, req)
			return nil
		},
	})
	if resp != nil {
		s.send(*resp)
	}
}

func (s *Server) handleInitialize(req *Request) {
	result := InitializeResult{
		ProtocolVersion: protocol.MCPVersion,
		Capabilities: Capabilities{
			Tools: &ToolsCapability{},
		},
		ServerInfo: ServerInfo{
			Name:    ServerName,
			Version: ServerVersion,
		},
	}
	s.sendResult(req.ID, result)
}

func (s *Server) handleToolsList(req *Request) {
	s.sendResult(req.ID, ToolsListResult{Tools: registeredTools()})
}

// handleToolsCall runs the shared tools/call skeleton
// (rpcloop.ToolsCall, kubestellar-mcp#1643): the params-decode failure
// reply, the InstrumentToolCall wrap, the unknown-tool reply code and the
// deprecated-alias record/log leg all live once in pkg/mcp/rpcloop, so
// this server and the sibling kubestellar-deploy server cannot drift on
// them again (the #1017 extraction stopped at the method table; every
// concern inside this body remained a two-site implementation until
// #1643). This server supplies only its decode (arguments as a map, so
// a non-object arguments value is undecodable and gets the shared
// -32602), its registry lookup and handler invocation, and its typed
// CallToolResult reply shaping.
func (s *Server) handleToolsCall(ctx context.Context, req *Request) {
	resp := rpcloop.ToolsCall(ctx, req, rpcloop.ToolsCallMethods{
		Decode: func(raw json.RawMessage) (string, string, interface{}, error) {
			var params CallToolParams
			if err := json.Unmarshal(raw, &params); err != nil {
				return "", "", nil, err
			}
			// Bounded before use as a span attribute or metrics/log
			// label: raw tool-call arguments are client-controlled, so
			// unrecognized cluster names are mapped to a fixed label
			// (see boundedClusterLabel).
			return params.Name, s.boundedClusterLabel(clusterArg(params.Arguments)), params, nil
		},
		Alias: func(name string) (rpcloop.ToolAlias, bool) {
			if alias, ok := toolRegistry.Alias(name); ok {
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
			callParams, _ := params.(CallToolParams)
			handler := findToolHandler(callParams.Name)
			if handler == nil {
				return nil, rpcloop.ToolCallOutcome{Found: false}
			}

			start := time.Now()
			result, isError, errKind := handler(ctx, s.deps(), callParams.Arguments)
			return result, rpcloop.ToolCallOutcome{
				Found:   true,
				IsError: isError,
				// The handler's own classification of its failure wins; a
				// handler that could not classify ("" for an error, or any
				// value for a success) falls back to the dispatch site's
				// context signal (issue #1609). metrics.RecordToolCall
				// normalizes a still-empty kind on an actual error to
				// ErrorKindUnknown, and ignores the kind entirely on a
				// success, so a handler that mislabels a success cannot
				// widen the label space.
				ErrKind:  firstErrKind(errKind, errKindFromContext(ctx)),
				Duration: time.Since(start),
			}
		},
		Reply: func(req *protocol.Request, reply interface{}, outcome rpcloop.ToolCallOutcome) *protocol.Response {
			text, _ := reply.(string)
			return protocol.NewResult(req.ID, CallToolResult{
				Content: []ContentBlock{{Type: "text", Text: text}},
				IsError: outcome.IsError,
			})
		},
	})
	// This server's handlers reply through s.send (serialized on s.mu
	// with every other writer, including the Loop's own parse-error
	// replies), so the skeleton's response is written here and Dispatch's
	// ToolsCall arm hands back nil - the same write contract the
	// pre-#1643 handleToolsCall carried, which the direct-call tests in
	// this package pin.
	if resp != nil {
		s.send(*resp)
	}
}

// errKindFromContext classifies a tool-call error using only the objective
// context signal available at the handleToolsCall call site: whether ctx was
// canceled or hit its deadline by the time the handler returned. It returns
// metrics.ErrorKindTimeout in that case, and "" otherwise (which
// RecordToolCall normalizes to metrics.ErrorKindUnknown for actual errors).
// Since issue #1609 it is the fallback behind the handler's own reported
// classification, not the only classifier: the handler return carries a
// metrics.ErrorKind populated at its known failure points (see
// handlers.ToolHandler), and only an unclassified failure reaches this.
func errKindFromContext(ctx context.Context) metrics.ErrorKind {
	if ctx.Err() != nil {
		return metrics.ErrorKindTimeout
	}
	return ""
}

// firstErrKind returns preferred when it names a real classification and
// fallback otherwise. A handler that reports a kind for a call the dispatch
// layer later sees as successful has it ignored by metrics.RecordToolCall, so
// this ordering only affects genuine failures.
func firstErrKind(preferred, fallback metrics.ErrorKind) metrics.ErrorKind {
	if preferred != "" {
		return preferred
	}
	return fallback
}

// clusterArg extracts a "cluster" argument from tool call arguments, if
// present, so single-cluster-scoped calls can be attributed to that cluster
// in metrics. It returns "" when absent, which RecordToolCall normalizes to
// a bounded "none" label value.
func clusterArg(args map[string]interface{}) string {
	if v, ok := args["cluster"].(string); ok {
		return v
	}
	return ""
}

// otherClusterLabel is the bounded label value used in place of a
// caller-supplied cluster name that does not match any cluster known to
// this server's kubeconfig.
const otherClusterLabel = "other"

// boundedClusterLabel validates a caller-supplied cluster name against this
// server's discovered kubeconfig contexts before it is used as a Prometheus
// metrics or log label. Tool-call arguments are entirely client-controlled,
// so passing clusterArg's return value through unchecked would let a caller
// generate an unbounded number of distinct label values (one per arbitrary
// string it sends), regardless of the metrics package's "cluster names are
// capped by the discovered cluster set" invariant. Unrecognized names are
// mapped to the fixed otherClusterLabel value; "" (no cluster argument) is
// passed through unchanged so RecordToolCall can normalize it to "none".
func (s *Server) boundedClusterLabel(cluster string) string {
	if cluster == "" {
		return cluster
	}
	if s.discoverer == nil {
		return otherClusterLabel
	}
	// The snapshot's last-good read (kubestellar-mcp#1790): this ran a
	// full kubeconfig read/merge/parse on EVERY tools/call that named a
	// cluster, because the label bound had to be checked against the
	// discovered set and discovery had no cache. DiscoverClusters now
	// serves its TTL-bounded snapshot (refreshing when stale), and
	// KnownClusterNames is the degraded read a failed refresh falls back
	// to - so a broken kubeconfig mid-session keeps the last good bound
	// instead of collapsing every label to "other".
	known, err := s.discoverer.DiscoverClusters("kubeconfig")
	if err != nil {
		for _, name := range s.discoverer.KnownClusterNames() {
			if name == cluster {
				return cluster
			}
		}
		return otherClusterLabel
	}
	for _, c := range known {
		if c.Name == cluster {
			return cluster
		}
	}
	return otherClusterLabel
}

// registerDiscoveredClusters runs one kubeconfig discovery at server
// startup so the metrics recording boundary (kubestellar-mcp#1634) holds a
// registered discovered-cluster set from the first tool call, not only
// after the session's first discovery-triggering call (kubestellar-mcp#1706).
// Before this, a cold kubestellar-ops process whose session called only
// detect_drift (with or without a "cluster" argument) never ran any path
// that registers the set - the #1702 attribution seam resolves the real
// current-context name but GetCurrentContext does not register, and the
// dispatch seam's boundedClusterLabel early-returns on an empty cluster
// argument - so every observation recorded cluster="other" for the
// process's whole life, the exact defect #1702 filed against surviving
// #1702's merge for this call pattern. The deploy binary does not share
// the gap: every fan-out funnels through ClientManager.DiscoverClusters,
// which registers on first use.
//
// The result is discarded: the call is for its SetDiscoveredClusters
// side effect (cluster.Discoverer.DiscoverClusters registers the
// discovered name set on every successful run). A failure logs and
// continues rather than failing the server: the recording boundary's
// conservative fallback then bounds every name to "other", which is
// exactly the pre-#1706 behavior for a broken kubeconfig, so a
// misconfigured startup degrades to the status quo instead of refusing
// to serve. Re-registration keeps its whole-snapshot replacement
// semantics: later discovery-triggering tool calls refresh the set as
// they always have.
func (s *Server) registerDiscoveredClusters() {
	if s.discoverer == nil {
		return
	}
	if _, err := s.discoverer.DiscoverClusters("kubeconfig"); err != nil {
		klog.Warningf("startup cluster discovery failed; metrics cluster labels bound to %q until a discovery-triggering call succeeds: %v", otherClusterLabel, err)
	}
}

func (s *Server) sendResult(id interface{}, result interface{}) {
	s.send(*protocol.NewResult(id, result))
}

// send writes resp to the transport, serialized against every other writer
// (including the rpcloop Loop's own parse-error replies) by s.mu. A response
// that cannot be marshaled is logged and dropped rather than emitting a
// partial frame. A response that cannot be written is counted inside
// rpcloop.SendResponse itself (mcpserver_response_write_failures_total,
// kubestellar-mcp#1425), so a broken stdio transport - the one failure mode
// in which every other mcpserver_* series keeps reporting success - is
// visible as a metric as well as this log line.
func (s *Server) send(resp Response) {
	if err := rpcloop.SendResponse(&s.mu, s.writer, &resp); err != nil {
		klog.Errorf("Failed to marshal MCP response: %v", err)
	}
}
