//go:build integration

package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	k8syaml "k8s.io/apimachinery/pkg/util/yaml"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/deploy"
	"github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
)

// newDeployDeps wires deploy.Deps directly to the shared envtest environment
// with a single hard-coded cluster, mirroring newKubectlDeps in
// kubectl_test.go and newLabelsDeps in labels_test.go (all three packages sit
// under pkg/deploy/mcp and share the same multicluster.Deps-style wiring
// rather than the pkg/mcp/server/handlers.Registry pattern used by
// workloads_test.go/rbac_test.go). Only the fields the scale_app/patch_app/
// list_cluster_capabilities handlers actually touch are wired; the
// deploy_app/find_clusters_for_workload tools get their own fully-real wiring
// in newDeployRealDeps below (TestDeployAppAndFindClusters).
func newDeployDeps(t *testing.T) deploy.Deps {
	t.Helper()

	clientset, err := kubernetes.NewForConfig(testCfg)
	require.NoError(t, err, "kubernetes.NewForConfig")

	execute := func(ctx context.Context, clusterName string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		name := clusterName
		if name == "" {
			name = integrationClusterName
		}
		result, err := fn(ctx, clientset, name)
		if err != nil {
			return []multicluster.ClusterResult{{Cluster: name, Error: err.Error()}}, nil
		}
		return []multicluster.ClusterResult{{Cluster: name, Result: result}}, nil
	}

	executeOnSelected := func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		results := make([]multicluster.ClusterResult, 0, len(clusterNames))
		for _, name := range clusterNames {
			result, err := fn(ctx, clientset, name)
			if err != nil {
				results = append(results, multicluster.ClusterResult{Cluster: name, Error: err.Error()})
				continue
			}
			results = append(results, multicluster.ClusterResult{Cluster: name, Result: result})
		}
		return results, nil
	}

	// The real *Server wires GetCapabilitiesForCluster to a
	// *multicluster.Selector; that method only reads Nodes().List and never
	// touches the selector's executor, so a nil-executor Selector is a
	// behavior-identical stand-in here.
	selector := multicluster.NewSelector(nil)

	return deploy.Deps{
		Execute:           execute,
		ExecuteOnSelected: executeOnSelected,
		DiscoverClusters: func() ([]multicluster.ClusterInfo, error) {
			return []multicluster.ClusterInfo{{Name: integrationClusterName}}, nil
		},
		GetConfig:                 func(string) (*rest.Config, error) { return testCfg, nil },
		GetCapabilitiesForCluster: selector.GetCapabilitiesForCluster,
		ValidateManifestDocs:      func(string) error { return nil },
	}
}

// seedDeployDeployment creates a Deployment the deploy-domain tools can find
// via app.MatchesApp (its "app" label matches the app name), returning the
// namespace/name it used.
func seedDeployDeployment(t *testing.T, clientset *kubernetes.Clientset, namespace, name string, replicas int32) {
	t.Helper()
	ctx := context.Background()

	_, err := clientset.CoreV1().Namespaces().Create(ctx, &corev1.Namespace{
		ObjectMeta: metav1.ObjectMeta{Name: namespace},
	}, metav1.CreateOptions{})
	require.NoErrorf(t, err, "create namespace %s", namespace)

	labels := map[string]string{"app": name}
	r := replicas
	_, err = clientset.AppsV1().Deployments(namespace).Create(ctx, &appsv1.Deployment{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace, Labels: labels},
		Spec: appsv1.DeploymentSpec{
			Replicas: &r,
			Selector: &metav1.LabelSelector{MatchLabels: labels},
			Template: corev1.PodTemplateSpec{
				ObjectMeta: metav1.ObjectMeta{Labels: labels},
				Spec: corev1.PodSpec{
					Containers: []corev1.Container{
						{Name: "app", Image: "registry.k8s.io/pause:3.9"},
					},
				},
			},
		},
	}, metav1.CreateOptions{})
	require.NoErrorf(t, err, "create deployment %s/%s", namespace, name)
}

