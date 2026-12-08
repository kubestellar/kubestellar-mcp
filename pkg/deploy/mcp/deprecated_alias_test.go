package mcp

import (
	"context"
	"flag"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// TestHandleToolCallDeprecatedAlias pins the deploy server's half of the
// v1.0 deprecation cycle (kubestellar-mcp#1469): a tools/call naming a
// registered deprecated alias dispatches the replacement tool's handler,
// records the mcpserver_deprecated_tool_calls_total counter under the old
// name, and emits one structured deprecation log line carrying the
// replacement and the removal version.
func TestHandleToolCallDeprecatedAlias(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{"alpha": "https://alpha.invalid"})
	server.RegisterDeprecatedTool("helm_rolls_back", "helm_rollback", "v0.9.27", "v0.11.0")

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

	before := deprecatedToolCallsTotalFor(t, "helm_rolls_back")

	resp := server.handleToolCall(context.Background(), &protocol.Request{
		JSONRPC: "2.0",
		ID:      1,
		Params: mustMarshalJSON(t, map[string]interface{}{
			"name":      "helm_rolls_back",
			"arguments": map[string]interface{}{},
		}),
	})
	require.NotNil(t, resp)
	// The alias must reach the replacement's handler (empty args produce
	// its validation error content), not the "Unknown tool" JSON-RPC arm.
	assert.Nil(t, resp.Error)
	payload, ok := resp.Result.(map[string]interface{})
	require.True(t, ok, "result is not a map")
	assert.Equal(t, true, payload["isError"], "helm_rollback with empty args should fail validation content")

	after := deprecatedToolCallsTotalFor(t, "helm_rolls_back")
	assert.Greater(t, after, before, "mcpserver_deprecated_tool_calls_total should increase for the alias's old name")

	klog.Flush()
	logged := buf.String()
	assert.Contains(t, logged, "deprecated tool alias called")
	assert.Contains(t, logged, "helm_rolls_back")
	assert.Contains(t, logged, "helm_rollback")
	assert.Contains(t, logged, "v0.11.0")
}

// TestRegisterDeprecatedToolUnknownTargetPanics pins the fail-fast
// contract: an alias whose replacement names no registered tool panics at
// registration rather than dispatching nothing at the first client call.
func TestRegisterDeprecatedToolUnknownTargetPanics(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{})
	defer func() {
		r := recover()
		require.NotNil(t, r, "RegisterDeprecatedTool with an unregistered target should panic")
		assert.Contains(t, fmt.Sprint(r), "is not a registered tool")
	}()
	server.RegisterDeprecatedTool("old_thing", "definitely_not_a_tool_xyz", "v0.9.27", "v0.11.0")
}

// TestHandleListToolsIncludesDeprecatedAlias pins the tools/list half: the
// alias stays discoverable until its removal version and its description
// carries the deprecation notice naming the replacement.
func TestHandleListToolsIncludesDeprecatedAlias(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{"alpha": "https://alpha.invalid"})
	server.RegisterDeprecatedTool("helm_rolls_back", "helm_rollback", "v0.9.27", "v0.11.0")

	resp := server.handleListTools(&protocol.Request{JSONRPC: "2.0", ID: 1})
	require.NotNil(t, resp)

	payload := resp.Result.(map[string]interface{})
	tools := payload["tools"].([]map[string]interface{})
	require.NotEmpty(t, tools)

	found := false
	for _, tool := range tools {
		if tool["name"] == "helm_rolls_back" {
			found = true
			desc, _ := tool["description"].(string)
			assert.Contains(t, desc, "DEPRECATED since v0.9.27")
			assert.Contains(t, desc, "helm_rollback")
			assert.Contains(t, desc, "v0.11.0")
		}
	}
	assert.True(t, found, "tools/list should still serve the deprecated alias")
}

// deprecatedToolCallsTotalFor reads the current value of the sunset
// counter's series for one tool name from the package's test registry.
func deprecatedToolCallsTotalFor(t *testing.T, tool string) float64 {
	t.Helper()
	families, err := metrics.Registry.Gather()
	require.NoError(t, err)
	for _, family := range families {
		if family.GetName() != "mcpserver_deprecated_tool_calls_total" {
			continue
		}
		for _, m := range family.GetMetric() {
			for _, l := range m.GetLabel() {
				if l.GetName() == "tool" && l.GetValue() == tool {
					return m.GetCounter().GetValue()
				}
			}
		}
	}
	return 0
}
