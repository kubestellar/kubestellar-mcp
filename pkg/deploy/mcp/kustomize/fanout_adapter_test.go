package kustomize

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// TestDepsAsFanoutBindsTheCanonicalInterface pins the child-2 (#1638)
// adapter surface for the kustomize domain: the struct-of-funcs Deps keeps
// its fields, and AsFanout() binds it to the canonical fanout.Deps so
// fanout.ResolveTargets consumes the same DiscoverClusters func field the
// handlers already use.
func TestDepsAsFanoutBindsTheCanonicalInterface(t *testing.T) {
	d := Deps{
		DiscoverClusters: func() ([]multicluster.ClusterInfo, error) {
			return []multicluster.ClusterInfo{
				{Name: "beta"},
				{Name: "alpha"},
			}, nil
		},
		ValidateClusters: fakeValidateClusters,
		ValidateManifest: fakeValidateManifest,
	}

	asFanout := d.AsFanout()
	require.NotNil(t, asFanout)

	// Discovery through the adapter returns names only, in the order the
	// func field reported them.
	names, err := asFanout.DiscoverClusterNames()
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, names)

	// ResolveTargets with an explicit list must not trigger discovery and
	// must hand back the caller's slice in the caller's order.
	got, err := fanout.ResolveTargets([]string{"beta", "alpha"}, asFanout)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)

	// ResolveTargets with no list defaults to discovery through the adapter.
	got, err = fanout.ResolveTargets(nil, asFanout)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)
}

// TestDepsDiscoverClusterNamesPropagatesDiscoveryError covers the error leg
// of the names-mapping method so the adapter's discovery arm is exercised on
// both paths.
func TestDepsDiscoverClusterNamesPropagatesDiscoveryError(t *testing.T) {
	d := Deps{
		DiscoverClusters: func() ([]multicluster.ClusterInfo, error) {
			return nil, errors.New("discovery unavailable")
		},
	}

	names, err := d.DiscoverClusterNames()
	assert.Nil(t, names)
	require.Error(t, err)
	assert.Contains(t, err.Error(), "discovery unavailable")
}

// TestKustomizeFanoutDepsExecuteOnSelectedRejects covers the wrapper's
// execution arm: the kustomize domain has no executor func field (it fans
// out through kubectl subprocesses), so the interface method reports that
// rather than silently doing nothing.
func TestKustomizeFanoutDepsExecuteOnSelectedRejects(t *testing.T) {
	d := Deps{
		DiscoverClusters: func() ([]multicluster.ClusterInfo, error) { return nil, nil },
	}

	results, err := d.AsFanout().ExecuteOnSelected(context.Background(), []string{"alpha"}, nil)
	assert.Nil(t, results)
	require.Error(t, err)
	assert.Contains(t, err.Error(), "kubectl subprocesses")
}

// Compile-time guard mirroring kustomize.go's own: the wrapper satisfies the
// canonical interface.
var _ fanout.Deps = kustomizeFanoutDeps{}
