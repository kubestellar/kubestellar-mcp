// Package kustomize provides the MCP tool handlers for building, applying,
// and deleting Kustomize manifests against one or more clusters. It was
// extracted from the flat pkg/deploy/mcp package as part of epic #983 phase 1
// (per-domain sub-package decomposition), mirroring the pattern established by
// pkg/mcp/tools/upgrades.
package kustomize

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/tooldef"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// Deps bundles the narrow set of collaborators the kustomize tools need from
// the root *Server: cluster discovery plus the two cross-domain validators
// (shared with the helm/kubectl/deploy domains) that must run before any
// built manifest is applied or deleted. The root package wires these to the
// real implementations; tests wire fakes.
type Deps struct {
	DiscoverClusters func() ([]multicluster.ClusterInfo, error)
	ValidateClusters func(clusters []string) error
	ValidateManifest func(manifest string) error
}

// DiscoverClusterNames maps the func field's []multicluster.ClusterInfo
// result to the names-only shape the canonical fanout.Deps interface
// declares (kubestellar-mcp#1638, child 2 of 3 decomposing
// kubestellar-mcp#1635). With this and AsFanout below, the struct-of-funcs
// Deps satisfies fanout.Deps with no change to its fields, so the
// in-package tests that wire the func fields directly keep compiling
// unchanged. The projection is the shared fanout.NamesFrom helper
// (kubestellar-mcp#1893): a one-line call, not a re-derived loop.
func (d Deps) DiscoverClusterNames() ([]string, error) {
	clusters, err := d.DiscoverClusters()
	if err != nil {
		return nil, err
	}
	return fanout.NamesFrom(clusters), nil
}

// kustomizeFanoutDeps adapts the struct-of-funcs Deps to the fanout.Deps
// interface. The kustomize domain carries no ExecuteOnSelected func field
// (its per-cluster work shells out to kubectl directly), so the wrapper only
// routes discovery; it exists so the domain can adopt the canonical shape
// without inventing a fan-out field nothing calls.
type kustomizeFanoutDeps struct {
	d Deps
}

// AsFanout returns this Deps bound to the canonical fanout.Deps interface
// (kubestellar-mcp#1638), so fanout.ResolveTargets consumes the same
// DiscoverClusters func field the handlers already use.
func (d Deps) AsFanout() fanout.Deps {
	return kustomizeFanoutDeps{d: d}
}

func (f kustomizeFanoutDeps) DiscoverClusterNames() ([]string, error) {
	return f.d.DiscoverClusterNames()
}

func (f kustomizeFanoutDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return nil, fmt.Errorf("kustomize domain fans out through kubectl subprocesses, not the executor")
}

// Compile-time interface compliance check, mirroring the guard the kubectl
// domain's adapter carries (kubectl.go).
var _ fanout.Deps = kustomizeFanoutDeps{}

// KustomizeResult represents the result of a kustomize operation
type KustomizeResult struct {
	Cluster   string `json:"cluster"`
	Path      string `json:"path"`
	Status    string `json:"status"` // applied, failed, would-apply
	Resources int    `json:"resources"`
	Message   string `json:"message,omitempty"`
}

// errExecFanoutFailed is the sentinel passed to metrics.RecordExecFanout for
// a per-cluster KustomizeResult with Status="failed". RecordExecFanout only
// branches on nil vs non-nil (the status label is "success"/"error"), so a
// fixed sentinel keeps the outcome mapping honest without inventing an
// error that carries message text the caller already put in
// KustomizeResult.Message.
var errExecFanoutFailed = errors.New("kustomize fan-out: per-cluster result status is failed")

