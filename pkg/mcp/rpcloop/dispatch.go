package rpcloop

import (
	"context"
	"fmt"
	"strings"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// Methods holds a server's Handlers for the MCP methods whose replies are
// server-specific. Dispatch owns every other arm of the JSON-RPC method
// table, so the two MCP servers can no longer drift on lifecycle
// notifications, ping, or unknown-method handling (see kubestellar-mcp#1017;
// pkg/deploy/mcp previously answered "ping" with -32601 and omitted the
// method name from its "Method not found" error). All three fields must be
// non-nil.
type Methods struct {
	Initialize Handler
	ToolsList  Handler
	ToolsCall  Handler
}

// notificationMethodPrefix is the JSON-RPC/MCP method namespace reserved
// for notifications: messages that carry no id and, per the spec, must not
// receive a response. The method table recognizes the lifecycle
// "initialized"/"notifications/initialized" pair by name; every other
// id-less method under this prefix is an unrecognized notification the
// server ignores (no reply, no protocol-error counter) rather than an
// unknown method, since mainstream MCP clients legitimately emit
// notifications/cancelled, notifications/roots/list_changed and
// notifications/progress on healthy sessions (kubestellar-mcp#1804).
const notificationMethodPrefix = "notifications/"

// Dispatch routes req to the matching Methods handler and returns the
// response Loop.Run should write, or nil when no reply is expected. It
// answers the "initialized"/"notifications/initialized" lifecycle
// notifications with nil, "ping" with an empty result, any other
// unrecognized method with a JSON-RPC -32601 "Method not found: <method>"
// error, and an id-less unrecognized method under the "notifications/"
// namespace with nil (an unrecognized notification is ignored, not
// rejected - see notificationMethodPrefix, kubestellar-mcp#1804).
func Dispatch(ctx context.Context, req *protocol.Request, m Methods) *protocol.Response {
	switch req.Method {
	case "initialize":
		return m.Initialize(ctx, req)
	case "initialized", "notifications/initialized":
		return nil
	case "tools/list":
		return m.ToolsList(ctx, req)
	case "tools/call":
		return m.ToolsCall(ctx, req)
	case "ping":
		return protocol.NewResult(req.ID, map[string]interface{}{})
	default:
		// The notification arm (kubestellar-mcp#1804): a JSON-RPC
		// notification - a request carrying no id - whose method sits in
		// the spec's "notifications/" namespace but is not one this
		// server implements is swallowed with no reply and no counter,
		// exactly like the lifecycle "initialized" pair above. The MCP
		// spec's notification namespace is not limited to initialized:
		// mainstream clients emit notifications/cancelled on every
		// user interrupt of an in-flight tool call,
		// notifications/roots/list_changed when their roots change, and
		// notifications/progress in newer revisions - all
		// spec-conformant traffic. Until this arm each of those took
		// the -32601 path: MCPServerProtocolErrors fired on any
		// non-zero count in 15m, so one user cancellation paged a
		// warning for a healthy session, and the wire carried a
		// "Method not found" reply addressed to an id nobody sent.
		// Servers ignore notifications they do not implement; a
		// notifications/ method that arrives WITH an id is not a
		// notification (they never carry ids and never receive
		// replies), so it keeps the counted -32601 path below - the
		// signal the alert exists to carry.
		if req.ID == nil && strings.HasPrefix(req.Method, notificationMethodPrefix) {
			return nil
		}
		// Recorded as a bounded kind, never the raw method name, so a
		// client probing with arbitrary method strings cannot widen the
		// metrics label space (see pkg/metrics package doc). The raw
		// method still reaches the client in the -32601 message below.
		metrics.RecordProtocolError(metrics.ProtocolErrorUnknownMethod)
		return protocol.NewError(req.ID, -32601, fmt.Sprintf("Method not found: %s", req.Method), nil)
	}
}
