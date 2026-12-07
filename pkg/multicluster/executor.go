package multicluster

import (
	"context"
	"sync"
	"time"

	"k8s.io/client-go/kubernetes"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// ClusterResult represents the result of an operation on a single cluster
type ClusterResult struct {
	Cluster string      `json:"cluster"`
	Result  interface{} `json:"result,omitempty"`
	Error   string      `json:"error,omitempty"`
}

const defaultMaxConcurrentClusterOperations = 20

// Executor handles multi-cluster operations
type Executor struct {
	manager        *ClientManager
	maxConcurrency int
}

// NewExecutor creates a new multi-cluster executor
func NewExecutor(manager *ClientManager) *Executor {
	return &Executor{
		manager:        manager,
		maxConcurrency: defaultMaxConcurrentClusterOperations,
	}
}

// ExecuteFunc is the function type for operations that run on a single cluster
type ExecuteFunc func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error)

// Execute runs an operation across clusters
// If clusterName is specified, runs on that cluster only
// If clusterName is empty, runs across all clusters in parallel
func (e *Executor) Execute(ctx context.Context, clusterName string, fn ExecuteFunc) ([]ClusterResult, error) {
	if clusterName != "" {
		// Single cluster mode
		return e.executeSingle(ctx, clusterName, fn)
	}

	// Multi-cluster mode
	return e.executeAll(ctx, fn)
}

// publishDiscoveredClusterCount records the reachable-cluster count behind
// mcpserver_active_clusters from the discovery result itself. It is the
// single gauge-publishing wire point for this package: every executor entry
// that resolves cluster names against discovery calls it, so a session whose
// traffic is entirely explicit-cluster (ExecuteOnSelected / executeSingle -
// the pin-everything operating mode the helm/kustomize/gitops tools are built
// around) keeps the gauge fresh instead of leaving it at whatever the last
// all-clusters fan-out recorded. Publishing the discovery count, not the
// selected-list length, preserves the gauge's documented meaning ("Number of
// clusters reachable in the most recent multi-cluster discovery", see
// pkg/metrics) and keeps the label space untouched (no label at all).
// Every outcome is recorded, including zero, so a genuine all-clusters-lost
// event is reflected regardless of which entry point observed it
// (kubestellar-mcp#888, #1422).
func (e *Executor) publishDiscoveredClusterCount(clusters []ClusterInfo) {
	metrics.SetActiveClusters(len(clusters))
}

// executeSingle runs the operation on a single cluster
func (e *Executor) executeSingle(ctx context.Context, clusterName string, fn ExecuteFunc) ([]ClusterResult, error) {
	// An explicit single-cluster call still observes the reachable-cluster
	// set: GetClient resolves the name against the same kubeconfig-backed
	// discovery the all-clusters fan-out uses, so publishing the discovered
	// count here keeps mcpserver_active_clusters current for sessions that
	// never issue an all-clusters call (kubestellar-mcp#1422).
	if clusters, err := e.manager.DiscoverClusters(); err == nil {
		e.publishDiscoveredClusterCount(clusters)
	}

	client, err := e.manager.GetClient(clusterName)
	if err != nil {
		klog.ErrorS(err, "multicluster operation failed to get client", "cluster", clusterName)
		// Recorded exactly as executeAcrossClusters' GetClient arm does
		// (kubestellar-mcp#1467): a single-cluster session whose named
		// cluster fails to resolve (credentials expired, context removed,
		// unreachable) otherwise produces zero
		// mcpserver_multicluster_operation_total series while every one of
		// its operations fails - invisible to the SLO 7 SLI and to
		// MCPServerHighMulticlusterOperationFailureRate by construction.
		metrics.RecordMulticlusterOperation(clusterName, err)
		return []ClusterResult{{
			Cluster: clusterName,
			Error:   err.Error(),
		}}, nil
	}

	start := time.Now()
	result, err := fn(ctx, client, clusterName)
	// Mirrors executeAcrossClusters' fn arm (kubestellar-mcp#1467): the
	// duration and outcome of the single-cluster operation land on the same
	// mcpserver_multicluster_operation_* series the fan-out legs record, so
	// a session pinned to one cluster contributes to the SLO 7 SLI instead
	// of disappearing from its numerator and denominator alike.
	metrics.RecordMulticlusterOperationDuration(clusterName, time.Since(start))
	metrics.RecordMulticlusterOperation(clusterName, err)
	if err != nil {
		klog.ErrorS(err, "multicluster operation failed", "cluster", clusterName)
		return []ClusterResult{{
			Cluster: clusterName,
			Error:   err.Error(),
		}}, nil
	}

	return []ClusterResult{{
		Cluster: clusterName,
		Result:  result,
	}}, nil
}

