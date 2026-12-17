package server

import (
	"bytes"
	"context"
	"path/filepath"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	clientcmd "k8s.io/client-go/tools/clientcmd"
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
// Counter assertions are before/after deltas, not absolute values:
// GitOpsDriftTotal is a process-global counter, and a sibling test in
// this same binary may already have recorded the same label pair (the
// same discipline pkg/cluster's discovery_metrics_registration_test.go
// applies). resetDiscoveredSetForColdStart RESETS the set to empty first
// (the true cold-start state of a fresh process) and clears it again on
// cleanup, so these tests neither depend on nor leak into sibling tests'
// registrations (the set is process-global in pkg/metrics).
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
	if err := s.Run(context.Background()); err != nil {
		t.Fatalf("Run() error = %v", err)
	}

	// A drift observation for a name the startup discovery must have
	// registered: the boundary lets it through under its own name.
	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified"))
	otherBefore := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified"))
	metrics.RecordGitOpsDrift("beta", 0, map[string]int{"modified": 1})
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified")); got != before+1 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"beta\",drift_type=\"modified\"} = %v, want %v (after Run, an observation for a discovered kubeconfig context must record under its own name, not cluster=\"other\"; kubestellar-mcp#1706)", got, before+1)
	}
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified")); got != otherBefore {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=%q,drift_type=\"modified\"} = %v, want %v (the observation for discovered context beta must not bound to other; the startup registration did not run; kubestellar-mcp#1706)", otherClusterLabel, got, otherBefore)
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
	if err := s.Run(context.Background()); err != nil {
		t.Fatalf("Run() error = %v", err)
	}

	betaBefore := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified"))
	otherBefore := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified"))
	metrics.RecordGitOpsDrift("beta", 0, map[string]int{"modified": 1})
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified")); got != betaBefore {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"beta\",drift_type=\"modified\"} = %v, want %v (an observation for %q must not mint its own series when the startup discovery failed and no set is registered)", got, betaBefore, "beta")
	}
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified")); got != otherBefore+1 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=%q,drift_type=\"modified\"} = %v, want %v (a failed startup discovery must bound every name to %q)", otherClusterLabel, got, otherBefore+1, otherClusterLabel)
	}
}

// TestRunSkipsRegistrationWithoutDiscoverer pins the guard arm of
// registerDiscoveredClusters: a Server constructed without a discoverer
// (the zero-Server shape several dispatch tests build directly) still
// runs its loop to a clean EOF, and the missing discoverer neither
// panics nor registers anything - Run's startup registration is
// strictly additive on servers that have a discoverer to run.
func TestRunSkipsRegistrationWithoutDiscoverer(t *testing.T) {
	resetDiscoveredSetForColdStart(t)

	var output bytes.Buffer
	s := &Server{reader: strings.NewReader(""), writer: &output}
	if err := s.Run(context.Background()); err != nil {
		t.Fatalf("Run() error = %v", err)
	}

	// The set was never registered by this Run: the boundary still maps
	// every name to "other" (the cold-start default the helper reset to).
	otherBefore := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified"))
	metrics.RecordGitOpsDrift("beta", 0, map[string]int{"modified": 1})
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherClusterLabel, "modified")); got != otherBefore+1 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=%q,drift_type=\"modified\"} = %v, want %v (a discoverer-less server must not register a set)", otherClusterLabel, got, otherBefore+1)
	}
	betaBefore := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified"))
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified")); got != betaBefore {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"beta\",drift_type=\"modified\"} = %v, want %v (a discoverer-less server must not pass names through the boundary)", got, betaBefore)
	}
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
