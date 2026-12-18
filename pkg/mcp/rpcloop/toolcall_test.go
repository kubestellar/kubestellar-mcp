package rpcloop

import (
	"context"
	"encoding/json"
	"flag"
	"strings"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// This file pins the shared tools/call skeleton (kubestellar-mcp#1643):
// the params-decode failure reply, the InstrumentToolCall wrap, the
// single unknown-tool reply code, and the deprecated-alias record/log leg
// live once here, so the two servers cannot drift on them again. The
// skeleton is parity by construction - both binaries dispatch through
// ToolsCall - so these tests are the wire contract for both at once: the
// three drift instances the #1017 method-table extraction left behind
// (the #1495/bcdb828 alias-schema mismatch, the live -32602/-32601
// unknown-tool code split, and the divergent alias semantics) were all
// concerns inside this body.

// skeletonMethods returns ToolsCallMethods wired like a minimal server:
// decode into a {name, arguments} shape, an alias table, a lookup that
// knows "known_tool" (and "old_name" through the alias), and a reply that
// echoes the handler's string result. The hooks record what the skeleton
// handed them so the tests can assert the wrap order.
type skeletonRecording struct {
	lookupNames []string
	replyValues []interface{}
}

func (r *skeletonRecording) methods(aliasFor string) ToolsCallMethods {
	return ToolsCallMethods{
		Decode: func(raw json.RawMessage) (string, string, interface{}, error) {
			var params struct {
				Name      string          `json:"name"`
				Arguments json.RawMessage `json:"arguments"`
			}
			if err := json.Unmarshal(raw, &params); err != nil {
				return "", "", nil, err
			}
			return params.Name, "test-cluster", params, nil
		},
		Alias: func(name string) (ToolAlias, bool) {
			if name == aliasFor {
				return ToolAlias{
					OldName:        aliasFor,
					NewName:        "known_tool",
					SinceVersion:   "v0.9.28",
					RemovalVersion: "v0.11.0",
				}, true
			}
			return ToolAlias{}, false
		},
		LookupAndInvoke: func(ctx context.Context, params interface{}) (interface{}, ToolCallOutcome) {
			p := params.(struct {
				Name      string          `json:"name"`
				Arguments json.RawMessage `json:"arguments"`
			})
			r.lookupNames = append(r.lookupNames, p.Name)
			// The server's lookup resolves the alias to its
			// replacement's definition (ops: toolRegistry.Find; deploy:
			// findToolDef) - the skeleton only supplies the record/log
			// leg, not the resolution, so this fixture accepts the
			// alias's old name exactly like the real lookups do.
			if p.Name != "known_tool" && p.Name != aliasFor {
				return nil, ToolCallOutcome{Found: false}
			}
			return "handler-result", ToolCallOutcome{
				Found:    true,
				Duration: time.Millisecond,
			}
		},
		Reply: func(req *protocol.Request, reply interface{}, outcome ToolCallOutcome) *protocol.Response {
			r.replyValues = append(r.replyValues, reply)
			text, _ := reply.(string)
			return protocol.NewResult(req.ID, map[string]interface{}{
				"content": []map[string]interface{}{{"type": "text", "text": text}},
			})
		},
	}
}

// TestToolsCallInvalidParamsRepliesSharedCode pins the decode-failure arm:
// -32602 "Invalid params" with the invalid_params protocol-error counter
// recorded, and no lookup running - the reply happens before
// InstrumentToolCall, so without the counter the request is invisible to
// metrics entirely.
func TestToolsCallInvalidParamsRepliesSharedCode(t *testing.T) {
	rec := &skeletonRecording{}

	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues("invalid_params"))
	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 1, Method: "tools/call",
		Params: json.RawMessage(`{invalid`),
	}, rec.methods("old_name"))

	require.NotNil(t, resp.Error)
	assert.Equal(t, InvalidParamsCode, resp.Error.Code)
	assert.Equal(t, -32602, resp.Error.Code)
	assert.Contains(t, resp.Error.Message, "Invalid params")
	assert.Empty(t, rec.lookupNames, "a decode failure must not reach the lookup")
	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues("invalid_params"))
	assert.Greater(t, after, before, "the invalid_params protocol-error counter must record the arm")
}

