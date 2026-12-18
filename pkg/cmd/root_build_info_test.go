package cmd

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"os"
	"testing"

	dto "github.com/prometheus/client_model/go"
	"github.com/stretchr/testify/require"
	"k8s.io/cli-runtime/pkg/genericclioptions"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// These tests pin the kubestellar-ops startup path's build-identity
// recording: when --metrics-addr is set, the run must record
// mcpserver_build_info from internal/version's ldflags values before the
// listener starts, and a SetBuildInfo refusal must exit 1 with a
// diagnostic rather than start the server on a wrong identity.

// buildInfoSeries gathers the single mcpserver_build_info series the
// process recorded, failing the test when the family is absent.
func buildInfoSeries(t *testing.T) *dto.Metric {
	t.Helper()
	families, err := metrics.Registry.Gather()
	if err != nil {
		t.Fatalf("Registry.Gather() error = %v", err)
	}
	for _, f := range families {
		if f.GetName() != "mcpserver_build_info" {
			continue
		}
		m := f.GetMetric()
		if len(m) != 1 {
			t.Fatalf("expected exactly one mcpserver_build_info series, got %d", len(m))
		}
		return m[0]
	}
	t.Fatal("mcpserver_build_info family absent; the startup path must record the build identity before the listener starts")
	return nil
}

func labelString(m *dto.Metric, name string) string {
	for _, l := range m.GetLabel() {
		if l.GetName() == name {
			return l.GetValue()
		}
	}
	return ""
}

// resetBuildInfoSeries clears and later restores the mcpserver_build_info
// family, so a test's recording cannot leak into other tests.
func resetBuildInfoSeries(t *testing.T) {
	t.Helper()
	metrics.BuildInfo.Reset()
	t.Cleanup(func() { metrics.BuildInfo.Reset() })
}

func TestRootRunRecordsBuildInfoBeforeMetricsServerStarts(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldSignalNotify := newMCPServer, signalNotify
	oldMetricsAddr := metricsAddr
	oldStart, oldShutdown := startMetricsServer, shutdownMetricsServer
	oldSetBuildInfo := setBuildInfo
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		signalNotify = oldSignalNotify
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		shutdownMetricsServer = oldShutdown
		setBuildInfo = oldSetBuildInfo
	})

	resetBuildInfoSeries(t)

	mcpServer = true
	configFlags = genericclioptions.NewConfigFlags(true)
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {}
	metricsAddr = "127.0.0.1:0"

	// The real seam, not a stub: the recording must hand
	// internal/version's ldflags values through, and the order assertion
	// (recorded before start) is the ordering an operator's first scrape
	// depends on.
	recordedBeforeStart := false
	setBuildInfo = metrics.SetBuildInfo
	startMetricsServer = func(addr string) (*http.Server, error) {
		recordedBeforeStart = true
		return &http.Server{}, nil
	}
	shutdownMetricsServer = func(ctx context.Context, srv *http.Server) error { return nil }
	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error { return nil }}
	}

	rootCmd.Run(rootCmd, nil)

	require.True(t, recordedBeforeStart, "metrics server must start only after the build identity is recorded")
	m := buildInfoSeries(t)
	require.Equal(t, version.Version, labelString(m, "version"), "version label must carry internal/version.Version (the --version / handshake value)")
	require.Equal(t, version.GitCommit, labelString(m, "commit"))
	require.Equal(t, version.BuildDate, labelString(m, "builddate"))
}

func TestRootRunExitsWhenBuildInfoRefuses(t *testing.T) {
	oldMCPServer, oldConfigFlags := mcpServer, configFlags
	oldNewMCPServer, oldSignalNotify := newMCPServer, signalNotify
	oldMetricsAddr := metricsAddr
	oldStart, oldShutdown := startMetricsServer, shutdownMetricsServer
	oldSetBuildInfo := setBuildInfo
	oldExitFunc, oldStderr := exitFunc, stderr
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		configFlags = oldConfigFlags
		newMCPServer = oldNewMCPServer
		signalNotify = oldSignalNotify
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		shutdownMetricsServer = oldShutdown
		setBuildInfo = oldSetBuildInfo
		exitFunc = oldExitFunc
		stderr = oldStderr
	})

	mcpServer = true
	configFlags = genericclioptions.NewConfigFlags(true)
	signalNotify = func(c chan<- os.Signal, sig ...os.Signal) {}
	metricsAddr = ":0"
	var errBuf bytes.Buffer
	stderr = &errBuf
	exitFunc = func(code int) { panic(exitCode(code)) }

	setBuildInfo = func(version, commit, buildDate string) error {
		return errors.New("empty version boom")
	}
	startMetricsServer = func(addr string) (*http.Server, error) {
		t.Fatalf("metrics server must not start when the build identity recording refuses")
		return nil, nil
	}
	shutdownCalled := false
	shutdownMetricsServer = func(ctx context.Context, srv *http.Server) error {
		shutdownCalled = true
		return nil
	}
	newMCPServer = func(string) mcpServerRunner {
		return fakeMCPRunner{runFn: func(ctx context.Context) error {
			t.Fatalf("MCP runner should not be invoked when build info recording fails")
			return nil
		}}
	}

	defer func() {
		recovered := recover()
		code, ok := recovered.(exitCode)
		require.True(t, ok, "expected exitCode panic, got %#v", recovered)
		require.Equal(t, exitCode(1), code)
		require.Contains(t, errBuf.String(), "metrics build info error")
		require.Contains(t, errBuf.String(), "empty version boom")
		require.False(t, shutdownCalled, "shutdown must not run when start never happened")
	}()

	rootCmd.Run(rootCmd, nil)
}