// TestDeployScalePatchCapabilities exercises pkg/deploy/mcp/deploy's
// scale_app, patch_app, and list_cluster_capabilities MCP tools end-to-end
// against a real kube-apiserver (envtest): a Deployment is seeded through the
// typed clientset, scale_app changes its replica count (verified on the live
// object), patch_app applies a strategic-merge patch (verified on the live
// object), and list_cluster_capabilities runs the real Nodes().List path
// (envtest has no kubelet, so it reports zero nodes). This is the real HTTP
// round-trip that the package's own unit tests (deploy_test.go,
// cluster_ops_test.go) fake with httptest servers and fake clientsets.
func TestDeployScalePatchCapabilities(t *testing.T) {
	ctx := context.Background()
	d := newDeployDeps(t)

	clientset, err := kubernetes.NewForConfig(testCfg)
	require.NoError(t, err, "kubernetes.NewForConfig")

	const namespace = "mcp-integration-deploy"
	const appName = "checkout"
	const initialReplicas int32 = 2
	seedDeployDeployment(t, clientset, namespace, appName, initialReplicas)

	t.Run("scale_app changes the live deployment replica count", func(t *testing.T) {
		const targetReplicas int32 = 5
		args, err := json.Marshal(map[string]interface{}{
			"app":       appName,
			"namespace": namespace,
			"replicas":  targetReplicas,
			"clusters":  []string{integrationClusterName},
		})
		require.NoError(t, err, "json.Marshal(scale_app args)")

		res, err := deploy.HandleScaleApp(ctx, d, args)
		require.NoError(t, err, "HandleScaleApp")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		results, ok := m["results"].([]multicluster.ClusterResult)
		require.Truef(t, ok, "expected []multicluster.ClusterResult in results, got %#v", m["results"])
		require.Len(t, results, 1, "expected exactly one per-cluster result")
		require.Empty(t, results[0].Error, "scale_app per-cluster error")

		dep, err := clientset.AppsV1().Deployments(namespace).Get(ctx, appName, metav1.GetOptions{})
		require.NoError(t, err, "Get deployment after scale_app")
		require.NotNil(t, dep.Spec.Replicas, "deployment spec.replicas after scale_app")
		require.Equal(t, targetReplicas, *dep.Spec.Replicas, "live deployment replica count after scale_app")
	})

	t.Run("patch_app applies a strategic-merge patch to the live deployment", func(t *testing.T) {
		args, err := json.Marshal(map[string]interface{}{
			"app":        appName,
			"namespace":  namespace,
			"patch":      `{"metadata":{"labels":{"tier":"frontend"}}}`,
			"patch_type": "strategic",
			"clusters":   []string{integrationClusterName},
		})
		require.NoError(t, err, "json.Marshal(patch_app args)")

		res, err := deploy.HandlePatchApp(ctx, d, args)
		require.NoError(t, err, "HandlePatchApp")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		results, ok := m["results"].([]multicluster.ClusterResult)
		require.Truef(t, ok, "expected []multicluster.ClusterResult in results, got %#v", m["results"])
		require.Len(t, results, 1, "expected exactly one per-cluster result")
		require.Empty(t, results[0].Error, "patch_app per-cluster error")

		dep, err := clientset.AppsV1().Deployments(namespace).Get(ctx, appName, metav1.GetOptions{})
		require.NoError(t, err, "Get deployment after patch_app")
		require.Equal(t, "frontend", dep.Labels["tier"], "live deployment label after patch_app")
	})

	t.Run("list_cluster_capabilities reports node capacity from the live apiserver", func(t *testing.T) {
		args, err := json.Marshal(map[string]interface{}{
			"cluster": integrationClusterName,
		})
		require.NoError(t, err, "json.Marshal(list_cluster_capabilities args)")

		res, err := deploy.HandleListClusterCapabilities(ctx, d, args)
		require.NoError(t, err, "HandleListClusterCapabilities")

		cap, ok := res.(*multicluster.ClusterCapabilities)
		require.Truef(t, ok, "expected *multicluster.ClusterCapabilities result, got %T", res)
		require.Equal(t, integrationClusterName, cap.Cluster, "capabilities cluster name")
		// envtest runs no kubelet, so there are no nodes to report; the real
		// Nodes().List round-trip still succeeds and returns an empty set.
		require.Equal(t, 0, cap.NodeCount, "envtest reports zero nodes")
		require.Equal(t, 0, cap.ReadyNodes, "envtest reports zero ready nodes")
	})

	t.Run("scale_app reports app-not-found for a missing deployment", func(t *testing.T) {
		args, err := json.Marshal(map[string]interface{}{
			"app":       "does-not-exist",
			"namespace": namespace,
			"replicas":  int32(1),
			"clusters":  []string{integrationClusterName},
		})
		require.NoError(t, err, "json.Marshal(scale_app args, missing app)")

		res, err := deploy.HandleScaleApp(ctx, d, args)
		require.NoError(t, err, "HandleScaleApp (missing app)")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		results, ok := m["results"].([]multicluster.ClusterResult)
		require.Truef(t, ok, "expected []multicluster.ClusterResult in results, got %#v", m["results"])
		require.Len(t, results, 1, "expected exactly one per-cluster result")
		require.NotEmpty(t, results[0].Error, "scale_app on a missing deployment should surface a per-cluster error")
	})
}

