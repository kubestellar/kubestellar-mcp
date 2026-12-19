package cluster

import (
	"context"
	"fmt"
	"time"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/clientcmd"
	"k8s.io/client-go/tools/clientcmd/api"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

const healthCheckTimeout = 10 * time.Second

// ClusterInfo contains information about a discovered cluster. It is the
// single cluster representation shared by both binaries:
// pkg/cluster.Discoverer (kubestellar-ops) and, via the
// multicluster.ClusterInfo type alias, pkg/multicluster.ClientManager
// (kubestellar-deploy). Each discoverer populates only the fields it knows
// about; the rest are left at their zero value.
type ClusterInfo struct {
	Name    string            // Context name
	Source  string            // "kubeconfig" or "kubestellar"
	Server  string            // API server URL
	Context string            // Kubeconfig context to use when connecting
	Current bool              // Is this the current context?
	Status  string            // Cluster status, e.g. "Unknown"
	Labels  map[string]string // Cluster labels (from kubeconfig or annotations)
}

// HealthInfo contains health information about a cluster
type HealthInfo struct {
	Status          string
	NodesReady      string
	APIServerStatus string
	Message         string
	Error           string
}

// Discoverer handles cluster discovery from multiple sources
type Discoverer struct {
	kubeconfig string
}

// NewDiscoverer creates a new cluster discoverer
func NewDiscoverer(kubeconfig string) *Discoverer {
	return &Discoverer{
		kubeconfig: kubeconfig,
	}
}

// RawClusterEntry is one context resolved by DiscoverRawClusterEntries from a
// raw kubeconfig api.Config.
type RawClusterEntry struct {
	ContextName string
	Server      string
	Current     bool
}

// DiscoverRawClusterEntries walks rawConfig.Contexts and resolves each
// context's referenced Cluster entry. It is the single place that owns this
// walk: pkg/cluster.Discoverer and pkg/multicluster.ClientManager both
// discover clusters from a raw kubeconfig api.Config and previously
// duplicated this loop, with the two copies silently drifting on how a
// context whose Cluster entry is missing (e.g. from partial edits or merged
// kubeconfig fragments) gets handled.
//
// Such a context is always skipped rather than surfaced as an error, since
// one orphaned context should not prevent discovery of the remaining, valid
// ones. onSkipped, if non-nil, is invoked with the context name and the
// missing cluster reference so a caller can log or otherwise surface the
// condition; a caller that passes nil keeps a silent skip.
func DiscoverRawClusterEntries(rawConfig api.Config, onSkipped func(contextName, clusterRef string)) []RawClusterEntry {
	var entries []RawClusterEntry

	for contextName, ctx := range rawConfig.Contexts {
		clusterConfig, ok := rawConfig.Clusters[ctx.Cluster]
		if !ok {
			if onSkipped != nil {
				onSkipped(contextName, ctx.Cluster)
			}
			continue
		}

		entries = append(entries, RawClusterEntry{
			ContextName: contextName,
			Server:      clusterConfig.Server,
			Current:     contextName == rawConfig.CurrentContext,
		})
	}

	return entries
}

// DiscoverClusters discovers clusters from the specified source. Every
// successful call also registers the discovered name set with
// metrics.SetDiscoveredClusters, mirroring the deploy binary's
// multicluster.ClientManager.DiscoverClusters: the two discoverers share
// DiscoverRawClusterEntries, so the name sets cannot diverge, and this is
// the choke point the ops binary's tool-call paths already funnel through
// (pkg/mcp/server's per-call cluster-label validation calls it lazily on
// every tools/call that names a cluster, and the list_clusters /
// get_cluster_health tools call it directly). Before this registration
// landed, a kubestellar-ops process with --metrics-addr set never
// registered a set at all, so the #1634 recording boundary's conservative
// fallback mapped every cluster-labeled observation - including a
// detect_drift call naming a valid kubeconfig context - onto the fixed
// cluster="other" label for the process's whole life, collapsing the
// per-cluster series the drift alerts and runbooks tell responders to
// isolate (kubestellar-mcp#1702).
//
// Every successful call also publishes the discovered count to
// mcpserver_active_clusters (metrics.SetActiveClusters, kubestellar-mcp
// #1721), the ops-side mirror of the deploy binary's
// publishDiscoveredClusterCount (#1422): before #1721 the gauge's only
// writer lived in pkg/multicluster.Executor, which only kubestellar-deploy
// constructs, so on a kubestellar-ops target the gauge sat at its zero
// default forever while this method ran the very discovery the gauge
// documents ("Number of clusters reachable in the most recent
// multi-cluster discovery"). Publishing here, from the discovery operation
// itself, gives the ops binary the same freshness properties #1422 gave
// the deploy side: the startup registration (pkg/mcp/server's
// registerDiscoveredClusters) publishes before the first scrape, every
// cluster-labeled tool call refreshes it, and a discovery that finds
// nothing publishes 0 rather than riding a stale value (the same
// whole-snapshot semantics SetDiscoveredClusters carries). A failed
// discovery publishes nothing and returns the error, leaving the last
// value in place - the degradation registerDiscoveredClusters already
// logs and continues past.
func (d *Discoverer) DiscoverClusters(source string) ([]ClusterInfo, error) {
	var clusters []ClusterInfo

	switch source {
	case "kubeconfig":
		kubeconfigClusters, err := d.discoverFromKubeconfig()
		if err != nil {
			metrics.RecordDiscoveryFailure()
			return nil, fmt.Errorf("kubeconfig discovery failed: %w", err)
		}
		clusters = append(clusters, kubeconfigClusters...)
	case "kubestellar":
		metrics.RecordDiscoveryFailure()
		return nil, fmt.Errorf("kubestellar cluster discovery is not yet implemented")
	case "all":
		kubeconfigClusters, err := d.discoverFromKubeconfig()
		if err != nil {
			metrics.RecordDiscoveryFailure()
			return nil, fmt.Errorf("kubeconfig discovery failed: %w", err)
		}
		clusters = append(clusters, kubeconfigClusters...)
	default:
		metrics.RecordDiscoveryFailure()
		return nil, fmt.Errorf("unsupported discovery source %q", source)
	}

	// TODO: Add KubeStellar discovery when source is "kubestellar" or "all"
	// This will query ManagedCluster CRDs from an ITS cluster

	// Register the discovered name set with the metrics recording
	// boundary, the same registration ClientManager.DiscoverClusters
	// performs on the deploy binary (see the method comment). A nil or
	// empty clusters slice registers an empty set rather than skipping
	// the call, matching SetDiscoveredClusters's whole-snapshot
	// replacement semantics: discovery ran, found nothing, so every
	// cluster-labeled observation bounds to "other" rather than riding a
	// stale earlier registration.
	discoveredNames := make([]string, 0, len(clusters))
	for _, c := range clusters {
		discoveredNames = append(discoveredNames, c.Name)
	}
	metrics.SetDiscoveredClusters(discoveredNames)

	// Publish the discovered count to the reachable-cluster gauge, the
	// same discovery-result value the deploy binary's
	// publishDiscoveredClusterCount records (#1422): the gauge's
	// documented meaning is the most recent discovery's reachable count,
	// and this method IS that discovery on the ops binary. Sits beside
	// the name-set registration, not inside it, so the two writers stay
	// independently readable (a discovery of zero clusters registers an
	// empty set AND publishes 0 - both whole-snapshot).
	metrics.SetActiveClusters(len(clusters))

	return clusters, nil
}

// discoverFromKubeconfig discovers clusters from kubeconfig contexts
func (d *Discoverer) discoverFromKubeconfig() ([]ClusterInfo, error) {
	loadingRules := clientcmd.NewDefaultClientConfigLoadingRules()
	if d.kubeconfig != "" {
		loadingRules.ExplicitPath = d.kubeconfig
	}

	config, err := loadingRules.Load()
	if err != nil {
		return nil, fmt.Errorf("failed to load kubeconfig: %w", err)
	}

	var clusters []ClusterInfo

	// Log each skipped context via klog, matching the parity sibling
	// pkg/multicluster.ClientManager.DiscoverClusters, so a dangling
	// context (its Cluster entry missing from the kubeconfig) is visible
	// to an operator instead of being silently dropped.
	onSkipped := func(contextName, clusterRef string) {
		klog.Warningf("skipping context %q: referenced cluster %q not found in kubeconfig", contextName, clusterRef)
	}

	for _, entry := range DiscoverRawClusterEntries(*config, onSkipped) {
		clusters = append(clusters, ClusterInfo{
			Name:    entry.ContextName,
			Source:  "kubeconfig",
			Server:  entry.Server,
			Context: entry.ContextName,
			Current: entry.Current,
			Status:  "Unknown",
		})
	}

	return clusters, nil
}

// CheckHealth checks the health of a cluster
func (d *Discoverer) CheckHealth(cluster ClusterInfo) (*HealthInfo, error) {
	client, err := d.buildClient(cluster.Context)
	if err != nil {
		return nil, fmt.Errorf("failed to build client: %w", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), healthCheckTimeout)
	defer cancel()

	// Check API server
	_, err = client.Discovery().ServerVersion()
	if err != nil {
		return &HealthInfo{
			Status:          "Unhealthy",
			APIServerStatus: "Unreachable",
			Message:         err.Error(),
		}, nil
	}

	// Get nodes
	nodes, err := client.CoreV1().Nodes().List(ctx, metav1.ListOptions{})
	if err != nil {
		return &HealthInfo{
			Status:          "Degraded",
			APIServerStatus: "Healthy",
			Message:         "Failed to list nodes: " + err.Error(),
		}, nil
	}

	// Count ready nodes
	readyCount := 0
	totalCount := len(nodes.Items)
	for _, node := range nodes.Items {
		for _, condition := range node.Status.Conditions {
			if condition.Type == "Ready" && condition.Status == "True" {
				readyCount++
				break
			}
		}
	}

	status := "Healthy"
	message := "All systems operational"
	if readyCount < totalCount {
		status = "Degraded"
		message = fmt.Sprintf("%d/%d nodes not ready", totalCount-readyCount, totalCount)
	}

	return &HealthInfo{
		Status:          status,
		NodesReady:      fmt.Sprintf("%d/%d", readyCount, totalCount),
		APIServerStatus: "Healthy",
		Message:         message,
	}, nil
}

// NewClientConfig returns a non-interactive kubeconfig client config. An empty
// kubeconfig uses the default loading rules; an empty contextName keeps the
// kubeconfig's current context.
func NewClientConfig(kubeconfig, contextName string) clientcmd.ClientConfig {
	loadingRules := clientcmd.NewDefaultClientConfigLoadingRules()
	if kubeconfig != "" {
		loadingRules.ExplicitPath = kubeconfig
	}

	configOverrides := &clientcmd.ConfigOverrides{}
	if contextName != "" {
		configOverrides.CurrentContext = contextName
	}

	return clientcmd.NewNonInteractiveDeferredLoadingClientConfig(loadingRules, configOverrides)
}

// buildClient builds a Kubernetes client for the given context
func (d *Discoverer) buildClient(contextName string) (*kubernetes.Clientset, error) {
	restConfig, err := NewClientConfig(d.kubeconfig, contextName).ClientConfig()
	if err != nil {
		return nil, err
	}

	restConfig.Timeout = healthCheckTimeout
	return kubernetes.NewForConfig(restConfig)
}

// CheckHealthByContext checks cluster health by context name
func (d *Discoverer) CheckHealthByContext(contextName string) (*HealthInfo, error) {
	return d.CheckHealth(ClusterInfo{Context: contextName})
}

// GetCurrentContext returns the current kubeconfig context name
func (d *Discoverer) GetCurrentContext() (string, error) {
	loadingRules := clientcmd.NewDefaultClientConfigLoadingRules()
	if d.kubeconfig != "" {
		loadingRules.ExplicitPath = d.kubeconfig
	}

	config, err := loadingRules.Load()
	if err != nil {
		return "", err
	}

	return config.CurrentContext, nil
}
