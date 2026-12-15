package rpcloop

import (
	"context"
	"encoding/json"
	"fmt"

	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// InvalidParamsCode is the JSON-RPC error code the shared tools/call
// skeleton replies for a "tools/call" whose params object failed decoding.
const InvalidParamsCode = -32602

// UnknownToolCode is the single JSON-RPC error code BOTH servers reply
// for a decoded "tools/call" naming no registered tool
// (kubestellar-mcp#1643): -32602, the code kubestellar-ops always used.
// A tool name is a parameter of the call, so an unregistered name is an
// invalid parameter, not an unknown method (-32601 is reserved for the
// method table's "Method not found" arm in Dispatch); more importantly,
// one code across both binaries means a client library branching on
// JSON-RPC error codes sees one behavior. Until #1643,
// kubestellar-deploy replied -32601 here - a wire-visible divergence of
// the exact class this skeleton exists to make impossible.
const UnknownToolCode = -32602

// ToolAlias describes one registered deprecated tool-name alias for the
// shared tools/call skeleton's record/log leg (the v1.0 deprecation
// cycle, kubestellar-mcp#1469). It is the transport-neutral projection of
// handlers.DeprecatedAlias (kubestellar-ops) and deploy's deprecatedAlias
// record (kubestellar-deploy): the skeleton records the sunset counter
// under OldName and logs the migration target, so both servers share one
// leg instead of two drifting mirrors.
type ToolAlias struct {
	// OldName is the alias - the name the client actually sent.
	OldName string
	// NewName is the tool's current name, shown in the deprecation log.
	NewName string
	// SinceVersion is the release the rename (and this alias) landed in.
	SinceVersion string
	// RemovalVersion is the release the old name stops resolving in.
	RemovalVersion string
}

// ToolsCallMethods is a server's per-arm half of the shared "tools/call"
// skeleton (kubestellar-mcp#1643), the same struct-of-funcs shape
// Methods uses for the method table. The skeleton owns every
// cross-cutting concern inside the tools/call body - the params-decode
// failure reply, the InstrumentToolCall wrap, the unknown-tool reply
// code, and the deprecated-alias record/log leg - so the two servers can
// no longer drift on any of them (the #1017 extraction deliberately
// stopped at the method table, leaving every concern below it a two-site
// implementation; three drift instances followed: the #1495/bcdb828
// alias-schema mismatch, and the live unknown-tool code split and
// per-call registry rebuild this landed with). Each server supplies only
// its decode, lookup-plus-invocation, and reply shaping, keeping its own
// handler and ToolDef signature (the shape reconciliation #1017's
// verification explicitly left out of scope stays out).
type ToolsCallMethods struct {
	// Decode decodes a tools/call params object into the server's own
	// params shape, returning the requested tool name, the bounded
	// cluster label for span/metrics attribution ("" when the call has
	// no single-cluster scope), the decoded params for later use by
	// LookupAndInvoke, or a non-nil error when the params do not decode.
	// A decode error gets the shared -32602 "Invalid params" reply and
	// the invalid_params protocol-error counter; the server's params
	// type stays its own (kubestellar-ops decodes arguments as a map,
	// kubestellar-deploy as raw JSON), so what counts as undecodable
	// remains each server's contract.
	Decode func(raw json.RawMessage) (name, cluster string, params interface{}, err error)
	// Alias returns the deprecated alias registered under name, if any.
	// The skeleton records the mcpserver_deprecated_tool_calls_total
	// counter and the structured deprecation log line from the record,
	// so both servers share one leg; LookupAndInvoke remains responsible
	// for resolving the alias to its replacement's handler.
	Alias func(name string) (ToolAlias, bool)
	// LookupAndInvoke resolves name (through any deprecated alias) and
	// invokes the handler using the traced ctx it is handed, reporting
	// the outcome. Found=false means no registered tool or alias
	// matched; the skeleton then replies the shared unknown-tool error
	// and InstrumentToolCall records the unknown_tool protocol error.
	// The returned reply is passed verbatim to Reply on the found path.
	LookupAndInvoke func(ctx context.Context, params interface{}) (reply interface{}, outcome ToolCallOutcome)
	// Reply shapes the wire response for a completed (found) call from
	// the handler's reply and outcome. Each server keeps its own result
	// shape (kubestellar-ops: a typed CallToolResult; kubestellar-deploy:
	// the content-block map), which #1017 left unreconciled and #1643
	// keeps that way.
	Reply func(req *protocol.Request, reply interface{}, outcome ToolCallOutcome) *protocol.Response
}

// ToolsCall is the shared "tools/call" body both servers dispatch
// through (kubestellar-mcp#1643): decode params (replying the shared
// -32602 "Invalid params" and recording the invalid_params counter on
// failure), wrap the dispatch in InstrumentToolCall, run the
// deprecated-alias record/log leg for a call that resolved through an
// alias, and reply the single shared unknown-tool code when the lookup
// found nothing. m supplies the per-server decode, lookup, and reply
// shaping (see ToolsCallMethods).
func ToolsCall(ctx context.Context, req *protocol.Request, m ToolsCallMethods) *protocol.Response {
	name, cluster, params, err := m.Decode(req.Params)
	if err != nil {
		// Recorded here because this reply happens before
		// InstrumentToolCall runs: an undecodable params object never
		// reaches the tool-call counters, so without this the request is
		// invisible to metrics entirely (see pkg/metrics package doc).
		metrics.RecordProtocolError(metrics.ProtocolErrorInvalidParams)
		return protocol.NewError(req.ID, InvalidParamsCode, "Invalid params", nil)
	}

	var reply interface{}

	outcome := InstrumentToolCall(ctx, name, cluster, func(ctx context.Context) ToolCallOutcome {
		// The v1.0 deprecation cycle (kubestellar-mcp#1469): a call that
		// resolved through a deprecated alias records the sunset counter
		// and one structured log line carrying the migration target, so
		// the removal decision is data-driven rather than a guessed
		// date. Recorded inside the dispatch closure, after decode but
		// before the handler runs, so a call through an alias that then
		// fails is still counted as a deprecated call. One leg in this
		// skeleton replaces the two per-server mirrors that #1495
		// landed in the same PR with divergent shapes (#1643).
		if alias, ok := m.Alias(name); ok {
			metrics.RecordDeprecatedToolCall(alias.OldName)
			klog.V(2).InfoS("deprecated tool alias called",
				"tool", alias.OldName,
				"replacement", alias.NewName,
				"deprecated_since", alias.SinceVersion,
				"removal_version", alias.RemovalVersion)
		}

		var dispatched ToolCallOutcome
		reply, dispatched = m.LookupAndInvoke(ctx, params)
		return dispatched
	})

	if !outcome.Found {
		return protocol.NewError(req.ID, UnknownToolCode, fmt.Sprintf("Unknown tool: %s", name), nil)
	}

	return m.Reply(req, reply, outcome)
}