// integrationManifestReader adapts *gitops.ManifestReader to
// deploy.ManifestReader, mirroring pkg/deploy/mcp/deploy_adapter.go's
// manifestReaderAdapter: deploy_app's non-dry-run path decodes the inline
// manifest string through the real reader.
type integrationManifestReader struct {
	reader *gitops.ManifestReader
}

func (a integrationManifestReader) ReadFromReader(r io.Reader) ([]gitops.Manifest, error) {
	return a.reader.ReadFromReader(r)
}

// newDeployRealDeps wires deploy.Deps with the REAL factories the production
// *Server binds (deploy_adapter.go): the gitops.ManifestReader for decoding
// the inline manifest string, the real gitops.Syncer for the dynamic-client
// apply round-trip, and the root package's validateManifestDocs logic for
// the sensitive-kind/namespace gate. Only the ValidateManifestDocs copy is
// local (the original is unexported in pkg/deploy/mcp, which this package
// cannot import without an import cycle through test infrastructure); it is
// a faithful re-implementation of the same sensitive-kind and namespace
// checks, documented per check, so the deploy_app path under test still
// runs its real validation failure branches when handed hostile manifests.
func newDeployRealDeps(t *testing.T) deploy.Deps {
	t.Helper()

	clientset, err := kubernetes.NewForConfig(testCfg)
	require.NoError(t, err, "kubernetes.NewForConfig")

	execute := func(ctx context.Context, clusterName string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		name := clusterName
		if name == "" {
			name = integrationClusterName
		}
		result, err := fn(ctx, clientset, name)
		if err != nil {
			return []multicluster.ClusterResult{{Cluster: name, Error: err.Error()}}, nil
		}
		return []multicluster.ClusterResult{{Cluster: name, Result: result}}, nil
	}

	executeOnSelected := func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		results := make([]multicluster.ClusterResult, 0, len(clusterNames))
		for _, name := range clusterNames {
			result, err := fn(ctx, clientset, name)
			if err != nil {
				results = append(results, multicluster.ClusterResult{Cluster: name, Error: err.Error()})
				continue
			}
			results = append(results, multicluster.ClusterResult{Cluster: name, Result: result})
		}
		return results, nil
	}

	return deploy.Deps{
		Execute:           execute,
		ExecuteOnSelected: executeOnSelected,
		DiscoverClusters: func() ([]multicluster.ClusterInfo, error) {
			return []multicluster.ClusterInfo{{Name: integrationClusterName}}, nil
		},
		GetConfig: func(clusterName string) (*rest.Config, error) {
			return testCfg, nil
		},
		GetManifestReader: func() deploy.ManifestReader {
			return integrationManifestReader{reader: gitops.NewManifestReader()}
		},
		GetManifestSyncer: func(config *rest.Config) (deploy.ManifestSyncer, error) {
			return gitops.NewSyncer(config)
		},
		ValidateManifestDocs: validateIntegrationManifestDocs,
	}
}

