package handlers

import (
	"fmt"

	"k8s.io/client-go/kubernetes"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// ResolveClusterClient extracts the "cluster" argument, extracts and
// validates the "namespace" argument, and resolves a client for that
// cluster — the same three steps every tool handler that lists a single
// namespaced/cluster-wide resource type starts with. Callers that get a
// non-empty errMsg should return it as-is. This mirrors the
// ListEventsForCluster helper pattern for the same reason: the call sites
// are leaf domain packages that intentionally do not import each other.
//
// Since issue #1609 the failure tuple also carries the classification of
// the underlying error, so callers that return errMsg as their message can
// forward errKind as their handler's third return value instead of
// collapsing back to "unknown". It is "" on success, matching
// ToolHandler's contract.
func (d *Deps) ResolveClusterClient(args map[string]interface{}) (client kubernetes.Interface, cluster, namespace, errMsg string, isErr bool, errKind metrics.ErrorKind) {
	cluster, _ = args["cluster"].(string)
	namespace, err := ExtractAndValidateNamespace(args)
	if err != nil {
		return nil, cluster, namespace, fmt.Sprintf("error: %v", err), true, metrics.ClassifyError(err)
	}

	client, err = d.GetClientForCluster(cluster)
	if err != nil {
		return nil, cluster, namespace, fmt.Sprintf("Failed to create client: %v", err), true, metrics.ClassifyError(err)
	}

	return client, cluster, namespace, "", false, ""
}
