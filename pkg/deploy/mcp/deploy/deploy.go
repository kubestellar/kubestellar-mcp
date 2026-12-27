// Package deploy implements the "deploy" domain MCP tools
// (list_cluster_capabilities, find_clusters_for_workload, deploy_app,
// scale_app, patch_app) extracted from pkg/deploy/mcp as part of epic #983
// (decompose pkg/deploy/mcp into per-domain sub-packages).
//
// This package is behavior-preserving: it holds the exact logic that used
// to live in pkg/deploy/mcp/tools_deploy.go, deploy_apply.go, and
// deploy_cluster_ops.go, moved to functions/methods that take a narrow Deps
// struct instead of the monolithic *Server type. The root package
// (pkg/deploy/mcp) wires this package in via a thin adapter
// (deploy_adapter.go) that re-exports the identifiers still referenced by
// in-package tests, mirroring the pattern used by pkg/mcp/tools/upgrades and
// pkg/deploy/mcp/app.
package deploy

import (
	"context"
	"encoding/json"
	"fmt"

	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/app"
	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// DeployResult represents the result of a deployment operation
type DeployResult struct {
	Cluster  string `json:"cluster"`
	Resource string `json:"resource"`
	Status   string `json:"status"` // created, updated, unchanged, failed
	Message  string `json:"message,omitempty"`
}

// deployAppSuccessStatuses is deploy_app's success set: one per DeployResult
// entry whose Status is in the set, the same per-result-entry unit every
// other deploy-domain fan-out tool (kubectl_apply/delete_resource,
// add_labels/remove_labels, helm_*, kustomize_*) counts. `unchanged` is an
// idempotent success (the resource is already in the desired state);
// `skipped` is an explicit non-application (kind excluded) and `failed` a
// failure, so neither counts (kubestellar-mcp#1583).
var deployAppSuccessStatuses = map[string]bool{
	"created":     true,
	"updated":     true,
	"unchanged":   true,
	"would-apply": true,
}

// executorAdapter satisfies app.Executor by delegating to a Deps.Execute
// func field, so HandleScaleApp can reuse app.GetAppInstances for its
// "discover clusters where the app runs" fallback without the deploy
// package depending on the whole *Server.
type executorAdapter struct {
	execute func(ctx context.Context, clusterName string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error)
}

func (e executorAdapter) Execute(ctx context.Context, clusterName string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return e.execute(ctx, clusterName, fn)
}

// HandleListClusterCapabilities returns cluster capabilities
func HandleListClusterCapabilities(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		Cluster string `json:"cluster"`
	}
	if args != nil {
		if err := json.Unmarshal(args, &params); err != nil {
			return nil, fmt.Errorf("invalid parameters: %w", err)
		}
	}

	if params.Cluster != "" {
		// Single cluster
		results, err := d.Execute(ctx, params.Cluster, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
			return d.GetCapabilitiesForCluster(ctx, client, clusterName)
		})
		if err != nil {
			return nil, err
		}
		if len(results) > 0 && results[0].Error == "" {
			return results[0].Result, nil
		}
		return nil, fmt.Errorf("failed to get capabilities for cluster %s", params.Cluster)
	}

	// All clusters. Clusters whose fan-out leg failed come back as
	// Unchecked-marked stub entries whose zero-value fields are a
	// placeholder, not a measurement; name them in uncheckedClusters so a
	// responder can tell "this cluster has no nodes" from "this cluster
	// could not be queried" (issue #1837, the get_app_logs convention).
	caps, err := d.GetClusterCapabilities(ctx)
	if err != nil {
		return nil, err
	}
	var uncheckedClusters []string
	for _, cap := range caps {
		if cap.Unchecked {
			uncheckedClusters = append(uncheckedClusters, cap.Cluster)
		}
	}
	if len(uncheckedClusters) > 0 {
		return map[string]interface{}{
			"clusters":          caps,
			"uncheckedClusters": uncheckedClusters,
		}, nil
	}
	return caps, nil
}

