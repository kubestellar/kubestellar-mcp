package cmd

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"os"
	"syscall"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

func TestDeployRootCommand_HasMetricsAddrFlag(t *testing.T) {
	cmd := NewRootCommand()
	flag := cmd.PersistentFlags().Lookup("metrics-addr")
	require.NotNil(t, flag, "expected metrics-addr flag to be registered")
	require.Equal(t, "string", flag.Value.Type(), "metrics-addr flag should be a string")
	require.Empty(t, flag.DefValue, "metrics-addr should default to empty (disabled)")
}

func TestDeployRootCommandRunE_MetricsServerStartFailureIsReturned(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldStart, oldShutdown, oldRunMCPServer := startMetricsServer, shutdownMetricsServer, runMCPServer
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		shutdownMetricsServer = oldShutdown
		runMCPServer = oldRunMCPServer
	})

	startMetricsServer = func(addr string) (*http.Server, error) {
		require.Equal(t, ":0", addr)
		return nil, errors.New("bind boom")
	}
	shutdownCalled := false
	shutdownMetricsServer = func(ctx context.Context, srv *http.Server) error {
		shutdownCalled = true
		return nil
	}
	runMCPServer = func(_ context.Context) error {
		t.Fatalf("MCP server should not be invoked when metrics startup fails")
		return nil
	}

	cmd := NewRootCommand()
	var output bytes.Buffer
	cmd.SetOut(&output)
	cmd.SetErr(&output)
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.PersistentFlags().Set("metrics-addr", ":0"))

	err := cmd.RunE(cmd, nil)
	require.EqualError(t, err, "bind boom")
	require.False(t, shutdownCalled, "shutdown must not run when start failed")
}

func TestDeployRootCommandRunE_StartsMetricsServerAndShutsDown(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldStart, oldShutdown, oldRunMCPServer := startMetricsServer, shutdownMetricsServer, runMCPServer
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		shutdownMetricsServer = oldShutdown
		runMCPServer = oldRunMCPServer
	})

	sentinel := &http.Server{}
	startCalled := false
	startMetricsServer = func(addr string) (*http.Server, error) {
		startCalled = true
		require.Equal(t, "127.0.0.1:0", addr)
		return sentinel, nil
	}
	shutdownCalled := false
	shutdownMetricsServer = func(ctx context.Context, srv *http.Server) error {
		shutdownCalled = true
		require.Same(t, sentinel, srv)
		require.NotNil(t, ctx)
		return nil
	}
	runCalled := false
	runMCPServer = func(_ context.Context) error {
		runCalled = true
		return nil
	}

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.PersistentFlags().Set("metrics-addr", "127.0.0.1:0"))
	require.NoError(t, cmd.RunE(cmd, nil))

	require.True(t, startCalled, "expected metrics server start to be invoked")
	require.True(t, runCalled, "expected MCP runner to be invoked")
	require.True(t, shutdownCalled, "expected deferred metrics shutdown to be invoked")
}

func TestDeployRootCommandRunE_NoMetricsAddrSkipsServer(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldStart, oldRunMCPServer := startMetricsServer, runMCPServer
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		runMCPServer = oldRunMCPServer
	})

	startMetricsServer = func(addr string) (*http.Server, error) {
		t.Fatalf("metrics server should not be started when metrics-addr is empty")
		return nil, nil
	}
	runCalled := false
	runMCPServer = func(_ context.Context) error {
		runCalled = true
		return nil
	}

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.RunE(cmd, nil))
	require.True(t, runCalled, "expected MCP runner to be invoked")
}

func TestDeployRootCommandRunE_MCPServerErrorIsLoggedAndReturned(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldRunMCPServer := runMCPServer
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		runMCPServer = oldRunMCPServer
	})

	wantErr := errors.New("mcp boom")
	runMCPServer = func(_ context.Context) error {
		return wantErr
	}

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	err := cmd.RunE(cmd, nil)
	require.ErrorIs(t, err, wantErr)
}

func TestDeployRootCommandRunE_SignalCancelsContext(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldRunMCPServer, oldSignalNotify := runMCPServer, signalNotify
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		runMCPServer = oldRunMCPServer
		signalNotify = oldSignalNotify
	})

	var capturedCh chan<- os.Signal
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {
		// Capture only the shutdown-signal registration (SIGINT/SIGTERM);
		// the SIGPIPE registration is a separate channel whose deliveries
		// must not cancel the server, covered by the dedicated SIGPIPE
		// tests.
		for _, s := range sig {
			if s == syscall.SIGINT {
				capturedCh = c
			}
		}
	}

	ctxCanceled := make(chan struct{})
	runMCPServer = func(ctx context.Context) error {
		capturedCh <- syscall.SIGTERM
		select {
		case <-ctx.Done():
			close(ctxCanceled)
			return ctx.Err()
		case <-time.After(5 * time.Second):
			t.Error("context was not canceled after signal delivery")
			return nil
		}
	}

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	err := cmd.RunE(cmd, nil)
	// Since kubestellar-mcp#1918 a signal-initiated cancellation is the
	// clean shutdown: the command returns nil (exit 0), not the
	// cancellation error. The context was still canceled - the
	// ctxCanceled select below proves the signal-to-context wiring.
	require.NoError(t, err)

	select {
	case <-ctxCanceled:
	case <-time.After(5 * time.Second):
		t.Fatal("expected context cancellation signal to be observed")
	}
}