// executeAll runs the operation across all clusters in parallel
func (e *Executor) executeAll(ctx context.Context, fn ExecuteFunc) ([]ClusterResult, error) {
	clusters, err := e.manager.DiscoverClusters()
	if err != nil {
		return nil, err
	}

	// Record every discovery outcome, including zero, so
	// mcpserver_active_clusters reflects a genuine all-clusters-lost event
	// instead of only ever being set on a non-empty result.
	e.publishDiscoveredClusterCount(clusters)

	clusterNames := make([]string, 0, len(clusters))
	for _, cluster := range clusters {
		clusterNames = append(clusterNames, cluster.Name)
	}

	return e.executeAcrossClusters(ctx, clusterNames, fn), nil
}

// ExecuteOnSelected runs the operation on selected clusters
func (e *Executor) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn ExecuteFunc) ([]ClusterResult, error) {
	// The selected list is caller-supplied and may name clusters that no
	// longer resolve, so the gauge publishes the discovered count (see
	// publishDiscoveredClusterCount), not len(clusterNames): the same
	// discovery the all-clusters leg runs, consulted on every explicit-
	// cluster fan-out so the reachable-cluster count stays current for
	// sessions that never issue an all-clusters call (kubestellar-mcp#1422).
	if clusters, err := e.manager.DiscoverClusters(); err == nil {
		e.publishDiscoveredClusterCount(clusters)
	}

	return e.executeAcrossClusters(ctx, clusterNames, fn), nil
}

func (e *Executor) executeAcrossClusters(ctx context.Context, clusterNames []string, fn ExecuteFunc) []ClusterResult {
	results := make([]ClusterResult, 0, len(clusterNames))
	sem := make(chan struct{}, e.concurrencyLimit())
	var wg sync.WaitGroup
	var mu sync.Mutex

	for _, clusterName := range clusterNames {
		sem <- struct{}{}
		wg.Add(1)
		go func(name string) {
			defer wg.Done()
			defer func() { <-sem }()

			client, err := e.manager.GetClient(name)
			if err != nil {
				klog.ErrorS(err, "multicluster fan-out failed to get client", "cluster", name)
				metrics.RecordMulticlusterOperation(name, err)
				mu.Lock()
				results = append(results, ClusterResult{
					Cluster: name,
					Error:   err.Error(),
				})
				mu.Unlock()
				return
			}

			start := time.Now()
			result, err := fn(ctx, client, name)
			metrics.RecordMulticlusterOperationDuration(name, time.Since(start))
			metrics.RecordMulticlusterOperation(name, err)
			if err != nil {
				klog.ErrorS(err, "multicluster fan-out operation failed", "cluster", name)
			}
			mu.Lock()
			if err != nil {
				results = append(results, ClusterResult{
					Cluster: name,
					Error:   err.Error(),
				})
			} else {
				results = append(results, ClusterResult{
					Cluster: name,
					Result:  result,
				})
			}
			mu.Unlock()
		}(clusterName)
	}

	wg.Wait()
	return results
}

func (e *Executor) concurrencyLimit() int {
	if e.maxConcurrency > 0 {
		return e.maxConcurrency
	}
	return defaultMaxConcurrentClusterOperations
}
