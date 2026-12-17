package cluster

import (
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// This file pins the ops binary's discovered-set registration
// (kubestellar-mcp#1702): pkg/cluster.Discoverer.DiscoverClusters must
// call metrics.SetDiscoveredClusters with the names it discovered, the
// same registration multicluster.ClientManager.DiscoverClusters performs
// for kubestellar-deploy. Before #1702 the ops binary was the recording
// boundary's blind spot - SetDiscoveredClusters's only production caller
// was the deploy binary's ClientManager, so a kubestellar-ops process
// with --metrics-addr set never registered a set, and the boundary's
// conservative fallback mapped every cluster-labeled observation
// (including a detect_drift call naming a valid kubeconfig context) onto
// the fixed cluster="other" label for the process's whole life. A
// refactor that drops this registration again has no test that reddens
// without these pins; the boundary tests in pkg/metrics call
// SetDiscoveredClusters in their own setup and so cannot see the
// production wiring at all.

// registerDiscoveredClustersForTest saves the current registered set,
// runs the registration under test, and restores the saved set on
// cleanup, so this test cannot leak its registration into sibling
// packages' tests (the set is process-global in pkg/metrics).
func registerDiscoveredClustersForTest(t *testing.T, names ...string) {
	t.Helper()

	metrics.SetDiscoveredClusters(names)
	t.Cleanup(func() { metrics.SetDiscoveredClusters(nil) })
}

// TestDiscoverClustersRegistersDiscoveredSet is the red-first pin of the
// registration wiring itself: after DiscoverClusters runs, a drift-style
// observation for a discovered name must record under that name (not
// "other"), proving the name set reached the recording boundary through
// the discovery path the ops binary actually runs.
func TestDiscoverClustersRegistersDiscoveredSet(t *testing.T) {
	registerDiscoveredClustersForTest(t)

	kubeconfig := writeTestKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
	}, "beta")

	if _, err := NewDiscoverer(kubeconfig).DiscoverClusters("all"); err != nil {
		t.Fatalf("DiscoverClusters() error = %v", err)
	}

	// A name discovery registered must pass the boundary: the drift
	// pair's counter records it under its own name. Before #1702 the set
	// stayed empty on the ops binary, so this recorded cluster="other"
	// and the per-cluster series the drift runbook's cluster-isolation
	// step reads could never exist.
	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified"))
	metrics.RecordGitOpsDrift("beta", 0, map[string]int{"modified": 1})
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("beta", "modified")); got != before+1 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"beta\",drift_type=\"modified\"} = %v, want %v (a discovered name must record under its own name)", got, before+1)
	}

	// A name discovery did not register must not mint its own series.
	metrics.RecordGitOpsDrift("ghost", 0, map[string]int{"modified": 1})
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("ghost", "modified")); got != 0 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"ghost\"} = %v, want 0 (an undiscovered name must not mint a series)", got)
	}
}

// TestDiscoverClustersReRegistersWholeSnapshot pins the whole-snapshot
// semantics on the ops discovery path: a second discovery whose kubeconfig
// lost a context must replace (not merge into) the earlier set, matching
// SetDiscoveredClusters's contract and the deploy binary's behavior.
func TestDiscoverClustersReRegistersWholeSnapshot(t *testing.T) {
	registerDiscoveredClustersForTest(t)

	first := writeTestKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
	}, "alpha")
	if _, err := NewDiscoverer(first).DiscoverClusters("kubeconfig"); err != nil {
		t.Fatalf("first DiscoverClusters() error = %v", err)
	}

	second := writeTestKubeconfig(t, map[string]string{
		"gamma": "https://gamma.example.com",
	}, "gamma")
	if _, err := NewDiscoverer(second).DiscoverClusters("kubeconfig"); err != nil {
		t.Fatalf("second DiscoverClusters() error = %v", err)
	}

	// alpha passed through the first registration; after the second
	// discovery replaced the set it must bound to "other", exactly as
	// re-registration behaves on the deploy binary.
	metrics.RecordGitOpsDrift("alpha", 0, map[string]int{"missing": 1})
	metrics.RecordGitOpsDrift("gamma", 0, map[string]int{"missing": 1})
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", "missing")); got != 0 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"alpha\"} = %v, want 0 (a name the replaced set no longer holds must not mint a series)", got)
	}
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("gamma", "missing")); got != 1 {
		t.Fatalf("mcpserver_gitops_drift_total{cluster=\"gamma\"} = %v, want 1 (a name the replaced set holds must record under its own name)", got)
	}
}
