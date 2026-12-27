package deploy

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/client-go/kubernetes"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/app"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

func TestHandleListClusterCapabilities_InvalidArgs(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandleListClusterCapabilities(context.Background(), fd.deps(), []byte(`{invalid`))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid parameters")
}

func TestHandleListClusterCapabilities_AllClusters(t *testing.T) {
	fd := newFakeDeps()
	fd.clusterCaps = func(ctx context.Context) ([]multicluster.ClusterCapabilities, error) {
		return []multicluster.ClusterCapabilities{{Cluster: "alpha"}}, nil
	}
	got, err := HandleListClusterCapabilities(context.Background(), fd.deps(), nil)
	require.NoError(t, err)
	caps, ok := got.([]multicluster.ClusterCapabilities)
	require.True(t, ok)
	assert.Len(t, caps, 1)
}

func TestHandleListClusterCapabilities_SingleClusterSuccess(t *testing.T) {
	fd := newFakeDeps()
	fd.clusters = []string{"alpha"}
	fd.capsForCluster = func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (*multicluster.ClusterCapabilities, error) {
		return &multicluster.ClusterCapabilities{Cluster: clusterName, NodeCount: 1}, nil
	}
	got, err := HandleListClusterCapabilities(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{"cluster": "alpha"}))
	require.NoError(t, err)
	caps, ok := got.(*multicluster.ClusterCapabilities)
	require.True(t, ok)
	assert.Equal(t, "alpha", caps.Cluster)
	assert.Equal(t, 1, caps.NodeCount)
}

func TestHandleListClusterCapabilities_SingleClusterUnknown(t *testing.T) {
	fd := newFakeDeps()
	fd.clusters = nil
	_, err := HandleListClusterCapabilities(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{"cluster": "missing"}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "failed to get capabilities for cluster missing")
}

func TestHandleFindClustersForWorkload_InvalidArgs(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandleFindClustersForWorkload(context.Background(), fd.deps(), []byte(`{invalid`))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid arguments")
}

// TestHandleFindClustersForWorkload_UncheckedClustersKeyOnFailurePath (issue
// #1837): the response carries the unchecked cluster names in
// uncheckedClusters on the failure path only, the same key get_app_logs
// landed with (#1828/#1829), so a responder can tell "no cluster matches"
// from "a cluster could not be queried".
func TestHandleFindClustersForWorkload_UncheckedClustersKeyOnFailurePath(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		return &multicluster.WorkloadPlacement{
			MatchingClusters:  []string{"good"},
			UncheckedClusters: []string{"broken"},
		}, nil
	}
	got, err := HandleFindClustersForWorkload(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"min_memory": "1Gi",
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, 1, result["count"])
	assert.Equal(t, []string{"good"}, result["matchingClusters"])
	assert.Equal(t, []string{"broken"}, result["uncheckedClusters"])
}

// TestHandleFindClustersForWorkload_HealthyResponseOmitsUncheckedKey (issue
// #1837): the key is present only on the failure path, so a healthy
// response stays byte-identical to the pre-#1837 shape.
func TestHandleFindClustersForWorkload_HealthyResponseOmitsUncheckedKey(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		return &multicluster.WorkloadPlacement{MatchingClusters: []string{"good"}}, nil
	}
	got, err := HandleFindClustersForWorkload(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"min_memory": "1Gi",
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, 1, result["count"])
	assert.Equal(t, []string{"good"}, result["matchingClusters"])
	assert.NotContains(t, result, "uncheckedClusters")
}

// TestHandleListClusterCapabilities_UncheckedNamedOnFailurePath (issue
// #1837): the all-clusters arm names the clusters it could not query in a
// top-level uncheckedClusters key (the get_app_logs convention) while the
// per-entry Unchecked field marks the stub entries themselves; the
// single-cluster arm already surfaced its failure as an error.
func TestHandleListClusterCapabilities_UncheckedNamedOnFailurePath(t *testing.T) {
	fd := newFakeDeps()
	fd.clusterCaps = func(ctx context.Context) ([]multicluster.ClusterCapabilities, error) {
		return []multicluster.ClusterCapabilities{
			{Cluster: "good", NodeCount: 1},
			{Cluster: "broken", Unchecked: true},
		}, nil
	}
	got, err := HandleListClusterCapabilities(context.Background(), fd.deps(), nil)
	require.NoError(t, err)
	result, ok := got.(map[string]interface{})
	require.True(t, ok, "expected map[string]interface{}, got %T", got)
	caps, ok := result["clusters"].([]multicluster.ClusterCapabilities)
	require.True(t, ok, "expected []multicluster.ClusterCapabilities in clusters, got %T", result["clusters"])
	require.Len(t, caps, 2)
	assert.Equal(t, "good", caps[0].Cluster)
	assert.True(t, caps[1].Unchecked, "broken entry must carry Unchecked: %+v", caps[1])
	assert.Equal(t, []string{"broken"}, result["uncheckedClusters"])
}

