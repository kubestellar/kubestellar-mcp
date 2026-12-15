package multicluster

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"sync/atomic"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

func TestExecutorExecuteSingleCluster(t *testing.T) {
	alphaClient := newTestClientset(t)
	executor := NewExecutor(&ClientManager{clients: map[string]*kubernetes.Clientset{"alpha": alphaClient}})

	results, err := executor.Execute(context.Background(), "alpha", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		if client != alphaClient {
			t.Fatal("executor passed unexpected client")
		}
		if clusterName != "alpha" {
			t.Fatalf("clusterName = %q, want alpha", clusterName)
		}
		return "ok", nil
	})
	if err != nil {
		t.Fatalf("Execute() error = %v", err)
	}
	if len(results) != 1 || results[0].Cluster != "alpha" || results[0].Result != "ok" || results[0].Error != "" {
		t.Fatalf("unexpected results: %#v", results)
	}
}

// TestExecutorExecuteAllRecordsZeroActiveClustersOnEmptyDiscovery guards
// against the executeAll fan-out path silently dropping the
// mcpserver_active_clusters update it is meant to record on every discovery
// outcome, including zero. It seeds the gauge with a non-zero prior value
// (as a real prior successful multi-cluster call would leave it) and
// asserts it reads 0 after an empty-discovery Execute("") call, so a
// genuine all-clusters-lost event is observable rather than the gauge
// staying stuck at its last non-zero value.
func TestExecutorExecuteAllRecordsZeroActiveClustersOnEmptyDiscovery(t *testing.T) {
	metrics.SetActiveClusters(3)

	manager := &ClientManager{clients: map[string]*kubernetes.Clientset{}}
	executor := NewExecutor(manager)

	results, err := executor.Execute(context.Background(), "", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		t.Fatal("fn should not run when discovery finds no clusters")
		return nil, nil
	})
	if err != nil {
		t.Fatalf("Execute() error = %v", err)
	}
	if len(results) != 0 {
		t.Fatalf("results = %#v, want empty", results)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 0 {
		t.Errorf("mcpserver_active_clusters = %v, want 0 after empty discovery", got)
	}
}

func TestExecutorExecuteAllRunsInParallel(t *testing.T) {
	manager := newTestManager(t, []string{"alpha", "beta", "gamma"})
	executor := NewExecutor(manager)

	started := int32(0)
	release := make(chan struct{})
	resultCh := make(chan []ClusterResult, 1)
	errCh := make(chan error, 1)

	go func() {
		results, err := executor.Execute(context.Background(), "", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
			atomic.AddInt32(&started, 1)
			<-release
			return clusterName + "-done", nil
		})
		if err != nil {
			errCh <- err
			return
		}
		resultCh <- results
	}()

	deadline := time.Now().Add(2 * time.Second)
	for atomic.LoadInt32(&started) < 3 {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for parallel workers, started=%d", atomic.LoadInt32(&started))
		}
		time.Sleep(10 * time.Millisecond)
	}
	close(release)

	select {
	case err := <-errCh:
		t.Fatalf("Execute() error = %v", err)
	case results := <-resultCh:
		if len(results) != 3 {
			t.Fatalf("result count = %d, want 3", len(results))
		}
		gotClusters := []string{results[0].Cluster, results[1].Cluster, results[2].Cluster}
		sort.Strings(gotClusters)
		if fmt.Sprint(gotClusters) != fmt.Sprint([]string{"alpha", "beta", "gamma"}) {
			t.Fatalf("clusters = %v, want [alpha beta gamma]", gotClusters)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for Execute() to finish")
	}
}

