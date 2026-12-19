// Package multicluster manages per-cluster Kubernetes clients built from a
// single kubeconfig, so callers can discover and talk to every context in
// that kubeconfig without re-parsing it per cluster.
package multicluster

import (
	"fmt"
	"sync"

	"github.com/kubestellar/kubestellar-mcp/pkg/cluster"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/clientcmd/api"
	"k8s.io/klog/v2"
)

// ClusterInfo represents a discovered cluster. It is an alias of
// cluster.ClusterInfo so that kubestellar-ops and kubestellar-deploy share a
// single cluster type; existing multicluster.ClusterInfo references and
// keyed literals keep compiling unchanged.
type ClusterInfo = cluster.ClusterInfo

// ClientManager manages Kubernetes clients for multiple clusters
type ClientManager struct {
	kubeconfig     string
	clients        map[string]*kubernetes.Clientset
	configs        map[string]*rest.Config
	mu             sync.RWMutex
	rawConfig      api.Config
	currentContext string
}

// NewClientManager creates a new multi-cluster client manager
func NewClientManager(kubeconfig string) (*ClientManager, error) {
	rawConfig, err := cluster.NewClientConfig(kubeconfig, "").RawConfig()
	if err != nil {
		return nil, fmt.Errorf("failed to load kubeconfig: %w", err)
	}

	return &ClientManager{
		kubeconfig:     kubeconfig,
		clients:        make(map[string]*kubernetes.Clientset),
		configs:        make(map[string]*rest.Config),
		rawConfig:      rawConfig,
		currentContext: rawConfig.CurrentContext,
	}, nil
}

// DiscoverClusters returns all clusters from kubeconfig. Contexts whose
// referenced Cluster entry is missing from the kubeconfig (e.g. partial
// edits or merged fragments) are skipped rather than surfaced as an error,
// since a single orphaned context should not prevent discovery of the
// remaining, valid clusters. Each skipped context is logged via klog so the
// misconfiguration is visible to operators instead of being silently
// dropped. The error return is reserved for future failure modes (e.g. if
// discovery grows to validate against the live API server); it is
// intentionally never non-nil today.
//
// Every call also registers the discovered name set with
// metrics.SetDiscoveredClusters: this method is the single discovery choke
// point both binaries share (the executor's fan-out legs, the deploy
// server's helm/kustomize/gitops domain adapters, and the ops server's
// tool-call bounding all funnel through it), so registering here keeps the
// mcpserver_* cluster labels, the mcpserver_active_clusters gauge, and the
// per-caller bounding helpers all reading one set
// (kubestellar-mcp#1634).
func (m *ClientManager) DiscoverClusters() ([]ClusterInfo, error) {
	var clusters []ClusterInfo

	entries := cluster.DiscoverRawClusterEntries(m.rawConfig, func(contextName, clusterRef string) {
		klog.Warningf("skipping context %q: referenced cluster %q not found in kubeconfig", contextName, clusterRef)
	})

	for _, entry := range entries {
		clusters = append(clusters, ClusterInfo{
			Name:    entry.ContextName,
			Server:  entry.Server,
			Current: entry.Current,
			Labels:  make(map[string]string),
		})
	}

	discoveredNames := make([]string, 0, len(clusters))
	for _, c := range clusters {
		discoveredNames = append(discoveredNames, c.Name)
	}
	metrics.SetDiscoveredClusters(discoveredNames)

	return clusters, nil
}

// RecordDiscoveryFailureOnce is the discovery-failure counter's
// deploy-side wiring (kubestellar-mcp#1736). DiscoverClusters's error
// return is intentionally never non-nil today, so no in-method error arm
// exists to record from yet; the exported helper sits at the choke point
// so a future failure mode (the method comment already reserves the
// error return for "validating against the live API server") records in
// the same change that introduces the arm - the same "land before the
// next instance" posture the response-write-failure counter (#1425) and
// the gitops failure arms (#1548) each carried. Not called on any
// production path yet; pinned by the ClientManager arm's test.
func (m *ClientManager) RecordDiscoveryFailureOnce() {
	metrics.RecordDiscoveryFailure()
}

// GetClient returns a Kubernetes client for the specified cluster
func (m *ClientManager) GetClient(clusterName string) (*kubernetes.Clientset, error) {
	m.mu.RLock()
	client, exists := m.clients[clusterName]
	m.mu.RUnlock()

	if exists {
		return client, nil
	}

	// Create new client
	m.mu.Lock()
	defer m.mu.Unlock()

	// Double-check after acquiring write lock
	if client, exists := m.clients[clusterName]; exists {
		return client, nil
	}

	config, err := m.getConfigForContext(clusterName)
	if err != nil {
		return nil, err
	}

	client, err = kubernetes.NewForConfig(config)
	if err != nil {
		return nil, fmt.Errorf("failed to create client for %s: %w", clusterName, err)
	}

	m.clients[clusterName] = client
	m.configs[clusterName] = config

	return client, nil
}

// GetConfig returns the REST config for the specified cluster
func (m *ClientManager) GetConfig(clusterName string) (*rest.Config, error) {
	m.mu.RLock()
	config, exists := m.configs[clusterName]
	m.mu.RUnlock()

	if exists {
		return config, nil
	}

	// Ensure client is created (which also caches config)
	_, err := m.GetClient(clusterName)
	if err != nil {
		return nil, err
	}

	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.configs[clusterName], nil
}

// getConfigForContext creates a REST config for a specific context
func (m *ClientManager) getConfigForContext(contextName string) (*rest.Config, error) {
	config, err := cluster.NewClientConfig(m.kubeconfig, contextName).ClientConfig()
	if err != nil {
		return nil, fmt.Errorf("failed to get config for context %s: %w", contextName, err)
	}

	return config, nil
}

// CurrentContext returns the current context name
func (m *ClientManager) CurrentContext() string {
	return m.currentContext
}
