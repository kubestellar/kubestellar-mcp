package fanout

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"sort"
	"sync"
	"sync/atomic"
	"testing"
	"time"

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

// TestRunClusterTasksBoundsConcurrency pins the shared helper's pacing
// contract (kubestellar-mcp#1892): no more than MaxConcurrentClusterOps
// tasks run at once, and every task eventually runs. The task bodies hold
// themselves started so the test observes the true concurrency width, the
// same shape the gitops pool's TestRunGitOpsClusterTasksBoundsConcurrency
// used before the two private pools collapsed into this one.
func TestRunClusterTasksBoundsConcurrency(t *testing.T) {
	clusters := make([]string, 0, MaxConcurrentClusterOps+5)
	for i := range MaxConcurrentClusterOps + 5 {
		clusters = append(clusters, fmt.Sprintf("cluster-%d", i))
	}

	var running atomic.Int32
	var maxRunning atomic.Int32
	release := make(chan struct{})
	started := make(chan struct{}, len(clusters))
	done := make(chan struct{})

	go func() {
		defer close(done)
		RunClusterTasks(clusters, func(cluster string) {
			current := running.Add(1)
			defer running.Add(-1)
			for {
				observed := maxRunning.Load()
				if current <= observed || maxRunning.CompareAndSwap(observed, current) {
					break
				}
			}
			started <- struct{}{}
			<-release
		})
	}()

	for range MaxConcurrentClusterOps {
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("timed out waiting for workers to start")
		}
	}

	select {
	case <-started:
		t.Fatal("started more workers than the concurrency limit allows")
	case <-time.After(100 * time.Millisecond):
	}

	close(release)

	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for tasks to finish")
	}

	if maxRunning.Load() > int32(MaxConcurrentClusterOps) {
		t.Fatalf("observed %d concurrent tasks, want <= %d", maxRunning.Load(), MaxConcurrentClusterOps)
	}
}

// TestRunClusterTasksCappedAllowsNarrowerWidth pins the domain-supplied
// cap: an ordering-sensitive domain can run narrower than the fleet-wide
// default, and the cap is enforced (1 means strictly serial).
func TestRunClusterTasksCappedAllowsNarrowerWidth(t *testing.T) {
	var running atomic.Int32
	var maxRunning atomic.Int32
	RunClusterTasksCapped(1, []string{"a", "b", "c"}, func(cluster string) {
		current := running.Add(1)
		defer running.Add(-1)
		for {
			observed := maxRunning.Load()
			if current <= observed || maxRunning.CompareAndSwap(observed, current) {
				break
			}
		}
	})
	if maxRunning.Load() > 1 {
		t.Fatalf("observed %d concurrent tasks under cap 1, want 1", maxRunning.Load())
	}
}

// TestRunClusterTasksIndexedKeepsSerialOrder pins the collection contract
// the helm/kustomize response shapes depend on: results[i] pairs with
// targets[i] no matter which goroutine finishes first. The task bodies
// finish in deliberately reversed order (later targets return first), so
// an append-under-completion-order implementation fails this test while
// the pre-sized positional slice passes it.
func TestRunClusterTasksIndexedKeepsSerialOrder(t *testing.T) {
	targets := []string{"a", "b", "c", "d"}
	results := RunClusterTasksIndexed(targets, func(cluster string, index int) string {
		// Later targets finish first: the reverse-of-serial completion
		// order that would scramble an append-based collector.
		time.Sleep(time.Duration(len(targets)-index) * 10 * time.Millisecond)
		return cluster
	})
	want := []string{"a", "b", "c", "d"}
	if !reflect.DeepEqual(results, want) {
		t.Fatalf("RunClusterTasksIndexed() = %v, want %v (serial order must hold under reverse completion)", results, want)
	}
}

// TestRunClusterTasksIndexedOverDiscoveryShape pins the generalized
// element type: the release-aware existence scan passes the discovery
// slice itself, so the helper must accept []ClusterInfo (or any element)
// without a names-only copy.
func TestRunClusterTasksIndexedOverDiscoveryShape(t *testing.T) {
	discovered := []multicluster.ClusterInfo{{Name: "alpha"}, {Name: "beta"}}
	names := RunClusterTasksIndexed(discovered, func(c multicluster.ClusterInfo, _ int) string {
		return c.Name
	})
	if !reflect.DeepEqual(names, []string{"alpha", "beta"}) {
		t.Fatalf("RunClusterTasksIndexed() = %v, want [alpha beta]", names)
	}
}

// TestRunClusterTasksCappedClampsNonPositiveCap pins the guard arm: a
// domain passing cap <= 0 (a miscomputed width, an unset env var) gets a
// serialized walk rather than an invalid channel or a panic.
func TestRunClusterTasksCappedClampsNonPositiveCap(t *testing.T) {
	var mu sync.Mutex
	ran := 0
	RunClusterTasksCapped(0, []string{"a", "b"}, func(cluster string) {
		mu.Lock()
		ran++
		mu.Unlock()
	})
	if ran != 2 {
		t.Fatalf("ran %d tasks under cap 0, want 2 (clamped to serial)", ran)
	}
	RunClusterTasksCapped(-3, []string{"a"}, func(cluster string) {
		mu.Lock()
		ran++
		mu.Unlock()
	})
	if ran != 3 {
		t.Fatalf("ran %d tasks total, want 3 (negative cap clamped too)", ran)
	}
}

// TestNamesFrom pins the shared []ClusterInfo → names projection's two
// observable contracts (kubestellar-mcp#1893): the order the discovery
// result reported, and the empty-but-non-nil shape a nil discovery keeps
// (the JSON response contract renders `targetClusters: []`, not null, on
// that path). Both edges were previously pinned only through the six
// per-domain DiscoverClusterNames copies this helper replaced.
func TestNamesFrom(t *testing.T) {
	got := NamesFrom([]multicluster.ClusterInfo{{Name: "beta"}, {Name: "alpha"}})
	if !reflect.DeepEqual(got, []string{"beta", "alpha"}) {
		t.Fatalf("NamesFrom() = %v, want [beta alpha] in discovery order", got)
	}

	empty := NamesFrom(nil)
	if empty == nil {
		t.Fatalf("NamesFrom(nil) = nil, want the empty-but-non-nil slice the JSON contract keeps")
	}
	if len(empty) != 0 {
		t.Fatalf("NamesFrom(nil) = %v, want empty", empty)
	}
}
