package multicluster

import (
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// This file pins the discovery-failure counter's deploy-side wiring
// (kubestellar-mcp#1736). ClientManager.DiscoverClusters's error return
// is intentionally never non-nil today (orphaned contexts are skipped
// with a klog warning, and the method comment reserves the error return
// for future failure modes), so there is no in-method error arm to
// record from yet. The counter's deploy arm therefore lives as the
// RecordDiscoveryFailureOnce helper on the same choke point - both
// binaries' fan-out paths funnel through this type - documented as the
// call site a future failure mode makes in the same change that
// introduces the arm, the same "land before the next instance" posture
// the response-write-failure counter (#1425) and the gitops failure
// arms (#1548) each carried.

// TestClientManagerDiscoveryFailureArmRecords pins that the deploy-side
// arm moves the one counter a future error return will record into:
// without this wiring, the first real DiscoverClusters failure mode
// would land silent, exactly the ops-side gap #1736 filed.
func TestClientManagerDiscoveryFailureArmRecords(t *testing.T) {
	manager := newClientManagerFromKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	before := testutil.ToFloat64(metrics.DiscoveryFailuresTotal)

	manager.RecordDiscoveryFailureOnce()

	if got := testutil.ToFloat64(metrics.DiscoveryFailuresTotal); got < before+1 {
		t.Fatalf("mcpserver_discovery_failures_total = %v after RecordDiscoveryFailureOnce (was %v), want >= %v (the ClientManager arm must record; kubestellar-mcp#1736)", got, before, before+1)
	}
}

// TestClientManagerDiscoverClustersDoesNotRecordFailureOnSuccess pins
// the other direction: a successful DiscoverClusters call (every
// context resolves) must not increment the failure counter, so the
// alert fires only on genuine discovery failures.
func TestClientManagerDiscoverClustersDoesNotRecordFailureOnSuccess(t *testing.T) {
	manager := newClientManagerFromKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	before := testutil.ToFloat64(metrics.DiscoveryFailuresTotal)

	if _, err := manager.DiscoverClusters(); err != nil {
		t.Fatalf("DiscoverClusters() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.DiscoveryFailuresTotal); got != before {
		t.Fatalf("mcpserver_discovery_failures_total = %v after a successful DiscoverClusters (was %v), want unchanged", got, before)
	}
}
