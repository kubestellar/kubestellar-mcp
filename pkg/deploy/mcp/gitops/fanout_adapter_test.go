package gitops

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	"k8s.io/client-go/rest"
)

// fakeClusterAccess is a ClusterAccess stand-in with a controllable
// discovery result, so the adapter tests do not depend on a real
// ClientManager.
type fakeClusterAccess struct {
	clusters    []multicluster.ClusterInfo
	discoverErr error
	discoveries int
}

func (a *fakeClusterAccess) DiscoverClusters() ([]multicluster.ClusterInfo, error) {
	a.discoveries++
	if a.discoverErr != nil {
		return nil, a.discoverErr
	}
	out := append([]multicluster.ClusterInfo(nil), a.clusters...)
	return out, nil
}

func (a *fakeClusterAccess) GetConfig(clusterName string) (*rest.Config, error) {
	return &rest.Config{Host: "https://" + clusterName + ".example.com"}, nil
}

// TestServerAsFanoutBindsTheCanonicalInterface pins the child-3 (#1639)
// adapter surface for the gitops domain: the concrete *Server shape keeps
// its fields, and AsFanout() binds it to the canonical fanout.Deps so
// fanout.ResolveTargets consumes the same Access discovery the handlers
// already use.
func TestServerAsFanoutBindsTheCanonicalInterface(t *testing.T) {
	access := &fakeClusterAccess{clusters: []multicluster.ClusterInfo{{Name: "beta"}, {Name: "alpha"}}}
	s := &Server{Access: access}

	asFanout := s.AsFanout()
	require.NotNil(t, asFanout)

	// Discovery through the adapter returns names only, in the order the
	// manager reported them.
	names, err := asFanout.DiscoverClusterNames()
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, names)
	assert.Equal(t, 1, access.discoveries)

	// ResolveTargets with an explicit list must not trigger discovery and
	// must hand back the caller's slice in the caller's order.
	got, err := fanout.ResolveTargets([]string{"beta", "alpha"}, asFanout)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)
	assert.Equal(t, 1, access.discoveries, "explicit list must not trigger discovery")

	// ResolveTargets with no list defaults to discovery through the adapter.
	got, err = fanout.ResolveTargets(nil, asFanout)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)
	assert.Equal(t, 2, access.discoveries, "empty list must default to discovery once")
}

// TestServerDiscoverClusterNamesPropagatesDiscoveryError covers the error
// leg of the names-mapping method so the adapter's discovery arm is
// exercised on both paths.
func TestServerDiscoverClusterNamesPropagatesDiscoveryError(t *testing.T) {
	s := &Server{Access: &fakeClusterAccess{discoverErr: context.DeadlineExceeded}}

	names, err := s.DiscoverClusterNames()
	assert.Nil(t, names)
	assert.ErrorIs(t, err, context.DeadlineExceeded)
}

// TestGitOpsFanoutDepsExecuteOnSelectedRejects covers the wrapper's
// execution arm: the gitops domain has no executor wiring (it fans out
// through the shared bounded fanout.RunClusterTasks pool), so the interface method
// reports that rather than silently doing nothing.
func TestGitOpsFanoutDepsExecuteOnSelectedRejects(t *testing.T) {
	s := &Server{Access: &fakeClusterAccess{}}

	results, err := s.AsFanout().ExecuteOnSelected(context.Background(), []string{"alpha"}, nil)
	assert.Nil(t, results)
	require.Error(t, err)
	assert.Contains(t, err.Error(), "bounded worker pool")
}

// Compile-time guards: the fake satisfies ClusterAccess, and the wrapper
// satisfies the canonical interface.
var _ ClusterAccess = (*fakeClusterAccess)(nil)
var _ fanout.Deps = gitopsFanoutDeps{}
