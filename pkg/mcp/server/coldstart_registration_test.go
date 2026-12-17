package server

import (
	"context"
	"path/filepath"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// This file pins the ops server's startup discovered-set registration
// (kubestellar-mcp#1706). The #1634 recording boundary bounds every
// cluster-labeled observation against the set registered via
// metrics.SetDiscoveredClusters, and #1702 taught the ops binary's
// discovery path to register it - but on a cold process nothing ran that
// path until the session's first discovery-triggering tool call, so a
// session that called only detect_drift (the runbook's
// cluster-isolation step is exactly this call shape) resolved a real
// kubeconfig context name and still recorded cluster="other" for the
// process's whole life. The pins here construct the server the way
// production does and do NOT pre-register the set in setup: that is the
// cold-start state every other attribution test in the tree papers over
// by calling SetDiscoveredClusters (or a helper that does) in its own
// setup, which is why none of them could see this wiring.
//
// registerDiscoveredForTestOnly RESETS the set to empty first (the true
// cold-start state of a fresh process) and restores whatever was
// registered on cleanup, so these tests neither depend on nor leak into
// sibling tests' registrations (the set is process-global in
// pkg/metrics).
func resetDiscoveredSetForColdStart(t *testing.T) {
	t.Helper()
	metrics.SetDiscoveredClusters(nil)
	t.Cleanup(func() { metrics.SetDiscoveredClusters(nil) })
}

// TestRunRegistersDiscoveredSetBeforeFirstToolCall is the red-first pin
// of the startup registration: after Run starts the loop, a drift-style
// observation for a name the startup discovery found must record under
// that name, not "other". Red with the registerDiscoveredClusters call
// removed from Run: the set stays empty and the boundary maps every
// name to "other".
func TestRunRegistersDiscoveredSetBeforeFirstToolCall(t *testing.T) {
	resetDiscoveredSetForColdStart(t)

	kubeconfig := writeColdStartKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
	}, "beta")

	// The server is constructed exactly the way production constructs
	// it: NewServer wires the real cluster.Discoverer over the
	// kubeconfig. Only the transport is a test pipe.
	s := NewServer(kubeconfig)
	s.SetTransport(strings.NewReader(`{"jsonrpc":"2.0","id":"ping-1","method":"ping"}`+"\n"), &strings.Builder{})
	require.NoError(t, s.Run(context.Background()))

	// A drift observation for a name the startup discovery must have
	// registered: the boundary lets it through under its own name.
	metrics.RecordGitOpsDrift("beta", 0, map[string]int{"modified": 1})

	value := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified"))
	assert.Equal(t, float64(1), value, "after Run, an observation for a discovered kubeconfig context must record under its own name, not cluster=\"other\" (kubestellar-mcp#1706)")

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified")); got != 0 {
		t.Fatalf("observation for discovered context beta bounded to %q; the startup registration did not run (kubestellar-mcp#1706)", otherClusterLabel)
	}
}

// TestRunToleratesStartupDiscoveryFailure pins the degradation path: a
// server whose kubeconfig cannot be loaded still serves, and the
// boundary's conservative fallback bounds every name to "other" - the
// pre-#1706 behavior for a broken kubeconfig, so a misconfigured
// startup degrades to the status quo instead of refusing to serve.
func TestRunToleratesStartupDiscoveryFailure(t *testing.T) {
	resetDiscoveredSetForColdStart(t)

	s := NewServer("/nonexistent/kubeconfig-for-coldstart-test")
	s.SetTransport(strings.NewReader(`{"jsonrpc":"2.0","id":"ping-1","method":"ping"}`+"\n"), &strings.Builder{})
	require.NoError(t, s.Run(context.Background()))

	metrics.RecordGitOpsDrift("beta", 0, map[string]int{"modified": 1})

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified")); got != 0 {
		t.Fatalf("observation for %q passed the boundary with an unreadable kubeconfig; the fallback to %q did not apply", "beta", otherClusterLabel)
	}
	value := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified"))
	assert.Equal(t, float64(1), value, "a failed startup discovery must bound every name to %q", otherClusterLabel)
}

// writeColdStartKubeconfig writes a kubeconfig with the named contexts
// and the named current context, mirroring the fixture helper
// pkg/cluster's tests use (writeTestKubeconfig); duplicated here because
// that helper is package-private to pkg/cluster.
func writeColdStartKubeconfig(t *testing.T, contexts map[string]string, current string) string {
	t.Helper()

	config := clientcmdapi.NewConfig()
	config.CurrentContext = current
	for name, server := range contexts {
		config.Contexts[name] = &clientcmdapi.Context{Cluster: name, AuthInfo: name}
		config.Clusters[name] = &clientcmdapi.Cluster{Server: server}
		config.AuthInfos[name] = &clientcmdapi.AuthInfo{}
	}

	kubeconfig := filepath.Join(t.TempDir(), "config")
	if err := clientcmd.WriteToFile(*config, kubeconfig); err != nil {
		t.Fatalf("WriteToFile() error = %v", err)
	}
	return kubeconfig
}
