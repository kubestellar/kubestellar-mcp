package gitops

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"reflect"
	"sort"
	"strings"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/api/resource"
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
		result := &DriftResult{
			Cluster:     clusterName,
			ResourceKey: manifest.GetKey().String(),
			Kind:        manifest.Kind,
			Namespace:   namespace,
			Name:        manifest.Metadata.Name,
			DriftType:   DriftTypeModified,
			Differences: differences,
		}
		// The full objects of a Secret would expose its values.
		if !isSecret(manifest) {
			result.GitValue = manifest.Raw
			result.ClusterValue = current.Object
		}
		return result, nil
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
	if isSecret(git) {
		differences = append(differences, compareSecretData(git, cluster)...)
	} else if git.Data != nil {
		clusterData, found, _ := unstructured.NestedMap(cluster.Object, "data")
		if !found {
			differences = append(differences, "data: missing in cluster")
		} else {
			dataDiffs := compareObjects("data", git.Data, clusterData)
			differences = append(differences, dataDiffs...)
		}
	}

	differences = append(differences, compareOtherFields(git, cluster)...)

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

// compareOtherFields compares the top-level fields that compareManifests does
// not handle itself, such as the rules of a ClusterRole or the subjects of a
// RoleBinding.
func compareOtherFields(git Manifest, cluster *unstructured.Unstructured) []string {
	_, aggregated := git.Raw["aggregationRule"]

	fields := make([]string, 0, len(git.Raw))
	for field := range git.Raw {
		switch field {
		case "apiVersion", "kind", "metadata", "status", "spec", "data":
			continue
		case "stringData":
			if isSecret(git) {
				continue // compared by compareSecretData
			}
		case "rules":
			if aggregated {
				continue // filled in by the cluster, not by git
			}
		}
		fields = append(fields, field)
	}
	sort.Strings(fields)

	var differences []string
	for _, field := range fields {
		expected, actual := git.Raw[field], cluster.Object[field]
		switch {
		case isEmptyValue(expected) && isEmptyValue(actual):
			// The API server may drop an empty field or return it as null.
		case actual == nil:
			differences = append(differences, fmt.Sprintf("%s: missing in cluster", field))
		default:
			differences = append(differences, compareValues(field, expected, actual)...)
		}
	}
	return differences
}

// isEmptyValue returns true for null and for lists and maps without entries.
func isEmptyValue(value interface{}) bool {
	switch v := value.(type) {
	case nil:
		return true
	case []interface{}:
		return len(v) == 0
	case map[string]interface{}:
		return len(v) == 0
	}
	return false
}

// isSecret returns true for core v1 Secrets.
func isSecret(manifest Manifest) bool {
	return manifest.APIVersion == "v1" && manifest.Kind == "Secret"
}

// compareSecretData compares data and stringData with the Secret's data in the
// cluster. The API server stores stringData base64-encoded in data, where it
// takes precedence. Values are left out of the differences on purpose.
func compareSecretData(git Manifest, cluster *unstructured.Unstructured) []string {
	expected := make(map[string]interface{}, len(git.Data))
	for key, value := range git.Data {
		expected[key] = value
	}
	stringData, _ := git.Raw["stringData"].(map[string]interface{})
	for key, value := range stringData {
		if text, ok := value.(string); ok {
			expected[key] = base64.StdEncoding.EncodeToString([]byte(text))
		}
	}

	clusterData, _, _ := unstructured.NestedMap(cluster.Object, "data")
	var differences []string
	for key, value := range expected {
		if actual, ok := clusterData[key]; !ok {
			differences = append(differences, fmt.Sprintf("data.%s: missing in cluster", key))
		} else if !reflect.DeepEqual(value, actual) {
			differences = append(differences, fmt.Sprintf("data.%s: value differs (hidden)", key))
		}
	}
	sort.Strings(differences)
	return differences
}

// compareObjects recursively compares two maps
func compareObjects(path string, expected, actual map[string]interface{}) []string {
	var differences []string

	for key, expectedVal := range expected {
		actualVal, exists := actual[key]
		newPath := fmt.Sprintf("%s.%s", path, key)

		if !exists {
			// The API server drops null fields and empty lists.
			if list, isList := expectedVal.([]interface{}); expectedVal != nil && (!isList || len(list) > 0) {
				differences = append(differences, fmt.Sprintf("%s: missing in cluster", newPath))
			}
			continue
		}

		// Skip certain fields that are managed by the system
		if isSystemManagedField(key) {
			continue
		}

		if quantityParents[path[strings.LastIndex(path, ".")+1:]] && equalQuantities(expectedVal, actualVal) {
			continue
		}

		differences = append(differences, compareValues(newPath, expectedVal, actualVal)...)
	}

	return differences
}

// quantityParents names the fields whose entries are resource quantities. The
// API server rewrites these, for example cpu: 1000m becomes "1". Strings
// anywhere else are compared as written.
var quantityParents = map[string]bool{
	"limits":   true,
	"requests": true,
	"capacity": true, // PersistentVolume
	"hard":     true, // ResourceQuota
}

// equalQuantities returns true if both values are the same resource quantity.
func equalQuantities(expected, actual interface{}) bool {
	expectedQuantity, err := resource.ParseQuantity(fmt.Sprint(expected))
	if err != nil {
		return false
	}
	actualQuantity, err := resource.ParseQuantity(fmt.Sprint(actual))
	return err == nil && expectedQuantity.Cmp(actualQuantity) == 0
}

// compareValues compares one expected value with its cluster counterpart.
// Only fields present in expected are checked, including inside list items,
// because the API server adds defaults (such as imagePullPolicy) to them.
func compareValues(path string, expected, actual interface{}) []string {
	switch expectedVal := expected.(type) {
	case map[string]interface{}:
		actualMap, ok := actual.(map[string]interface{})
		if !ok {
			return []string{fmt.Sprintf("%s: type mismatch", path)}
		}
		return compareObjects(path, expectedVal, actualMap)

	case []interface{}:
		// Lists of different lengths are reported whole, below.
		if actualList, ok := actual.([]interface{}); ok && len(actualList) == len(expectedVal) {
			var differences []string
			for i := range expectedVal {
				differences = append(differences, compareValues(fmt.Sprintf("%s[%d]", path, i), expectedVal[i], actualList[i])...)
			}
			return differences
		}
	}

	if reflect.DeepEqual(expected, actual) {
		return nil
	}
	expectedJSON, _ := json.Marshal(expected)
	actualJSON, _ := json.Marshal(actual)
	return []string{fmt.Sprintf("%s: %s (expected: %s)", path, string(actualJSON), string(expectedJSON))}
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
