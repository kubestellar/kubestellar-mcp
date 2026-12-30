// Package fanout declares the canonical dependency-injection shape for the
// deploy domains' shared fan-out concern: cluster discovery, execution across
// the selected clusters, and the "default the target clusters to discovery
// when the caller passed none" prologue that every multi-cluster handler
// needs. It sits beside tooldef as a leaf of pkg/deploy/mcp, importing only
// pkg/multicluster, so every domain package can depend on it without a cycle
// (fan-out is already the bottom of the deploy graph).
//
// The interface is the labels.Deps shape (kubestellar-mcp#1637, child 1 of 3
// decomposing kubestellar-mcp#1635): the four divergent DI shapes the #983
// epic left behind all provide these two methods directly or through their
// adapters, so promoting this shape to canonical lets the struct-of-funcs
// domains satisfy it with a thin wrapper rather than a rewrite.
package fanout

import (
	"context"
	"sync"

	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// Deps is the narrow set of fan-out capabilities every multi-cluster deploy
// domain needs from the root *mcp.Server: cluster discovery and fan-out
// execution across selected clusters. It mirrors the labels package's Deps
// interface (minus the sensitive-kind guards that stay in the root package
// per the #983 epic's non-goals).
type Deps interface {
	// DiscoverClusterNames returns the names of every cluster the manager
	// currently knows about, used as the fallback target set when the
	// caller does not specify `clusters`.
	DiscoverClusterNames() ([]string, error)
	// ExecuteOnSelected runs fn against each named cluster, fanning out
	// concurrently and collecting per-cluster results/errors.
	ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error)
}

// ResolveTargets resolves the clusters a fan-out tool should run against.
// When the caller passed an explicit cluster list it is returned as-is;
// when the list is empty the target set defaults to every cluster
// discovery reports, and a discovery failure propagates to the caller.
//
// It replaces the 8-to-10-line prologue that was re-inlined at nine handler
// sites across the domain packages (kubestellar-mcp#1635); each of those
// sites becomes one call. The append (rather than a fresh make) preserves
// the inlined prologue's exact nil-ness: a caller passing no clusters while
// discovery reports none still gets a nil slice, so the tools' JSON
// response keeps rendering `targetClusters: null` byte-identically.
func ResolveTargets(clusters []string, deps Deps) ([]string, error) {
	if len(clusters) > 0 {
		return clusters, nil
	}
	names, err := deps.DiscoverClusterNames()
	if err != nil {
		return nil, err
	}
	return append(clusters, names...), nil
}

// MaxConcurrentClusterOps bounds how many clusters a fan-out executes against
// at once. It is the one shared pacing constant for every fan-out model
// (kubestellar-mcp#1892): the executor-backed tools
// (defaultMaxConcurrentClusterOperations in pkg/multicluster/executor.go) and
// the sequential-domain helpers (RunClusterTasks here, replacing gitops's
// private maxConcurrentClusters) run at the same width, so a fleet-wide helm
// install and an equivalent executor-backed apply pace alike. Domains with
// ordering-sensitive ops pass their own narrower cap to RunClusterTasks.
const MaxConcurrentClusterOps = 20

// RunClusterTasks runs fn over the target list under the same bounded
// semaphore the executor and the gitops worker pool use, replacing the
// strictly-sequential per-cluster loops the helm and kustomize domains
// hand-rolled (kubestellar-mcp#1892): a waiting multi-cluster helm
// operation previously scaled linearly with cluster count (5 clusters x a
// 10m --timeout = 50 wall-clock minutes) while every executor-backed tool
// finished in the slowest single cluster's time.
//
// The per-cluster func keeps its own contract: fn must be safe to invoke
// concurrently (the gitops call sites already are - they guard their shared
// accumulators with a mutex). Callers that need per-cluster results in the
// serial order use RunClusterTasksIndexed, which collects into a pre-sized
// slice by position rather than appending under a lock.
func RunClusterTasks(clusterNames []string, fn func(cluster string)) {
	RunClusterTasksCapped(MaxConcurrentClusterOps, clusterNames, fn)
}

// RunClusterTasksCapped is RunClusterTasks with a domain-supplied
// concurrency cap, for ordering- or load-sensitive operations that must run
// narrower than the fleet-wide default.
func RunClusterTasksCapped(cap int, clusterNames []string, fn func(cluster string)) {
	if cap < 1 {
		cap = 1
	}
	sem := make(chan struct{}, cap)
	var wg sync.WaitGroup

	for _, clusterName := range clusterNames {
		sem <- struct{}{}
		wg.Add(1)
		go func(cluster string) {
			defer wg.Done()
			defer func() { <-sem }()
			fn(cluster)
		}(clusterName)
	}

	wg.Wait()
}

// RunClusterTasksIndexed runs fn over the target list under the bounded
// semaphore and collects each element's result into a pre-sized slice keyed
// by its position, so the returned slice keeps the serial order the
// sequential loops produced (the response contract every aggregate builds
// on: aggregateHelmResults pairs results[i] with targetClusters[i]) no
// matter which goroutine finishes first. The target list may be names or
// the richer discovery shape ([]ClusterInfo), whichever the caller already
// holds; each call receives the element and its index, and distinct indices
// make the write per goroutine disjoint, so no lock guards the slice.
func RunClusterTasksIndexed[E any, T any](targets []E, fn func(target E, index int) T) []T {
	results := make([]T, len(targets))
	sem := make(chan struct{}, MaxConcurrentClusterOps)
	var wg sync.WaitGroup

	for i, target := range targets {
		sem <- struct{}{}
		wg.Add(1)
		go func(target E, index int) {
			defer wg.Done()
			defer func() { <-sem }()
			results[index] = fn(target, index)
		}(target, i)
	}

	wg.Wait()
	return results
}

// NamesFrom projects a discovery result into the names-only list
// DiscoverClusterNames returns, preserving the empty-but-non-nil shape the
// JSON response contract keeps (`targetClusters: []`, not null, when
// discovery finds nothing). It is the single shared projection the six
// per-domain DiscoverClusterNames adapters and the gitops twin
// (clusterNames / discoverOnce) collapsed onto (kubestellar-mcp#1893):
// before it, each domain re-implemented the same 7-line loop by hand, the
// exact sub-jscpd-floor paste class #1836's GVR gate was accepted for, one
// shape over - a future fan-out-wide change (say "names and the known set")
// would have had to touch all six copies.
func NamesFrom(clusters []multicluster.ClusterInfo) []string {
	names := make([]string, 0, len(clusters))
	for _, c := range clusters {
		names = append(names, c.Name)
	}
	return names
}
