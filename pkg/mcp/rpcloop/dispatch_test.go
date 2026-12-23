package rpcloop

import (
	"context"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

type ctxKey struct{}

// recordingMethods returns Methods whose handlers reply with a result naming
// the handler that ran, and records the ctx each handler received.
func recordingMethods(got *[]string, gotCtx *[]context.Context) Methods {
	handler := func(name string) Handler {
		return func(ctx context.Context, req *protocol.Request) *protocol.Response {
			*got = append(*got, name)
			*gotCtx = append(*gotCtx, ctx)
			return protocol.NewResult(req.ID, name)
		}
	}
	return Methods{
		Initialize: handler("initialize"),
		ToolsList:  handler("tools/list"),
		ToolsCall:  handler("tools/call"),
	}
}

func TestDispatchRoutesServerSpecificMethods(t *testing.T) {
	for _, method := range []string{"initialize", "tools/list", "tools/call"} {
		t.Run(method, func(t *testing.T) {
			var got []string
			var gotCtx []context.Context
			ctx := context.WithValue(context.Background(), ctxKey{}, method)

			resp := Dispatch(ctx, &protocol.Request{JSONRPC: "2.0", ID: 7, Method: method}, recordingMethods(&got, &gotCtx))

			require.NotNil(t, resp)
			assert.Nil(t, resp.Error)
			assert.Equal(t, method, resp.Result)
			assert.Equal(t, 7, resp.ID)
			assert.Equal(t, []string{method}, got)
			require.Len(t, gotCtx, 1)
			assert.Equal(t, method, gotCtx[0].Value(ctxKey{}), "handler must receive the ctx passed to Dispatch")
		})
	}
}

func TestDispatchLifecycleNotificationsReturnNil(t *testing.T) {
	for _, method := range []string{"initialized", "notifications/initialized"} {
		t.Run(method, func(t *testing.T) {
			var got []string
			var gotCtx []context.Context

			resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", Method: method}, recordingMethods(&got, &gotCtx))

			assert.Nil(t, resp)
			assert.Empty(t, got, "no server handler should run for a lifecycle notification")
		})
	}
}

func TestDispatchPingReturnsEmptyResult(t *testing.T) {
	var got []string
	var gotCtx []context.Context

	resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", ID: "ping-1", Method: "ping"}, recordingMethods(&got, &gotCtx))

	require.NotNil(t, resp)
	assert.Nil(t, resp.Error)
	assert.Equal(t, "ping-1", resp.ID)
	assert.Equal(t, map[string]interface{}{}, resp.Result)
	assert.Empty(t, got)
}

func TestDispatchUnknownMethodReturnsMethodNotFound(t *testing.T) {
	var got []string
	var gotCtx []context.Context

	resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", ID: 3, Method: "bogus/method"}, recordingMethods(&got, &gotCtx))

	require.NotNil(t, resp)
	require.NotNil(t, resp.Error)
	assert.Equal(t, 3, resp.ID)
	assert.Equal(t, -32601, resp.Error.Code)
	assert.Equal(t, "Method not found: bogus/method", resp.Error.Message)
	assert.Nil(t, resp.Result)
	assert.Empty(t, got)
}

// TestDispatchUnknownMethodRecordsMetric covers the metrics half of the
// -32601 arm: until mcpserver_protocol_errors_total existed, a client stuck
// calling a mistyped or version-mismatched method name was indistinguishable
// from an idle server in every mcpserver_* series, since no server-specific
// handler ever ran.
func TestDispatchUnknownMethodRecordsMetric(t *testing.T) {
	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))

	var got []string
	var gotCtx []context.Context

	resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", ID: 4, Method: "bogus/method"}, recordingMethods(&got, &gotCtx))

	require.NotNil(t, resp)
	require.NotNil(t, resp.Error)

	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))
	assert.Equal(t, before+1, after, "an unrecognized method must record exactly one unknown_method increment")
}

