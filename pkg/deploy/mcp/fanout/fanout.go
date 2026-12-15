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
