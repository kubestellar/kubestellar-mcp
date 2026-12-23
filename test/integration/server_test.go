//go:build integration

package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server"
)

// TestMCPServerWireCycle drives the production kubestellar-ops MCP server
// end-to-end over its real wire composition (kubestellar-mcp#1679): the
// Server constructed by NewServer with the envtest kubeconfig, the shared
// rpcloop framing/dispatch underneath Run, and the real envtest-backed tool
// handlers behind handlers.Deps - one process, one pipe pair, no stubbed
// seams. The suite's other files dispatch tool handlers through
// handlers.Registry.Find directly; this file is the only place the
// composition the binary actually serves - rpcloop.NewLoop on the server's
// transport, the shared method table, tools/call through the real
// InstrumentToolCall wrap - runs at all.
//
// The transport seam is Server.SetTransport, the exported form of the
// reader/writer fields the in-package unit tests set directly; stdin/stdout
// stay the defaults for the real binary.
func TestMCPServerWireCycle(t *testing.T) {
	kubeconfigPath := writeIntegrationKubeconfig(t)

	// One request stream covering the whole cycle: the malformed line
	// first (the -32700 arm must not stop the loop), then initialize,
	// the initialized notification (no reply expected), an unrecognized
	// notification (notifications/cancelled, the method every
	// mainstream MCP client emits when the user interrupts a call -
	// must produce no reply and no protocol-error count,
	// kubestellar-mcp#1804), tools/list, a real tools/call of
	// list_clusters against envtest, ping, and an unknown method.
	requests := strings.Join([]string{
		`{not-json}`,
		`{"jsonrpc":"2.0","id":"init-1","method":"initialize"}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99}}`,
		`{"jsonrpc":"2.0","id":"list-1","method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":"call-1","method":"tools/call","params":{"name":"list_clusters","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":"ping-1","method":"ping"}`,
		`{"jsonrpc":"2.0","id":"missing-1","method":"definitely/not/a/method"}`,
	}, "\n") + "\n"

	// A plain bytes.Buffer is safe here for the same reason the unit
	// tests' is: every write to it - handler replies through s.send and
	// the Loop's parse-error replies - is serialized on the server's own
	// mutex (Run hands it to Loop.SetWriteMutex), and the test reads the
	// buffer only after Run returns.
	var output bytes.Buffer
	s := server.NewServer(kubeconfigPath)
	s.SetTransport(strings.NewReader(requests), &output)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	require.NoError(t, s.Run(ctx), "server Run must exit cleanly on input EOF")

	responses := decodeWireResponses(t, output.String())
	require.Len(t, responses, 6, "one reply per request except the two notifications (initialized and the unrecognized notifications/cancelled, kubestellar-mcp#1804): %s", output.String())

	// 1. The malformed line produced the -32700 parse error and did not
	// stop the loop: every later request still got its reply.
	parseErr := responses[0]
	require.NotNil(t, parseErr.Error)
	assert.Equal(t, -32700, parseErr.Error.Code)
	assert.Equal(t, "Parse error", parseErr.Error.Message)
	assert.Nil(t, parseErr.ID, "parse-error replies carry a null id")

	// 2. initialize: the real handshake shape, serverInfo.name and the
	// protocol version.
	init := responses[1]
	require.Nil(t, init.Error)
	require.NotNil(t, init.Result)
	var initResult protocol.InitializeResult
	require.NoError(t, json.Unmarshal(init.Result, &initResult))
	assert.Equal(t, "kubestellar-ops", initResult.ServerInfo.Name)
	assert.Equal(t, protocol.MCPVersion, initResult.ProtocolVersion)
	require.NotNil(t, initResult.Capabilities.Tools, "initialize must advertise the tools capability")

	// 3. Both notifications produced no reply: responses[2] is
	// tools/list's, verified by id below. The unrecognized
	// notifications/cancelled (kubestellar-mcp#1804) produced no reply
	// either - no -32601 frame addressed to an id nobody sent - which
	// is why the response count stayed at 6 despite the 8 request
	// lines.

	// 4. tools/list: the real registered tool set through the server's
	// own registeredTools(), which only the unit tests had exercised.
	list := responses[2]
	require.Nil(t, list.Error)
	assert.Equal(t, "list-1", list.ID)
	require.NotNil(t, list.Result)
	var listResult protocol.ToolsListResult
	require.NoError(t, json.Unmarshal(list.Result, &listResult))
	require.NotEmpty(t, listResult.Tools, "tools/list must expose the registered tools")
	toolNames := make(map[string]bool, len(listResult.Tools))
	for _, tool := range listResult.Tools {
		toolNames[tool.Name] = true
	}
	for _, name := range []string{"list_clusters", "get_cluster_health", "get_pods", "get_deployments"} {
		assert.Truef(t, toolNames[name], "tools/list must include %q, got %d tools", name, len(listResult.Tools))
	}

	// 5. tools/call of list_clusters through the real wire path:
	// rpcloop.ToolsCall -> InstrumentToolCall -> the real
	// pkg/cluster.Discoverer behind handlers.Deps (clientcmd loading,
	// TLS, discovery), with the typed CallToolResult reply shaping.
	call := responses[3]
	require.Nil(t, call.Error)
	assert.Equal(t, "call-1", call.ID)
	require.NotNil(t, call.Result)
	var callResult protocol.CallToolResult
	require.NoError(t, json.Unmarshal(call.Result, &callResult))
	assert.False(t, callResult.IsError, "list_clusters against envtest must succeed: %s", call.Result)
	require.NotEmpty(t, callResult.Content)
	var text string
	for _, block := range callResult.Content {
		if block.Type == "text" {
			text = block.Text
		}
	}
	assert.Contains(t, text, "Discovered clusters:")
	assert.Contains(t, text, "- "+integrationClusterName+" (current)")
	assert.Contains(t, text, "Server: "+testCfg.Host)

	// 6. ping: the shared result shape.
	ping := responses[4]
	require.Nil(t, ping.Error)
	assert.Equal(t, "ping-1", ping.ID)
	require.NotNil(t, ping.Result)
	assert.JSONEq(t, `{}`, string(ping.Result))

	// 7. The unknown method: -32601 naming the method.
	missing := responses[5]
	require.NotNil(t, missing.Error)
	assert.Equal(t, -32601, missing.Error.Code)
	assert.Contains(t, missing.Error.Message, "Method not found")
	assert.Contains(t, missing.Error.Message, "definitely/not/a/method")
}