// HandleFindClustersForWorkload finds clusters matching requirements
func HandleFindClustersForWorkload(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		GPUType   string            `json:"gpu_type"`
		MinGPU    int64             `json:"min_gpu"`
		MinMemory string            `json:"min_memory"`
		MinCPU    string            `json:"min_cpu"`
		Labels    map[string]string `json:"labels"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	req := multicluster.WorkloadRequirements{
		GPUType:    params.GPUType,
		MinGPU:     params.MinGPU,
		MinMemory:  params.MinMemory,
		MinCPU:     params.MinCPU,
		NodeLabels: params.Labels,
	}

	placement, err := d.FindClustersForWorkload(ctx, req)
	if err != nil {
		return nil, err
	}
	// A Deps wiring whose FindClustersForWorkload returns a nil placement
	// with no error (every fake in the tree does) must read as "no matches",
	// never a panic.
	if placement == nil {
		placement = &multicluster.WorkloadPlacement{}
	}

	clusters := placement.MatchingClusters
	// Clusters whose fan-out leg failed are excluded from matchingClusters
	// (their zero-value capabilities are a placeholder, not a measurement)
	// and named in uncheckedClusters on the failure path only, the same
	// get_app_logs convention: without this, a broken cluster read as a
	// placement recommendation whenever no requirements were passed
	// (issue #1837).
	response := map[string]interface{}{
		"matchingClusters": clusters,
		"count":            len(clusters),
		"requirements":     req,
	}
	if len(placement.UncheckedClusters) > 0 {
		response["uncheckedClusters"] = placement.UncheckedClusters
	}
	return response, nil
}

// HandleDeployApp deploys an app to clusters
func HandleDeployApp(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		Manifest string   `json:"manifest"`
		Clusters []string `json:"clusters"`
		GPUType  string   `json:"gpu_type"`
		MinGPU   int64    `json:"min_gpu"`
		DryRun   bool     `json:"dry_run"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if err := d.ValidateManifestDocs(params.Manifest); err != nil {
		return nil, err
	}

	// Determine target clusters
	targetClusters := params.Clusters
	if len(targetClusters) == 0 {
		if params.GPUType != "" || params.MinGPU > 0 {
			// Find clusters matching GPU requirements. An unchecked cluster
			// (a failed fan-out leg) is never a match here: its zero-value
			// capabilities are a placeholder, not a measurement, so it must
			// not silently become a deploy target (issue #1837).
			req := multicluster.WorkloadRequirements{
				GPUType: params.GPUType,
				MinGPU:  params.MinGPU,
			}
			placement, err := d.FindClustersForWorkload(ctx, req)
			if err != nil {
				return nil, fmt.Errorf("failed to find matching clusters: %w", err)
			}
			if placement != nil {
				targetClusters = placement.MatchingClusters
			}
		} else {
			// All clusters, via the shared fan-out prologue
			var err error
			targetClusters, err = fanout.ResolveTargets(nil, d.AsFanout())
			if err != nil {
				return nil, err
			}
		}
	}

	if len(targetClusters) == 0 {
		return nil, fmt.Errorf("no clusters found matching requirements")
	}

	// Deploy to clusters
	results, err := d.ExecuteOnSelected(ctx, targetClusters, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return ApplyManifest(ctx, d, client, clusterName, params.Manifest, params.DryRun)
	})
	if err != nil {
		return nil, err
	}

	// Summarize results
	var deployResults []DeployResult
	successCount := 0
	for _, result := range results {
		if result.Error != "" {
			// The Executor already recorded this cluster's Go-error
			// outcome (its GetClient arm or fn's error return); the
			// in-band recording is only for the nil-error entries below,
			// so nothing double-counts.
			deployResults = append(deployResults, DeployResult{
				Cluster: result.Cluster,
				Status:  "failed",
				Message: result.Error,
			})
		} else if dr, ok := result.Result.([]DeployResult); ok {
			deployResults = append(deployResults, dr...)
			for _, r := range dr {
				if r.Status == "failed" {
					// An in-band per-resource failure: fn returned nil
					// error, so the Executor recorded the cluster as
					// status="success" while the response entry says
					// failed. One observation per failed result entry,
					// the same count the response carries
					// (kubestellar-mcp#1577).
					multicluster.RecordInBandMutationFailure(targetClusters, r.Cluster)
				}
				if deployAppSuccessStatuses[r.Status] {
					successCount++
				}
			}
		}
	}

	return map[string]interface{}{
		"targetClusters": targetClusters,
		"successCount":   successCount,
		"totalClusters":  len(targetClusters),
		"results":        deployResults,
		"dryRun":         params.DryRun,
	}, nil
}