func resolveKustomizePath(path string) (string, error) {
	cleanedPath := filepath.Clean(path)
	absPath, err := filepath.Abs(cleanedPath)
	if err != nil {
		return "", fmt.Errorf("failed to resolve path %q: %w", path, err)
	}

	resolvedPath, err := filepath.EvalSymlinks(absPath)
	if err != nil {
		return "", fmt.Errorf("failed to resolve path %q: %w", path, err)
	}

	workingDir, err := os.Getwd()
	if err != nil {
		return "", fmt.Errorf("failed to determine working directory: %w", err)
	}

	resolvedWorkingDir, err := filepath.EvalSymlinks(workingDir)
	if err != nil {
		return "", fmt.Errorf("failed to resolve working directory: %w", err)
	}

	resolvedTempDir, err := filepath.EvalSymlinks(os.TempDir())
	if err != nil {
		return "", fmt.Errorf("failed to resolve temp directory: %w", err)
	}

	allowedBases := []string{resolvedWorkingDir, resolvedTempDir}
	for _, base := range allowedBases {
		relPath, err := filepath.Rel(base, resolvedPath)
		if err == nil && relPath != ".." && !strings.HasPrefix(relPath, ".."+string(filepath.Separator)) {
			return resolvedPath, nil
		}
	}

	return "", fmt.Errorf("path %q resolves outside allowed directories", path)
}

func parseKustomizeBuildResult(buildResult interface{}) (string, int, error) {
	buildMap, ok := buildResult.(map[string]interface{})
	if !ok {
		return "", 0, fmt.Errorf("unexpected kustomize build result type: %T", buildResult)
	}

	manifest, ok := buildMap["output"].(string)
	if !ok {
		return "", 0, fmt.Errorf("unexpected kustomize build output type: %T", buildMap["output"])
	}

	resourceCount, ok := buildMap["resources"].(int)
	if !ok {
		return "", 0, fmt.Errorf("unexpected kustomize build resources type: %T", buildMap["resources"])
	}

	return manifest, resourceCount, nil
}

// kustomizeBuildParams holds the arguments for kustomize_build. It is a
// named type (not an anonymous struct) so the #1399 property test can
// reflection-enumerate its fields and fail when a new argv-bound field is
// added without a validator.
type kustomizeBuildParams struct {
	Path string `json:"path"`
}

// handleKustomizeBuild builds kustomize output without applying
func (d Deps) handleKustomizeBuild(ctx context.Context, args json.RawMessage) (interface{}, error) {
	var params kustomizeBuildParams
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if params.Path == "" {
		return nil, fmt.Errorf("path is required")
	}

	resolvedPath, err := resolveKustomizePath(params.Path)
	if err != nil {
		return nil, err
	}
	params.Path = resolvedPath

	// Verify path exists and contains kustomization.yaml
	if _, err := os.Stat(filepath.Join(params.Path, "kustomization.yaml")); os.IsNotExist(err) {
		if _, err := os.Stat(filepath.Join(params.Path, "kustomization.yml")); os.IsNotExist(err) {
			return nil, fmt.Errorf("no kustomization.yaml or kustomization.yml found in %s", params.Path)
		}
	}

	// Run kustomize build
	cmd := exec.CommandContext(ctx, "kustomize", "build", params.Path)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	if err := cmd.Run(); err != nil {
		// Try kubectl kustomize as fallback
		cmd = exec.CommandContext(ctx, "kubectl", "kustomize", params.Path)
		stdout.Reset()
		stderr.Reset()
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr
		if err := cmd.Run(); err != nil {
			return nil, fmt.Errorf("kustomize build failed: %s", stderr.String())
		}
	}

	// Count resources in output
	resourceCount := strings.Count(stdout.String(), "kind:")

	return map[string]interface{}{
		"path":      params.Path,
		"output":    stdout.String(),
		"resources": resourceCount,
	}, nil
}

// kustomizeClusterAction applies or deletes a kustomize-built manifest on a
// single cluster, returning the per-cluster result.
type kustomizeClusterAction func(ctx context.Context, cluster, path, manifest string, resourceCount int, dryRun bool) KustomizeResult

