package app

import (
	"context"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// executorFanoutDeps adapts an Executor plus a cluster-name discovery
// function to the canonical fanout.Deps interface (kubestellar-mcp#1638,
// child 2 of 3 decomposing kubestellar-mcp#1635). The app domain's
// single-method Executor shape stays exactly as it is; this adapter is the
// tiny binding that lets its callers resolve the shared "default the target
// clusters to discovery when the caller passed none" prologue through
// fanout.ResolveTargets like every other deploy domain.
type executorFanoutDeps struct {
	executor             Executor
	discoverClusterNames func() ([]string, error)
}

// AsFanout binds an Executor and a cluster-name discovery function to the
// canonical fanout.Deps interface. Discovery is names-native already (the
// app domain has no []ClusterInfo producer of its own), so the caller
// supplies it; the adapter's ExecuteOnSelected fans out through the
// Executor's Execute with the empty (all-clusters) selector, the same
// mechanism the app handlers use.
func AsFanout(executor Executor, discoverClusterNames func() ([]string, error)) fanout.Deps {
	return executorFanoutDeps{
		executor:             executor,
		discoverClusterNames: discoverClusterNames,
	}
}

func (f executorFanoutDeps) DiscoverClusterNames() ([]string, error) {
	return f.discoverClusterNames()
}

func (f executorFanoutDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return f.executor.Execute(ctx, "", fn)
}

// Compile-time interface compliance check, mirroring the guard the other
// domain adapters carry.
var _ fanout.Deps = executorFanoutDeps{}