func TestExecutorExecuteAllAggregatesErrors(t *testing.T) {
	manager := newTestManager(t, []string{"alpha", "beta", "gamma"})
	manager.kubeconfig = "/does/not/exist"
	delete(manager.clients, "gamma")

	executor := NewExecutor(manager)
	results, err := executor.Execute(context.Background(), "", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		if clusterName == "beta" {
			return nil, errors.New("beta failed")
		}
		return clusterName + "-ok", nil
	})
	if err != nil {
		t.Fatalf("Execute() error = %v", err)
	}

	if len(results) != 3 {
		t.Fatalf("result count = %d, want 3", len(results))
	}

	byCluster := make(map[string]ClusterResult, len(results))
	for _, result := range results {
		byCluster[result.Cluster] = result
	}

	if got := byCluster["alpha"]; got.Result != "alpha-ok" || got.Error != "" {
		t.Fatalf("unexpected alpha result: %#v", got)
	}
	if got := byCluster["beta"]; got.Error != "beta failed" {
		t.Fatalf("unexpected beta result: %#v", got)
	}
	if got := byCluster["gamma"]; got.Error == "" {
		t.Fatalf("expected gamma client error, got %#v", got)
	}
}

// TestExecutorExecuteAllRecordsPerClusterMetrics guards the per-cluster
// mcpserver_multicluster_operation_total outcome recorded by
// executeAcrossClusters: a fan-out tool call's overall
// mcpserver_tool_calls_total entry uses cluster="none" (see
// rpcloop.InstrumentToolCall), so this metric is the only place a
// per-cluster success/failure is observable for these calls.
func TestExecutorExecuteAllRecordsPerClusterMetrics(t *testing.T) {
	manager := newTestManager(t, []string{"alpha", "beta", "gamma"})
	manager.kubeconfig = "/does/not/exist"
	delete(manager.clients, "gamma")

	before := map[string]float64{
		"alpha-success": testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "success")),
		"beta-error":    testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("beta", "error")),
		"gamma-error":   testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("gamma", "error")),
	}

	executor := NewExecutor(manager)
	if _, err := executor.Execute(context.Background(), "", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		if clusterName == "beta" {
			return nil, errors.New("beta failed")
		}
		return clusterName + "-ok", nil
	}); err != nil {
		t.Fatalf("Execute() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "success")); got != before["alpha-success"]+1 {
		t.Errorf("alpha success count = %v, want %v", got, before["alpha-success"]+1)
	}
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("beta", "error")); got != before["beta-error"]+1 {
		t.Errorf("beta error count = %v, want %v", got, before["beta-error"]+1)
	}
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("gamma", "error")); got != before["gamma-error"]+1 {
		t.Errorf("gamma (GetClient failure) error count = %v, want %v", got, before["gamma-error"]+1)
	}
}

func TestExecutorExecuteAllRecordsPerClusterDuration(t *testing.T) {
	manager := newTestManager(t, []string{"dur-alpha"})
	executor := NewExecutor(manager)

	count := func() uint64 {
		families, err := metrics.Registry.Gather()
		if err != nil {
			t.Fatalf("Gather() error = %v", err)
		}
		for _, f := range families {
			if f.GetName() != "mcpserver_multicluster_operation_duration_seconds" {
				continue
			}
			for _, m := range f.GetMetric() {
				for _, l := range m.GetLabel() {
					if l.GetName() == "cluster" && l.GetValue() == "dur-alpha" {
						return m.GetHistogram().GetSampleCount()
					}
				}
			}
		}
		return 0
	}
	before := count()

	if _, err := executor.ExecuteOnSelected(context.Background(), []string{"dur-alpha"}, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return "ok", nil
	}); err != nil {
		t.Fatalf("ExecuteOnSelected() error = %v", err)
	}

	if got := count(); got != before+1 {
		t.Errorf("duration sample count = %v, want %v", got, before+1)
	}
}