// sensitiveIntegrationKinds mirrors the sensitive-kind blocklist in
// pkg/deploy/mcp/manifest_util.go (secret/serviceaccount/RBAC/webhook/cert
// kinds). A local copy rather than a shared constant: the production map is
// unexported and lives in the root deploy/mcp package, which this suite
// cannot import.
var sensitiveIntegrationKinds = map[string]bool{
	"clusterrole":                       true,
	"clusterroles":                      true,
	"clusterrolebinding":                true,
	"clusterrolebindings":               true,
	"role":                              true,
	"roles":                             true,
	"rolebinding":                       true,
	"rolebindings":                      true,
	"secret":                            true,
	"secrets":                           true,
	"serviceaccount":                    true,
	"serviceaccounts":                   true,
	"sa":                                true,
	"mutatingwebhookconfiguration":      true,
	"mutatingwebhookconfigurations":     true,
	"validatingwebhookconfiguration":    true,
	"validatingwebhookconfigurations":   true,
	"mutatingadmissionpolicy":           true,
	"mutatingadmissionpolicies":         true,
	"mutatingadmissionpolicybinding":    true,
	"mutatingadmissionpolicybindings":   true,
	"validatingadmissionpolicy":         true,
	"validatingadmissionpolicies":       true,
	"validatingadmissionpolicybinding":  true,
	"validatingadmissionpolicybindings": true,
	"certificatesigningrequest":         true,
	"certificatesigningrequests":        true,
	"podsecuritypolicy":                 true,
	"podsecuritypolicies":               true,
}

// validateIntegrationManifestDocs mirrors pkg/deploy/mcp's
// validateManifestDocs (manifest_util.go) for the integration suite: every
// --- separated document is decoded, sensitive kinds are blocked with the
// same error text the production validator returns (asserted by the
// deploy_app rejects-sensititive-kinds subtest), and Namespace-kind objects
// plus namespaced manifests are run through nsval.ValidateNamespace.
func validateIntegrationManifestDocs(manifest string) error {
	for _, doc := range strings.Split(manifest, "---") {
		doc = strings.TrimSpace(doc)
		if doc == "" {
			continue
		}
		obj := &unstructured.Unstructured{}
		data, err := k8syaml.ToJSON([]byte(doc))
		if err != nil {
			continue
		}
		if err := json.Unmarshal(data, obj); err != nil || obj.GetKind() == "" {
			continue
		}
		if sensitiveIntegrationKinds[strings.ToLower(obj.GetKind())] {
			return fmt.Errorf("%q resources are blocked via MCP kubectl tools to prevent privilege escalation; use kubectl directly for this sensitive operation", obj.GetKind())
		}
		if strings.EqualFold(obj.GetKind(), "namespace") || strings.EqualFold(obj.GetKind(), "namespaces") {
			if err := nsval.ValidateNamespace(obj.GetName()); err != nil {
				return fmt.Errorf("invalid namespace in manifest: %w", err)
			}
		} else if ns := obj.GetNamespace(); ns != "" {
			if err := nsval.ValidateNamespace(ns); err != nil {
				return fmt.Errorf("invalid namespace in manifest: %w", err)
			}
		}
	}
	return nil
}

