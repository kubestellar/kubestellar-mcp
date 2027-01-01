package cmd

import (
	"context"
	"errors"
	"os"
	"syscall"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/cli-runtime/pkg/genericclioptions"
)

// TestRootRunMCPServerCancelsContextOnShutdownSignal exercises the shutdown
// goroutine started in the MCP-server branch of rootCmd.Run: it delivers a
// real signal through the channel signalNotify hands out and asserts the
// context passed to the MCP runner is canceled as a result, matching the
// graceful-shutdown contract of --mcp-server.
func TestRootRunMCPServerCancelsContextOnShutdownSignal(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldSignalNotify := newMCPServer, signalNotify
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		signalNotify = oldSignalNotify
	})

	mcpServer = true
	configFlags = genericclioptions.NewConfigFlags(true)

	// Deliver the shutdown signal synchronously through the buffered
	// channel so the goroutine that awaits it can run and call cancel().
	// Only the shutdown registration (SIGINT/SIGTERM) delivers; the
	// SIGPIPE registration is a separate channel and must never receive
	// a shutdown signal.
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {
		for _, s := range sig {
			if s == syscall.SIGINT {
				c <- s
			}
		}
	}

	ctxCanceled := make(chan struct{})
	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error {
			<-ctx.Done()
			close(ctxCanceled)
			return nil
		}}
	}

	rootCmd.Run(rootCmd, nil)

	select {
	case <-ctxCanceled:
	case <-time.After(2 * time.Second):
		t.Fatal("expected shutdown signal to cancel the MCP server context")
	}
}

// TestNewMCPServerDefaultConstructsRealServer exercises the default
// newMCPServer var (never overridden by any test cleanup) to guard the
// production wiring between rootCmd and pkg/mcp/server.NewServer.
func TestNewMCPServerDefaultConstructsRealServer(t *testing.T) {
	srv := newMCPServer("some-kubeconfig-path")
	require.NotNil(t, srv, "expected default newMCPServer to construct a runner")
}

// TestRootRunMCPServerStopsSignalNotificationOnNormalReturn guards against
// leaking the signal.Notify registration when the MCP server returns without
// any signal being delivered.
func TestRootRunMCPServerStopsSignalNotificationOnNormalReturn(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldSignalNotify, oldSignalStop := newMCPServer, signalNotify, signalStop
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		signalNotify = oldSignalNotify
		signalStop = oldSignalStop
	})

	mcpServer = true
	configFlags = genericclioptions.NewConfigFlags(true)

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

	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error { return nil }}
	}

	rootCmd.Run(rootCmd, nil)

	require.NotNil(t, notifiedCh)
	require.Equal(t, notifiedCh, stoppedCh, "expected signalStop to be called with the channel passed to signalNotify")
}

// TestRootRunMCPServerRegistersSIGPIPEForEpipeDelivery guards the
// registration that makes mcpserver_response_write_failures_total
// reachable on the real stdio transport: without signal.Notify(SIGPIPE),
// the Go runtime's epipecheck turns an EPIPE write to fd 1 into a SIGPIPE
// the default disposition handles by killing the process, before
// rpcloop.SendResponse's error branch (the counter's only increment site)
// ever runs. Verified empirically: this exact loop shape against a dead
// pipe exits 141 with the counter at zero when SIGPIPE is not notified,
// and returns "write /dev/stdout: broken pipe" to the loop when it is.
// The test asserts the registration exists and is separate from the
// shutdown-signal channel, so a delivered SIGPIPE cannot be mistaken for
// a shutdown request (kubestellar-mcp#1425).
func TestRootRunMCPServerRegistersSIGPIPEForEpipeDelivery(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldSignalNotify, oldSignalStop := newMCPServer, signalNotify, signalStop
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		signalNotify = oldSignalNotify
		signalStop = oldSignalStop
	})

	mcpServer = true
	configFlags = genericclioptions.NewConfigFlags(true)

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

	runReturned := make(chan struct{})
	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error {
			close(runReturned)
			return nil
		}}
	}

	rootCmd.Run(rootCmd, nil)
	<-runReturned

	require.Equal(t, 1, sigpipeRegistrations,
		"expected exactly one SIGPIPE registration so EPIPE on fd 1 reaches SendResponse as an error")
	require.NotNil(t, shutdownCh, "sanity: the shutdown-signal registration must still exist")
}

// TestRootRunMCPServerDrainsSIGPIPEChannel guards the drain goroutine: a
// registered-but-never-drained channel still delivers the first EPIPE as an
// error (registration alone disables the runtime's die-on-EPIPE), but once
// its single buffered slot fills, subsequent deliveries are dropped and the
// default death-on-EPIPE behavior silently returns mid-loop. The test fills
// the channel's single buffered slot and then requires a second send to
// eventually succeed - only a live drain goroutine consuming the buffered
// delivery frees the slot. A lone send into the empty channel would succeed
// with the goroutine deleted, passing the test vacuously.
func TestRootRunMCPServerDrainsSIGPIPEChannel(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldSignalNotify, oldSignalStop := newMCPServer, signalNotify, signalStop
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		signalNotify = oldSignalNotify
		signalStop = oldSignalStop
	})

	mcpServer = true
	configFlags = genericclioptions.NewConfigFlags(true)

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

	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error { return nil }}
	}

	rootCmd.Run(rootCmd, nil)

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

// TestRootRunMCPServerTreatsContextCanceledAsCleanExit pins the exit-code
// half of SLO 3 (kubestellar-mcp#1918): a server loop that returns
// context.Canceled is a signal-initiated shutdown, so the command must NOT
// take the error exit (exitFunc(1)) - the process exits 0 with the
// "stopped after shutdown signal" log line. Before this arm, every
// SIGTERM exit was exit 1 with "MCP server stopped with an error".
func TestRootRunMCPServerTreatsContextCanceledAsCleanExit(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldExitFunc := newMCPServer, exitFunc
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		exitFunc = oldExitFunc
	})

	configFlags = genericclioptions.NewConfigFlags(true)
	// The flag is set through the command, not the package var:
	// rootCmd.PersistentFlags().BoolVar resets mcpServer to its default
	// at registration, so a var assignment made before Run is discarded.
	require.NoError(t, rootCmd.PersistentFlags().Set("mcp-server", "true"))

	exited := false
	exitFunc = func(int) { exited = true }

	// No signal is delivered: the runner itself returns the cancellation
	// the signal goroutine would have produced.
	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error {
			return context.Canceled
		}}
	}

	rootCmd.Run(rootCmd, nil)

	assert.False(t, exited, "a context.Canceled server return is a clean shutdown and must not exit 1 (SLO 3, kubestellar-mcp#1918)")
}

// TestRootRunMCPServerStillExitsOneOnRealServerError pins the other side of
// the same arm: an error that is NOT context.Canceled keeps the error exit,
// so the clean-shutdown carve-out cannot swallow real failures.
func TestRootRunMCPServerStillExitsOneOnRealServerError(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldExitFunc := newMCPServer, exitFunc
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		exitFunc = oldExitFunc
	})

	configFlags = genericclioptions.NewConfigFlags(true)
	require.NoError(t, rootCmd.PersistentFlags().Set("mcp-server", "true"))

	exitCode := 0
	exitFunc = func(code int) { exitCode = code }

	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error {
			return errors.New("real transport failure")
		}}
	}

	rootCmd.Run(rootCmd, nil)

	assert.Equal(t, 1, exitCode, "a non-cancellation server error must keep the exit-1 error path")
}
