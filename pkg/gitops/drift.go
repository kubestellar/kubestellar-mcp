package gitops

import (
	"context"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// DriftType indicates the type of drift detected
type DriftType string

const (
	DriftTypeMissing  DriftType = "missing"  // Resource exists in git but not in cluster
	DriftTypeModified DriftType = "modified" // Resource differs between git and cluster
	// DriftTypeError marks a resource whose drift check could not be
	// completed (API error, RBAC denial, REST-mapper resolution failure).
	// It is NOT drift: the resource's cluster state is unknown, and
	// counting it as missing conflates "genuinely absent" with "we could
	// not look" - the conflation kubestellar-mcp#1490 split out of the
	// missing value. checkResource already separates the two conditions
	// (apierrors.IsNotFound returns a genuine-missing result; every other
	// error returns err), so recording that distinction here is a one-line
	// change at the arm that drops it.
	DriftTypeError DriftType = "error"
)

// DriftResult represents a detected drift
type DriftResult struct {
	Cluster      string      `json:"cluster"`
	ResourceKey  string      `json:"resourceKey"`
	Kind         string      `json:"kind"`
	Namespace    string      `json:"namespace"`
	Name         string      `json:"name"`
	DriftType    DriftType   `json:"driftType"`
	Differences  []string    `json:"differences,omitempty"`
	GitValue     interface{} `json:"gitValue,omitempty"`
	ClusterValue interface{} `json:"clusterValue,omitempty"`
}

// DriftDetector detects drift between git manifests and cluster state
type DriftDetector struct {
	client     *kubernetes.Clientset
	dynClient  dynamic.Interface
	restMapper meta.RESTMapper
}

// NewDriftDetector creates a new drift detector
func NewDriftDetector(config *rest.Config) (*DriftDetector, error) {
	client, err := kubernetes.NewForConfig(config)
	if err != nil {
		return nil, err
	}

	dynClient, err := dynamic.NewForConfig(config)
	if err != nil {
		return nil, err
	}

	return &DriftDetector{
		client:     client,
		dynClient:  dynClient,
		restMapper: newRESTMapper(config),
	}, nil
}

// DetectDrift compares git manifests against cluster state
func (d *DriftDetector) DetectDrift(ctx context.Context, manifests []Manifest, clusterName string) ([]DriftResult, error) {
	start := time.Now()
	klog.V(2).InfoS("gitops drift detection started", "cluster", clusterName, "manifests", len(manifests))

	var drifts []DriftResult

	// Build a map of expected resources from git
	expected := make(map[string]Manifest)
	for _, m := range manifests {
		key := m.GetKey().String()
		expected[key] = m
	}

	// Check each manifest against cluster state
	for key, manifest := range expected {
		drift, err := d.checkResource(ctx, manifest, clusterName)
		if err != nil {
			klog.ErrorS(err, "gitops drift check failed", "cluster", clusterName, "kind", manifest.Kind, "name", manifest.Metadata.Name)
			// Record the failed check as DriftTypeError, not drift: the
			// resource's cluster state is unknown (API error, RBAC
			// denial), so counting it as missing would conflate "genuinely
			// absent" with "we could not look" in
			// mcpserver_gitops_drift_total (kubestellar-mcp#1490). The
			// Differences prose keeps the error for the human-readable
			// tool response exactly as before.
			drifts = append(drifts, DriftResult{
				Cluster:     clusterName,
				ResourceKey: key,
				Kind:        manifest.Kind,
				Namespace:   manifest.GetNamespace(),
				Name:        manifest.Metadata.Name,
				DriftType:   DriftTypeError,
				Differences: []string{fmt.Sprintf("Error checking resource: %v", err)},
			})
			continue
		}

		if drift != nil {
			drifts = append(drifts, *drift)
		}
	}

	klog.V(2).InfoS("gitops drift detection completed", "cluster", clusterName, "checked", len(expected), "drifts", len(drifts))

	driftCounts := make(map[string]int, len(drifts))
	for _, dr := range drifts {
		driftCounts[string(dr.DriftType)]++
	}
	metrics.RecordGitOpsDrift(clusterName, time.Since(start), driftCounts)

	return drifts, nil
}

// checkResource checks a single resource for drift
func (d *DriftDetector) checkResource(ctx context.Context, manifest Manifest, clusterName string) (*DriftResult, error) {
	mapping, err := resolveManifestResource(manifest, d.restMapper)
	if err != nil {
		return nil, err
	}

	var namespace string
	if !mapping.ClusterScoped {
		namespace = manifest.GetNamespace()
	}

	var current *unstructured.Unstructured
	if mapping.ClusterScoped {
		current, err = d.dynClient.Resource(mapping.GVR).Get(ctx, manifest.Metadata.Name, metav1.GetOptions{})
	} else {
		current, err = d.dynClient.Resource(mapping.GVR).Namespace(namespace).Get(ctx, manifest.Metadata.Name, metav1.GetOptions{})
	}

	if err != nil {
		// Only treat as missing if resource truly doesn't exist
		if !apierrors.IsNotFound(err) {
			return nil, fmt.Errorf("failed to get resource: %w", err)
		}

		// Resource doesn't exist in cluster
		return &DriftResult{
			Cluster:     clusterName,
			ResourceKey: manifest.GetKey().String(),
			Kind:        manifest.Kind,
			Namespace:   namespace,
			Name:        manifest.Metadata.Name,
			DriftType:   DriftTypeMissing,
			Differences: []string{"Resource does not exist in cluster"},
			GitValue:    manifest.Raw,
		}, nil
	}

	// Compare relevant fields
	differences := d.compareManifests(manifest, current)
	if len(differences) > 0 {
		return &DriftResult{
			Cluster:      clusterName,
			ResourceKey:  manifest.GetKey().String(),
			Kind:         manifest.Kind,
			Namespace:    namespace,
			Name:         manifest.Metadata.Name,
			DriftType:    DriftTypeModified,
			Differences:  differences,
			GitValue:     manifest.Raw,
			ClusterValue: current.Object,
		}, nil
	}

	return nil, nil
}

// compareManifests compares a git manifest with cluster state
func (d *DriftDetector) compareManifests(git Manifest, cluster *unstructured.Unstructured) []string {
	var differences []string

	// Compare spec if present
	if git.Spec != nil {
		clusterSpec, found, _ := unstructured.NestedMap(cluster.Object, "spec")
		if !found {
			differences = append(differences, "spec: missing in cluster")
		} else {
			specDiffs := compareObjects("spec", git.Spec, clusterSpec)
			differences = append(differences, specDiffs...)
		}
	}

	// Compare data for ConfigMaps/Secrets
	if git.Data != nil {
		clusterData, found, _ := unstructured.NestedMap(cluster.Object, "data")
		if !found {
			differences = append(differences, "data: missing in cluster")
		} else {
			dataDiffs := compareObjects("data", git.Data, clusterData)
			differences = append(differences, dataDiffs...)
		}
	}

	// Compare labels
	if git.Metadata.Labels != nil {
		clusterLabels, _, _ := unstructured.NestedStringMap(cluster.Object, "metadata", "labels")
		for k, v := range git.Metadata.Labels {
			if cv, ok := clusterLabels[k]; !ok {
				differences = append(differences, fmt.Sprintf("label %s: missing in cluster (expected: %s)", k, v))
			} else if cv != v {
				differences = append(differences, fmt.Sprintf("label %s: %s (expected: %s)", k, cv, v))
			}
		}
	}

	return differences
}

// compareObjects recursively compares two maps
func compareObjects(path string, expected, actual map[string]interface{}) []string {
	var differences []string

	for key, expectedVal := range expected {
		actualVal, exists := actual[key]
		newPath := fmt.Sprintf("%s.%s", path, key)

		if !exists {
			differences = append(differences, fmt.Sprintf("%s: missing in cluster", newPath))
			continue
		}

		// Skip certain fields that are managed by the system
		if isSystemManagedField(key) {
			continue
		}

		// Handle nested maps
		if expectedMap, ok := expectedVal.(map[string]interface{}); ok {
			if actualMap, ok := actualVal.(map[string]interface{}); ok {
				nested := compareObjects(newPath, expectedMap, actualMap)
				differences = append(differences, nested...)
			} else {
				differences = append(differences, fmt.Sprintf("%s: type mismatch", newPath))
			}
			continue
		}

		// Compare values
		if !reflect.DeepEqual(expectedVal, actualVal) {
			expectedJSON, _ := json.Marshal(expectedVal)
			actualJSON, _ := json.Marshal(actualVal)
			differences = append(differences, fmt.Sprintf("%s: %s (expected: %s)", newPath, string(actualJSON), string(expectedJSON)))
		}
	}

	return differences
}

// IsManifestClusterScoped resolves manifest scope via the RESTMapper when available.
func (d *DriftDetector) IsManifestClusterScoped(manifest Manifest) bool {
	mapping, err := resolveManifestResource(manifest, d.restMapper)
	if err != nil {
		return IsClusterScoped(manifest.Kind)
	}
	return mapping.ClusterScoped
}

// kindToResource converts Kind to resource name
func kindToResource(kind string) string {
	// Common mappings
	mappings := map[string]string{
		"Deployment":              "deployments",
		"Service":                 "services",
		"ConfigMap":               "configmaps",
		"Secret":                  "secrets",
		"Pod":                     "pods",
		"StatefulSet":             "statefulsets",
		"DaemonSet":               "daemonsets",
		"ReplicaSet":              "replicasets",
		"Job":                     "jobs",
		"CronJob":                 "cronjobs",
		"Ingress":                 "ingresses",
		"ServiceAccount":          "serviceaccounts",
		"Role":                    "roles",
		"RoleBinding":             "rolebindings",
		"ClusterRole":             "clusterroles",
		"ClusterRoleBinding":      "clusterrolebindings",
		"PersistentVolumeClaim":   "persistentvolumeclaims",
		"PersistentVolume":        "persistentvolumes",
		"Namespace":               "namespaces",
		"NetworkPolicy":           "networkpolicies",
		"HorizontalPodAutoscaler": "horizontalpodautoscalers",
		"StorageClass":            "storageclasses",
		"PriorityClass":           "priorityclasses",
		"IngressClass":            "ingressclasses",
		"RuntimeClass":            "runtimeclasses",
		"PodSecurityPolicy":       "podsecuritypolicies",
		"Endpoints":               "endpoints",
	}

	if resource, ok := mappings[kind]; ok {
		return resource
	}

	// Default: lowercase and add 's'
	return strings.ToLower(kind) + "s"
}

// IsClusterScoped returns true if the kind is cluster-scoped
func IsClusterScoped(kind string) bool {
	clusterScoped := map[string]bool{
		"Namespace":                true,
		"Node":                     true,
		"PersistentVolume":         true,
		"ClusterRole":              true,
		"ClusterRoleBinding":       true,
		"CustomResourceDefinition": true,
		"StorageClass":             true,
		"PriorityClass":            true,
	}
	return clusterScoped[kind]
}

// isSystemManagedField returns true if the field is managed by Kubernetes
func isSystemManagedField(field string) bool {
	systemFields := map[string]bool{
		"resourceVersion":   true,
		"uid":               true,
		"creationTimestamp": true,
		"generation":        true,
		"managedFields":     true,
		"selfLink":          true,
		"status":            true,
		"clusterIP":         true,
		"clusterIPs":        true,
		"nodeName":          true,
		"podIP":             true,
		"podIPs":            true,
		"hostIP":            true,
	}
	return systemFields[field]
}
