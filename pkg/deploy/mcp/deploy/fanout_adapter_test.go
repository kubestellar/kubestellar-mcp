package deploy

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"

	"k8s.io/client-go/kubernetes"
)

// TestDepsAsFanoutBindsTheCanonicalInterface pins the child-2 (#1638)
// adapter surface for the deploy domain: the struct-of-funcs Deps keeps its
// fields, and AsFanout() binds it to the canonical fanout.Deps so
// fanout.ResolveTargets consumes the same DiscoverClusters func field the
// handlers already use.
func TestDepsAsFanoutBindsTheCanonicalInterface(t *testing.T) {
	f := newFakeDeps()
	f.clusters = []string{"beta", "alpha"}
	d := f.deps()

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
	f := newFakeDeps()
	f.discoverErr = context.DeadlineExceeded
	d := f.deps()

	names, err := d.DiscoverClusterNames()
	assert.Nil(t, names)
	assert.ErrorIs(t, err, context.DeadlineExceeded)
}

// TestDeployFanoutDepsExecuteOnSelectedDelegates covers the wrapper's
// execution delegation: the same selection the handler's func field fans out
// reaches the fake's ExecuteOnSelected func.
func TestDeployFanoutDepsExecuteOnSelectedDelegates(t *testing.T) {
	f := newFakeDeps()
	f.clusters = []string{"alpha"}

	// The fake snapshots executeSel when deps() builds the Deps, so the
	// override must be in place before the binding, not after it.
	var selected []string
	f.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		selected = append([]string(nil), clusterNames...)
		return nil, nil
	}
	d := f.deps()

	noop := func(ctx context.Context, client *kubernetes.Clientset, cluster string) (interface{}, error) {
		return "ran:" + cluster, nil
	}
	_, err := d.AsFanout().ExecuteOnSelected(context.Background(), []string{"alpha"}, noop)
	require.NoError(t, err)
	assert.Equal(t, []string{"alpha"}, selected)

	// The wrapper's ExecuteOnSelected must also propagate a selection-side
	// execution error unchanged.
	errSel := &fakeDeps{clusters: []string{"alpha"}}
	errSel.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		return nil, context.Canceled
	}
	_, err = errSel.deps().AsFanout().ExecuteOnSelected(context.Background(), []string{"alpha"}, noop)
	assert.ErrorIs(t, err, context.Canceled)
}

// Compile-time guard mirroring register.go's own: the wrapper satisfies the
// canonical interface.
var _ fanout.Deps = deployFanoutDeps{}
