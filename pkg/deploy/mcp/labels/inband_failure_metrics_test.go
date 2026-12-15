package labels

import (
	"context"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"k8s.io/client-go/kubernetes"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// This file covers the in-band failure recording runLabelMutation's result
// loop makes through multicluster.RecordInBandMutationFailure
// (kubestellar-mcp#1577): an add_labels / remove_labels per-cluster failure
// is reported inside a successful tool response (exec returns nil error and
// a LabelResult whose Status is "failed"), so the Executor has already
// recorded status="success" for the cluster and without this recording the
// failure is invisible on /metrics - the SLO 7 SLI and
// MCPServerHighMulticlusterOperationFailureRate read a clean window while
// the response says the cluster failed. Delta-asserted against the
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

// TestHandleAddLabelsRecordsInBandAPIFailure covers the in-band arm through
// the real API path: a cluster whose PATCH returns 403 is classified
// "failed" by ClassifyMutationResult with nil error, and must record
// exactly one status="error" observation for that cluster.
func TestHandleAddLabelsRecordsInBandAPIFailure(t *testing.T) {
	srv := startServerErrServer(t)
	registerDiscoveredForTest(t, "cA")
	defer srv.Close()

	deps := &fakeDeps{clients: map[string]*kubernetes.Clientset{"cA": clientForServer(t, srv)}}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("cA", "error"))

	res, err := HandleAddLabels(context.Background(), deps, mustMarshalJSON(t, map[string]interface{}{"kind": "deployment", "name": "demo", "namespace": "apps", "labels": map[string]string{"env": "prod"}, "clusters": []string{"cA"}}))
	require.NoError(t, err)
	decoded := decodeLabelsResp(t, res)
	assert.Equal(t, []string{"failed"}, labelResultsStatuses(decoded))

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("cA", "error")); got != before+1 {
		t.Errorf("cA error count = %v, want %v (one observation per failed in-band entry)", got, before+1)
	}
}

// TestHandleAddLabelsNotFoundsAreNotFailures pins the conservative default
// the fix documents: a "not-found" result is discovery, not an operation
// failure (matching the exec-fanout domains' treatment), so it must not
// record a status="error" observation even though it is not a success.
func TestHandleAddLabelsNotFoundsAreNotFailures(t *testing.T) {
	srv := startNotFoundServer(t)
	registerDiscoveredForTest(t, "cA")
	defer srv.Close()

	deps := &fakeDeps{clients: map[string]*kubernetes.Clientset{"cA": clientForServer(t, srv)}}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("cA", "error"))

	res, err := HandleAddLabels(context.Background(), deps, mustMarshalJSON(t, map[string]interface{}{"kind": "deployment", "name": "demo", "namespace": "apps", "labels": map[string]string{"env": "prod"}, "clusters": []string{"cA"}}))
	require.NoError(t, err)
	decoded := decodeLabelsResp(t, res)
	assert.Equal(t, []string{"not-found"}, labelResultsStatuses(decoded))

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("cA", "error")); got != before {
		t.Errorf("cA error count = %v, want unchanged %v (not-found is not a failure)", got, before)
	}
}

// TestHandleAddLabelsDoesNotDoubleCountExecutorError pins the division of
// recording: a cluster whose exec returned a Go error is already recorded
// by the Executor, so the handler's result loop must not add a second
// observation for it.
func TestHandleAddLabelsDoesNotDoubleCountExecutorError(t *testing.T) {
	srv := patchAcceptingServer(t, nil)
	registerDiscoveredForTest(t, "cA", "ghost")
	defer srv.Close()

	deps := &fakeDeps{clients: map[string]*kubernetes.Clientset{"cA": clientForServer(t, srv)}}
	deps.execErrs = map[string]error{"ghost": assert.AnError}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("ghost", "error"))

	res, err := HandleAddLabels(context.Background(), deps, mustMarshalJSON(t, map[string]interface{}{"kind": "deployment", "name": "demo", "namespace": "apps", "labels": map[string]string{"env": "prod"}, "clusters": []string{"cA", "ghost"}}))
	require.NoError(t, err)
	decoded := decodeLabelsResp(t, res)
	statuses := labelResultsStatuses(decoded)
	require.Contains(t, statuses, "failed")

	// The fake ExecuteOnSelected does not itself record (it is not the
	// real Executor), so any delta here is the handler's loop recording
	// for the error entry it saw - the double-count the division forbids.
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("ghost", "error")); got != before {
		t.Errorf("ghost error count = %v, want unchanged %v (the Executor owns the Go-error outcome)", got, before)
	}
}
