package kubectl

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"

	"k8s.io/client-go/kubernetes"
)

// TestDepsAsFanoutBindsTheCanonicalInterface pins the child-1 (#1637) adapter
// surface: the struct-of-funcs Deps keeps its fields, and AsFanout() binds it
// to the canonical fanout.Deps so fanout.ResolveTargets consumes the same
// func fields the handlers already use.
func TestDepsAsFanoutBindsTheCanonicalInterface(t *testing.T) {
	f := newFakeDeps()
	f.clusters = []string{"beta", "alpha"}
	d := f.deps()

	asFanout := d.AsFanout()
	require.NotNil(t, asFanout)

	// Discovery through the adapter returns names only, sorted the way the
	// fake's DiscoverClusters sorts them.
	names, err := asFanout.DiscoverClusterNames()
	require.NoError(t, err)
	assert.Equal(t, []string{"alpha", "beta"}, names)

	// The warm-up discovery above already bumped the fake's counter, so the
	// arms below assert deltas from the count captured here rather than
	// absolute totals.
	discoveriesAfterWarmup := f.discoveries

	// ResolveTargets with an explicit list must not trigger discovery and
	// must hand back the caller's slice in the caller's order.
	got, err := fanout.ResolveTargets([]string{"beta", "alpha"}, asFanout)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)
	assert.Equal(t, discoveriesAfterWarmup, f.discoveries, "explicit list must not trigger discovery")

	// ResolveTargets with no list defaults to discovery through the adapter
	// (the second discovery this test makes: the direct call above was first).
	got, err = fanout.ResolveTargets(nil, asFanout)
	require.NoError(t, err)
	assert.Equal(t, []string{"alpha", "beta"}, got)
	assert.Equal(t, discoveriesAfterWarmup+1, f.discoveries, "empty list must default to discovery once")
}

// TestDepsDiscoverClusterNamesPropagatesDiscoveryError covers the error leg
// of the names-mapping method so the adapter's discovery arm is exercised on
// both paths.
func TestDepsDiscoverClusterNamesPropagatesDiscoveryError(t *testing.T) {
	f := newFakeDeps()
	f.discoverErr = context.DeadlineExceeded
	d := f.deps()

	names, err := d.AsFanout().DiscoverClusterNames()
	assert.Nil(t, names)
	assert.ErrorIs(t, err, context.DeadlineExceeded)
}

// TestFanoutDepsExecuteOnSelectedDelegates covers the wrapper's execution
// delegation: the same selection the handler's func field fans out reaches
// the fake's recorded selections.
func TestFanoutDepsExecuteOnSelectedDelegates(t *testing.T) {
	f := newFakeDeps()
	f.clusters = []string{"alpha", "beta"}
	d := f.deps()
	asFanout := d.AsFanout()

	results, err := asFanout.ExecuteOnSelected(context.Background(), []string{"alpha"}, func(ctx context.Context, client *kubernetes.Clientset, cluster string) (interface{}, error) {
		return "ran:" + cluster, nil
	})
	require.NoError(t, err)
	require.Len(t, results, 1)
	assert.Equal(t, "alpha", results[0].Cluster)
	require.Len(t, f.selected, 1)
	assert.Equal(t, []string{"alpha"}, f.selected[0])

	// The wrapper's ExecuteOnSelected must also propagate a discovery-side
	// execution error unchanged.
	f.executeErr = context.Canceled
	_, err = d.AsFanout().ExecuteOnSelected(context.Background(), []string{"alpha"}, nil)
	assert.ErrorIs(t, err, context.Canceled)
}

// Compile-time guard mirroring kubectl.go's own: the wrapper satisfies the
// canonical interface.
var _ fanout.Deps = fanoutDeps{}