// TestHandleListClusterCapabilities_HealthyAllClustersStaysArray (issue
// #1837): when every leg succeeds the response stays the bare
// []ClusterCapabilities the pre-fix tool returned, so healthy responses are
// byte-identical and consumers type-switching on the array keep working.
func TestHandleListClusterCapabilities_HealthyAllClustersStaysArray(t *testing.T) {
	fd := newFakeDeps()
	fd.clusterCaps = func(ctx context.Context) ([]multicluster.ClusterCapabilities, error) {
		return []multicluster.ClusterCapabilities{{Cluster: "alpha", NodeCount: 1}}, nil
	}
	got, err := HandleListClusterCapabilities(context.Background(), fd.deps(), nil)
	require.NoError(t, err)
	caps, ok := got.([]multicluster.ClusterCapabilities)
	require.True(t, ok, "expected []multicluster.ClusterCapabilities, got %T", got)
	assert.Len(t, caps, 1)
	assert.False(t, caps[0].Unchecked)
}

// TestHandleDeployApp_UncheckedClusterIsNotATarget (issue #1837): a cluster
// whose fan-out leg failed must not silently become a deploy target when
// deploy_app resolves targets by GPU requirements; before the fix the
// zero-value capabilities matched the vacuous requirement set.
func TestHandleDeployApp_UncheckedClusterIsNotATarget(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		return &multicluster.WorkloadPlacement{
			MatchingClusters:  []string{"good"},
			UncheckedClusters: []string{"broken"},
		}, nil
	}
	fd.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		results := make([]multicluster.ClusterResult, 0, len(clusterNames))
		for _, name := range clusterNames {
			results = append(results, multicluster.ClusterResult{Cluster: name, Result: []DeployResult{{Cluster: name, Resource: "demo-config", Status: "would-apply"}}})
		}
		return results, nil
	}
	got, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
		"gpu_type": "nvidia.com/gpu",
		"dry_run":  true,
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, []string{"good"}, result["targetClusters"])
}

// TestHandleListClusterCapabilities_GetClusterCapabilitiesError (issue
// #1837): the all-clusters arm now surfaces GetClusterCapabilities' error
// instead of returning the fan-out's partial slice (the single-cluster arm
// already returned its error).
func TestHandleListClusterCapabilities_GetClusterCapabilitiesError(t *testing.T) {
	fd := newFakeDeps()
	fd.clusterCaps = func(ctx context.Context) ([]multicluster.ClusterCapabilities, error) {
		return nil, errors.New("selector boom")
	}
	_, err := HandleListClusterCapabilities(context.Background(), fd.deps(), nil)
	require.Error(t, err)
	assert.Contains(t, err.Error(), "selector boom")
}

// TestHandleFindClustersForWorkload_NilPlacementIsNoMatches (issue #1837):
// a Deps wiring whose FindClustersForWorkload returns a nil placement with
// no error (the fakes did before #1837, and out-of-tree wirings still can)
// must read as "no matches", never a panic.
func TestHandleFindClustersForWorkload_NilPlacementIsNoMatches(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		return nil, nil
	}
	got, err := HandleFindClustersForWorkload(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"min_memory": "1Gi",
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, 0, result["count"])
	assert.Empty(t, result["matchingClusters"])
	assert.NotContains(t, result, "uncheckedClusters")
}

func TestHandleFindClustersForWorkload_Success(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		assert.Equal(t, "nvidia.com/gpu", req.GPUType)
		return &multicluster.WorkloadPlacement{MatchingClusters: []string{"gpu-cluster"}}, nil
	}
	got, err := HandleFindClustersForWorkload(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"gpu_type": "nvidia.com/gpu",
		"min_gpu":  2,
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, 1, result["count"])
	assert.Equal(t, []string{"gpu-cluster"}, result["matchingClusters"])
}

func TestHandleDeployApp_InvalidArgs(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandleDeployApp(context.Background(), fd.deps(), []byte(`{invalid`))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid arguments")
}

