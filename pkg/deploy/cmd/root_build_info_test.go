package cmd

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"testing"

	dto "github.com/prometheus/client_model/go"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// These tests pin the kubestellar-deploy startup path's build-identity
// recording (the mirror of pkg/cmd/root_build_info_test.go): when
// --metrics-addr is set, RunE must record mcpserver_build_info from
// internal/version's ldflags values before the listener starts, and a
// SetBuildInfo refusal must return the error rather than start the server
// on a wrong identity.

func deployBuildInfoSeries(t *testing.T) *dto.Metric {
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

func deployBuildInfoLabel(m *dto.Metric, name string) string {
	for _, l := range m.GetLabel() {
		if l.GetName() == name {
			return l.GetValue()
		}
	}
	return ""
}

func resetDeployBuildInfoSeries(t *testing.T) {
	t.Helper()
	metrics.BuildInfo.Reset()
	t.Cleanup(func() { metrics.BuildInfo.Reset() })
}

func TestDeployRootCommandRunE_RecordsBuildInfoBeforeMetricsServerStarts(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldStart, oldShutdown, oldRunMCPServer := startMetricsServer, shutdownMetricsServer, runMCPServer
	oldSetBuildInfo := setBuildInfo
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		shutdownMetricsServer = oldShutdown
		runMCPServer = oldRunMCPServer
		setBuildInfo = oldSetBuildInfo
	})

	resetDeployBuildInfoSeries(t)

	recordedBeforeStart := false
	setBuildInfo = metrics.SetBuildInfo
	startMetricsServer = func(addr string) (*http.Server, error) {
		recordedBeforeStart = true
		return &http.Server{}, nil
	}
	shutdownMetricsServer = func(ctx context.Context, srv *http.Server) error { return nil }
	runMCPServer = func(_ context.Context) error { return nil }

	cmd := NewRootCommand()
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.PersistentFlags().Set("metrics-addr", "127.0.0.1:0"))
	require.NoError(t, cmd.RunE(cmd, nil))

	require.True(t, recordedBeforeStart, "metrics server must start only after the build identity is recorded")
	m := deployBuildInfoSeries(t)
	require.Equal(t, version.Version, deployBuildInfoLabel(m, "version"), "version label must carry internal/version.Version (the --version / handshake value)")
	require.Equal(t, version.GitCommit, deployBuildInfoLabel(m, "commit"))
	require.Equal(t, version.BuildDate, deployBuildInfoLabel(m, "builddate"))
}

func TestDeployRootCommandRunE_BuildInfoRefusalIsReturnedBeforeStart(t *testing.T) {
	oldMCPServer, oldMetricsAddr := mcpServer, metricsAddr
	oldStart, oldShutdown, oldRunMCPServer := startMetricsServer, shutdownMetricsServer, runMCPServer
	oldSetBuildInfo := setBuildInfo
	t.Cleanup(func() {
		mcpServer = oldMCPServer
		metricsAddr = oldMetricsAddr
		startMetricsServer = oldStart
		shutdownMetricsServer = oldShutdown
		runMCPServer = oldRunMCPServer
		setBuildInfo = oldSetBuildInfo
	})

	startMetricsServer = func(addr string) (*http.Server, error) {
		t.Fatalf("metrics server must not start when the build identity recording refuses")
		return nil, nil
	}
	shutdownCalled := false
	shutdownMetricsServer = func(ctx context.Context, srv *http.Server) error {
		shutdownCalled = true
		return nil
	}
	runMCPServer = func(_ context.Context) error {
		t.Fatalf("MCP server should not be invoked when build info recording fails")
		return nil
	}
	setBuildInfo = func(version, commit, buildDate string) error {
		return errors.New("empty version boom")
	}

	cmd := NewRootCommand()
	var output bytes.Buffer
	cmd.SetOut(&output)
	cmd.SetErr(&output)
	require.NoError(t, cmd.PersistentFlags().Set("mcp-server", "true"))
	require.NoError(t, cmd.PersistentFlags().Set("metrics-addr", ":0"))

	err := cmd.RunE(cmd, nil)
	require.EqualError(t, err, "empty version boom")
	require.False(t, shutdownCalled, "shutdown must not run when start never happened")
}
