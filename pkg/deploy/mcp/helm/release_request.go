package helm

import (
	"context"
	"errors"
	"fmt"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
)

// errExecFanoutFailed is the sentinel passed to metrics.RecordExecFanout for
// a per-cluster HelmResult with Status="failed". RecordExecFanout only
// branches on nil vs non-nil (the status label is "success"/"error"), so a
// fixed sentinel keeps the outcome mapping honest without inventing an
// error that carries message text the caller already put in HelmResult.
var errExecFanoutFailed = errors.New("helm fan-out: per-cluster result status is failed")

// prepareHelmReleaseRequest validates the release_name/namespace/clusters
// arguments and resolves the target clusters for an operation that acts on
// an existing release (helm_rollback, helm_uninstall). When the caller does
// not specify clusters explicitly, it falls back to discovering the clusters
// where the release actually exists. This is shared because both handlers
// need identical validation and the same "find where this release lives"
// fallback; see #1317.
func (s *Server) prepareHelmReleaseRequest(ctx context.Context, releaseName, namespace string, clusters []string) (string, []string, error) {
	if releaseName == "" {
		return "", nil, fmt.Errorf("release_name is required")
	}

	if namespace == "" {
		namespace = "default"
	}

	// Validate namespace to prevent access to system namespaces (#377).
	if err := nsval.ValidateNamespace(namespace); err != nil {
		return "", nil, fmt.Errorf("invalid namespace: %w", err)
	}

	// Validate identifiers against Kubernetes naming rules to prevent flag injection (#269).
	if err := validateHelmIdentifier("release_name", releaseName); err != nil {
		return "", nil, err
	}
	if err := validateHelmIdentifier("namespace", namespace); err != nil {
		return "", nil, err
	}

	// Validate user-supplied cluster names (#289).
	if err := validateHelmClusters(clusters); err != nil {
		return "", nil, err
	}

	// Resolve target clusters. This is not the plain discovery-default
	// prologue the other fan-out sites share (that one is
	// fanout.ResolveTargets): the release-aware tools default to the
	// clusters where the release actually exists, so discovery is only the
	// candidate set the existence check filters.
	targetClusters := clusters
	if len(targetClusters) == 0 {
		discovered, err := s.Access.DiscoverClusters()
		if err != nil {
			return "", nil, err
		}
		// The existence scan is a read-only helm status probe per
		// discovered cluster; it fans out under the shared bounded
		// semaphore (kubestellar-mcp#1892) instead of the serial scan the
		// release-aware fallback previously ran, and the surviving names
		// keep discovery order through the position-keyed collection.
		exists := fanout.RunClusterTasksIndexed(discovered, func(c multicluster.ClusterInfo, _ int) bool {
			return s.helmReleaseExists(ctx, c.Name, releaseName, namespace)
		})
		for i, c := range discovered {
			if exists[i] {
				targetClusters = append(targetClusters, c.Name)
			}
		}
	}

	if len(targetClusters) == 0 {
		return "", nil, fmt.Errorf("release %s not found in any cluster", releaseName)
	}

	return namespace, targetClusters, nil
}

// aggregateHelmResults builds the standard helm tool-handler response: the
// resolved target clusters, how many of results succeeded (per
// successStatuses), and the raw per-cluster results. Shared by
// handleHelmInstall, handleHelmRollback, and handleHelmUninstall, which only
// differ in which HelmResult.Status values count as a success; see #1317.
//
// It is also the single recording point for the helm domain's per-cluster
// metrics (kubestellar-mcp#1397): these handlers report per-cluster failures
// inside a successful tool response (Status="failed" is a result, not a Go
// error), so without metrics.RecordExecFanout a fully-failing fan-out still
// records mcpserver_tool_calls_total{status="success"} for the overall call
// and the failure is invisible on /metrics. cluster is bounded by
// validateHelmClusters, which every handler runs before fan-out.
func aggregateHelmResults(targetClusters []string, results []HelmResult, dryRun bool, successStatuses ...string) map[string]interface{} {
	success := make(map[string]bool, len(successStatuses))
	for _, st := range successStatuses {
		success[st] = true
	}

	successCount := 0
	for _, r := range results {
		if success[r.Status] {
			successCount++
		}
		var failed error
		if r.Status == "failed" {
			failed = errExecFanoutFailed
		}
		metrics.RecordExecFanout(metrics.ExecFanoutHelm, r.Cluster, failed)
	}

	return map[string]interface{}{
		"targetClusters": targetClusters,
		"successCount":   successCount,
		"totalClusters":  len(targetClusters),
		"results":        results,
		"dryRun":         dryRun,
	}
}
