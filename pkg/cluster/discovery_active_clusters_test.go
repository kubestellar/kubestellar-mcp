package cluster

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// This file pins the ops binary's reachable-cluster gauge publication
// (kubestellar-mcp#1721). mcpserver_active_clusters documents "Number of
// clusters reachable in the most recent multi-cluster discovery", but
// until #1721 its only writer was pkg/multicluster.Executor's
// publishDiscoveredClusterCount - a type only kubestellar-deploy
// constructs - so on a kubestellar-ops target the gauge sat at its zero
// default forever while pkg/cluster.Discoverer.DiscoverClusters ran the
// very discovery the gauge documents (at startup via
// registerDiscoveredClusters, and on every cluster-labeled tool call,
// list_clusters, and get_cluster_health). #1090 scoped the gauge away
// from kubestellar-ops as a stopgap precisely because no ops-side choke
// point existed; #1702/#1706 built it, and #1422 settled the semantics
// (publish the discovered count from the discovery operation itself,
// discovered count not selection length, zero on empty discovery). These
// pins hold the ops half of that shape.
//
// Gauge assertions read testutil.ToFloat64(metrics.ActiveClusters) and
// restore the gauge to 0 on cleanup: the gauge is process-global in
// pkg/metrics, and a sibling test in this binary (or the
// pkg/multicluster tests, when run in the same process as vet-style
// runs) may have left a value behind.

// TestDiscoverClustersPublishesActiveClusters is the red-first pin of
// the publication wiring: after DiscoverClusters runs over a kubeconfig
// with three contexts, the gauge reads 3. Red with the
// metrics.SetActiveClusters call removed from DiscoverClusters: the
// gauge keeps whatever value it held (here, the stale 7 a prior
// discovery would have left).
func TestDiscoverClustersPublishesActiveClusters(t *testing.T) {
	metrics.SetActiveClusters(7)
	t.Cleanup(func() { metrics.SetActiveClusters(0) })

	kubeconfig := writeTestKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
		"gamma": "https://gamma.example.com",
	}, "beta")

	if _, err := NewDiscoverer(kubeconfig).DiscoverClusters("all"); err != nil {
		t.Fatalf("DiscoverClusters() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 3 {
		t.Fatalf("mcpserver_active_clusters = %v after DiscoverClusters over 3 contexts, want 3 (the ops discovery path must publish the discovered count; kubestellar-mcp#1721)", got)
	}
}

// TestDiscoverClustersPublishesZeroOnEmptyKubeconfig pins the
// whole-snapshot direction #888 established for the deploy side: a
// discovery that finds no contexts publishes 0, not the stale prior
// value, so a genuine all-contexts-lost event (an emptied or re-pointed
// kubeconfig) reaches MCPServerActiveClustersDroppedToZero through the
// ops binary's own discovery too.
func TestDiscoverClustersPublishesZeroOnEmptyKubeconfig(t *testing.T) {
	metrics.SetActiveClusters(5)
	t.Cleanup(func() { metrics.SetActiveClusters(0) })

	kubeconfig := writeTestKubeconfig(t, map[string]string{}, "")

	if _, err := NewDiscoverer(kubeconfig).DiscoverClusters("all"); err != nil {
		t.Fatalf("DiscoverClusters() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 0 {
		t.Fatalf("mcpserver_active_clusters = %v after DiscoverClusters over an empty kubeconfig, want 0 (a discovery that found nothing must replace, not retain, the prior value; kubestellar-mcp#1721)", got)
	}
}

// TestDiscoverClustersFailureLeavesGaugeUnchanged pins the degradation
// arm: a discovery that fails (unreadable kubeconfig) publishes nothing
// and leaves the last value in place, matching the failure handling
// registerDiscoveredClusters already carries (log and continue, the
// boundary's conservative fallback as the degradation). A failure
// publishing 0 would fire MCPServerActiveClustersDroppedToZero on every
// transient kubeconfig error, the false-positive shape #1090 filed
// against.
func TestDiscoverClustersFailureLeavesGaugeUnchanged(t *testing.T) {
	metrics.SetActiveClusters(4)
	t.Cleanup(func() { metrics.SetActiveClusters(0) })

	if _, err := NewDiscoverer("/nonexistent/kubeconfig-active-clusters-test").DiscoverClusters("kubeconfig"); err == nil {
		t.Fatal("DiscoverClusters() succeeded over a nonexistent kubeconfig, want error")
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 4 {
		t.Fatalf("mcpserver_active_clusters = %v after a failed DiscoverClusters, want 4 (a failed discovery must leave the last published value, not publish 0; kubestellar-mcp#1721)", got)
	}
}

// TestDiscoverClustersRecordsDiscoveryFailureOnBadKubeconfig is the
// red-first pin of the discovery-failure counter's ops-side arm
// (kubestellar-mcp#1736): a DiscoverClusters call that fails at the
// kubeconfig load must increment mcpserver_discovery_failures_total.
// Without the counter, this failure was invisible to every mcpserver_*
// series - the gauge keeps its last value by design (a transient
// kubeconfig error must not page), and the in-band tool-call errors
// classify as error_kind="unknown". Red with the
// metrics.RecordDiscoveryFailure call removed from the error arm.
func TestDiscoverClustersRecordsDiscoveryFailureOnBadKubeconfig(t *testing.T) {
	dir := newTestDir(t)
	kubeconfig := filepath.Join(dir, "broken-kubeconfig")
	if err := os.WriteFile(kubeconfig, []byte("clusters: ["), 0o600); err != nil {
		t.Fatalf("WriteFile() error = %v", err)
	}

	before := testutil.ToFloat64(metrics.DiscoveryFailuresTotal)

	if _, err := NewDiscoverer(kubeconfig).DiscoverClusters("kubeconfig"); err == nil {
		t.Fatal("DiscoverClusters() expected an error for a broken kubeconfig")
	}

	if got := testutil.ToFloat64(metrics.DiscoveryFailuresTotal); got < before+1 {
		t.Fatalf("mcpserver_discovery_failures_total = %v after a failed DiscoverClusters (was %v), want >= %v (the ops discovery failure arm must record; kubestellar-mcp#1736)", got, before, before+1)
	}
}

// TestDiscoverClustersDoesNotRecordDiscoveryFailureOnSuccess pins the
// other direction: a successful discovery must not increment the
// failure counter, or the alert would fire on healthy traffic.
func TestDiscoverClustersDoesNotRecordDiscoveryFailureOnSuccess(t *testing.T) {
	kubeconfig := writeTestKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	before := testutil.ToFloat64(metrics.DiscoveryFailuresTotal)

	if _, err := NewDiscoverer(kubeconfig).DiscoverClusters("all"); err != nil {
		t.Fatalf("DiscoverClusters() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.DiscoveryFailuresTotal); got != before {
		t.Fatalf("mcpserver_discovery_failures_total = %v after a successful DiscoverClusters (was %v), want unchanged", got, before)
	}
}