// HandleScaleApp scales an app across clusters
func HandleScaleApp(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		App       string   `json:"app"`
		Namespace string   `json:"namespace"`
		Replicas  int32    `json:"replicas"`
		Clusters  []string `json:"clusters"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	// Validate namespace to prevent access to system namespaces (#377).
	if params.Namespace != "" {
		if err := nsval.ValidateNamespace(params.Namespace); err != nil {
			return nil, fmt.Errorf("invalid namespace: %w", err)
		}
	}

	// Get target clusters
	targetClusters := params.Clusters
	if len(targetClusters) == 0 {
		// Find clusters where app runs
		instances, _ := app.GetAppInstances(ctx, executorAdapter{execute: d.Execute}, args)
		if instanceMap, ok := instances.(map[string]interface{}); ok {
			if instList, ok := instanceMap["instances"].([]app.AppInstance); ok {
				clusterSet := make(map[string]bool)
				for _, inst := range instList {
					clusterSet[inst.Cluster] = true
				}
				for c := range clusterSet {
					targetClusters = append(targetClusters, c)
				}
			}
		}
	}

	if len(targetClusters) == 0 {
		return nil, fmt.Errorf("app %s not found in any cluster", params.App)
	}

	// Scale on each cluster
	results, err := d.ExecuteOnSelected(ctx, targetClusters, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return ScaleAppInCluster(ctx, client, clusterName, params.App, params.Namespace, params.Replicas)
	})
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{
		"app":      params.App,
		"replicas": params.Replicas,
		"results":  results,
	}, nil
}

// HandlePatchApp patches an app across clusters
func HandlePatchApp(ctx context.Context, d Deps, args json.RawMessage) (interface{}, error) {
	var params struct {
		App       string   `json:"app"`
		Namespace string   `json:"namespace"`
		Patch     string   `json:"patch"`
		PatchType string   `json:"patch_type"`
		Clusters  []string `json:"clusters"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	// Validate namespace to prevent access to system namespaces (#377).
	if params.Namespace != "" {
		if err := nsval.ValidateNamespace(params.Namespace); err != nil {
			return nil, fmt.Errorf("invalid namespace: %w", err)
		}
	}

	patchType := types.StrategicMergePatchType
	switch params.PatchType {
	case "merge":
		patchType = types.MergePatchType
	case "json":
		patchType = types.JSONPatchType
	}

	// Get target clusters, defaulting to discovery when the caller passed
	// none (the fan-out prologue every domain shares).
	targetClusters, err := fanout.ResolveTargets(params.Clusters, d.AsFanout())
	if err != nil {
		return nil, err
	}

	// Patch on each cluster
	results, err := d.ExecuteOnSelected(ctx, targetClusters, func(ctx context.Context, client *kubernetes.Clientset, clusterName string) (interface{}, error) {
		return PatchAppInCluster(ctx, client, clusterName, params.App, params.Namespace, []byte(params.Patch), patchType)
	})
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{
		"app":     params.App,
		"results": results,
	}, nil
}