// handleKustomizeOperation holds the orchestration shared by
// handleKustomizeApply and handleKustomizeDelete: parse/validate args,
// build+validate the manifest, resolve target clusters, run action per
// cluster, and tally successes against successStatuses. The two callers
// differ only in which per-cluster action runs and which result statuses
// count as success.
//
// It is also the kustomize domain's single recording point for per-cluster
// metrics (kubestellar-mcp#1397): a per-cluster failure is a
// KustomizeResult{Status:"failed"} inside a successful tool response, not a
// Go error, so without metrics.RecordExecFanout a fully-failing fan-out
// still records mcpserver_tool_calls_total{status="success"} for the overall
// call and the failure is invisible on /metrics. cluster is bounded by
// d.ValidateClusters, which runs before fan-out.
// kustomizeOperationParams holds the arguments shared by kustomize_apply
// and kustomize_delete. It is a named type (not an anonymous struct) so
// the #1399 property test can reflection-enumerate its fields and fail
// when a new argv-bound field is added without a validator.
type kustomizeOperationParams struct {
	Path     string   `json:"path"`
	Clusters []string `json:"clusters"`
	DryRun   bool     `json:"dry_run"`
}

func (d Deps) handleKustomizeOperation(ctx context.Context, args json.RawMessage, action kustomizeClusterAction, successStatuses ...string) (interface{}, error) {
	var params kustomizeOperationParams
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if params.Path == "" {
		return nil, fmt.Errorf("path is required")
	}

	if err := d.ValidateClusters(params.Clusters); err != nil {
		return nil, err
	}

	resolvedPath, err := resolveKustomizePath(params.Path)
	if err != nil {
		return nil, err
	}
	params.Path = resolvedPath

	// Build kustomize output first
	buildResult, err := d.handleKustomizeBuild(ctx, args)
	if err != nil {
		return nil, fmt.Errorf("kustomize build failed: %w", err)
	}

	manifest, resourceCount, err := parseKustomizeBuildResult(buildResult)
	if err != nil {
		return nil, err
	}
	if err := d.ValidateManifest(manifest); err != nil {
		return nil, err
	}

	// Resolve target clusters, defaulting to discovery when the caller
	// passed none (the fan-out prologue every domain shares).
	targetClusters, err := fanout.ResolveTargets(params.Clusters, d.AsFanout())
	if err != nil {
		return nil, err
	}

	if len(targetClusters) == 0 {
		return nil, fmt.Errorf("no clusters available")
	}

	// The per-cluster build+apply fans out under the shared bounded
	// semaphore (kubestellar-mcp#1892), collecting into a pre-sized slice
	// keyed by position so results keeps the serial order the response
	// contract pairs with targetClusters; only the pacing changes. The
	// metrics arms inside the task are the same per-cluster observations
	// the sequential loop recorded (RecordExecFanoutDuration /
	// RecordExecFanout are safe for concurrent use: they only touch
	// pre-registered Prometheus collectors).
	results := fanout.RunClusterTasksIndexed(targetClusters, func(cluster string, _ int) KustomizeResult {
		start := time.Now()
		result := action(ctx, cluster, params.Path, manifest, resourceCount, params.DryRun)
		metrics.RecordExecFanoutDuration(metrics.ExecFanoutKustomize, cluster, time.Since(start))
		var failed error
		if result.Status == "failed" {
			failed = errExecFanoutFailed
		}
		metrics.RecordExecFanout(metrics.ExecFanoutKustomize, cluster, failed)
		return result
	})

	successCount := 0
	for _, r := range results {
		for _, status := range successStatuses {
			if r.Status == status {
				successCount++
				break
			}
		}
	}

	return map[string]interface{}{
		"path":           params.Path,
		"targetClusters": targetClusters,
		"successCount":   successCount,
		"totalClusters":  len(targetClusters),
		"results":        results,
		"dryRun":         params.DryRun,
	}, nil
}

// handleKustomizeApply applies kustomize output to clusters
func (d Deps) handleKustomizeApply(ctx context.Context, args json.RawMessage) (interface{}, error) {
	return d.handleKustomizeOperation(ctx, args, d.applyKustomize, "applied", "would-apply")
}

