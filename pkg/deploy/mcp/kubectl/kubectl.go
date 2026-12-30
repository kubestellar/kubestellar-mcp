// Package kubectl provides the MCP tool handlers for delete_resource and
// kubectl_apply against one or more clusters. It was extracted from the flat
// pkg/deploy/mcp package as part of epic #983 phase 1 (per-domain sub-package
// decomposition), mirroring the pattern established by
// pkg/mcp/tools/upgrades and pkg/deploy/mcp/kustomize.
package kubectl

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
)

// Deps bundles the narrow set of collaborators the kubectl tools need from
// the root *Server: cluster discovery, cluster selection, per-cluster REST
// config, and the sensitive-kind / manifest helpers shared with the other
// domains. The root package wires these to the real implementations; tests
// wire fakes.
type Deps struct {
	DiscoverClusters      func() ([]multicluster.ClusterInfo, error)
	ExecuteOnSelected     func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error)
	GetConfig             func(clusterName string) (*rest.Config, error)
	IsSensitiveKind       func(kind string) bool
	SensitiveKindError    func(kind string) error
	ManifestSensitiveKind func(doc string) (string, bool)
	IsNamespaceKind       func(kind string) bool
	YAMLToJSON            func(y string) string
	UnstructuredFromYAML  func(y string, obj *unstructured.Unstructured) error
}

// DiscoverClusterNames maps the func field's []multicluster.ClusterInfo
// result to the names-only shape the canonical fanout.Deps interface
// declares (kubestellar-mcp#1637). With this and AsFanout below, the
// struct-of-funcs Deps satisfies fanout.Deps with no change to its fields,
// so the in-package tests that wire the func fields directly keep compiling
// unchanged. The projection is the shared fanout.NamesFrom helper
// (kubestellar-mcp#1893): a one-line call, not a re-derived loop.
func (d Deps) DiscoverClusterNames() ([]string, error) {
	clusters, err := d.DiscoverClusters()
	if err != nil {
		return nil, err
	}
	return fanout.NamesFrom(clusters), nil
}

// fanoutDeps adapts the struct-of-funcs Deps to the fanout.Deps interface.
// Go forbids a method named ExecuteOnSelected on a type that also carries an
// ExecuteOnSelected field, so the binding rides this one-field wrapper
// instead of Deps' own method set; every other capability resolves through
// the DiscoverClusterNames method above.
type fanoutDeps struct {
	d Deps
}

// AsFanout returns this Deps bound to the canonical fanout.Deps interface
// (kubestellar-mcp#1637), so fanout.ResolveTargets and any future
// fan-out-wide concern can consume the kubectl domain's collaborators
// without the domain adopting the interface shape itself.
func (d Deps) AsFanout() fanout.Deps {
	return fanoutDeps{d: d}
}

func (f fanoutDeps) DiscoverClusterNames() ([]string, error) {
	return f.d.DiscoverClusterNames()
}

func (f fanoutDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return f.d.ExecuteOnSelected(ctx, clusterNames, fn)
}

// Compile-time interface compliance check, mirroring the guard the labels
// adapter carries (labels_adapter.go).
var _ fanout.Deps = fanoutDeps{}

// DeleteResult represents the result of a delete operation.
type DeleteResult struct {
	Cluster   string `json:"cluster"`
	Resource  string `json:"resource"`
	Name      string `json:"name"`
	Namespace string `json:"namespace,omitempty"`
	Status    string `json:"status"` // deleted, not-found, failed
	Message   string `json:"message,omitempty"`
}

// ApplyResult represents the result of an apply operation.
type ApplyResult struct {
	Cluster   string `json:"cluster"`
	Kind      string `json:"kind"`
	Name      string `json:"name"`
	Namespace string `json:"namespace,omitempty"`
	Status    string `json:"status"` // created, updated, unchanged, failed
	Message   string `json:"message,omitempty"`
}

