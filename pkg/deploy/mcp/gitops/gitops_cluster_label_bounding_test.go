package gitops

import (
	"context"
	"errors"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	upstreamgitops "github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/client-go/rest"
)

// This file pins the cluster-label bounding that #1549's review asked for on
// the whole-cluster failure arms (#1548): before those arms, the gitops
// series were recorded only inside DriftDetector.DetectDrift / Syncer.Sync,
// which run after GetConfig resolved the cluster name against the kubeconfig,
// so the cluster label was bounded to the kubeconfig context set (the
// invariant pkg/metrics documents). The arms record caller-supplied strings,
// so an MCP client could otherwise grow mcpserver_gitops_* cardinality one
// series per arbitrary string. Unrecognized names map to the fixed "other"
// label value - the same shape pkg/mcp/server's boundedClusterLabel uses for
// the tool-call path - while the tool response keeps the raw name (the #1490
// in-band contract: the caller still learns which name failed).

// TestBoundedGitOpsClusterLabelBucketsNames pins the mapping itself.
func TestBoundedGitOpsClusterLabelBucketsNames(t *testing.T) {
	known := map[string]bool{"alpha": true, "beta": true}

	server := &Server{}

	if got := server.boundedGitOpsClusterLabel("alpha", known); got != "alpha" {
		t.Errorf("boundedGitOpsClusterLabel(\"alpha\") = %q, want \"alpha\" (known context passes through)", got)
	}
	if got := server.boundedGitOpsClusterLabel("ghost", known); got != otherGitOpsClusterLabel {
		t.Errorf("boundedGitOpsClusterLabel(\"ghost\") = %q, want %q (unknown context is bucketed)", got, otherGitOpsClusterLabel)
	}
	if got := server.boundedGitOpsClusterLabel("a-string-no-identifier-validator-could-accept-{}", known); got != otherGitOpsClusterLabel {
		t.Errorf("boundedGitOpsClusterLabel(garbage) = %q, want %q (garbage is bucketed, never a new series)", got, otherGitOpsClusterLabel)
	}
	if got := server.boundedGitOpsClusterLabel("", known); got != "" {
		t.Errorf("boundedGitOpsClusterLabel(\"\") = %q, want \"\" (empty passes through; RecordGitOps* normalizes it)", got)
	}
	if got := server.boundedGitOpsClusterLabel("alpha", nil); got != otherGitOpsClusterLabel {
		t.Errorf("boundedGitOpsClusterLabel(\"alpha\", nil) = %q, want %q (nil set is the conservative fallback)", got, otherGitOpsClusterLabel)
	}
}

// TestKnownGitOpsClustersFromKubeconfig pins that the bounded set is the
// server's own discovered contexts, computed through the same Access the
// fan-out uses.
func TestKnownGitOpsClustersFromKubeconfig(t *testing.T) {
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
		"beta":  "https://127.0.0.1:2",
	})

	known := server.knownGitOpsClusters()
	require.NotNil(t, known, "knownGitOpsClusters over a populated kubeconfig must return a set")
	assert.True(t, known["alpha"], "alpha is a kubeconfig context")
	assert.True(t, known["beta"], "beta is a kubeconfig context")
	assert.False(t, known["ghost"], "ghost is not a kubeconfig context")
}

// TestKnownGitOpsClustersNilAccess pins the nil-Access fallback: a Server
// wired without discovery bounds every label rather than minting series.
func TestKnownGitOpsClustersNilAccess(t *testing.T) {
	server := &Server{}
	if known := server.knownGitOpsClusters(); known != nil {
		t.Errorf("knownGitOpsClusters() with nil Access = %v, want nil (all labels bucket to other)", known)
	}
}

// TestHandleDetectDriftBucketsUnknownClusterLabel drives the full drift
// fan-out with a caller-supplied unknown cluster name and asserts the
// observation lands on the bounded "other" label, never on the raw name -
// the red-first pin for the review finding (without the bounding, the
// observation lands on cluster="ghost" and "other" reads 0).
func TestHandleDetectDriftBucketsUnknownClusterLabel(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})

	// Delta-asserted: the registry is process-global and the getconfig
	// error twins in this package already recorded "other" observations.
	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherGitOpsClusterLabel, string(upstreamgitops.DriftTypeError)))

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"ghost"},
	}))
	require.NoError(t, err)

	// The in-band response keeps the raw name (#1490 contract).
	result := got.(*DriftResult)
	require.Len(t, result.Drifts, 1)
	assert.Equal(t, "ghost", result.Drifts[0].Cluster)

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("ghost", string(upstreamgitops.DriftTypeError))); got != 0 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"ghost\",drift_type=\"error\"} = %v, want 0 (unknown name must not mint a series)", got)
	}
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherGitOpsClusterLabel, string(upstreamgitops.DriftTypeError))); got != before+1 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=%q,drift_type=\"error\"} = %v, want %v (unknown name records on the bounded label)", otherGitOpsClusterLabel, got, before+1)
	}
}

