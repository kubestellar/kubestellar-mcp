//go:build integration

package integration

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	deploycmd "github.com/kubestellar/kubestellar-mcp/pkg/deploy/cmd"
)

// TestDeployRootCommandMetricsServerScrape drives the metrics observability
// path end-to-end for the first time (kubestellar-mcp#1760): the real
// kubestellar-deploy root command (deploycmd.NewRootCommand, the same
// constructor cmd/kubestellar-deploy's Execute uses) with --mcp-server and
// --metrics-addr set, so the RunE startup wiring runs exactly as a
// monitoring-enabled deployment runs it - setBuildInfo (the real
// metrics.SetBuildInfo on internal/version's values), startMetricsServer
// (the real metrics.StartServer listener with its /metrics + /healthz mux),
// runMCPServer (the real mcp.RunMCPServer over swapped os.Stdin/os.Stdout),
// and the deferred shutdownMetricsServer (metrics.Shutdown) after the MCP
// loop exits on input EOF.
//
// Every unit test of this wiring (pkg/deploy/cmd/root_metrics_test.go,
// root_build_info_test.go) stubs all four seams, so the composition is what
// only this test can see: the build identity recorded BEFORE the listener
// starts (an operator's first scrape of a target must already answer
// "which build is this" - the mcpserver_build_info contract), the listener
// answering /healthz and /metrics on a real socket, the wire-path series
// (discovery latency, tool calls) landing on the same registry the scrape
// reads, and the graceful shutdown actually closing the listener when the
// command returns. The integration profile before this test showed
// SetBuildInfo, StartServer, Shutdown and healthzHandler at 0 covered
// blocks (run 50511788774, 2026-12-19).
//
// The transport seam is the deploy server's os.Stdin/os.Stdout swap
// (swapDeployStdio's technique; RunMCPServer reads both handles at call
// time), with one difference the metrics lifecycle forces: the request
// write end stays OPEN while the scrapes happen, because the metrics
// listener is shut down by RunE's defer the moment the MCP loop exits on
// EOF - a scrape after EOF races the deferred Shutdown. Keeping stdin open
// holds the loop in its read, the listener stays up for the scrapes, and
// closing stdin is then the test's own controlled shutdown signal.
func TestDeployRootCommandMetricsServerScrape(t *testing.T) {
	// mcp.NewServer (behind RunMCPServer) builds its ClientManager from
	// the default clientcmd loading rules; reach it through KUBECONFIG,
	// the same env seam deploy_server_test.go uses.
	t.Setenv("KUBECONFIG", writeIntegrationKubeconfig(t))

	// Reserve a TCP port the metrics listener can bind: metrics.StartServer
	// does not expose the bound address (its Addr carries the input
	// verbatim, and a ":0" bind is unfindable), so the test picks a free
	// port up front - reserve, read the assigned address, release, and hand
	// the address to --metrics-addr. The release-to-rebind window is the
	// standard reserve technique; the listener binds within milliseconds
	// and nothing else in the test process competes for it.
	reserve, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err, "reserve a free TCP port for the metrics listener")
	metricsAddr := reserve.Addr().String()
	require.NoError(t, reserve.Close(), "release the reserved port so StartServer can bind it")

	// initialize + tools/list + one real tools/call: the requests whose
	// metrics the scrape then asserts. The discovery-latency observation
	// is the one the timer records between initialize and tools/list; the
	// tool-call series needs an actual tools/call dispatch - tools/list
	// alone never reaches metrics.RecordToolCall (rpcloop.InstrumentToolCall
	// is the only recording site, and it runs on the ToolsCall skeleton,
	// not the list arm), so the request that proves the wire path and the
	// metrics path share one registry has to drive a tool. list_cluster_capabilities
	// is the same tool deploy_server_test.go's wire cycle calls against
	// envtest (a live Nodes().List that reports zero nodes, no kubelet
	// needed) - cheap, side-effect-free, and exercised over this exact
	// composition already. The write end stays open (deployStdioKeepOpen
	// below); the replies are drained but not asserted line-by-line -
	// deploy_server_test.go owns the wire contract; this test owns the
	// metrics contract.
	requests := strings.Join([]string{
		`{"jsonrpc":"2.0","id":"init-1","method":"initialize"}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","id":"list-1","method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":"call-1","method":"tools/call","params":{"name":"list_cluster_capabilities","arguments":{}}}`,
	}, "\n") + "\n"
	collect := deployStdioKeepOpen(t, requests)

	cmd := deploycmd.NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.PersistentFlags().Set("metrics-addr", metricsAddr))

	// RunE blocks until stdin EOF (the server loop's clean-shutdown shape),
	// so it runs in a goroutine while the test drives the listener. The
	// signal registration RunE performs (SIGINT/SIGTERM/SIGPIPE via
	// signal.Notify, with signal.Stop defers) is the real production
	// wiring; in-process it is safe - the deferred signalStop restores the
	// previous dispositions, the same as any cobra command test that runs
	// a signal-registering RunE.
	runErr := make(chan error, 1)
	go func() {
		runErr <- cmd.RunE(cmd, nil)
	}()

	// The listener must come up: poll /healthz (the liveness probe an
	// operator's kubelet hits) until it answers. If RunE fails first (a
	// bind error, a build-info refusal), the poll surfaces it instead of
	// timing out blind.
	healthzURL := fmt.Sprintf("http://%s/healthz", metricsAddr)
	client := &http.Client{Timeout: 2 * time.Second}
	// require.Eventually runs this condition on its own goroutine, so the
	// RunE-failure check must NOT FailNow from inside (testify documents
	// the condition must only return): instead the run's error is captured
	// and surfaced by the outer assertion after the poll loses.
	runErrEarly := make(chan error, 1)
	require.Eventually(t, func() bool {
		select {
		case err := <-runErr:
			select {
			case runErrEarly <- err:
			default:
			}
			return false
		default:
		}
		resp, err := client.Get(healthzURL)
		if err != nil {
			return false
		}
		defer resp.Body.Close()
		return resp.StatusCode == http.StatusOK
	}, 15*time.Second, 100*time.Millisecond, "the metrics listener must serve /healthz on %s (RunE error if any: %v)", metricsAddr, func() error {
		select {
		case err := <-runErrEarly:
			return err
		default:
			return nil
		}
	}())

	// The liveness body contract: 200 with "ok" (healthzHandler, which no
	// integration path reached before this test).
	resp, err := client.Get(healthzURL)
	require.NoError(t, err, "GET /healthz")
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err, "read /healthz body")
	assert.Equal(t, http.StatusOK, resp.StatusCode, "healthz status")
	assert.Equal(t, "ok", strings.TrimSpace(string(body)), "healthz body")

	// The scrape: a real Prometheus scrape of /metrics. Asserts the three
	// halves of the composition only this test can see:
	//   1. the build identity is already recorded (SetBuildInfo ran BEFORE
	//      the listener started - the contract's whole point - and carries
	//      internal/version's values; a test binary sets no ldflags, so
	//      the documented defaults are the expected labels);
	//   2. the body is the Prometheus text exposition format the scrape
	//      endpoint exists to serve;
	//   3. the wire-path series the request pair recorded are on the same
	//      registry the listener scrapes (discovery latency and one tool
	//      call), proving the metrics and MCP paths share one process
	//      state rather than two parallel wirings.
	scrapeURL := fmt.Sprintf("http://%s/metrics", metricsAddr)
	var scrape string
	require.Eventually(t, func() bool {
		resp, err := client.Get(scrapeURL)
		if err != nil {
			return false
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return false
		}
		body, err := io.ReadAll(resp.Body)
		if err != nil {
			return false
		}
		scrape = string(body)
		// The discovery-latency observation lands when the tools/list
		// reply is written and the tool-call series when the tools/call
		// dispatch completes, both of which race the first scrape by
		// design (the replies are drained by the collector goroutine);
		// poll until both observations are visible.
		return strings.Contains(scrape, "mcpserver_discovery_latency_seconds_bucket") &&
			strings.Contains(scrape, "mcpserver_tool_calls_total")
	}, 15*time.Second, 200*time.Millisecond, "the scrape must expose the wire-path series")

	assert.Contains(t, scrape, "# HELP", "the scrape body is Prometheus text exposition")
	buildLine := fmt.Sprintf("mcpserver_build_info{builddate=%q,commit=%q,version=%q} 1",
		version.BuildDate, version.GitCommit, version.Version)
	assert.Contains(t, scrape, buildLine,
		"the build identity must be on the listener's first scrape, carrying internal/version's values")
	assert.Contains(t, scrape, "mcpserver_discovery_latency_seconds_bucket",
		"the initialize->tools/list pair the test sent must be observable on the scrape")
	assert.Contains(t, scrape, "mcpserver_tool_calls_total",
		"a recorded tool-call series must share the registry the listener scrapes")

	// Controlled shutdown: close the request write end so the server loop
	// sees EOF, RunE returns, and its deferred metrics.Shutdown closes the
	// listener. Both are asserted: the clean nil return, and the listener
	// being GONE - a metrics server that survives its command's return is
	// a leaked listener, and no unit test can see it (they stub the
	// shutdown seam).
	collect()
	select {
	case err := <-runErr:
		require.NoError(t, err, "RunE must return cleanly on input EOF with the metrics listener up")
	case <-time.After(30 * time.Second):
		t.Fatal("RunE did not return after stdin EOF")
	}

	resp, err = client.Get(healthzURL)
	require.Error(t, err, "the metrics listener must be closed after RunE returns (graceful shutdown)")
	if resp != nil {
		resp.Body.Close()
	}
}

// deployStdioKeepOpen is swapDeployStdio's keep-open variant: the request
// write end is handed back to the caller instead of being closed upfront,
// because the metrics listener this test scrapes is torn down by RunE's
// deferred Shutdown the moment the MCP loop exits on input EOF - every
// scrape has to happen while the loop is still blocked reading stdin. The
// returned collector closes the write end (the caller's controlled
// shutdown signal) and then yields everything the server wrote, the same
// drain shape swapDeployStdio uses. Takes the same deployStdioMu, so the
// process-global handle swap stays serialized with the other deploy
// stdio tests.
func deployStdioKeepOpen(t *testing.T, requests string) func() string {
	t.Helper()

	deployStdioMu.Lock()

	inR, inW, err := os.Pipe()
	require.NoError(t, err, "os.Pipe for the request stream")
	_, err = io.WriteString(inW, requests)
	require.NoError(t, err, "write the request stream")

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
		require.NoError(t, inW.Close(), "close the request write end so the loop sees EOF")
		require.NoError(t, outW.Close(), "close the reply write end so the drain finishes")
		collected := <-drained
		require.NotEmpty(t, collected, "the reply stream must carry the server's responses")
		return collected
	}
}