// HandleDeleteResource deletes a resource from one or more clusters.
func HandleDeleteResource(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		Kind      string   `json:"kind"`
		Name      string   `json:"name"`
		Namespace string   `json:"namespace"`
		Clusters  []string `json:"clusters"`
		DryRun    bool     `json:"dry_run"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if params.Kind == "" || params.Name == "" {
		return nil, fmt.Errorf("kind and name are required")
	}

	if d.IsSensitiveKind(params.Kind) {
		return nil, d.SensitiveKindError(params.Kind)
	}

	// Validate namespace to prevent access to system namespaces (#377).
	// For kind Namespace the protected value is name (cluster-scoped), not the
	// namespace field — otherwise deleting kube-system etc. would be allowed.
	if d.IsNamespaceKind(params.Kind) {
		if err := nsval.ValidateNamespace(params.Name); err != nil {
			return nil, fmt.Errorf("invalid namespace: %w", err)
		}
	} else if params.Namespace != "" {
		if err := nsval.ValidateNamespace(params.Namespace); err != nil {
			return nil, fmt.Errorf("invalid namespace: %w", err)
		}
	}

	targetClusters, err := fanout.ResolveTargets(params.Clusters, d.AsFanout())
	if err != nil {
		return nil, err
	}

	results, err := d.ExecuteOnSelected(ctx, targetClusters, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return DeleteResourceInCluster(ctx, client, clusterName, params.Kind, params.Name, params.Namespace, params.DryRun)
	})
	if err != nil {
		return nil, err
	}

	var deleteResults []DeleteResult
	successCount := 0
	for _, result := range results {
		if result.Error != "" {
			// The Executor already recorded this cluster's Go-error
			// outcome (its GetClient arm or fn's error return); the
			// in-band recording is only for the nil-error entries below,
			// so nothing double-counts.
			deleteResults = append(deleteResults, DeleteResult{
				Cluster:  result.Cluster,
				Resource: params.Kind,
				Name:     params.Name,
				Status:   "failed",
				Message:  result.Error,
			})
		} else if dr, ok := result.Result.(DeleteResult); ok {
			deleteResults = append(deleteResults, dr)
			switch dr.Status {
			case "deleted", "would-delete":
				successCount++
			case "failed":
				// An in-band per-cluster failure: fn returned nil error,
				// so the Executor recorded this cluster as
				// status="success" while the response entry says failed.
				// One observation per failed result entry, the same
				// count the response carries (kubestellar-mcp#1577).
				multicluster.RecordInBandMutationFailure(targetClusters, dr.Cluster)
			}
		}
	}

	return map[string]interface{}{
		"targetClusters": targetClusters,
		"successCount":   successCount,
		"totalClusters":  len(targetClusters),
		"results":        deleteResults,
		"dryRun":         params.DryRun,
	}, nil
}

// HandleKubectlApply applies any Kubernetes manifest using dynamic client.
func HandleKubectlApply(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		Manifest string   `json:"manifest"`
		Clusters []string `json:"clusters"`
		DryRun   bool     `json:"dry_run"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if params.Manifest == "" {
		return nil, fmt.Errorf("manifest is required")
	}

	for _, doc := range strings.Split(params.Manifest, "---") {
		if kind, blocked := d.ManifestSensitiveKind(doc); blocked {
			return nil, d.SensitiveKindError(kind)
		}
	}

	targetClusters, err := fanout.ResolveTargets(params.Clusters, d.AsFanout())
	if err != nil {
		return nil, err
	}

	results, err := d.ExecuteOnSelected(ctx, targetClusters, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return ApplyManifestDynamic(ctx, d, clusterName, params.Manifest, params.DryRun)
	})
	if err != nil {
		return nil, err
	}

	var applyResults []ApplyResult
	successCount := 0
	for _, result := range results {
		if result.Error != "" {
			// The Executor already recorded this cluster's Go-error
			// outcome; the in-band recording is only for the nil-error
			// entries below, so nothing double-counts.
			applyResults = append(applyResults, ApplyResult{
				Cluster: result.Cluster,
				Status:  "failed",
				Message: result.Error,
			})
		} else if ar, ok := result.Result.([]ApplyResult); ok {
			applyResults = append(applyResults, ar...)
			for _, r := range ar {
				switch r.Status {
				case "created", "updated", "would-apply":
					successCount++
				case "failed":
					// An in-band per-resource failure: fn returned nil
					// error, so the Executor recorded the cluster as
					// status="success" while the response entry says
					// failed. One observation per failed result entry,
					// the same count the response carries
					// (kubestellar-mcp#1577).
					multicluster.RecordInBandMutationFailure(targetClusters, r.Cluster)
				}
			}
		}
	}

	return map[string]interface{}{
		"targetClusters": targetClusters,
		"successCount":   successCount,
		"totalClusters":  len(targetClusters),
		"results":        applyResults,
		"dryRun":         params.DryRun,
	}, nil
}