func TestHandleDeployApp_ValidateManifestDocsError(t *testing.T) {
	fd := newFakeDeps()
	fd.validateErr = errors.New("bad manifest")
	_, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "kind: Pod",
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "bad manifest")
}

func TestHandleDeployApp_FindClustersForWorkloadError(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		return nil, errors.New("selector boom")
	}
	_, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "kind: Pod",
		"gpu_type": "nvidia.com/gpu",
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "failed to find matching clusters")
}

func TestHandleDeployApp_NoMatchingClusters(t *testing.T) {
	fd := newFakeDeps()
	fd.findClusters = func(ctx context.Context, req multicluster.WorkloadRequirements) (*multicluster.WorkloadPlacement, error) {
		return &multicluster.WorkloadPlacement{}, nil
	}
	_, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "kind: Pod",
		"gpu_type": "nvidia.com/gpu",
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "no clusters found matching requirements")
}

func TestHandleDeployApp_DiscoverClustersFallback(t *testing.T) {
	fd := newFakeDeps()
	fd.clusters = []string{"alpha", "beta"}
	manifest := "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n"
	got, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": manifest,
		"dry_run":  true,
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.ElementsMatch(t, []string{"alpha", "beta"}, result["targetClusters"])
	assert.Equal(t, 2, result["totalClusters"])
}

func TestHandleDeployApp_DiscoverClustersError(t *testing.T) {
	fd := newFakeDeps()
	fd.discoverErr = errors.New("discover boom")
	manifest := "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n"
	_, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": manifest,
		"dry_run":  true,
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "discover boom")
}

func TestHandleDeployApp_DryRunAcrossClustersAndFailedSummary(t *testing.T) {
	fd := newFakeDeps()
	fd.configErrs["ghost"] = errors.New(`context "ghost" does not exist`)
	manifest := "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n"
	got, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": manifest,
		"clusters": []string{"alpha", "ghost"},
		"dry_run":  true,
	})) // fd.execute is nil -> default fake uses ExecuteOnSelected below

	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, []string{"alpha", "ghost"}, result["targetClusters"])
	assert.Equal(t, 2, result["totalClusters"])
	assert.Equal(t, 1, result["successCount"])

	deployResults := result["results"].([]DeployResult)
	var failed, ok bool
	for _, dr := range deployResults {
		if dr.Cluster == "ghost" {
			assert.Equal(t, "failed", dr.Status)
			failed = true
		}
		if dr.Cluster == "alpha" {
			assert.Equal(t, "would-apply", dr.Status)
			ok = true
		}
	}
	assert.True(t, failed, "expected a failed DeployResult for ghost")
	assert.True(t, ok, "expected a would-apply DeployResult for alpha")
}

// TestHandleDeployApp_SuccessCountCountsResultEntriesNotClusters pins the
// per-result-entry successCount contract deploy_app shares with its sibling
// deploy-domain fan-out tools (kubectl_apply, delete_resource,
// add_labels/remove_labels, helm_*, kustomize_*): one per DeployResult entry
// whose Status is in deployAppSuccessStatuses, never one per cluster. The
// old per-cluster counter read 1 for this shape - one cluster returning one
// failed and one skipped entry with zero successes - and read 3 for a
// cluster with three failed entries (kubestellar-mcp#1583).
func TestHandleDeployApp_SuccessCountCountsResultEntriesNotClusters(t *testing.T) {
	fd := newFakeDeps()
	fd.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		return []multicluster.ClusterResult{
			// alpha returned two entries, neither in the success set: a
			// failed apply and an explicitly skipped kind. Under the old
			// per-cluster counter this cluster alone bumped successCount.
			{Cluster: "alpha", Result: []DeployResult{
				{Cluster: "alpha", Resource: "demo-config", Status: "failed", Message: "apply refused"},
				{Cluster: "alpha", Resource: "demo-secret", Status: "skipped", Message: "kind excluded"},
			}},
			// beta returned one failed and one unchanged entry: only the
			// unchanged idempotent-success counts.
			{Cluster: "beta", Result: []DeployResult{
				{Cluster: "beta", Resource: "demo-config", Status: "unchanged"},
				{Cluster: "beta", Resource: "demo-service", Status: "failed", Message: "apply refused"},
			}},
		}, nil
	}

	got, err := HandleDeployApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"manifest": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\n",
		"clusters": []string{"alpha", "beta"},
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, 2, result["totalClusters"])
	// 4 result entries, exactly 1 in the success set (beta's unchanged).
	// The per-cluster counter read 2 for this shape.
	assert.Equal(t, 1, result["successCount"])

	deployResults := result["results"].([]DeployResult)
	require.Len(t, deployResults, 4)
}

