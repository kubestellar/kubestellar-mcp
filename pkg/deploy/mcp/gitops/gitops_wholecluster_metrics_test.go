package gitops

import (
	"context"
	"errors"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"k8s.io/client-go/rest"

	upstreamgitops "github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// This file covers the whole-cluster failure arms' metrics recording
// (kubestellar-mcp#1548): HandleDetectDrift's NewDriftDetector /
// DetectDrift-err arms and HandleSyncFromGit's NewManifestSyncer arm.
// Each arm appends an in-band failure entry to the tool response; since
// #1548 each also records exactly one mcpserver_gitops_drift_total
// {drift_type="error"} / mcpserver_gitops_sync_total{action="failed"}
// observation for the failed cluster, because the ordinary recording
// sites (DriftDetector.DetectDrift / Syncer.Sync) never run when the arm
// fires. The GetConfig arms are covered by the extended
// gitops_getconfig_error_test.go twins; these tests stub the factories so
// the later arms are reachable deterministically (with the real
// DriftDetector, DetectDrift returns (drifts, nil) unconditionally, so the
// err arm needs a stub).

// driftTestDetector is a stub DriftDetector whose DetectDrift returns the
// configured results/error.
type driftTestDetector struct {
	drifts []upstreamgitops.DriftResult
	err    error
}

func (d *driftTestDetector) DetectDrift(_ context.Context, _ []upstreamgitops.Manifest, _ string) ([]upstreamgitops.DriftResult, error) {
	return d.drifts, d.err
}

// syncTestSyncer is a stub ManifestSyncer whose Sync returns the
// configured summary/error.
type syncTestSyncer struct {
	summary *upstreamgitops.SyncSummary
	err     error
}

func (s *syncTestSyncer) Sync(_ context.Context, _ []upstreamgitops.Manifest, _ string, _ upstreamgitops.SyncOptions) (*upstreamgitops.SyncSummary, error) {
	return s.summary, s.err
}

// TestHandleDetectDriftRecordsMetricsOnDetectorError covers the
// "Failed to detect drift" arm: a detector stub returning an error must
// append the in-band DriftTypeError entry AND record exactly one
// mcpserver_gitops_drift_total{drift_type="error"} observation for the
// cluster. Before #1548 this arm produced the response entry with no
// series at all.
func TestHandleDetectDriftRecordsMetricsOnDetectorError(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	server.NewDriftDetector = func(_ *rest.Config) (DriftDetector, error) {
		return &driftTestDetector{err: errors.New("detector exploded")}, nil
	}

	// Delta-asserted because the registry is process-global and shared
	// across the whole test binary: sibling tests in this package already
	// recorded error observations for "alpha" (the real-detector
	// unreachable-server tests), so the absolute count is not 1 - the
	// same before/after shape pkg/gitops/drift_detect_test.go uses.
	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError)))

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
	}))
	require.NoError(t, err)

	result := got.(*DriftResult)
	require.Len(t, result.Drifts, 1)
	assert.Equal(t, "alpha", result.Drifts[0].Cluster)
	assert.Equal(t, upstreamgitops.DriftTypeError, result.Drifts[0].DriftType)
	assert.Contains(t, result.Drifts[0].Differences[0], "Failed to detect drift")

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError))); got != before+1 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"alpha\",drift_type=\"error\"} = %v, want %v (detector-error arm adds exactly one observation)", got, before+1)
	}
}

// TestHandleDetectDriftRecordsMetricsOnNewDriftDetectorError covers the
// "Failed to create detector" arm: a factory returning a construction
// error must append the in-band DriftTypeError entry AND record exactly
// one error observation for the cluster.
func TestHandleDetectDriftRecordsMetricsOnNewDriftDetectorError(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	server.NewDriftDetector = func(_ *rest.Config) (DriftDetector, error) {
		return nil, errors.New("bad rest config")
	}

	// Delta-asserted: see TestHandleDetectDriftRecordsMetricsOnDetectorError.
	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError)))

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
	}))
	require.NoError(t, err)

	result := got.(*DriftResult)
	require.Len(t, result.Drifts, 1)
	assert.Equal(t, upstreamgitops.DriftTypeError, result.Drifts[0].DriftType)
	assert.Contains(t, result.Drifts[0].Differences[0], "Failed to create detector")

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError))); got != before+1 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"alpha\",drift_type=\"error\"} = %v, want %v (NewDriftDetector-error arm adds exactly one observation)", got, before+1)
	}
}