func TestExecutorExecuteOnSelectedBoundsConcurrency(t *testing.T) {
	manager := newTestManager(t, []string{"alpha", "beta", "gamma", "delta", "epsilon"})
	executor := NewExecutor(manager)
	executor.maxConcurrency = 2

	var running atomic.Int32
	var maxRunning atomic.Int32
	release := make(chan struct{})
	started := make(chan struct{}, len(manager.clients))
	resultCh := make(chan []ClusterResult, 1)
	errCh := make(chan error, 1)

	go func() {
		results, err := executor.ExecuteOnSelected(context.Background(), []string{"alpha", "beta", "gamma", "delta", "epsilon"}, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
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
			return clusterName + "-done", nil
		})
		if err != nil {
			errCh <- err
			return
		}
		resultCh <- results
	}()

	for range 2 {
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("timed out waiting for bounded workers to start")
		}
	}

	select {
	case <-started:
		t.Fatal("started more workers than the concurrency limit allows")
	case <-time.After(100 * time.Millisecond):
	}

	close(release)

	select {
	case err := <-errCh:
		t.Fatalf("ExecuteOnSelected() error = %v", err)
	case results := <-resultCh:
		if len(results) != 5 {
			t.Fatalf("result count = %d, want 5", len(results))
		}
		if maxRunning.Load() > 2 {
			t.Fatalf("max concurrency = %d, want <= 2", maxRunning.Load())
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for ExecuteOnSelected() to finish")
	}
}

// TestExecutorExecuteOnSelectedUpdatesActiveClusters guards the
// explicit-cluster fan-out leg's gauge publication (kubestellar-mcp#1422):
// ExecuteOnSelected must publish the discovered reachable-cluster count to
// mcpserver_active_clusters, so a session whose traffic is entirely
// explicit-cluster (deploy_app/helm/kustomize/gitops/labels with a clusters
// list, the pin-everything operating mode) keeps the gauge current instead
// of leaving it at whatever the last all-clusters fan-out recorded. Without
// this wire point a real all-clusters-lost event observed only through
// explicit-cluster calls leaves the gauge at its stale non-zero value and
// MCPServerActiveClustersDroppedToZero stays silent.
func TestExecutorExecuteOnSelectedUpdatesActiveClusters(t *testing.T) {
	// Seed a stale prior value, as a real earlier all-clusters call would
	// have left (mirroring TestExecutorExecuteAllRecordsZeroActiveClusters
	// OnEmptyDiscovery's seeding of the opposite direction).
	metrics.SetActiveClusters(3)

	manager := newTestManager(t, []string{"alpha", "beta"})
	executor := NewExecutor(manager)

	if _, err := executor.ExecuteOnSelected(context.Background(), []string{"alpha"}, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return "ok", nil
	}); err != nil {
		t.Fatalf("ExecuteOnSelected() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 2 {
		t.Errorf("mcpserver_active_clusters = %v after ExecuteOnSelected, want 2 (the discovered count, not the selected-list length)", got)
	}
}

// TestExecutorExecuteOnSelectedPublishesDiscoveredCountNotSelectionLength
// guards which number the explicit-cluster leg publishes: the gauge's
// documented meaning is the reachable-cluster count from discovery, so an
// operator selecting 1 of 5 discovered clusters must still see 5 - a
// caller-supplied list length would make the gauge flap with every
// selection rather than track reachability.
func TestExecutorExecuteOnSelectedPublishesDiscoveredCountNotSelectionLength(t *testing.T) {
	manager := newTestManager(t, []string{"alpha", "beta", "gamma", "delta", "epsilon"})
	executor := NewExecutor(manager)

	if _, err := executor.ExecuteOnSelected(context.Background(), []string{"alpha"}, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return "ok", nil
	}); err != nil {
		t.Fatalf("ExecuteOnSelected() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 5 {
		t.Errorf("mcpserver_active_clusters = %v, want 5 (discovered count) even though only 1 cluster was selected", got)
	}
}

// TestExecutorExecuteOnSelectedRecordsZeroOnEmptyDiscovery covers the #888
// all-clusters-lost shape through the explicit-cluster wire point: a fan-out
// call against a kubeconfig whose discovery yields zero clusters must drive
// the gauge to 0 even when the caller selected specific names, so
// MCPServerActiveClustersDroppedToZero can fire from this path too.
func TestExecutorExecuteOnSelectedRecordsZeroOnEmptyDiscovery(t *testing.T) {
	metrics.SetActiveClusters(3)

	manager := &ClientManager{clients: map[string]*kubernetes.Clientset{}}
	executor := NewExecutor(manager)

	if _, err := executor.ExecuteOnSelected(context.Background(), []string{"alpha"}, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		t.Fatal("fn should not run when discovery finds no clusters")
		return nil, nil
	}); err != nil {
		t.Fatalf("ExecuteOnSelected() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 0 {
		t.Errorf("mcpserver_active_clusters = %v, want 0 after empty discovery via ExecuteOnSelected", got)
	}
}