func TestDeployRootCommandRunE_StopsSignalNotificationOnNormalReturn(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldRunMCPServer, oldSignalNotify, oldSignalStop := runMCPServer, signalNotify, signalStop
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		runMCPServer = oldRunMCPServer
		signalNotify = oldSignalNotify
		signalStop = oldSignalStop
	})

	var notifiedCh chan<- os.Signal
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {
		// Capture only the shutdown-signal registration (SIGINT/SIGTERM);
		// the SIGPIPE registration is a separate channel with its own
		// signalStop pairing, covered by the dedicated SIGPIPE tests.
		for _, s := range sig {
			if s == syscall.SIGINT {
				notifiedCh = c
			}
		}
	}

	var stoppedCh chan<- os.Signal
	signalStop = func(c chan<- os.Signal) {
		stoppedCh = c
	}

	runMCPServer = func(ctx context.Context) error { return nil }

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.RunE(cmd, nil))

	require.NotNil(t, notifiedCh)
	require.Equal(t, notifiedCh, stoppedCh, "expected signalStop to be called with the channel passed to signalNotify")
}

// TestDeployRootCommandRunE_RegistersSIGPIPEForEpipeDelivery guards the
// registration that makes mcpserver_response_write_failures_total
// reachable on the real stdio transport: without signal.Notify(SIGPIPE),
// the Go runtime's epipecheck turns an EPIPE write to fd 1 into a SIGPIPE
// the default disposition handles by killing the process, before
// rpcloop.SendResponse's error branch (the counter's only increment site)
// ever runs - verified empirically: this exact loop shape against a dead
// pipe exits 141 with the counter at zero when SIGPIPE is not notified,
// and returns "write /dev/stdout: broken pipe" to the loop when it is.
// The SIGPIPE registration must be separate from the shutdown-signal
// channel so a delivered SIGPIPE cannot be mistaken for a shutdown
// request (kubestellar-mcp#1425).
func TestDeployRootCommandRunE_RegistersSIGPIPEForEpipeDelivery(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldRunMCPServer, oldSignalNotify, oldSignalStop := runMCPServer, signalNotify, signalStop
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		runMCPServer = oldRunMCPServer
		signalNotify = oldSignalNotify
		signalStop = oldSignalStop
	})

	var shutdownCh chan<- os.Signal
	sigpipeRegistrations := 0
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {
		for _, s := range sig {
			if s == syscall.SIGPIPE {
				sigpipeRegistrations++
			}
		}
		if len(sig) == 1 && sig[0] == syscall.SIGPIPE {
			return
		}
		shutdownCh = c
	}
	signalStop = func(c chan<- os.Signal) {}

	runMCPServer = func(ctx context.Context) error { return nil }

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.RunE(cmd, nil))

	require.Equal(t, 1, sigpipeRegistrations,
		"expected exactly one SIGPIPE registration so EPIPE on fd 1 reaches SendResponse as an error")
	require.NotNil(t, shutdownCh, "sanity: the shutdown-signal registration must still exist")
}

// TestDeployRootCommandRunE_DrainsSIGPIPEChannel guards the drain
// goroutine: a registered-but-never-drained channel still delivers the
// first EPIPE as an error, but once its single buffered slot fills,
// subsequent deliveries are dropped and the default death-on-EPIPE
// behavior silently returns mid-loop. The test fills the channel's single
// buffered slot and then requires a second send to eventually succeed -
// only a live drain goroutine consuming the buffered delivery frees the
// slot. A lone send into the empty channel would succeed with the
// goroutine deleted, passing the test vacuously.
func TestDeployRootCommandRunE_DrainsSIGPIPEChannel(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldRunMCPServer, oldSignalNotify, oldSignalStop := runMCPServer, signalNotify, signalStop
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		runMCPServer = oldRunMCPServer
		signalNotify = oldSignalNotify
		signalStop = oldSignalStop
	})

	var pipeCh chan<- os.Signal
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {
		if len(sig) == 1 && sig[0] == syscall.SIGPIPE {
			pipeCh = c
		}
	}
	signalStop = func(c chan<- os.Signal) {
		// Do not stop notification: signal.Stop does not close the
		// channel, and the drain goroutine must still be running here for
		// the delivery below to be consumed.
	}

	runMCPServer = func(ctx context.Context) error { return nil }

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.RunE(cmd, nil))

	require.NotNil(t, pipeCh, "expected a dedicated SIGPIPE channel to be registered")
	// The channel is buffered (capacity 1). Fill its single slot first: a
	// send into the empty channel succeeds even with the drain goroutine
	// deleted, so only the second send proves anything. The drain goroutine
	// must consume the buffered delivery for a second send to eventually
	// succeed; if nothing drains, the channel stays full and the poll below
	// times out.
	select {
	case pipeCh <- syscall.SIGPIPE:
	default:
		t.Fatal("sanity: first send into the empty buffered channel must not block")
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case pipeCh <- syscall.SIGPIPE:
			return
		default:
			time.Sleep(5 * time.Millisecond)
		}
	}
	t.Fatal("SIGPIPE channel never drained; the drain goroutine is not running")
}