// TestHandleDetectDriftNoDoubleCountOnSuccess guards the no-double-count
// invariant #1548's change depends on: a cluster that runs the detector
// successfully records its outcomes only via DetectDrift's own
// RecordGitOpsDrift call, never from a failure arm. The stub returns no
// drifts and no error, so the whole fan-out must leave the error series
// untouched for this cluster.
func TestHandleDetectDriftNoDoubleCountOnSuccess(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	server.NewDriftDetector = func(_ *rest.Config) (DriftDetector, error) {
		return &driftTestDetector{}, nil
	}

	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError)))

	_, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
	}))
	require.NoError(t, err)

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError))); got != before {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"alpha\",drift_type=\"error\"} = %v, want unchanged %v (successful detector run must not add an error observation)", got, before)
	}
}

// TestHandleSyncFromGitRecordsMetricsOnNewSyncerError covers the
// "Failed to create syncer" arm: a factory returning a construction error
// must append the in-band SyncSummary{Failed:1} entry AND record exactly
// one mcpserver_gitops_sync_total{action="failed"} observation for the
// cluster. Before #1548 this arm produced the response entry with no
// series at all.
func TestHandleSyncFromGitRecordsMetricsOnNewSyncerError(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	server.NewManifestSyncer = func(_ *rest.Config) (ManifestSyncer, error) {
		return nil, errors.New("bad rest config")
	}

	// Delta-asserted: the registry is process-global, so sibling tests may
	// already have recorded failed observations for "alpha".
	before := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("alpha", string(upstreamgitops.SyncActionFailed)))

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	result := got.(*SyncResult)
	require.Len(t, result.Summaries, 1)
	assert.Equal(t, "alpha", result.Summaries[0].Cluster)
	assert.Equal(t, 1, result.Summaries[0].Failed)
	assert.Contains(t, result.Summaries[0].Results[0].Message, "Failed to create syncer")

	if got := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("alpha", string(upstreamgitops.SyncActionFailed))); got != before+1 {
		t.Errorf("mcpserver_gitops_sync_total{cluster=\"alpha\",action=\"failed\"} = %v, want %v (NewManifestSyncer-error arm adds exactly one observation)", got, before+1)
	}
}

// TestHandleSyncFromGitRecordsMetricsOnSyncerError covers the
// syncer.Sync error arm: a stub syncer returning an error must append the
// in-band Failed summary AND record exactly one failed observation for
// the cluster.
func TestHandleSyncFromGitRecordsMetricsOnSyncerError(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	server.NewManifestSyncer = func(_ *rest.Config) (ManifestSyncer, error) {
		return &syncTestSyncer{err: errors.New("sync exploded")}, nil
	}

	// Delta-asserted: see TestHandleSyncFromGitRecordsMetricsOnNewSyncerError.
	before := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("alpha", string(upstreamgitops.SyncActionFailed)))

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	result := got.(*SyncResult)
	require.Len(t, result.Summaries, 1)
	assert.Equal(t, 1, result.Summaries[0].Failed)
	assert.Contains(t, result.Summaries[0].Results[0].Message, "Failed to sync")

	if got := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("alpha", string(upstreamgitops.SyncActionFailed))); got != before+1 {
		t.Errorf("mcpserver_gitops_sync_total{cluster=\"alpha\",action=\"failed\"} = %v, want %v (syncer.Sync-error arm adds exactly one observation)", got, before+1)
	}
}

// TestHandleSyncFromGitNoDoubleCountOnSuccess is the sync-side twin of
// TestHandleDetectDriftNoDoubleCountOnSuccess: a cluster whose syncer runs
// and succeeds records its outcomes only through Syncer.Sync's own
// RecordGitOpsSync call. The stub returns a clean summary, so the fan-out
// must leave the failed series untouched for this cluster.
func TestHandleSyncFromGitNoDoubleCountOnSuccess(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	server.NewManifestSyncer = func(_ *rest.Config) (ManifestSyncer, error) {
		return &syncTestSyncer{summary: &upstreamgitops.SyncSummary{
			Cluster:   "alpha",
			Results:   []upstreamgitops.SyncResult{},
			Created:   1,
			Unchanged: 0,
		}}, nil
	}

	before := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("alpha", string(upstreamgitops.SyncActionFailed)))

	_, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	if got := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("alpha", string(upstreamgitops.SyncActionFailed))); got != before {
		t.Errorf("mcpserver_gitops_sync_total{cluster=\"alpha\",action=\"failed\"} = %v, want unchanged %v (successful sync must not add a failed observation)", got, before)
	}
}