// DeleteResourceInCluster deletes a resource in a single cluster.
// The client parameter uses kubernetes.Interface (not *kubernetes.Clientset)
// so callers can pass a fake clientset from k8s.io/client-go/kubernetes/fake in tests.
func DeleteResourceInCluster(ctx context.Context, client kubernetes.Interface, clusterName, kind, name, namespace string, dryRun bool) (DeleteResult, error) {
	result := DeleteResult{
		Cluster:   clusterName,
		Resource:  kind,
		Name:      name,
		Namespace: namespace,
	}

	if dryRun {
		result.Status = "would-delete"
		result.Message = fmt.Sprintf("Would delete %s/%s", kind, name)
		return result, nil
	}

	var err error
	ns := namespace
	if ns == "" {
		ns = "default"
	}

	switch strings.ToLower(kind) {
	case "deployment", "deployments":
		err = client.AppsV1().Deployments(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "service", "services", "svc":
		err = client.CoreV1().Services(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "configmap", "configmaps", "cm":
		err = client.CoreV1().ConfigMaps(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "secret", "secrets":
		err = client.CoreV1().Secrets(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "pod", "pods":
		err = client.CoreV1().Pods(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "statefulset", "statefulsets", "sts":
		err = client.AppsV1().StatefulSets(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "daemonset", "daemonsets", "ds":
		err = client.AppsV1().DaemonSets(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "job", "jobs":
		err = client.BatchV1().Jobs(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "cronjob", "cronjobs":
		err = client.BatchV1().CronJobs(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "ingress", "ingresses", "ing":
		err = client.NetworkingV1().Ingresses(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "pvc", "persistentvolumeclaim", "persistentvolumeclaims":
		err = client.CoreV1().PersistentVolumeClaims(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "namespace", "namespaces", "ns":
		err = client.CoreV1().Namespaces().Delete(ctx, name, metav1.DeleteOptions{})
	case "serviceaccount", "serviceaccounts", "sa":
		err = client.CoreV1().ServiceAccounts(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "role", "roles":
		err = client.RbacV1().Roles(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "rolebinding", "rolebindings":
		err = client.RbacV1().RoleBindings(ns).Delete(ctx, name, metav1.DeleteOptions{})
	case "clusterrole", "clusterroles":
		err = client.RbacV1().ClusterRoles().Delete(ctx, name, metav1.DeleteOptions{})
	case "clusterrolebinding", "clusterrolebindings":
		err = client.RbacV1().ClusterRoleBindings().Delete(ctx, name, metav1.DeleteOptions{})
	default:
		result.Status = "failed"
		result.Message = fmt.Sprintf("Unsupported resource kind: %s", kind)
		return result, nil
	}

	result.Status, result.Message = multicluster.ClassifyMutationResult(err, "deleted", fmt.Sprintf("%s/%s not found", kind, name))

	return result, nil
}

// ApplyManifestDynamic applies manifests using the dynamic client for any resource type.
func ApplyManifestDynamic(ctx context.Context, d Deps, clusterName, manifest string, dryRun bool) ([]ApplyResult, error) {
	var results []ApplyResult

	config, err := d.GetConfig(clusterName)
	if err != nil {
		return nil, fmt.Errorf("failed to get config for cluster %s: %w", clusterName, err)
	}

	dynClient, err := dynamic.NewForConfig(config)
	if err != nil {
		return nil, fmt.Errorf("failed to create dynamic client: %w", err)
	}

	docs := strings.Split(manifest, "---")
	for _, doc := range docs {
		doc = strings.TrimSpace(doc)
		if doc == "" {
			continue
		}

		obj := &unstructured.Unstructured{}
		if err := obj.UnmarshalJSON([]byte(d.YAMLToJSON(doc))); err != nil {
			if err := d.UnstructuredFromYAML(doc, obj); err != nil {
				results = append(results, ApplyResult{
					Cluster: clusterName,
					Status:  "failed",
					Message: fmt.Sprintf("failed to parse manifest: %v", err),
				})
				continue
			}
		}

		kind := obj.GetKind()
		name := obj.GetName()
		namespace := obj.GetNamespace()
		if namespace == "" {
			namespace = "default"
		}

		// Validate namespace from manifest to prevent access to system namespaces (#377).
		// For kind Namespace the protected value is metadata.name (cluster-scoped).
		// Append failure and continue rather than returning early, so prior results are preserved (#626).
		if d.IsNamespaceKind(kind) {
			if err := nsval.ValidateNamespace(name); err != nil {
				results = append(results, ApplyResult{Cluster: clusterName, Status: "failed",
					Message: fmt.Sprintf("invalid namespace in manifest: %v", err)})
				continue
			}
		} else if namespace != "" {
			if err := nsval.ValidateNamespace(namespace); err != nil {
				results = append(results, ApplyResult{Cluster: clusterName, Status: "failed",
					Message: fmt.Sprintf("invalid namespace in manifest: %v", err)})
				continue
			}
		}

		result := ApplyResult{
			Cluster:   clusterName,
			Kind:      kind,
			Name:      name,
			Namespace: namespace,
		}

		if dryRun {
			result.Status = "would-apply"
			result.Message = fmt.Sprintf("Would apply %s/%s to namespace %s", kind, name, namespace)
			results = append(results, result)
			continue
		}

		gvr, namespaced := GetGVR(kind)
		if gvr.Resource == "" {
			result.Status = "failed"
			result.Message = fmt.Sprintf("unknown resource kind: %s", kind)
			results = append(results, result)
			continue
		}

		var resourceClient dynamic.ResourceInterface
		if namespaced {
			resourceClient = dynClient.Resource(gvr).Namespace(namespace)
		} else {
			resourceClient = dynClient.Resource(gvr)
		}

		existing, err := resourceClient.Get(ctx, name, metav1.GetOptions{})
		if err == nil {
			obj.SetResourceVersion(existing.GetResourceVersion())
			_, err = resourceClient.Update(ctx, obj, metav1.UpdateOptions{})
			if err != nil {
				result.Status = "failed"
				result.Message = err.Error()
			} else {
				result.Status = "updated"
			}
		} else {
			_, err = resourceClient.Create(ctx, obj, metav1.CreateOptions{})
			if err != nil {
				result.Status = "failed"
				result.Message = err.Error()
			} else {
				result.Status = "created"
			}
		}

		results = append(results, result)
	}

	return results, nil
}
