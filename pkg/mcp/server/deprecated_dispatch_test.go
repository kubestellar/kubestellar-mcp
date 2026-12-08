package server

import (
	"bytes"
	"encoding/json"
	"flag"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/cluster"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// TestHandleToolsCallDeprecatedAlias pins the v1.0 deprecation-cycle
// dispatch leg (kubestellar-mcp#1469): a tools/call naming a registered
// deprecated alias must execute the replacement tool's handler, return its
// result, record the mcpserver_deprecated_tool_calls_total counter under
// the old name, and emit one structured deprecation log line carrying the
// replacement and the removal version.
func TestHandleToolsCallDeprecatedAlias(t *testing.T) {
	RegisterDeprecatedTool("list_clusters_alias_test", "list_clusters", "v0.9.27", "v0.11.0")

	// klog defaults to --logtostderr=true and the deprecation line is
	// V(2)-gated, so disable the former and raise verbosity before
	// capturing, matching captureKlog's pattern in rpcloop_test.go.
	var buf bytes.Buffer
	fs := flag.NewFlagSet("test", flag.ContinueOnError)
	klog.InitFlags(fs)
	require.NoError(t, fs.Set("logtostderr", "false"))
	require.NoError(t, fs.Set("v", "2"))
	klog.SetOutput(&buf)
	defer klog.SetOutput(nil)

	// Count the sunset counter before the call so the assertion is about
	// the delta this call makes, not the absolute value other tests in
	// this package may have moved.
	before := deprecatedToolCallsTotalFor(t, "list_clusters_alias_test")

	result, rpcErr := callTool(t, &Server{
		discoverer: stubDiscoverer{discoverClusters: func(source string) ([]cluster.ClusterInfo, error) {
			return []cluster.ClusterInfo{{Name: "alpha", Context: "alpha", Source: "kubeconfig", Server: "https://alpha", Current: true, Status: "Healthy"}}, nil
		}},
	}, "list_clusters_alias_test", map[string]interface{}{"source": "all"})
	require.Nil(t, rpcErr, "deprecated alias call should dispatch, not error")
	assert.Contains(t, result.Content[0].Text, "Discovered clusters:", "alias should return the replacement tool's result")

	after := deprecatedToolCallsTotalFor(t, "list_clusters_alias_test")
	assert.Greater(t, after, before, "mcpserver_deprecated_tool_calls_total should increase for the alias's old name")

	klog.Flush()
	logged := buf.String()
	assert.Contains(t, logged, "deprecated tool alias called", "structured deprecation log line should be emitted")
	assert.Contains(t, logged, "list_clusters_alias_test")
	assert.Contains(t, logged, "list_clusters")
	assert.Contains(t, logged, "v0.11.0")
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

// TestHandleToolsListIncludesDeprecatedAlias pins the tools/list half: the
// alias stays discoverable until its removal version, its description
// carries the deprecation notice, and its entry decodes into the protocol
// Tool shape clients consume.
func TestHandleToolsListIncludesDeprecatedAlias(t *testing.T) {
	// A different old name than the dispatch test's alias: both tests
	// register into the shared package-level registry, and a second
	// registration of the same old name panics by design (the duplicate
	// guard pinned in handlers' TestRegistry_RegisterDeprecatedAlias).
	RegisterDeprecatedTool("list_clusters_legacy_test", "list_clusters", "v0.9.27", "v0.11.0")

	var buf bytes.Buffer
	s := &Server{writer: &buf}
	s.handleToolsList(&Request{ID: "tools-dep-1"})

	responses := decodeResponses(t, buf.String())
	require.Len(t, responses, 1)
	require.Nil(t, responses[0].Error)

	var result ToolsListResult
	require.NoError(t, json.Unmarshal(responses[0].Result, &result))

	found := false
	for _, tool := range result.Tools {
		if tool.Name == "list_clusters_legacy_test" {
			found = true
			assert.Contains(t, tool.Description, "DEPRECATED since v0.9.27")
			assert.Contains(t, tool.Description, "use \"list_clusters\" instead")
			assert.Contains(t, tool.Description, "v0.11.0")
		}
	}
	assert.True(t, found, "tools/list should still serve the deprecated alias")
	assert.Contains(t, result.Tools[len(result.Tools)-1].Name, "_test",
		"the alias entry should be appended after the registered tools")
	assert.Equal(t, "object", result.Tools[len(result.Tools)-1].InputSchema.Type,
		"the alias entry carries an empty object schema (the replacement defines the contract), matching every other listed tool")
}
