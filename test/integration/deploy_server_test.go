//go:build integration

package integration

import (
	"context"
	"encoding/json"
	"io"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
)

// TestDeployServerWireCycle is the kubestellar-deploy twin of
// TestMCPServerWireCycle (kubestellar-mcp#1679 landed the ops server's
// wire cycle; issue #1720 tracks this one): it drives the production
// deploy server end-to-end over its real wire composition - NewServer
// (the real multicluster.ClientManager over the envtest kubeconfig), the
// shared rpcloop framing/dispatch underneath Run, handleToolCall's
// toolCallParams decode, findToolDef, and the InstrumentToolCall wrap -
// in one process. The suite's other deploy-domain files (deploy_test.go,
// kubectl_test.go, labels_test.go, kustomize_test.go, gitops_test.go,
// app_test.go) dispatch through adapters (handlers.Registry.Find or
// direct Deps wiring); this file is the only place the deploy binary's
// own composition runs at all.
//
// The transport seam differs from the ops server's exported
// SetTransport: deploy's Run reads os.Stdin/os.Stdout at call time (per
// its doc comment, so tests that swap them before calling Run keep
// working), and both handles are typed *os.File, so this test swaps them
// for real os.Pipe ends (see swapDeployStdio) rather than the in-memory
// strings.Reader/bytes.Buffer the ops server's seam accepts. The swap
// also means the test must not run in parallel with others in the
// package; the suite runs serially today (no t.Parallel anywhere in
// test/integration), and the deploy package's own
// server_lifecycle_success_test.go uses the same technique.
func TestDeployServerWireCycle(t *testing.T) {
	// NewServer builds its ClientManager from the default clientcmd
	// loading rules (no kubeconfig argument seam, unlike the ops
	// server's NewServer(kubeconfig)), so the envtest kubeconfig has to
	// reach it through the environment.
	t.Setenv("KUBECONFIG", writeIntegrationKubeconfig(t))

	// The same request cycle as the ops test: the malformed line first
	// (the -32700 arm must not stop the loop), initialize, the
	// initialized notification (no reply), an unrecognized notification
	// (notifications/cancelled, no reply and no protocol-error count,
	// kubestellar-mcp#1804), tools/list, a real tools/call of
	// list_cluster_capabilities against envtest, ping, and an unknown
	// method.
	requests := strings.Join([]string{
		`{not-json}`,
		`{"jsonrpc":"2.0","id":"init-1","method":"initialize"}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99}}`,
		`{"jsonrpc":"2.0","id":"list-1","method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":"call-1","method":"tools/call","params":{"name":"list_cluster_capabilities","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":"ping-1","method":"ping"}`,
		`{"jsonrpc":"2.0","id":"missing-1","method":"definitely/not/a/method"}`,
	}, "\n") + "\n"

	// The deploy server has no SetTransport seam; swap the
	// process-global stdin/stdout Run reads for pipe ends carrying the
	// stream. Every write - handler replies through the loop's send and
	// the parse-error replies - is serialized on the server's writeMu,
	// which Run hands to Loop.SetWriteMutex, and the collector drains
	// the reply pipe only after Run returns.
	collectOutput := swapDeployStdio(t, requests)

	srv, err := mcp.NewServer()
	require.NoError(t, err, "NewServer over the envtest kubeconfig")

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	require.NoError(t, srv.Run(ctx), "deploy server Run must exit cleanly on input EOF")

	raw := collectOutput()
	responses := decodeWireResponses(t, raw)
	require.Len(t, responses, 6, "one reply per request except the two notifications (initialized and the unrecognized notifications/cancelled, kubestellar-mcp#1804): %s", raw)

	// 1. The malformed line produced the -32700 parse error and did not
	// stop the loop: every later request still got its reply.
	parseErr := responses[0]
	require.NotNil(t, parseErr.Error)
	assert.Equal(t, -32700, parseErr.Error.Code)
	assert.Equal(t, "Parse error", parseErr.Error.Message)
	assert.Nil(t, parseErr.ID, "parse-error replies carry a null id")

	// 2. initialize: the real handshake shape, this binary's
	// serverInfo.name and the shared protocol version.
	init := responses[1]
	require.Nil(t, init.Error)
	require.NotNil(t, init.Result)
	var initResult protocol.InitializeResult
	require.NoError(t, json.Unmarshal(init.Result, &initResult))
	assert.Equal(t, "kubestellar-deploy", initResult.ServerInfo.Name)
	assert.Equal(t, protocol.MCPVersion, initResult.ProtocolVersion)
	require.NotNil(t, initResult.Capabilities.Tools, "initialize must advertise the tools capability")

	// 3. Both notifications produced no reply: responses[2] is
	// tools/list's, verified by id below. The unrecognized
	// notifications/cancelled (kubestellar-mcp#1804) produced no reply
	// either - no -32601 frame addressed to an id nobody sent - which
	// is why the response count stayed at 6 despite the 8 request
	// lines.

	// 4. tools/list: the real registered tool set through the server's
	// own toolDefs() (the cached registry the dispatch path shares),
	// which only the unit tests had exercised.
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
	for _, name := range []string{"list_cluster_capabilities", "deploy_app", "kubectl_apply", "helm_install"} {
		assert.Truef(t, toolNames[name], "tools/list must include %q, got %d tools", name, len(listResult.Tools))
	}

	// 5. tools/call of list_cluster_capabilities through the real wire
	// path: rpcloop.ToolsCall -> InstrumentToolCall ->
	// handleToolCall's decode/findToolDef -> the real
	// multicluster.Selector/ClientManager fan-out behind the adapter
	// (clientcmd loading, TLS, a live Nodes().List against envtest,
	// which runs no kubelet so the cluster reports zero nodes).
	call := responses[3]
	require.Nil(t, call.Error)
	assert.Equal(t, "call-1", call.ID)
	require.NotNil(t, call.Result)
	var callResult protocol.CallToolResult
	require.NoError(t, json.Unmarshal(call.Result, &callResult))
	assert.False(t, callResult.IsError, "list_cluster_capabilities against envtest must succeed: %s", call.Result)
	require.NotEmpty(t, callResult.Content)
	var text string
	for _, block := range callResult.Content {
		if block.Type == "text" {
			text = block.Text
		}
	}
	// The reply is the JSON-marshaled []multicluster.ClusterCapabilities
	// for every discovered cluster: exactly the envtest context, with a
	// zero node count (no kubelet in envtest).
	var capabilities []map[string]interface{}
	require.NoError(t, json.Unmarshal([]byte(text), &capabilities), "reply text is the marshaled capabilities: %s", text)
	require.Len(t, capabilities, 1, "one entry per discovered cluster: %s", text)
	assert.Equal(t, integrationClusterName, capabilities[0]["cluster"], "the envtest context is the discovered cluster: %s", text)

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

// TestDeployServerToolsCallUnknownTool pins the deploy server's
// unknown-tool arm over the wire: a tool name findToolDef does not know
// comes back as the shared JSON-RPC error reply (rpcloop.UnknownToolCode,
// "Unknown tool: <name>") - the single code both servers reply with since
// #1643 unified the skeleton (this server previously replied -32601 for
// the same condition). The ops server's twin of this test is
// TestMCPServerToolsCallUnknownTool.
func TestDeployServerToolsCallUnknownTool(t *testing.T) {
	t.Setenv("KUBECONFIG", writeIntegrationKubeconfig(t))

	requests := strings.Join([]string{
		`{"jsonrpc":"2.0","id":"call-unknown","method":"tools/call","params":{"name":"definitely_not_a_tool","arguments":{}}}`,
	}, "\n") + "\n"

	collectOutput := swapDeployStdio(t, requests)

	srv, err := mcp.NewServer()
	require.NoError(t, err, "NewServer over the envtest kubeconfig")

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	require.NoError(t, srv.Run(ctx))

	responses := decodeWireResponses(t, collectOutput())
	require.Len(t, responses, 1)
	resp := responses[0]
	require.NotNil(t, resp.Error, "unknown tool must reply with the shared JSON-RPC error")
	assert.Equal(t, -32602, resp.Error.Code)
	assert.Contains(t, resp.Error.Message, "Unknown tool: definitely_not_a_tool")
	assert.Equal(t, "call-unknown", resp.ID)
}

// deployStdioMu guards the os.Stdin/os.Stdout swap below: Go test
// functions in one package may run in parallel only via t.Parallel, which
// nothing in this package uses, but the guard makes the process-global
// swap safe against any future parallel test that touches the same
// handles and documents why the swap is serialized.
var deployStdioMu sync.Mutex

// swapDeployStdio replaces os.Stdin/os.Stdout with pipe ends carrying the
// request stream and collecting the reply stream, returning a function
// that yields everything the server wrote once Run has returned. Run
// reads both handles at call time (its doc comment commits to that), so
// the swap takes effect for the loop's whole lifetime; os.Stdin and
// os.Stdout are typed *os.File, so the in-memory strings.Reader and
// bytes.Buffer the ops server's SetTransport accepts cannot be assigned
// here - real os.Pipe pairs carry them instead. The request write end is
// closed immediately (a single pre-buffered stream, well under the pipe
// buffer), so Run sees EOF after the last request and exits cleanly. The
// reply read end is drained by a goroutine from the moment the swap is
// made, so a reply stream larger than the pipe buffer (a growing
// tools/list registry) cannot deadlock the server's writes while the
// test is still blocked in Run; the returned collector closes the write
// end, waits for that drain, and hands back everything collected. Both
// original handles are restored in t.Cleanup.
func swapDeployStdio(t *testing.T, requests string) func() string {
	t.Helper()

	deployStdioMu.Lock()

	inR, inW, err := os.Pipe()
	require.NoError(t, err, "os.Pipe for the request stream")
	_, err = io.WriteString(inW, requests)
	require.NoError(t, err, "write the request stream")
	require.NoError(t, inW.Close(), "close the request write end so Run sees EOF")

	outR, outW, err := os.Pipe()
	require.NoError(t, err, "os.Pipe for the reply stream")

	drained := make(chan string, 1)
	go func() {
		collected, err := io.ReadAll(outR)
		if err != nil {
			drained <- ""
			return
		}
		drained <- string(collected)
	}()

	origIn, origOut := os.Stdin, os.Stdout
	os.Stdin, os.Stdout = inR, outW
	t.Cleanup(func() {
		os.Stdin, os.Stdout = origIn, origOut
		deployStdioMu.Unlock()
	})

	return func() string {
		require.NoError(t, outW.Close(), "close the reply write end so the drain finishes")
		collected := <-drained
		require.NotEmpty(t, collected, "the reply stream must carry the server's responses")
		return collected
	}
}
