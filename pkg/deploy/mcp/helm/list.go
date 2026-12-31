package helm

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
)

func (s *Server) handleHelmList(ctx context.Context, args json.RawMessage) (interface{}, error) {
	var params struct {
		Namespace string   `json:"namespace"`
		AllNs     bool     `json:"all_namespaces"`
		Filter    string   `json:"filter"`
		Clusters  []string `json:"clusters"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	// Validate user-supplied cluster names (#289).
	if err := validateHelmClusters(params.Clusters); err != nil {
		return nil, err
	}

	// Validate namespace to prevent flag injection (#344).
	if err := validateHelmIdentifier("namespace", params.Namespace); err != nil {
		return nil, err
	}

	// Validate namespace to prevent access to system namespaces (#377).
	if params.Namespace != "" {
		if err := nsval.ValidateNamespace(params.Namespace); err != nil {
			return nil, fmt.Errorf("invalid namespace: %w", err)
		}
	}

	// Validate filter to prevent flag injection (#344).
	if params.Filter != "" && strings.HasPrefix(params.Filter, "-") {
		return nil, fmt.Errorf("filter %q must not begin with '-' (possible flag injection)", params.Filter)
	}

	// Resolve target clusters, defaulting to discovery when the caller
	// passed none (the fan-out prologue every domain shares).
	targetClusters, err := fanout.ResolveTargets(params.Clusters, s.AsFanout())
	if err != nil {
		return nil, err
	}

	// The read-only list probe fans out under the shared bounded semaphore
	// (kubestellar-mcp#1892): a fleet-wide helm list previously scanned
	// clusters one at a time, scaling linearly with fleet size while every
	// executor-backed read scaled with ceil(n/20). helmList shells out to
	// the helm CLI per cluster and touches no shared state, so the per-task
	// func is concurrency-safe by construction; the map is assembled after
	// the walk from the position-keyed results, keeping the serial
	// iteration's skip-empty-clusters shape.
	perCluster := fanout.RunClusterTasksIndexed(targetClusters, func(cluster string, _ int) []HelmReleaseInfo {
		return s.helmList(ctx, cluster, params.Namespace, params.AllNs, params.Filter)
	})
	allReleases := make(map[string][]HelmReleaseInfo)
	for i, cluster := range targetClusters {
		if len(perCluster[i]) > 0 {
			allReleases[cluster] = perCluster[i]
		}
	}

	totalReleases := 0
	for _, releases := range allReleases {
		totalReleases += len(releases)
	}

	return map[string]interface{}{
		"clusters":      targetClusters,
		"releases":      allReleases,
		"totalReleases": totalReleases,
	}, nil
}

// helmList runs helm list for a single cluster
func (s *Server) helmList(ctx context.Context, cluster, namespace string, allNs bool, filter string) []HelmReleaseInfo {
	cmdArgs := []string{"list", "--kube-context", cluster, "-o", "json"}

	if allNs {
		cmdArgs = append(cmdArgs, "--all-namespaces")
	} else if namespace != "" {
		cmdArgs = append(cmdArgs, "--namespace", namespace)
	}

	if filter != "" {
		cmdArgs = append(cmdArgs, "--filter", filter)
	}

	stdout, _, err := execHelm(ctx, nil, cluster, false, cmdArgs...)
	if err != nil {
		return nil
	}

	var releases []HelmReleaseInfo
	if err := json.Unmarshal(stdout.Bytes(), &releases); err != nil {
		return nil
	}
	return releases
}

// helmReleaseExists checks if a release exists in a cluster
func (s *Server) helmReleaseExists(ctx context.Context, cluster, releaseName, namespace string) bool {
	cmdArgs := []string{"status", releaseName,
		"--namespace", namespace,
		"--kube-context", cluster,
	}

	_, _, err := execHelm(ctx, nil, cluster, false, cmdArgs...)
	return err == nil
}