// TestExecutorExecuteSingleUpdatesActiveClusters guards the single-cluster
// leg (Execute with an explicit clusterName, e.g. list_cluster_capabilities
// with cluster set): it must publish the discovered count too, so a session
// that only ever names one cluster still refreshes the gauge.
func TestExecutorExecuteSingleUpdatesActiveClusters(t *testing.T) {
	metrics.SetActiveClusters(7)

	manager := newTestManager(t, []string{"alpha", "beta", "gamma"})
	executor := NewExecutor(manager)

	if _, err := executor.Execute(context.Background(), "alpha", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return "ok", nil
	}); err != nil {
		t.Fatalf("Execute() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 3 {
		t.Errorf("mcpserver_active_clusters = %v after single-cluster Execute, want 3 (the discovered count)", got)
	}
}

// TestExecutorExecuteSingleRecordsPerClusterMetrics guards the operation
// half of the single-cluster leg (#1467): executeSingle must record the
// per-cluster outcome into mcpserver_multicluster_operation_total exactly
// as executeAcrossClusters does, on all three arms (fn success, fn error,
// GetClient error). Until it did, a session pinned to one cluster (e.g.
// list_cluster_capabilities with cluster set) contributed nothing to the
// SLO 7 SLI - a single-cluster GetClient failure (the credentials-expired /
// context-removed shape) produced zero status="error" series, and a
// single-cluster fn failure was invisible to
// MCPServerHighMulticlusterOperationFailureRate by construction.
func TestExecutorExecuteSingleRecordsPerClusterMetrics(t *testing.T) {
	manager := newTestManager(t, []string{"alpha", "beta"})
	executor := NewExecutor(manager)

	before := map[string]float64{
		"alpha-success": testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "success")),
		"alpha-error":   testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")),
		// Arm 3's manager has an empty rawConfig, so its discovery
		// registers an empty discovered set and the recording boundary
		// maps the unresolvable name to the fixed "other" label
		// (kubestellar-mcp#1634) - the exact caller-supplied-name
		// exposure that boundary exists to bound.
		"other-error": testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("other", "error")),
	}

	// Arm 1: fn success on a resolvable cluster.
	if _, err := executor.Execute(context.Background(), "alpha", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return "ok", nil
	}); err != nil {
		t.Fatalf("Execute() error = %v", err)
	}
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "success")); got != before["alpha-success"]+1 {
		t.Errorf("alpha success count = %v after single-cluster Execute, want %v", got, before["alpha-success"]+1)
	}

	// Arm 2: fn error on a resolvable cluster.
	if _, err := executor.Execute(context.Background(), "alpha", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return nil, errors.New("boom")
	}); err != nil {
		t.Fatalf("Execute() error = %v", err)
	}
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")); got != before["alpha-error"]+1 {
		t.Errorf("alpha error count = %v after single-cluster fn failure, want %v", got, before["alpha-error"]+1)
	}

	// Arm 3: GetClient failure on an unresolvable cluster (no client, no
	// kubeconfig on disk), mirroring the fan-out suite's
	// TestExecutorExecuteAllRecordsPerClusterMetrics gamma arm.
	noClientManager := &ClientManager{
		clients:    map[string]*kubernetes.Clientset{},
		kubeconfig: "/does/not/exist",
	}
	if _, err := NewExecutor(noClientManager).Execute(context.Background(), "beta", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		t.Fatal("fn should not run when GetClient fails")
		return nil, nil
	}); err != nil {
		t.Fatalf("Execute() error = %v", err)
	}
	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("other", "error")); got != before["other-error"]+1 {
		t.Errorf("beta (GetClient failure, bounded to other) error count = %v, want %v", got, before["other-error"]+1)
	}
}