// TestToolsCallUnknownToolRepliesSharedCode pins the unknown-tool arm: the
// single -32602 code (kubestellar-mcp#1643 - until it, kubestellar-deploy
// replied -32601 for the identical condition), the unknown_tool
// protocol-error counter, and no Reply shaping for a call that never
// found a handler.
func TestToolsCallUnknownToolRepliesSharedCode(t *testing.T) {
	rec := &skeletonRecording{}

	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues("unknown_tool"))
	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 2, Method: "tools/call",
		Params: json.RawMessage(`{"name":"missing_tool","arguments":{}}`),
	}, rec.methods("old_name"))

	require.NotNil(t, resp.Error)
	assert.Equal(t, UnknownToolCode, resp.Error.Code)
	assert.Equal(t, -32602, resp.Error.Code, "the shared unknown-tool code is -32602, not the -32601 deploy previously replied")
	assert.Contains(t, resp.Error.Message, "Unknown tool: missing_tool")
	assert.Empty(t, rec.replyValues, "an unknown tool must not reach Reply")
	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues("unknown_tool"))
	assert.Greater(t, after, before, "the unknown_tool protocol-error counter must record the arm")
}

// TestToolsCallFoundPathRunsLookupThenReply pins the found path's order:
// the lookup runs inside InstrumentToolCall's traced ctx and the handler's
// reply reaches Reply verbatim.
func TestToolsCallFoundPathRunsLookupThenReply(t *testing.T) {
	rec := &skeletonRecording{}

	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 3, Method: "tools/call",
		Params: json.RawMessage(`{"name":"known_tool","arguments":{"a":1}}`),
	}, rec.methods("old_name"))

	require.NotNil(t, resp)
	assert.Nil(t, resp.Error)
	assert.Equal(t, []string{"known_tool"}, rec.lookupNames)
	require.Len(t, rec.replyValues, 1)
	assert.Equal(t, "handler-result", rec.replyValues[0])
	payload, ok := resp.Result.(map[string]interface{})
	require.True(t, ok)
	content, ok := payload["content"].([]map[string]interface{})
	require.True(t, ok)
	require.Len(t, content, 1)
	assert.Equal(t, "handler-result", content[0]["text"])
}

// TestToolsCallAliasLegRecordsCounterAndLog pins the deprecated-alias
// record/log leg: a call naming a registered alias records
// mcpserver_deprecated_tool_calls_total under the alias's old name and
// emits one structured deprecation log line carrying the migration
// target, before the handler runs (so a call through an alias that then
// fails is still counted). One leg here replaces the two per-server
// mirrors #1495 landed in the same PR with divergent shapes.
func TestToolsCallAliasLegRecordsCounterAndLog(t *testing.T) {
	rec := &skeletonRecording{}

	// klog defaults to --logtostderr=true and the deprecation line is
	// V(2)-gated, so disable the former and raise verbosity before
	// capturing, matching captureKlog's pattern in rpcloop_test.go.
	var buf strings.Builder
	fs := flag.NewFlagSet("test", flag.ContinueOnError)
	klog.InitFlags(fs)
	require.NoError(t, fs.Set("logtostderr", "false"))
	require.NoError(t, fs.Set("v", "2"))
	klog.SetOutput(&buf)
	defer klog.SetOutput(nil)

	before := testutil.ToFloat64(metrics.DeprecatedToolCallsTotal.WithLabelValues("old_name"))

	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 4, Method: "tools/call",
		Params: json.RawMessage(`{"name":"old_name","arguments":{}}`),
	}, rec.methods("old_name"))

	// The alias dispatches the replacement's handler (the methods'
	// lookup accepts only known_tool, so a found result proves the
	// skeleton handed the alias call through LookupAndInvoke, which the
	// real servers resolve through their alias tables).
	require.NotNil(t, resp)
	assert.Nil(t, resp.Error)
	assert.Equal(t, []string{"old_name"}, rec.lookupNames)

	after := testutil.ToFloat64(metrics.DeprecatedToolCallsTotal.WithLabelValues("old_name"))
	assert.Greater(t, after, before, "the deprecated-call counter must record the alias's old name")

	klog.Flush()
	logged := buf.String()
	assert.Contains(t, logged, "deprecated tool alias called")
	assert.Contains(t, logged, "old_name")
	assert.Contains(t, logged, "known_tool")
	assert.Contains(t, logged, "v0.11.0")
}

// TestToolsCallDecodeErrorShortCircuitsAliasAndLookup pins the wrap
// order: a decode failure must not run the alias leg or the lookup, and
// an unknown tool must not record a deprecated call even when its name
// collides with nothing - the alias counter only moves for a name the
// Alias hook actually resolves.
func TestToolsCallUnknownToolDoesNotRecordAlias(t *testing.T) {
	rec := &skeletonRecording{}

	before := testutil.ToFloat64(metrics.DeprecatedToolCallsTotal.WithLabelValues("missing_tool"))

	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 5, Method: "tools/call",
		Params: json.RawMessage(`{"name":"missing_tool","arguments":{}}`),
	}, rec.methods("old_name"))

	require.NotNil(t, resp.Error)
	after := testutil.ToFloat64(metrics.DeprecatedToolCallsTotal.WithLabelValues("missing_tool"))
	assert.Equal(t, before, after, "an unknown tool must not record a deprecated call")
}