func TestHandleScaleApp_InvalidArgs(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandleScaleApp(context.Background(), fd.deps(), []byte(`{invalid`))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid arguments")
}

func TestHandleScaleApp_RejectsSystemNamespace(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandleScaleApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "demo", "replicas": 3, "namespace": "kube-system",
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid namespace")
}

func TestHandleScaleApp_NoClustersAndNoInstances(t *testing.T) {
	fd := newFakeDeps()
	fd.execute = func(ctx context.Context, clusterName string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		// Simulate app.GetAppInstances finding nothing anywhere.
		return []multicluster.ClusterResult{{Cluster: "only", Result: []app.AppInstance{}}}, nil
	}
	_, err := HandleScaleApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "missing-app", "replicas": 3,
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "missing-app not found in any cluster")
}

func TestHandleScaleApp_AutoDiscoversClustersFromInstances(t *testing.T) {
	fd := newFakeDeps()
	fd.execute = func(ctx context.Context, clusterName string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		return []multicluster.ClusterResult{{
			Cluster: "discovered-cluster",
			Result: []app.AppInstance{
				{Cluster: "discovered-cluster", Name: "demo"},
			},
		}}, nil
	}
	fd.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		results := make([]multicluster.ClusterResult, 0, len(clusterNames))
		for _, name := range clusterNames {
			results = append(results, multicluster.ClusterResult{Cluster: name, Result: map[string]interface{}{"scaled": true}})
		}
		return results, nil
	}
	got, err := HandleScaleApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "demo", "replicas": 4,
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, "demo", result["app"])
	assert.Equal(t, int32(4), result["replicas"])
}

func TestHandleScaleApp_ExplicitMissingClusterReturnsClusterError(t *testing.T) {
	fd := newFakeDeps()
	fd.configErrs["missing"] = errors.New(`context "missing" does not exist`)
	got, err := HandleScaleApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "demo", "replicas": 3, "clusters": []string{"missing"},
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	clusterResults := result["results"].([]multicluster.ClusterResult)
	require.Len(t, clusterResults, 1)
	assert.Equal(t, "missing", clusterResults[0].Cluster)
	assert.Contains(t, clusterResults[0].Error, `context "missing" does not exist`)
}

func TestHandlePatchApp_InvalidArgs(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandlePatchApp(context.Background(), fd.deps(), []byte(`{invalid`))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid arguments")
}

func TestHandlePatchApp_RejectsSystemNamespace(t *testing.T) {
	fd := newFakeDeps()
	_, err := HandlePatchApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "demo", "patch": "{}", "namespace": "kube-system",
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "invalid namespace")
}

func TestHandlePatchApp_DiscoverClustersFallback(t *testing.T) {
	fd := newFakeDeps()
	fd.clusters = []string{"only"}
	fd.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
		results := make([]multicluster.ClusterResult, 0, len(clusterNames))
		for _, name := range clusterNames {
			results = append(results, multicluster.ClusterResult{Cluster: name, Result: map[string]interface{}{"patched": true}})
		}
		return results, nil
	}
	got, err := HandlePatchApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "demo", "patch": `{"spec":{"replicas":2}}`,
	}))
	require.NoError(t, err)
	result := got.(map[string]interface{})
	assert.Equal(t, "demo", result["app"])
}

func TestHandlePatchApp_DiscoverClustersError(t *testing.T) {
	fd := newFakeDeps()
	fd.discoverErr = errors.New("discover boom")
	_, err := HandlePatchApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
		"app": "demo", "patch": "{}",
	}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "discover boom")
}

func TestHandlePatchApp_PatchTypes(t *testing.T) {
	for _, tt := range []struct {
		patchType string
	}{{""}, {"merge"}, {"json"}} {
		fd := newFakeDeps()
		fd.executeSel = func(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
			results := make([]multicluster.ClusterResult, 0, len(clusterNames))
			for _, name := range clusterNames {
				results = append(results, multicluster.ClusterResult{Cluster: name, Result: map[string]interface{}{"patched": true}})
			}
			return results, nil
		}
		got, err := HandlePatchApp(context.Background(), fd.deps(), mustMarshalJSON(t, map[string]interface{}{
			"app": "demo", "patch": "{}", "patch_type": tt.patchType, "clusters": []string{"cA"},
		}))
		require.NoError(t, err)
		result := got.(map[string]interface{})
		assert.Equal(t, "demo", result["app"])
	}
}
