package app

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
)

// TestExecutorAsFanoutBindsTheCanonicalInterface pins the child-2 (#1638)
// adapter surface for the app domain: the single-method Executor interface
// stays as-is, and AsFanout binds an Executor plus a discovery function to
// the canonical fanout.Deps so fanout.ResolveTargets can serve the same
// default-to-discovery prologue the app-domain callers need.
func TestExecutorAsFanoutBindsTheCanonicalInterface(t *testing.T) {
	executor := &fakeExecutor{}
	discovered := 0
	deps := AsFanout(executor, func() ([]string, error) {
		discovered++
		return []string{"beta", "alpha"}, nil
	})

	// Discovery through the adapter returns the names the function
	// reported, in its order.
	names, err := deps.DiscoverClusterNames()
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, names)
	assert.Equal(t, 1, discovered)

	// ResolveTargets with an explicit list must not trigger discovery and
	// must hand back the caller's slice in the caller's order.
	got, err := fanout.ResolveTargets([]string{"beta", "alpha"}, deps)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)
	assert.Equal(t, 1, discovered, "explicit list must not trigger discovery")

	// ResolveTargets with no list defaults to discovery through the adapter.
	got, err = fanout.ResolveTargets(nil, deps)
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, got)
	assert.Equal(t, 2, discovered, "empty list must default to discovery once")
}

// TestExecutorAsFanoutPropagatesDiscoveryError covers the error leg of the
// adapter's discovery arm.
func TestExecutorAsFanoutPropagatesDiscoveryError(t *testing.T) {
	deps := AsFanout(&fakeExecutor{}, func() ([]string, error) {
		return nil, context.DeadlineExceeded
	})

	names, err := deps.DiscoverClusterNames()
	assert.Nil(t, names)
	assert.ErrorIs(t, err, context.DeadlineExceeded)
}

// TestExecutorAsFanoutExecuteOnSelectedDelegates covers the adapter's
// execution delegation: the canonical interface's ExecuteOnSelected fans out
// through the Executor's single-cluster Execute with the empty (all-clusters)
// selector, matching how the app handlers themselves fan out.
func TestExecutorAsFanoutExecuteOnSelectedDelegates(t *testing.T) {
	executor := &fakeExecutor{order: []string{"alpha", "beta"}}
	deps := AsFanout(executor, func() ([]string, error) { return nil, nil })

	results, err := deps.ExecuteOnSelected(context.Background(), []string{"alpha", "beta"}, nil)
	require.NoError(t, err)
	assert.Len(t, results, 0, "fn is nil; the fake records the call and returns no results")
	require.Len(t, executor.calls, 2)
	assert.Equal(t, []string{"alpha", "beta"}, executor.calls)

	// The adapter must also propagate an executor-side error unchanged.
	executor = &fakeExecutor{execErr: context.Canceled}
	deps = AsFanout(executor, func() ([]string, error) { return nil, nil })
	_, err = deps.ExecuteOnSelected(context.Background(), nil, nil)
	assert.ErrorIs(t, err, context.Canceled)
}
