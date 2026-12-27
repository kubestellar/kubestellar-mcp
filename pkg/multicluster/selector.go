package multicluster

import (
	"context"
	"fmt"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
)

// ClusterCapabilities represents what a cluster can run. An entry with
// Unchecked set is a placeholder for a cluster whose fan-out leg failed
// (connectivity, credentials, RBAC, timeout): every numeric field reads as
// the zero value because the cluster was never measured, not because it is
// empty (kubestellar-mcp#1837).
type ClusterCapabilities struct {
	Cluster           string            `json:"cluster"`
	NodeCount         int               `json:"nodeCount"`
	ReadyNodes        int               `json:"readyNodes"`
	TotalCPU          string            `json:"totalCpu"`
	TotalMemory       string            `json:"totalMemory"`
	AllocatableCPU    string            `json:"allocatableCpu"`
	AllocatableMemory string            `json:"allocatableMemory"`
	GPUs              []GPUInfo         `json:"gpus,omitempty"`
	Labels            map[string]string `json:"labels,omitempty"`
	// Unchecked marks the entry as a placeholder for a cluster that could
	// not be queried at all, the same polarity get_app_status carries for
	// its unchecked count: a cluster nobody could measure is never a
	// placement recommendation.
	Unchecked bool `json:"unchecked,omitempty"`
}

// GPUInfo represents GPU availability
type GPUInfo struct {
	Type     string `json:"type"`     // nvidia.com/gpu, amd.com/gpu, etc.
	Quantity int64  `json:"quantity"` // Total available
}

// WorkloadRequirements defines what a workload needs
type WorkloadRequirements struct {
	MinCPU     string            `json:"minCpu,omitempty"`
	MinMemory  string            `json:"minMemory,omitempty"`
	GPUType    string            `json:"gpuType,omitempty"`
	MinGPU     int64             `json:"minGpu,omitempty"`
	NodeLabels map[string]string `json:"nodeLabels,omitempty"`
}

// Selector handles cluster selection based on workload requirements
type Selector struct {
	executor *Executor
}

// NewSelector creates a new cluster selector
func NewSelector(executor *Executor) *Selector {
	return &Selector{
		executor: executor,
	}
}

// GetClusterCapabilities returns capabilities for all clusters
func (s *Selector) GetClusterCapabilities(ctx context.Context) ([]ClusterCapabilities, error) {
	results, err := s.executor.Execute(ctx, "", func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return s.GetCapabilitiesForCluster(ctx, client, clusterName)
	})
	if err != nil {
		return nil, err
	}

	var capabilities []ClusterCapabilities
	for _, result := range results {
		if result.Error != "" {
			// Keep the stub entry (consumers indexing by cluster name do
			// not break) but mark it: a cluster whose leg failed reads as
			// an empty-but-real cluster otherwise, and with no requirements
			// passed it becomes a placement recommendation (issue #1837).
			capabilities = append(capabilities, ClusterCapabilities{
				Cluster:   result.Cluster,
				Unchecked: true,
			})
			continue
		}
		if cap, ok := result.Result.(*ClusterCapabilities); ok {
			capabilities = append(capabilities, *cap)
		}
	}

	return capabilities, nil
}

// GetCapabilitiesForCluster gets capabilities for a single cluster
func (s *Selector) GetCapabilitiesForCluster(ctx context.Context, client *kubernetes.Clientset, clusterName string) (*ClusterCapabilities, error) {
	nodes, err := client.CoreV1().Nodes().List(ctx, metav1.ListOptions{})
	if err != nil {
		return nil, fmt.Errorf("failed to list nodes: %w", err)
	}

	cap := &ClusterCapabilities{
		Cluster:   clusterName,
		NodeCount: len(nodes.Items),
		Labels:    make(map[string]string),
	}

	var totalCPU, totalMemory resource.Quantity
	var allocatableCPU, allocatableMemory resource.Quantity
	gpuCounts := make(map[string]int64)

	for _, node := range nodes.Items {
		// Count ready nodes
		for _, condition := range node.Status.Conditions {
			if condition.Type == corev1.NodeReady && condition.Status == corev1.ConditionTrue {
				cap.ReadyNodes++
				break
			}
		}

		// Sum resources
		if cpu := node.Status.Capacity.Cpu(); cpu != nil {
			totalCPU.Add(*cpu)
		}
		if mem := node.Status.Capacity.Memory(); mem != nil {
			totalMemory.Add(*mem)
		}
		if cpu := node.Status.Allocatable.Cpu(); cpu != nil {
			allocatableCPU.Add(*cpu)
		}
		if mem := node.Status.Allocatable.Memory(); mem != nil {
			allocatableMemory.Add(*mem)
		}

		// Check for GPUs
		for resourceName, quantity := range node.Status.Allocatable {
			if isGPUResource(string(resourceName)) {
				gpuCounts[string(resourceName)] += quantity.Value()
			}
		}

		// Collect common labels
		for key, value := range node.Labels {
			if isClusterLabel(key) {
				cap.Labels[key] = value
			}
		}
	}

	cap.TotalCPU = totalCPU.String()
	cap.TotalMemory = totalMemory.String()
	cap.AllocatableCPU = allocatableCPU.String()
	cap.AllocatableMemory = allocatableMemory.String()

	for gpuType, count := range gpuCounts {
		cap.GPUs = append(cap.GPUs, GPUInfo{
			Type:     gpuType,
			Quantity: count,
		})
	}

	return cap, nil
}

