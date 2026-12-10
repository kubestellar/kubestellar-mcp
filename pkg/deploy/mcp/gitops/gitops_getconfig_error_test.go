package gitops

import (
	"context"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	upstreamgitops "github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestHandleDetectDriftReportsGetConfigError covers the outer GetConfig error
// branch on handleDetectDrift (tools_gitops.go: `config, err := s.manager.GetConfig(cluster)`).
// When a caller names a cluster that is not present in the ClientManager's
// kubeconfig, GetConfig returns an error before any drift work happens, and
// the handler emits a synthetic DriftResult with DriftType=Error (unknown
// state, not missing drift - kubestellar-mcp#1490) citing "Failed to get
// config". Since kubestellar-mcp#1548 the arm also records that outcome in
// mcpserver_gitops_drift_total{drift_type="error"} - the recording call
// otherwise lives inside DriftDetector.DetectDrift, which never runs here,
// so the MCPServerGitOpsDriftCheckErrors alert would read a clean window
// while every named cluster fails.
func TestHandleDetectDriftReportsGetConfigError(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	// Kubeconfig has only "alpha"; caller asks about "ghost" → GetConfig fails.
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"ghost"},
	}))
	require.NoError(t, err)

	result := got.(*DriftResult)
	assert.Equal(t, 1, result.ClusterCount)
	require.Len(t, result.Drifts, 1)
	assert.Equal(t, "ghost", result.Drifts[0].Cluster)
	assert.Equal(t, upstreamgitops.DriftTypeError, result.Drifts[0].DriftType)
	require.NotEmpty(t, result.Drifts[0].Differences)
	assert.Contains(t, result.Drifts[0].Differences[0], "Failed to get config")

	// #1548: the whole-cluster failure must be metrics-visible, not just an
	// in-band response entry. One error observation per failed cluster,
	// matching the response's single DriftTypeError entry.
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("ghost", string(upstreamgitops.DriftTypeError))); got != 1 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"ghost\",drift_type=\"error\"} = %v, want 1 (whole-cluster GetConfig failure)", got)
	}
}

// TestHandleSyncFromGitReportsGetConfigError is the sync-side twin of the
// drift GetConfig-error test — verifies that handleSyncFromGit emits a
// SyncSummary with Failed=1 and a "Failed to get config" message when
// s.manager.GetConfig returns an error for the requested cluster. Since
// kubestellar-mcp#1548 the arm also records that outcome in
// mcpserver_gitops_sync_total{action="failed"} - Syncer.Sync never runs
// here, so the MCPServerHighGitOpsSyncFailureRate numerator would
// otherwise read nothing while every named cluster fails.
func TestHandleSyncFromGitReportsGetConfigError(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"ghost"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	result := got.(*SyncResult)
	require.Len(t, result.Summaries, 1)
	assert.Equal(t, "ghost", result.Summaries[0].Cluster)
	assert.Equal(t, 1, result.Summaries[0].Failed)
	require.Len(t, result.Summaries[0].Results, 1)
	assert.Equal(t, upstreamgitops.SyncActionFailed, result.Summaries[0].Results[0].Action)
	assert.Contains(t, result.Summaries[0].Results[0].Message, "Failed to get config")

	// #1548: the whole-cluster sync failure must be metrics-visible, one
	// failed observation per failed cluster, matching the summary's
	// Failed=1.
	if got := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("ghost", string(upstreamgitops.SyncActionFailed))); got != 1 {
		t.Errorf("mcpserver_gitops_sync_total{cluster=\"ghost\",action=\"failed\"} = %v, want 1 (whole-cluster GetConfig failure)", got)
	}
}

// TestHandleDetectDriftDiscoveryPopulatesTargets covers the discovery-fallback
// range loop on handleDetectDrift (`for _, c := range clusters { targetClusters = append(...) }`).
// The peer discovery test uses an empty kubeconfig so the loop body never runs;
// this test populates the kubeconfig so DiscoverClusters returns real entries
// and the handler processes them as targets. The unreachable server URLs cause
// DetectDrift to emit synthetic per-cluster error DriftResults — which is fine;
// what we're locking is that the discovered cluster names actually flow into
// the drift result.
func TestHandleDetectDriftDiscoveryPopulatesTargets(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
		"beta":  "https://127.0.0.1:2",
	})

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo": repo,
		"path": "manifests",
		// no `clusters` → discovery fallback populates targetClusters
	}))
	require.NoError(t, err)

	result := got.(*DriftResult)
	assert.Equal(t, 2, result.ClusterCount)
	// Both discovered clusters must appear in the drift results.
	seen := map[string]bool{}
	for _, d := range result.Drifts {
		seen[d.Cluster] = true
	}
	assert.True(t, seen["alpha"], "expected discovered cluster 'alpha' in drift results")
	assert.True(t, seen["beta"], "expected discovered cluster 'beta' in drift results")
}

// TestHandleSyncFromGitDiscoveryPopulatesTargets is the sync-side twin: covers
// the same discovery-fallback range loop on handleSyncFromGit and verifies
// discovered cluster names appear as SyncSummary entries.
func TestHandleSyncFromGitDiscoveryPopulatesTargets(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
		"beta":  "https://127.0.0.1:2",
	})

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":    repo,
		"path":    "manifests",
		"dry_run": true,
		// no `clusters` → discovery fallback populates targetClusters
	}))
	require.NoError(t, err)

	result := got.(*SyncResult)
	require.Len(t, result.Summaries, 2)
	seen := map[string]bool{}
	for _, s := range result.Summaries {
		seen[s.Cluster] = true
	}
	assert.True(t, seen["alpha"], "expected discovered cluster 'alpha' in sync summaries")
	assert.True(t, seen["beta"], "expected discovered cluster 'beta' in sync summaries")
}
