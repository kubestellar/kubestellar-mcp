package labels

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"k8s.io/client-go/kubernetes"
)

// TestDepsIsTheCanonicalFanoutInterface pins the child-2 (#1638) shape move:
// labels.Deps is now an alias of fanout.Deps, so every existing reference
// site (handlers, runLabelMutation, Tools, the root adapter, the fakes)
// keeps compiling unchanged while the domain speaks the canonical interface.
func TestDepsIsTheCanonicalFanoutInterface(t *testing.T) {
	var d Deps = &fakeDeps{clusterNames: []string{"beta", "alpha"}}

	// The alias is bidirectional: a labels.Deps is a fanout.Deps and vice
	// versa, with no wrapper in between.
	var canonical fanout.Deps = d
	require.NotNil(t, canonical)

	names, err := canonical.DiscoverClusterNames()
	require.NoError(t, err)
	assert.Equal(t, []string{"alpha", "beta"}, names)

	var roundTrip Deps = canonical
	_, err = roundTrip.DiscoverClusterNames()
	require.NoError(t, err)
}

// TestRunLabelMutationResolvesThroughFanoutPrologue pins that the extracted
// prologue now routes through fanout.ResolveTargets with the same contract
// the inlined version had: an explicit list passes through untouched, an
// empty list defaults to discovery, and a discovery error propagates.
func TestRunLabelMutationResolvesThroughFanoutPrologue(t *testing.T) {
	// Explicit list: discovery must not run.
	deps := &fakeDeps{clusterNames: []string{"gamma"}}
	_, targets, _, err := runLabelMutation(context.Background(), deps, "deployment", "demo", "", []string{"beta", "alpha"},
		func(ctx context.Context, client *kubernetes.Clientset, cluster string) (interface{}, error) {
			return nil, nil
		},
		func(status string) bool { return true })
	require.NoError(t, err)
	assert.Equal(t, []string{"beta", "alpha"}, targets)

	// Empty list: defaults to discovery.
	_, targets, _, err = runLabelMutation(context.Background(), deps, "deployment", "demo", "", nil,
		func(ctx context.Context, client *kubernetes.Clientset, cluster string) (interface{}, error) {
			return nil, nil
		},
		func(status string) bool { return true })
	require.NoError(t, err)
	assert.Equal(t, []string{"gamma"}, targets)

	// Discovery failure propagates.
	failing := &fakeDeps{discoverErr: errors.New("discovery unavailable")}
	_, _, _, err = runLabelMutation(context.Background(), failing, "deployment", "demo", "", nil,
		func(ctx context.Context, client *kubernetes.Clientset, cluster string) (interface{}, error) {
			return nil, nil
		},
		func(status string) bool { return true })
	require.Error(t, err)
	assert.Contains(t, err.Error(), "discovery unavailable")
}

// TestSensitiveKindDepsSplitFromFanout pins the other half of the shape
// move: the sensitive-kind guards this domain additionally needs are now a
// separate narrow interface that the same adapter value satisfies, so a
// Deps that carries the guards keeps working at every call site.
func TestSensitiveKindDepsSplitFromFanout(t *testing.T) {
	var deps Deps = &fakeDeps{sensitive: map[string]bool{"secret": true}}

	guards, ok := deps.(SensitiveKindDeps)
	require.True(t, ok, "the in-package fake must satisfy both interfaces, as the root adapter does")
	assert.True(t, guards.IsSensitiveKind("Secret"))
	require.Error(t, guards.SensitiveKindError("Secret"))
}

// Compile-time guards: the fakes satisfy both the canonical alias and the
// split sensitive-kind interface.
var (
	_ Deps              = (*fakeDeps)(nil)
	_ SensitiveKindDeps = (*fakeDeps)(nil)
	_ fanout.Deps       = (*fakeDeps)(nil)
)
