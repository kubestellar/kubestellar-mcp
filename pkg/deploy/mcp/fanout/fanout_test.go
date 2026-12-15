package fanout

import (
	"context"
	"errors"
	"reflect"
	"sort"
	"testing"

	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// fakeDeps is the labels-package fake shape (fixtures_test.go) reduced to the
// two fan-out capabilities Deps declares: discovery answers clusterNames or
// discoverErr, and ExecuteOnSelected records each selection so a test can
// assert whether the fan-out ran (ResolveTargets itself never runs it).
type fakeDeps struct {
	clusterNames []string
	discoverErr  error
	discoveries  int
	selected     [][]string
}

func (d *fakeDeps) DiscoverClusterNames() ([]string, error) {
	d.discoveries++
	if d.discoverErr != nil {
		return nil, d.discoverErr
	}
	out := append([]string(nil), d.clusterNames...)
	sort.Strings(out)
	return out, nil
}

func (d *fakeDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	d.selected = append(d.selected, append([]string(nil), clusterNames...))
	return nil, nil
}

func TestResolveTargets(t *testing.T) {
	discoverErr := errors.New("discovery boom")

	cases := []struct {
		name             string
		clusters         []string
		clusterNames     []string
		discoverErr      error
		want             []string
		wantErr          error
		wantDiscoveries  int
		wantNilForResult bool
	}{
		{
			name:            "explicit clusters pass through untouched",
			clusters:        []string{"beta", "alpha"},
			clusterNames:    []string{"gamma"},
			want:            []string{"beta", "alpha"},
			wantDiscoveries: 0,
		},
		{
			name:            "empty clusters default to discovery",
			clusters:        nil,
			clusterNames:    []string{"gamma", "beta", "alpha"},
			want:            []string{"alpha", "beta", "gamma"},
			wantDiscoveries: 1,
		},
		{
			name:            "discovery error propagates",
			clusters:        nil,
			discoverErr:     discoverErr,
			wantErr:         discoverErr,
			wantDiscoveries: 1,
		},
		{
			name:             "discovery reporting no clusters yields a nil set",
			clusters:         nil,
			clusterNames:     nil,
			want:             nil,
			wantDiscoveries:  1,
			wantNilForResult: true,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			deps := &fakeDeps{
				clusterNames: tc.clusterNames,
				discoverErr:  tc.discoverErr,
			}

			got, err := ResolveTargets(tc.clusters, deps)

			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ResolveTargets() error = %v, want %v", err, tc.wantErr)
				}
				if got != nil {
					t.Fatalf("ResolveTargets() = %v, want nil alongside the error", got)
				}
				return
			}
			if err != nil {
				t.Fatalf("ResolveTargets() error = %v, want nil", err)
			}

			// ResolveTargets preserves the order it was handed, so the
			// expectation must be in the same order as the input it
			// mirrors: sort both sides and compare as multisets.
			sorted := append([]string(nil), got...)
			sort.Strings(sorted)
			want := append([]string(nil), tc.want...)
			sort.Strings(want)
			if !reflect.DeepEqual(sorted, want) {
				t.Fatalf("ResolveTargets() = %v, want %v", got, tc.want)
			}
			if tc.wantNilForResult && got != nil {
				t.Fatalf("ResolveTargets() = %v, want a nil slice so the tools' targetClusters keeps rendering null", got)
			}
			if !tc.wantNilForResult && got == nil {
				t.Fatalf("ResolveTargets() = nil, want %v", tc.want)
			}

			if deps.discoveries != tc.wantDiscoveries {
				t.Fatalf("discovery invoked %d times, want %d", deps.discoveries, tc.wantDiscoveries)
			}
			if len(deps.selected) != 0 {
				t.Fatalf("ResolveTargets() fanned execution out %d times, want 0: it resolves the target set only", len(deps.selected))
			}
		})
	}
}

// TestResolveTargetsReturnsCallerSlice pins the pass-through identity the
// inlined prologue had: with an explicit cluster list the handler hands its
// own params.Clusters slice to the executor, not a copy, so the response's
// targetClusters is the caller's list in the caller's order.
func TestResolveTargetsReturnsCallerSlice(t *testing.T) {
	deps := &fakeDeps{clusterNames: []string{"gamma"}}
	clusters := []string{"beta", "alpha"}

	got, err := ResolveTargets(clusters, deps)
	if err != nil {
		t.Fatalf("ResolveTargets() error = %v", err)
	}
	if len(got) != 2 || got[0] != "beta" || got[1] != "alpha" {
		t.Fatalf("ResolveTargets() = %v, want [beta alpha]", got)
	}
	if deps.discoveries != 0 {
		t.Fatalf("discovery invoked %d times, want 0: an explicit list must not trigger discovery", deps.discoveries)
	}
}

// TestDepsSatisfiedByMethodSet is the compile-time guard the labels adapter
// carries (labels_adapter.go): any type with the two methods is a
// fanout.Deps, which is what lets the struct-of-funcs domains bind through a
// thin wrapper (kubectl.Deps.AsFanout).
var _ Deps = (*fakeDeps)(nil)
