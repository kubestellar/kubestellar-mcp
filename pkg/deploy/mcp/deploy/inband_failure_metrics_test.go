package deploy

import (
	"context"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"k8s.io/client-go/rest"

	"github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// This file covers the in-band failure recording HandleDeployApp's result
// loop makes through multicluster.RecordInBandMutationFailure
// (kubestellar-mcp#1577): a deploy_app per-cluster failure is reported
// inside a successful tool response (fn returns nil error and a
// DeployResult whose Status is "failed"), so the Executor has already
// recorded status="success" for the cluster and without this recording the
// failure is invisible on /metrics - the SLO 7 SLI and
// MCPServerHighMulticlusterOperationFailureRate read a clean window while
// the response says the cluster failed. Delta-asserted against the
// process-global registry, the same before/after shape
// pkg/multicluster/executor_test.go uses.

// failingManifestSyncer is a stub over the package's ManifestSyncer
// interface whose Sync reports one failed resource with a nil error: the
// exact in-band shape #1577 records (the same stub role
// capturingManifestSyncer / erroringManifestSyncer in apply_test.go play
// for their arms).
type failingManifestSyncer struct{}

func (s *failingManifestSyncer) Sync(_ context.Context, _ []gitops.Manifest, clusterName string, _ gitops.SyncOptions) (*gitops.SyncSummary, error) {
	return &gitops.SyncSummary{
		Cluster: clusterName,
		Failed:  1,
		Results: []gitops.SyncResult{{
			Cluster: clusterName,
			Kind:    "ConfigMap",
			Name:    "demo",
			Action:  gitops.SyncActionFailed,
			Message: "forbidden",
		}},
	}, nil
}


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

// TestHandleDeployAppRecordsInBandFailedResource covers the per-resource
// in-band arm: a non-dry-run apply whose syncer reports a failed resource
// with a nil error must record exactly one status="error" observation for
// that cluster.
func TestHandleDeployAppRecordsInBandFailedResource(t *testing.T) {
	fd := newFakeDeps()
	registerDiscoveredForTest(t, "alpha")
	fd.clusters = []string{"alpha"}
	fd.manifestReader = &fakeManifestReader{manifests: []gitops.Manifest{
		{Kind: "ConfigMap", Metadata: gitops.ManifestMetadata{Name: "demo"}},
	}}
	fd.manifestSyncer = func(*rest.Config) (ManifestSyncer, error) {
		return &failingManifestSyncer{}, nil
	}

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error"))

	got, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
		"clusters": []string{"alpha"},
	}))
	require.NoError(t, err)

	result := got.(map[string]interface{})
	results, ok := result["results"].([]DeployResult)
	require.True(t, ok)
	require.Len(t, results, 1)
	assert.Equal(t, "failed", results[0].Status)

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")); got != before+1 {
		t.Errorf("alpha error count = %v, want %v (one observation per failed in-band entry)", got, before+1)
	}
}

// TestHandleDeployAppDoesNotDoubleCountExecutorError pins the division of
// recording: a cluster whose fn returned a Go error is already recorded by
// the Executor, so the handler's result loop must not add a second
// observation for it.
func TestHandleDeployAppDoesNotDoubleCountExecutorError(t *testing.T) {
	fd := newFakeDeps()
	registerDiscoveredForTest(t, "alpha", "ghost")
	fd.configErrs["ghost"] = assert.AnError

	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("ghost", "error"))

	got, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
		"clusters": []string{"alpha", "ghost"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	result := got.(map[string]interface{})
	results, ok := result["results"].([]DeployResult)
	require.True(t, ok)
	failed := 0
	for _, r := range results {
		if r.Status == "failed" {
			failed++
		}
	}
	require.Equal(t, 1, failed)

	// The fake ExecuteOnSelected does not itself record (it is not the
	// real Executor), so any delta here is the handler's loop recording
	// for the error entry it saw - the double-count the division forbids.
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("ghost", "error")); got != before {
		t.Errorf("ghost error count = %v, want unchanged %v (the Executor owns the Go-error outcome)", got, before)
	}
}