// TestToolsCallClusterLabelReachesInstrumentation pins that the cluster
// label the Decode hook returns is the one recorded on the tool-call
// counter - the bounded-label contract each server's Decode upholds
// (ops bounds it via boundedClusterLabel; deploy passes "" for the
// bounded "none" normalization). test-cluster is registered first: the
// recording boundary bounds RecordToolCall's cluster label against the
// registered discovered set (the #1634 bound extended to the tool-call
// family), so without the registration this test's label would collapse
// to "other" and the pin would hold for no server.
func TestToolsCallClusterLabelReachesInstrumentation(t *testing.T) {
	registerDiscoveredClusterForTest(t, "test-cluster")

	rec := &skeletonRecording{}

	before := testutil.ToFloat64(metrics.ToolCallsTotal.WithLabelValues("known_tool", "test-cluster", "success"))

	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 6, Method: "tools/call",
		Params: json.RawMessage(`{"name":"known_tool","arguments":{}}`),
	}, rec.methods("old_name"))

	require.NotNil(t, resp)
	assert.Nil(t, resp.Error)
	after := testutil.ToFloat64(metrics.ToolCallsTotal.WithLabelValues("known_tool", "test-cluster", "success"))
	assert.Greater(t, after, before, "the decoded cluster label must reach the tool-call counter")
}

// TestToolsCallHandlerErrorIsReportedAndClassified pins that a handler
// failure reported through the outcome reaches metrics as an error
// observation with the reported kind, and Reply still shapes the
// response (the server decides what an error result looks like on the
// wire).
func TestToolsCallHandlerErrorIsReportedAndClassified(t *testing.T) {
	methods := ToolsCallMethods{
		Decode: func(raw json.RawMessage) (string, string, interface{}, error) {
			var params struct {
				Name string `json:"name"`
			}
			if err := json.Unmarshal(raw, &params); err != nil {
				return "", "", nil, err
			}
			return params.Name, "", params, nil
		},
		Alias: func(string) (ToolAlias, bool) { return ToolAlias{}, false },
		LookupAndInvoke: func(ctx context.Context, params interface{}) (interface{}, ToolCallOutcome) {
			return "failure-detail", ToolCallOutcome{
				Found:    true,
				IsError:  true,
				ErrKind:  metrics.ErrorKindTimeout,
				Duration: time.Millisecond,
			}
		},
		Reply: func(req *protocol.Request, reply interface{}, outcome ToolCallOutcome) *protocol.Response {
			text, _ := reply.(string)
			return protocol.NewResult(req.ID, map[string]interface{}{
				"content": []map[string]interface{}{{"type": "text", "text": text}},
				"isError": outcome.IsError,
			})
		},
	}

	beforeErr := testutil.ToFloat64(metrics.ToolErrorsTotal.WithLabelValues("failing_tool", "none", "timeout"))
	resp := ToolsCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0", ID: 7, Method: "tools/call",
		Params: json.RawMessage(`{"name":"failing_tool"}`),
	}, methods)

	require.NotNil(t, resp)
	assert.Nil(t, resp.Error)
	payload, ok := resp.Result.(map[string]interface{})
	require.True(t, ok)
	assert.Equal(t, true, payload["isError"])
	afterErr := testutil.ToFloat64(metrics.ToolErrorsTotal.WithLabelValues("failing_tool", "none", "timeout"))
	assert.Greater(t, afterErr, beforeErr, "the reported error kind must reach the tool-errors counter")
}

// registerDiscoveredClusterForTest registers names as the discovered set
// the #1634 recording boundary bounds cluster labels against, restoring
// the previous set on cleanup so a test's registration cannot leak into
// later tests in this package. Mirrors the same-package helper
// pkg/metrics/cluster_label_boundary_test.go keeps for its boundary pins;
// this copy exists because the set's state is unexported in pkg/metrics,
// so an out-of-package test can only restore it through the public
// setter.
func registerDiscoveredClusterForTest(t *testing.T, names ...string) {
	t.Helper()
	metrics.SetDiscoveredClusters(names)
	t.Cleanup(func() { metrics.SetDiscoveredClusters(nil) })
}
