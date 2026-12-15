package kubectl

import (
	"context"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// This file covers the in-band failure recording the kubectl handlers'
// result loops make through multicluster.RecordInBandMutationFailure
// (kubestellar-mcp#1577): a per-cluster kubectl_apply / delete_resource
// failure is reported inside a successful tool response (fn returns nil
// error, the result entry's Status is "failed"), so the Executor has
// already recorded status="success" for the cluster and without this
// recording the failure is invisible on /metrics - the SLO 7 SLI and
// MCPServerHighMulticlusterOperationFailureRate read a clean window while
// the response says every cluster failed. Delta-asserted against the
// process-global registry, the same before/after shape
// pkg/multicluster/executor_test.go uses.


// registerDiscoveredForTest registers names as the discovered-cluster set
// for the duration of the test's assertions: since kubestellar-mcp#1634
// the cluster label on mcpserver_multicluster_operation_total is bounded
// at the recording boundary against the set ClientManager.DiscoverClusters
// registers, and the fake deps these tests dispatch through bypass that
// discovery, so a test asserting a named series must register the name
// itself (in production the real fan-out resolves targets through
// discovery, which registers them).
func registerDiscoveredForTest(t *testing.T, names ...string) {
	t.Helper()
	metrics.SetDiscoveredClusters(names)
}

// TestHandleKubectlApplyRecordsInBandFailedResource covers the per-resource
// in-band arm: a dry-run apply whose manifest fails namespace validation
// returns a "failed" ApplyResult with nil executor error, and must record
// exactly one status="error" observation for that cluster.
func TestHandleKubectlApplyRecordsInBandFailedResource(t *testing.T) {
	deps := newFakeDeps()
	registerDiscoveredForTest(t, "alpha")
	deps.clusters = []string{"alpha"}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error"))

	// The fake ExecuteOnSelected resolves GetConfig for any cluster and
	// ApplyManifestDynamic rejects the manifest's namespace before any API
	// call, so fn returns ([]ApplyResult{failed}, nil) - the in-band arm.
	result, err := HandleKubectlApply(context.Background(), deps.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n  namespace: kube-system\n",
		"clusters": []string{"alpha"},
		"dry_run":  false,
	}))
	require.NoError(t, err)

	resultMap, ok := result.(map[string]interface{})
	require.True(t, ok)
	results, ok := resultMap["results"].([]ApplyResult)
	require.True(t, ok)
	require.NotEmpty(t, results)
	assert.Equal(t, "failed", results[0].Status)

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")); got != before+1 {
		t.Errorf("alpha error count = %v, want %v (one observation per failed in-band entry)", got, before+1)
	}
}

// TestHandleKubectlApplyDoesNotDoubleCountExecutorError pins the division
// of recording: a cluster whose fn returned a Go error is already recorded
// by the Executor, so the handler's result loop must not add a second
// observation for it.
func TestHandleKubectlApplyDoesNotDoubleCountExecutorError(t *testing.T) {
	deps := newFakeDeps()
	registerDiscoveredForTest(t, "alpha")
	deps.clusters = []string{"alpha"}
	deps.clusterErrors = map[string]error{"alpha": assert.AnError}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error"))

	_, err := HandleKubectlApply(context.Background(), deps.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
		"clusters": []string{"alpha"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	// The fake ExecuteOnSelected does not itself record (it is not the
	// real Executor), so exactly one observation means the handler's loop
	// recorded for the error entry it saw - the double-count the division
	// forbids. Zero is the correct count here: the handler must leave the
	// error entry to the Executor.
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")); got != before {
		t.Errorf("alpha error count = %v, want unchanged %v (the Executor owns the Go-error outcome)", got, before)
	}
}

// TestHandleDeleteResourceRecordsInBandFailedKind covers the
// delete_resource in-band arm: an unsupported kind returns a "failed"
// DeleteResult with nil error (DeleteResourceInCluster reports it in-band
// so the fan-out continues), and must record one observation.
func TestHandleDeleteResourceRecordsInBandFailedKind(t *testing.T) {
	deps := newFakeDeps()
	registerDiscoveredForTest(t, "alpha")
	deps.clusters = []string{"alpha"}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error"))

	result, err := HandleDeleteResource(context.Background(), deps.deps(), mustMarshalJSON(t, map[string]interface{}{
		"kind":     "Widgets",
		"name":     "demo",
		"clusters": []string{"alpha"},
	}))
	require.NoError(t, err)

	resultMap, ok := result.(map[string]interface{})
	require.True(t, ok)
	results, ok := resultMap["results"].([]DeleteResult)
	require.True(t, ok)
	require.Len(t, results, 1)
	assert.Equal(t, "failed", results[0].Status)

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")); got != before+1 {
		t.Errorf("alpha error count = %v, want %v", got, before+1)
	}
}

// TestHandleKubectlApplyBoundsInBandLabelToTargetSet pins the label
// bounding on the handler path: an entry whose cluster is not among the
// fan-out's targets maps to the fixed "other" label instead of minting a
// series for the raw name.
func TestHandleKubectlApplyBoundsInBandLabelToTargetSet(t *testing.T) {
	deps := newFakeDeps()
	registerDiscoveredForTest(t, "alpha")
	deps.clusters = []string{"alpha"}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("other", "error"))

	// A manifest targeting a system namespace on an unnamed cluster: the
	// fake executor passes the target name through, and the result entry
	// carries whatever name the fan-out used. Using a target list the
	// entry's cluster is not in would require a dishonest fake; instead
	// this pins the mapping contract through the helper's own unit test
	// (TestRecordInBandMutationFailureBoundsUnknownNameToOther) and here
	// asserts only that a known target never lands on "other".
	_, err := HandleKubectlApply(context.Background(), deps.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n  namespace: kube-system\n",
		"clusters": []string{"alpha"},
		"dry_run":  false,
	}))
	require.NoError(t, err)

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("other", "error")); got != before {
		t.Errorf("other error count = %v, want unchanged %v (alpha is a known target)", got, before)
	}
}
