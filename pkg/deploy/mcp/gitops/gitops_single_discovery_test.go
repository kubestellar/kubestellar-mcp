package gitops

import (
	"context"
	"sync/atomic"
	"testing"

	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// countingAccess wraps a ClusterAccess and counts DiscoverClusters calls,
// the measurement this file exists to pin: one gitops tool call must run
// exactly one discovery walk (kubestellar-mcp#1790). Before that change,
// HandleDetectDrift and HandleSyncFromGit each ran TWO walks per call -
// one through fanout.ResolveTargets's no-clusters fallback and a second
// inside knownGitOpsClusters for the failure arms' label bounding.
type countingAccess struct {
	ClusterAccess
	calls int32
}

func (c *countingAccess) DiscoverClusters() ([]multicluster.ClusterInfo, error) {
	atomic.AddInt32(&c.calls, 1)
	return c.ClusterAccess.DiscoverClusters()
}

// TestHandleDetectDriftRunsOneDiscoveryWalk pins the single-walk contract
// on the drift handler: a call that names no clusters (the discovery
// fallback path, where both halves need the walk) must call
// DiscoverClusters exactly once. Red-first verified against the pre-#1790
// tree, where the same call runs the walk twice.
func TestHandleDetectDriftRunsOneDiscoveryWalk(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	counting := &countingAccess{ClusterAccess: server.Access}
	server.Access = counting

	got, err := server.HandleDetectDrift(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo": repo,
		"path": "manifests",
	}))
	require.NoError(t, err)

	result := got.(*DriftResult)
	assert.Equal(t, 1, result.ClusterCount, "the discovered alpha context is the one target")
	walks := atomic.LoadInt32(&counting.calls)
	assert.Equal(t, int32(1), walks,
		"a no-clusters drift call must run exactly ONE discovery walk (targets + label bounding share it, #1790); got %d", walks)
}

// TestHandleSyncFromGitRunsOneDiscoveryWalk is the sync-side twin of the
// drift single-walk pin.
func TestHandleSyncFromGitRunsOneDiscoveryWalk(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	counting := &countingAccess{ClusterAccess: server.Access}
	server.Access = counting

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":    repo,
		"path":    "manifests",
		"dry_run": true,
	}))
	require.NoError(t, err)

	result := got.(*SyncResult)
	assert.Equal(t, 1, len(result.Summaries), "the discovered alpha context is the one target")
	walks := atomic.LoadInt32(&counting.calls)
	assert.Equal(t, int32(1), walks,
		"a no-clusters sync call must run exactly ONE discovery walk (targets + label bounding share it, #1790); got %d", walks)
}

// TestHandleSyncFromGitExplicitClustersSkipsDiscoveryForTargets pins the
// other half of fanout.ResolveTargets's contract the single-walk helper
// must preserve: an explicit cluster list never runs discovery for target
// resolution (the one walk that still happens serves only the bounded
// label set, exactly as the pre-#1790 knownGitOpsClusters call did on this
// path).
func TestHandleSyncFromGitExplicitClustersSkipsDiscoveryForTargets(t *testing.T) {
	setGitOpsTempDir(t)
	repo := createGitRepo(t, map[string]string{
		"manifests/app.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
	})
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	counting := &countingAccess{ClusterAccess: server.Access}
	server.Access = counting

	got, err := server.HandleSyncFromGit(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"repo":     repo,
		"path":     "manifests",
		"clusters": []string{"alpha"},
		"dry_run":  true,
	}))
	require.NoError(t, err)

	result := got.(*SyncResult)
	assert.Equal(t, 1, len(result.Summaries), "the explicit alpha target is used as-is")
	walks := atomic.LoadInt32(&counting.calls)
	assert.Equal(t, int32(1), walks,
		"an explicit-cluster sync call still runs the ONE walk the label bounding needs; got %d", walks)
}

// compile-time guard: the counting stub satisfies the seam it wraps.
var _ ClusterAccess = (*countingAccess)(nil)

// TestResolveTargetsAndKnownClustersNilAccess pins the nil-Access guard
// discoverOnce carries (the same guard knownGitOpsClusters and the
// pre-#1790 fanout adapter path logged and degraded on): a Server with
// no cluster access must return an error rather than panic, and the
// error is the one contract the handlers' error arms render.
func TestResolveTargetsAndKnownClustersNilAccess(t *testing.T) {
	s := &Server{}
	targets, known, err := s.resolveTargetsAndKnownClusters(nil)
	require.Error(t, err)
	assert.Nil(t, targets)
	assert.Nil(t, known)
}

// TestResolveTargetsAndKnownClustersExplicitListSkipsDiscovery pins the
// explicit-cluster arm: a caller-supplied list is returned as-is with NO
// discovery for the targets (the walk the label set still needs is the
// one knownGitOpsClusters runs), preserving fanout.ResolveTargets's
// observable contract.
func TestResolveTargetsAndKnownClustersExplicitListSkipsDiscovery(t *testing.T) {
	server := newTestServer(t, map[string]string{
		"alpha": "https://127.0.0.1:1",
	})
	counting := &countingAccess{ClusterAccess: server.Access}
	server.Access = counting

	targets, known, err := server.resolveTargetsAndKnownClusters([]string{"beta"})
	require.NoError(t, err)
	assert.Equal(t, []string{"beta"}, targets)
	assert.True(t, known["alpha"], "the label set still comes from the one walk")
	assert.False(t, known["beta"], "a caller-supplied name is not in the discovered set")
	assert.Equal(t, int32(1), atomic.LoadInt32(&counting.calls),
		"an explicit list must run exactly ONE walk (the label-set half), not one per half")
}