// WorkloadPlacement is FindClustersForWorkload's result: the clusters whose
// measured capabilities meet the requirements, plus the clusters that could
// not be measured at all. The two are disjoint - an unchecked cluster is
// never a match (issue #1837) - and both come from the same fan-out, so a
// cluster can never appear in neither list (the silent-drop shape) or in
// both (an incoherent recommendation).
type WorkloadPlacement struct {
	MatchingClusters  []string `json:"matchingClusters"`
	UncheckedClusters []string `json:"uncheckedClusters,omitempty"`
}

// FindClustersForWorkload finds clusters that can run the specified workload
func (s *Selector) FindClustersForWorkload(ctx context.Context, req WorkloadRequirements) (*WorkloadPlacement, error) {
	capabilities, err := s.GetClusterCapabilities(ctx)
	if err != nil {
		return nil, err
	}

	placement := &WorkloadPlacement{}
	for _, cap := range capabilities {
		if cap.Unchecked {
			placement.UncheckedClusters = append(placement.UncheckedClusters, cap.Cluster)
		}
		// clusterMeetsRequirements is the single decision point: it returns
		// false for an unchecked entry, so the two lists stay disjoint
		// without a second copy of the polarity here.
		if s.clusterMeetsRequirements(cap, req) {
			placement.MatchingClusters = append(placement.MatchingClusters, cap.Cluster)
		}
	}

	return placement, nil
}

// clusterMeetsRequirements checks if a cluster meets workload requirements
func (s *Selector) clusterMeetsRequirements(cap ClusterCapabilities, req WorkloadRequirements) bool {
	// A cluster nobody could query is never a placement recommendation,
	// not even under the vacuous no-requirements case: its zero-value
	// fields are a placeholder, not a measurement (issue #1837).
	if cap.Unchecked {
		return false
	}

	// Check GPU requirements
	if req.GPUType != "" {
		hasGPU := false
		for _, gpu := range cap.GPUs {
			if gpu.Type == req.GPUType && gpu.Quantity >= req.MinGPU {
				hasGPU = true
				break
			}
		}
		if !hasGPU {
			return false
		}
	} else if req.MinGPU > 0 {
		// Any GPU type
		totalGPU := int64(0)
		for _, gpu := range cap.GPUs {
			totalGPU += gpu.Quantity
		}
		if totalGPU < req.MinGPU {
			return false
		}
	}

	// Check memory requirements
	if req.MinMemory != "" {
		required, err := resource.ParseQuantity(req.MinMemory)
		if err != nil {
			// An unparseable requirement can never be satisfied; do not
			// silently match clusters against an invalid constraint.
			return false
		}
		available, err := resource.ParseQuantity(cap.AllocatableMemory)
		if err != nil || available.Cmp(required) < 0 {
			return false
		}
	}

	// Check CPU requirements
	if req.MinCPU != "" {
		required, err := resource.ParseQuantity(req.MinCPU)
		if err != nil {
			// An unparseable requirement can never be satisfied; do not
			// silently match clusters against an invalid constraint.
			return false
		}
		available, err := resource.ParseQuantity(cap.AllocatableCPU)
		if err != nil || available.Cmp(required) < 0 {
			return false
		}
	}

	// Check node labels
	for key, value := range req.NodeLabels {
		if cap.Labels[key] != value {
			return false
		}
	}

	return true
}

// isGPUResource checks if a resource name represents a GPU
func isGPUResource(resourceName string) bool {
	gpuResources := []string{
		"nvidia.com/gpu",
		"amd.com/gpu",
		"intel.com/gpu",
		"habana.ai/gaudi",
	}
	for _, gpu := range gpuResources {
		if resourceName == gpu {
			return true
		}
	}
	return false
}

// isClusterLabel checks if a label is relevant for cluster identification
func isClusterLabel(key string) bool {
	clusterLabels := []string{
		"topology.kubernetes.io/region",
		"topology.kubernetes.io/zone",
		"node.kubernetes.io/instance-type",
		"kubernetes.io/arch",
		"kubernetes.io/os",
	}
	for _, label := range clusterLabels {
		if key == label {
			return true
		}
	}
	return false
}
