package gitops

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// The #1790 single-walk helper's uncovered branches: the nil-Access guard,
// the discovery-error propagation, and the empty/nil projections the
// JSON contract keeps byte-identical with fanout.ResolveTargets's. These
// pin the arms the happy-path single-discovery tests
// (gitops_single_discovery_test.go) do not reach, so the refactor's
// per-package coverage floor holds.

// TestDiscoverOnceRejectsNilAccess pins the guard the handlers inherit:
// a Server wired without Access fails loudly rather than panicking on
// the nil interface, the same shape knownGitOpsClusters's nil-Access
// fallback takes (TestKnownGitOpsClustersNilAccess).
func TestDiscoverOnceRejectsNilAccess(t *testing.T) {
	server := &Server{}

	names, known, err := server.discoverOnce()
	require.Error(t, err)
	assert.Contains(t, err.Error(), "no cluster access")
	assert.Nil(t, names)
	assert.Nil(t, known)
}

// TestResolveTargetsAndKnownClustersPropagatesDiscoveryError pins that a
// failed discovery on the no-clusters path surfaces as the handler's
// error, exactly as fanout.ResolveTargets's fallback did before #1790 -
// the error must not be swallowed into an empty target list.
func TestResolveTargetsAndKnownClustersPropagatesDiscoveryError(t *testing.T) {
	server := &Server{Access: &fakeClusterAccess{discoverErr: context.DeadlineExceeded}}

	targets, known, err := server.resolveTargetsAndKnownClusters(nil)
	require.ErrorIs(t, err, context.DeadlineExceeded)
	assert.Nil(t, targets)
	assert.Nil(t, known)
}

// TestResolveTargetsAndKnownClustersEmptyDiscoveryKeepsNilTargets pins the
// nil-ness contract the JSON response keeps: a discovery that finds
// nothing on the fallback path yields a nil (not empty-slice) target
// list, byte-identical with fanout.ResolveTargets's behavior over a nil
// caller slice, so `targetClusters` still renders null.
func TestResolveTargetsAndKnownClustersEmptyDiscoveryKeepsNilTargets(t *testing.T) {
	server := &Server{Access: &fakeClusterAccess{}}

	targets, known, err := server.resolveTargetsAndKnownClusters(nil)
	require.NoError(t, err)
	assert.Nil(t, targets, "empty discovery must keep the nil target slice the JSON contract renders as null")
	assert.Nil(t, known, "clusterNameSet maps an empty discovery to nil (knownGitOpsClusters's nil-on-nothing-usable contract)")
}

// TestClusterNamesEmptyIsNonNil pins the projection's other edge: a nil
// discovery result still yields the empty-but-non-nil names slice
// DiscoverClusterNames promises (`targetClusters: []`, not null, on that
// path). The projection is the shared fanout.NamesFrom helper
// (kubestellar-mcp#1893), so the pin holds it there too.
func TestClusterNamesEmptyIsNonNil(t *testing.T) {
	names := fanout.NamesFrom(nil)
	assert.NotNil(t, names)
	assert.Empty(t, names)
}

// TestClusterNameSetEmptyIsNil pins the label-set projection's empty
// branch: no clusters means no usable bounding set, so nil (never an
// empty map every label would miss) is the value.
func TestClusterNameSetEmptyIsNil(t *testing.T) {
	assert.Nil(t, clusterNameSet(nil))
	assert.Nil(t, clusterNameSet([]multicluster.ClusterInfo{}))
	set := clusterNameSet([]multicluster.ClusterInfo{{Name: "alpha"}})
	require.NotNil(t, set)
	assert.True(t, set["alpha"])
}