// TestMCPServerToolsCallUnknownTool pins the tools/call unknown-tool arm
// over the wire: a tool name the registry does not know comes back as the
// shared JSON-RPC error reply (rpcloop.UnknownToolCode, "Unknown tool:
// <name>") - the single code both servers reply with - not as a protocol
// success carrying a tool-level error.
func TestMCPServerToolsCallUnknownTool(t *testing.T) {
	kubeconfigPath := writeIntegrationKubeconfig(t)

	requests := strings.Join([]string{
		`{"jsonrpc":"2.0","id":"call-unknown","method":"tools/call","params":{"name":"definitely_not_a_tool","arguments":{}}}`,
	}, "\n") + "\n"

	var output bytes.Buffer
	s := server.NewServer(kubeconfigPath)
	s.SetTransport(strings.NewReader(requests), &output)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	require.NoError(t, s.Run(ctx))

	responses := decodeWireResponses(t, output.String())
	require.Len(t, responses, 1)
	resp := responses[0]
	require.NotNil(t, resp.Error, "unknown tool must reply with the shared JSON-RPC error")
	assert.Equal(t, -32602, resp.Error.Code)
	assert.Contains(t, resp.Error.Message, "Unknown tool: definitely_not_a_tool")
	assert.Equal(t, "call-unknown", resp.ID)
}

// rpcEnvelope is the wire-level response frame the unit tests decode into
// (pkg/mcp/server's own rpcEnvelope): Result as raw JSON so typed results
// can be unmarshalled from it for assertion.
type rpcEnvelope struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      interface{}     `json:"id,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *protocol.Error `json:"error,omitempty"`
}

// decodeWireResponses splits the newline-delimited response stream the
// rpcloop emits and decodes each frame, mirroring the shape the in-package
// unit tests' decodeResponses helper pins.
func decodeWireResponses(t *testing.T, output string) []rpcEnvelope {
	t.Helper()

	lines := strings.Split(strings.TrimSpace(output), "\n")
	responses := make([]rpcEnvelope, 0, len(lines))
	for _, line := range lines {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var resp rpcEnvelope
		require.NoErrorf(t, json.Unmarshal([]byte(line), &resp), "response line is not valid JSON-RPC: %q", line)
		responses = append(responses, resp)
	}
	return responses
}