// applyKustomize applies kustomize manifest to a single cluster
func (d Deps) applyKustomize(ctx context.Context, cluster, path, manifest string, resourceCount int, dryRun bool) KustomizeResult {
	result := KustomizeResult{
		Cluster:   cluster,
		Path:      path,
		Resources: resourceCount,
	}

	if dryRun {
		result.Status = "would-apply"
		result.Message = fmt.Sprintf("Would apply %d resources from %s", resourceCount, path)
		return result
	}

	// Apply using kubectl apply -f -
	cmdArgs := []string{"apply", "-f", "-", "--context", cluster}
	cmd := exec.CommandContext(ctx, "kubectl", cmdArgs...)
	cmd.Stdin = strings.NewReader(manifest)

	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	if err := cmd.Run(); err != nil {
		result.Status = "failed"
		result.Message = stderr.String()
		return result
	}

	result.Status = "applied"
	result.Message = stdout.String()
	return result
}

// handleKustomizeDelete deletes resources from kustomize output
func (d Deps) handleKustomizeDelete(ctx context.Context, args json.RawMessage) (interface{}, error) {
	return d.handleKustomizeOperation(ctx, args, d.deleteKustomize, "deleted", "would-delete")
}

// deleteKustomize deletes resources from a single cluster
func (d Deps) deleteKustomize(ctx context.Context, cluster, path, manifest string, resourceCount int, dryRun bool) KustomizeResult {
	result := KustomizeResult{
		Cluster:   cluster,
		Path:      path,
		Resources: resourceCount,
	}

	if dryRun {
		result.Status = "would-delete"
		result.Message = fmt.Sprintf("Would delete %d resources from %s", resourceCount, path)
		return result
	}

	// Delete using kubectl delete -f -
	cmdArgs := []string{"delete", "-f", "-", "--context", cluster, "--ignore-not-found"}
	cmd := exec.CommandContext(ctx, "kubectl", cmdArgs...)
	cmd.Stdin = strings.NewReader(manifest)

	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	if err := cmd.Run(); err != nil {
		result.Status = "failed"
		result.Message = stderr.String()
		return result
	}

	result.Status = "deleted"
	result.Message = stdout.String()
	return result
}

// Tools returns all kustomize tool definitions in registration order, with
// each handler already bound to d. The root package's kustomizeToolDefs
// adapter appends this slice as-is, so the order here is the order the tools
// appear in tools/list.
func (d Deps) Tools() []tooldef.ToolDef {
	return []tooldef.ToolDef{
		{
			Name:        "kustomize_build",
			Description: "Build kustomize output from a directory containing kustomization.yaml. Returns the rendered manifests.",
			InputSchema: map[string]interface{}{
				"type": "object",
				"properties": map[string]interface{}{
					"path": tooldef.StringProperty("Path to directory containing kustomization.yaml"),
				},
				"required": []string{"path"},
			},
			Handler: d.handleKustomizeBuild,
		},
		{
			Name:        "kustomize_apply",
			Description: "Build and apply kustomize output to clusters.",
			InputSchema: map[string]interface{}{
				"type": "object",
				"properties": map[string]interface{}{
					"path":     tooldef.StringProperty("Path to directory containing kustomization.yaml"),
					"dry_run":  tooldef.DryRunProperty(),
					"clusters": tooldef.ClustersProperty("Target clusters (all clusters if not specified)"),
				},
				"required": []string{"path"},
			},
			Handler: d.handleKustomizeApply,
		},
		{
			Name:        "kustomize_delete",
			Description: "Build kustomize output and delete those resources from clusters.",
			InputSchema: map[string]interface{}{
				"type": "object",
				"properties": map[string]interface{}{
					"path":     tooldef.StringProperty("Path to directory containing kustomization.yaml"),
					"dry_run":  tooldef.DryRunProperty(),
					"clusters": tooldef.ClustersProperty("Target clusters (all clusters if not specified)"),
				},
				"required": []string{"path"},
			},
			Handler: d.handleKustomizeDelete,
		},
	}
}