// TestDeployAppAndFindClusters exercises pkg/deploy/mcp/deploy's deploy_app
// and find_clusters_for_workload MCP tools end-to-end against a real
// kube-apiserver (envtest) — the two of the package's five tools
// TestDeployScalePatchCapabilities above leaves out. deploy_app's
// non-dry-run path runs the real gitops.Syncer (RESTMapper discovery,
// dynamic-client create, then server-side-apply on re-apply) that its unit
// tests stub with a fake ManifestSyncer, and find_clusters_for_workload
// runs the real multicluster.Selector label-matching path
// (GetCapabilitiesForCluster -> isClusterLabel -> clusterMeetsRequirements)
// against a seeded Node, which the unit suite only fakes with httptest
// servers. The Node is deleted in a t.Cleanup so cluster_test.go's
// "Nodes Ready: 0/0" and upgrades_test.go's "All nodes ready (0/0)"
// assertions keep holding regardless of test order (the same discipline
// TestWorkloadsRemainingTools uses).
func TestDeployAppAndFindClusters(t *testing.T) {
	ctx := context.Background()
	d := newDeployRealDeps(t)

	const namespace = "mcp-integration-deploy-app"
	const cmName = "mcp-integration-deploy-app-cm"
	const gpuNodeName = "mcp-integration-deploy-gpu-node"

	clientset, err := kubernetes.NewForConfig(testCfg)
	require.NoError(t, err, "kubernetes.NewForConfig")

	_, err = clientset.CoreV1().Namespaces().Create(ctx, &corev1.Namespace{
		ObjectMeta: metav1.ObjectMeta{Name: namespace},
	}, metav1.CreateOptions{})
	require.NoErrorf(t, err, "create namespace %s", namespace)

	manifest := "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: " + cmName + "\n  namespace: " + namespace + "\ndata:\n  key: from-deploy-app\n"

	deployArgs := func(extra map[string]interface{}) json.RawMessage {
		m := map[string]interface{}{
			"manifest": manifest,
			"clusters": []string{integrationClusterName},
		}
		for k, v := range extra {
			m[k] = v
		}
		args, err := json.Marshal(m)
		require.NoError(t, err, "json.Marshal(deploy_app args)")
		return args
	}

	t.Run("deploy_app dry-run reports would-apply and creates nothing", func(t *testing.T) {
		res, err := deploy.HandleDeployApp(ctx, d, deployArgs(map[string]interface{}{"dry_run": true}))
		require.NoError(t, err, "HandleDeployApp (dry-run)")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		require.Equal(t, 1, m["successCount"], "dry-run should report one successful cluster")
		require.Equal(t, true, m["dryRun"], "dry_run flag should round-trip in the result")
		deployResults, ok := m["results"].([]deploy.DeployResult)
		require.Truef(t, ok, "expected []deploy.DeployResult in results, got %#v", m["results"])
		require.Len(t, deployResults, 1)
		require.Equal(t, "would-apply", deployResults[0].Status, "dry-run should report would-apply")

		_, err = clientset.CoreV1().ConfigMaps(namespace).Get(ctx, cmName, metav1.GetOptions{})
		require.Truef(t, apierrors.IsNotFound(err), "dry-run must not create the ConfigMap; got err=%v", err)
	})

	t.Run("deploy_app applies the manifest through the real syncer", func(t *testing.T) {
		res, err := deploy.HandleDeployApp(ctx, d, deployArgs(nil))
		require.NoError(t, err, "HandleDeployApp (apply)")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		require.Equal(t, 1, m["successCount"], "apply should report one successful cluster")
		require.Equal(t, []string{integrationClusterName}, m["targetClusters"])
		deployResults, ok := m["results"].([]deploy.DeployResult)
		require.Truef(t, ok, "expected []deploy.DeployResult in results, got %#v", m["results"])
		require.Len(t, deployResults, 1)
		require.Equal(t, "created", deployResults[0].Status, "first apply should report created")
		require.Equal(t, "ConfigMap/"+cmName, deployResults[0].Resource)

		cm, err := clientset.CoreV1().ConfigMaps(namespace).Get(ctx, cmName, metav1.GetOptions{})
		require.NoError(t, err, "ConfigMap should exist after deploy_app")
		require.Equal(t, "from-deploy-app", cm.Data["key"], "ConfigMap data should match the applied manifest")
	})

	t.Run("deploy_app re-apply takes the server-side-apply update path", func(t *testing.T) {
		res, err := deploy.HandleDeployApp(ctx, d, deployArgs(nil))
		require.NoError(t, err, "HandleDeployApp (re-apply)")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		deployResults, ok := m["results"].([]deploy.DeployResult)
		require.Truef(t, ok, "expected []deploy.DeployResult in results, got %#v", m["results"])
		require.Len(t, deployResults, 1)
		require.Contains(t, []string{"updated", "unchanged"}, deployResults[0].Status,
			"re-applying an existing object should report the SSA update/unchanged arm, got %q", deployResults[0].Status)
	})

	t.Run("deploy_app rejects a sensitive kind before any cluster call", func(t *testing.T) {
		secretManifest := "apiVersion: v1\nkind: Secret\nmetadata:\n  name: should-be-blocked\n"
		args, err := json.Marshal(map[string]interface{}{
			"manifest": secretManifest,
			"clusters": []string{integrationClusterName},
		})
		require.NoError(t, err, "json.Marshal(deploy_app args, sensitive kind)")

		_, err = deploy.HandleDeployApp(ctx, d, args)
		require.Error(t, err, "HandleDeployApp should reject a Secret manifest")
		require.Contains(t, err.Error(), "blocked via MCP kubectl tools")
	})

	// The GPU node powers the find_clusters_for_workload subtests: the real
	// Selector.GetCapabilitiesForCluster collects nvidia.com/gpu from the
	// Node's allocatable resources and the topology label through
	// isClusterLabel, both of which the fan-out then matches in
	// clusterMeetsRequirements. No Ready condition, and deleted in cleanup,
	// so the zero-node/zero-ready assertions in cluster_test.go and
	// upgrades_test.go stay valid.
	gpuNode := &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{
			Name: gpuNodeName,
			Labels: map[string]string{
				"topology.kubernetes.io/region":  "mcp-integration-region",
				"node-role.kubernetes.io/worker": "",
			},
		},
		Status: corev1.NodeStatus{
			NodeInfo: corev1.NodeSystemInfo{KubeletVersion: "v1.30.0"},
			Allocatable: corev1.ResourceList{
				corev1.ResourceCPU:    resource.MustParse("4"),
				corev1.ResourceMemory: resource.MustParse("16Gi"),
				"nvidia.com/gpu":      resource.MustParse("2"),
			},
		},
	}
	_, err = clientset.CoreV1().Nodes().Create(ctx, gpuNode, metav1.CreateOptions{})
	require.NoError(t, err, "create GPU node")
	t.Cleanup(func() {
		_ = clientset.CoreV1().Nodes().Delete(context.Background(), gpuNodeName, metav1.DeleteOptions{})
	})

	// A real Selector over the real executor + kubeconfig-backed manager, the
	// same wiring pkg/deploy/mcp/server.go builds in NewServer: discovery
	// lists every kubeconfig context, GetClient builds a live clientset per
	// context, and the fan-out runs GetCapabilitiesForCluster against each.
	kubeconfigPath := writeIntegrationKubeconfig(t)
	manager, err := multicluster.NewClientManager(kubeconfigPath)
	require.NoError(t, err, "multicluster.NewClientManager")
	executor := multicluster.NewExecutor(manager)
	selector := multicluster.NewSelector(executor)
	realDeps := newDeployRealDeps(t)
	realDeps.FindClustersForWorkload = selector.FindClustersForWorkload

	t.Run("find_clusters_for_workload matches the seeded node labels and GPU", func(t *testing.T) {
		args, err := json.Marshal(map[string]interface{}{
			"gpu_type":   "nvidia.com/gpu",
			"min_gpu":    1,
			"min_memory": "8Gi",
			"min_cpu":    "2",
			"labels":     map[string]string{"topology.kubernetes.io/region": "mcp-integration-region"},
		})
		require.NoError(t, err, "json.Marshal(find_clusters_for_workload args)")

		res, err := deploy.HandleFindClustersForWorkload(ctx, realDeps, args)
		require.NoError(t, err, "HandleFindClustersForWorkload (match)")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		require.Equal(t, 1, m["count"], "the envtest cluster should match the requirements: %#v", m)
		require.Equal(t, []string{integrationClusterName}, m["matchingClusters"])
	})

	t.Run("find_clusters_for_workload returns zero for a non-matching region", func(t *testing.T) {
		args, err := json.Marshal(map[string]interface{}{
			"labels": map[string]string{"topology.kubernetes.io/region": "does-not-exist"},
		})
		require.NoError(t, err, "json.Marshal(find_clusters_for_workload args, no match)")

		res, err := deploy.HandleFindClustersForWorkload(ctx, realDeps, args)
		require.NoError(t, err, "HandleFindClustersForWorkload (no match)")

		m, ok := res.(map[string]interface{})
		require.Truef(t, ok, "expected map[string]interface{} result, got %T", res)
		require.Equal(t, 0, m["count"], "no cluster should match a region no node carries")
		require.Empty(t, m["matchingClusters"])
	})
}