// TestHandleSyncFromGitBucketsUnknownClusterLabel is the sync-side twin.
func TestHandleSyncFromGitBucketsUnknownClusterLabel(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})

	before := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues(otherGitOpsClusterLabel, string(upstreamgitops.SyncActionFailed)))

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"ghost"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	// The in-band summary keeps the raw name (#1490 contract).
	result := got.(*SyncResult)
	require.Len(t, result.Summaries, 1)
	assert.Equal(t, "ghost", result.Summaries[0].Cluster)

	if got := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues("ghost", string(upstreamgitops.SyncActionFailed))); got != 0 {
		t.Errorf("mcpserver_gitops_sync_total{cluster=\"ghost\",action=\"failed\"} = %v, want 0 (unknown name must not mint a series)", got)
	}
	if got := testutil.ToFloat64(metrics.GitOpsSyncTotal.WithLabelValues(otherGitOpsClusterLabel, string(upstreamgitops.SyncActionFailed))); got != before+1 {
		t.Errorf("mcpserver_gitops_sync_total{cluster=%q,action=\"failed\"} = %v, want %v (unknown name records on the bounded label)", otherGitOpsClusterLabel, got, before+1)
	}
}

// TestHandleDetectDriftKnownClusterLabelPassesThrough pins the other
// direction: a name the kubeconfig knows is NOT bucketed, so the alert's
// cluster-isolation step (runbook step 2) can still attribute a whole-cluster
// failure to the right context.
func TestHandleDetectDriftKnownClusterLabelPassesThrough(t *testing.T) {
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

	// Delta-asserted: sibling tests already recorded "alpha" error
	// observations (the real-detector unreachable-server tests).
	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError)))

	_, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
	}))
	require.NoError(t, err)

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("alpha", string(upstreamgitops.DriftTypeError))); got != before+1 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"alpha\",drift_type=\"error\"} = %v, want %v (known context passes through the bounding)", got, before+1)
	}
}

// TestKnownGitOpsClustersEmptyKubeconfigBoundsToOther pins the empty-set
// arm of knownGitOpsClusters: a kubeconfig with no valid contexts makes
// discovery return an empty slice, and the conservative fallback is nil
// (every label bucketed to otherGitOpsClusterLabel) rather than an empty
// non-nil set, which would pass every known[cluster] lookup as false and
// behave identically - but the nil shape is what the handler comments
// promise, and the bucketing below proves the end-to-end consequence on
// the drift fan-out: a caller-named cluster records on "other".
func TestKnownGitOpsClustersEmptyKubeconfigBoundsToOther(t *testing.T) {
	server := newTestServer(t, map[string]string{})
	if known := server.knownGitOpsClusters(); known != nil {
		t.Errorf("knownGitOpsClusters() over an empty kubeconfig = %v, want nil (the conservative fallback: no cluster is known, so every label buckets to other)", known)
	}
}

// TestHandleDetectDriftEmptyKubeconfigBucketsCallerSuppliedName drives the
// drift fan-out against an empty kubeconfig with a caller-supplied cluster
// name: discovery yields no known set, so the GetConfig-error arm's
// observation must land on the bounded "other" label, never on the raw
// name - the full-chain pin for the nil-set fallback the empty-kubeconfig
// arm above returns (the same shape the nil-Access test holds for the
// other way the set can be nil).
func TestHandleDetectDriftEmptyKubeconfigBucketsCallerSuppliedName(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{})

	before := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherGitOpsClusterLabel, string(upstreamgitops.DriftTypeError)))

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"ghost"},
	}))
	require.NoError(t, err)

	// The in-band response keeps the raw name (#1490 contract).
	result := got.(*DriftResult)
	require.Len(t, result.Drifts, 1)
	assert.Equal(t, "ghost", result.Drifts[0].Cluster)

	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues("ghost", string(upstreamgitops.DriftTypeError))); got != 0 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=\"ghost\",drift_type=\"error\"} = %v, want 0 (no known set: the raw name must not mint a series)", got)
	}
	if got := testutil.ToFloat64(metrics.GitOpsDriftTotal.WithLabelValues(otherGitOpsClusterLabel, string(upstreamgitops.DriftTypeError))); got != before+1 {
		t.Errorf("mcpserver_gitops_drift_total{cluster=%q,drift_type=\"error\"} = %v, want %v (nil known set buckets the caller-supplied name)", otherGitOpsClusterLabel, got, before+1)
	}
}

// failingDiscoveryAccess is a stub ClusterAccess whose DiscoverClusters
// returns an error, driving the err arm of knownGitOpsClusters that the real
// *multicluster.ClientManager never takes today (pkg/multicluster documents
// the error return as reserved for future failure modes, e.g. discovery
// validating against a live API server). The interface permits the error, so
// the arm's contract - a failed discovery bounds every label rather than
// minting series - is pinned here against the day the real manager grows it.
type failingDiscoveryAccess struct{}

func (failingDiscoveryAccess) DiscoverClusters() ([]multicluster.ClusterInfo, error) {
	return nil, errors.New("discovery exploded")
}

func (failingDiscoveryAccess) GetConfig(_ string) (*rest.Config, error) {
	return nil, errors.New("no config")
}

// TestKnownGitOpsClustersDiscoveryErrorBoundsToOther pins the err arm of
// knownGitOpsClusters: when DiscoverClusters fails, the fallback is nil
// (every label bucketed to otherGitOpsClusterLabel) - the same conservative
// fallback the nil-Access and empty-kubeconfig arms take. The real
// ClientManager never returns the error today (see
// pkg/multicluster/client.go's DiscoverClusters doc), so this is the only
// way the arm's contract is pinned; without it a future error mode would
// be free to mint series per caller-supplied name again.
func TestKnownGitOpsClustersDiscoveryErrorBoundsToOther(t *testing.T) {
	server := &Server{Access: failingDiscoveryAccess{}}
	if known := server.knownGitOpsClusters(); known != nil {
		t.Errorf("knownGitOpsClusters() with a failing DiscoverClusters = %v, want nil (the conservative fallback: every label buckets to other)", known)
	}
}