// TestExecutorExecuteSingleRecordsPerClusterDuration guards the latency
// half of the single-cluster leg (#1467): executeSingle must observe
// mcpserver_multicluster_operation_duration_seconds for the fn arm (the
// operation itself), mirroring the fan-out suite's
// TestExecutorExecuteAllRecordsPerClusterDuration, so
// MCPServerHighMulticlusterOperationLatencyP95 sees single-cluster traffic
// too. The GetClient-failure arm records no duration, matching the fan-out
// leg's GetClient arm.
func TestExecutorExecuteSingleRecordsPerClusterDuration(t *testing.T) {
	manager := newTestManager(t, []string{"dur-single"})
	executor := NewExecutor(manager)

	count := func() uint64 {
		families, err := metrics.Registry.Gather()
		if err != nil {
			t.Fatalf("Gather() error = %v", err)
		}
		for _, f := range families {
			if f.GetName() != "mcpserver_multicluster_operation_duration_seconds" {
				continue
			}
			for _, m := range f.GetMetric() {
				for _, l := range m.GetLabel() {
					if l.GetName() == "cluster" && l.GetValue() == "dur-single" {
						return m.GetHistogram().GetSampleCount()
					}
				}
			}
		}
		return 0
	}
	before := count()

	if _, err := executor.Execute(context.Background(), "dur-single", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return "ok", nil
	}); err != nil {
		t.Fatalf("Execute() error = %v", err)
	}

	if got := count(); got != before+1 {
		t.Errorf("duration sample count = %v after single-cluster Execute, want %v", got, before+1)
	}
}

// TestExecutorExecuteOnSelectedPublishesEmptyKubeconfigAsZero covers the
// empty-rawConfig arm of the explicit-cluster publication point: a manager
// whose kubeconfig loaded but contains no contexts (an empty or fully
// stripped kubeconfig, distinct from the clients-only zero-value manager in
// TestExecutorExecuteOnSelectedRecordsZeroOnEmptyDiscovery) discovers zero
// clusters, and the fan-out must still drive the gauge to 0 - the #888
// all-clusters-lost shape - rather than leaving the stale seeded value.
func TestExecutorExecuteOnSelectedPublishesEmptyKubeconfigAsZero(t *testing.T) {
	metrics.SetActiveClusters(4)

	// rawConfig parses (no discovery error) but has no Contexts entries.
	manager := &ClientManager{clients: map[string]*kubernetes.Clientset{}}
	executor := NewExecutor(manager)

	if _, err := executor.ExecuteOnSelected(context.Background(), []string{"alpha"}, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		t.Fatal("fn should not run when discovery finds no clusters")
		return nil, nil
	}); err != nil {
		t.Fatalf("ExecuteOnSelected() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 0 {
		t.Errorf("mcpserver_active_clusters = %v, want 0 after empty-kubeconfig discovery via ExecuteOnSelected", got)
	}
}

func newTestManager(t *testing.T, clusters []string) *ClientManager {
	t.Helper()

	contexts := make(map[string]*clientcmdapi.Context, len(clusters))
	clusterConfigs := make(map[string]*clientcmdapi.Cluster, len(clusters))
	clients := make(map[string]*kubernetes.Clientset, len(clusters))
	for _, name := range clusters {
		contexts[name] = &clientcmdapi.Context{Cluster: name}
		clusterConfigs[name] = &clientcmdapi.Cluster{Server: "https://" + name}
		clients[name] = newTestClientset(t)
	}

	return &ClientManager{
		clients: clients,
		rawConfig: clientcmdapi.Config{
			CurrentContext: clusters[0],
			Contexts:       contexts,
			Clusters:       clusterConfigs,
		},
		currentContext: clusters[0],
	}
}

func newTestClientset(t *testing.T) *kubernetes.Clientset {
	t.Helper()

	client, err := kubernetes.NewForConfig(&rest.Config{Host: "http://127.0.0.1"})
	if err != nil {
		t.Fatalf("NewForConfig() error = %v", err)
	}
	return client
}