// TestDispatchKnownMethodDoesNotRecordMetric guards against over-counting:
// every routed method (including ping, which Dispatch answers itself) must
// leave the unknown_method series untouched.
func TestDispatchKnownMethodDoesNotRecordMetric(t *testing.T) {
	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))

	var got []string
	var gotCtx []context.Context

	resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", ID: 5, Method: "ping"}, recordingMethods(&got, &gotCtx))
	require.NotNil(t, resp)
	assert.Nil(t, resp.Error)

	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))
	assert.Equal(t, before, after, "a known method must not record an unknown_method increment")
}

// TestDispatchNotificationPrefixReturnsNilWithoutMetric pins the
// notification arm of the method table's default case
// (kubestellar-mcp#1804): a JSON-RPC notification - a request carrying no
// id - whose method sits in the spec's "notifications/" namespace but is
// not one this server implements must be swallowed, exactly like the
// lifecycle "initialized"/"notifications/initialized" pair. Until this
// arm, a healthy client session in which the user cancels one in-flight
// tool call sent "notifications/cancelled" (emitted by every mainstream
// MCP client on interrupt), took the -32601 unknown-method path: the
// counter's unknown_method kind incremented, MCPServerProtocolErrors
// fired on it (any non-zero count in 15m), and the wire carried a
// "Method not found" reply addressed to an id nobody sent - while the
// alert's numerator was meant to carry "a client that cannot make a
// single valid request", not spec-conformant traffic.
func TestDispatchNotificationPrefixReturnsNilWithoutMetric(t *testing.T) {
	for _, method := range []string{"notifications/cancelled", "notifications/roots/list_changed", "notifications/progress", "notifications/something-not-in-any-spec"} {
		t.Run(method, func(t *testing.T) {
			before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))

			var got []string
			var gotCtx []context.Context

			resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", Method: method, Params: []byte(`{"requestId":7}`)}, recordingMethods(&got, &gotCtx))

			assert.Nil(t, resp, "a notification in the notifications/ namespace must produce no reply")
			assert.Empty(t, got, "no server handler should run for an unrecognized notification")

			after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))
			assert.Equal(t, before, after, "an unrecognized notifications/ notification must not record an unknown_method increment")
		})
	}
}

// TestDispatchNotificationPrefixWithIDRecordsUnknownMethod guards the
// boundary of the notification arm from the other side: the arm keys on
// the method namespace, not on "any method I do not know". A request
// carrying an id and naming a notifications/ method is a spec violation
// (notifications never carry ids and never receive replies), so it keeps
// taking the -32601 path and stays counted - the signal
// MCPServerProtocolErrors exists to carry. Without this arm the prefix
// guard would silently swallow that violation too.
func TestDispatchNotificationPrefixWithIDRecordsUnknownMethod(t *testing.T) {
	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))

	var got []string
	var gotCtx []context.Context

	resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", ID: 8, Method: "notifications/cancelled"}, recordingMethods(&got, &gotCtx))

	require.NotNil(t, resp, "a notifications/ method carrying an id is a request and must get the -32601 reply")
	require.NotNil(t, resp.Error)
	assert.Equal(t, -32601, resp.Error.Code)

	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))
	assert.Equal(t, before+1, after, "an id-bearing notifications/ method must record exactly one unknown_method increment")
}

// TestDispatchNilIDMethodOutsideNotificationNamespaceRecordsUnknownMethod
// pins the other boundary: an id-less method outside the notifications/
// namespace is not a notification any MCP revision defines, so it keeps
// the -32601 unknown-method reply and the counter increment. The arm is
// scoped to the notification namespace, not to "no id", so a client
// sending a bare non-notification method without an id (a spec violation
// on its own - a request without an id is not a request either) remains
// the counted, replied-to defect it always was.
func TestDispatchNilIDMethodOutsideNotificationNamespaceRecordsUnknownMethod(t *testing.T) {
	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))

	var got []string
	var gotCtx []context.Context

	resp := Dispatch(context.Background(), &protocol.Request{JSONRPC: "2.0", Method: "bogus/method"}, recordingMethods(&got, &gotCtx))

	require.NotNil(t, resp, "an id-less method outside notifications/ must keep the -32601 reply")
	require.NotNil(t, resp.Error)
	assert.Equal(t, -32601, resp.Error.Code)

	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorUnknownMethod)))
	assert.Equal(t, before+1, after, "an id-less non-notification method must record exactly one unknown_method increment")
}
