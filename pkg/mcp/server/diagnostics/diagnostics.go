// Package diagnostics provides the kubestellar-ops cluster-diagnostics MCP
// tool handlers (find_pod_issues, find_deployment_issues,
// check_resource_limits, check_security_issues, analyze_namespace,
// get_warning_events). It was extracted from the flat pkg/mcp/server
// package as part of kubestellar-mcp#1027 (per-domain sub-package
// decomposition), mirroring the pattern established for pkg/deploy/mcp in
// #983. It depends only on the leaf pkg/mcp/server/handlers package, never
// on pkg/mcp/server itself.
//
// These handlers used to be registered from
// pkg/mcp/server/tools_workloads_registry.go's init(), an unadvertised
// cross-domain edge where the workloads registry owned diagnostics tools.
// This package's own Register function closes that edge: pkg/mcp/server
// calls diagnostics.Register(toolRegistry) directly, immediately after
// workloads.Register(toolRegistry), so tools/list ordering is unchanged.
package diagnostics

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// listPodsForCluster builds a client for cluster, lists pods (namespace-scoped
// if namespace is non-empty, otherwise cluster-wide), and formats a single
// "error: true" tuple shared by every diagnostics tool that starts by
// listing pods. Callers that get a non-empty errMsg should return it as-is.
func listPodsForCluster(ctx context.Context, d *handlers.Deps, cluster, namespace string) (pods *corev1.PodList, errMsg string, isErr bool, errKind metrics.ErrorKind) {
	client, err := d.GetClientForCluster(cluster)
	if err != nil {
		return nil, fmt.Sprintf("Failed to create client: %v", err), true, metrics.ClassifyError(err)
	}

	if namespace == "" {
		pods, err = client.CoreV1().Pods("").List(ctx, metav1.ListOptions{})
	} else {
		pods, err = client.CoreV1().Pods(namespace).List(ctx, metav1.ListOptions{})
	}
	if err != nil {
		return nil, fmt.Sprintf("Failed to list pods: %v", err), true, metrics.ClassifyError(err)
	}

	return pods, "", false, ""
}

// listPodsForClusterArgs extracts and validates cluster/namespace from raw tool
// args, then delegates to listPodsForCluster. Validation failures use the same
// "error: ..." format as the inline handlers did.
func listPodsForClusterArgs(ctx context.Context, d *handlers.Deps, args map[string]interface{}) (pods *corev1.PodList, errMsg string, isErr bool, errKind metrics.ErrorKind) {
	cluster, _ := args["cluster"].(string)
	namespace, err := handlers.ExtractAndValidateNamespace(args)
	if err != nil {
		return nil, fmt.Sprintf("error: %v", err), true, metrics.ClassifyError(err)
	}
	return listPodsForCluster(ctx, d, cluster, namespace)
}

func toolGetWarningEvents(ctx context.Context, d *handlers.Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind) {
	cluster, _ := args["cluster"].(string)
	namespace, err := handlers.ExtractAndValidateNamespace(args)
	if err != nil {
		return fmt.Sprintf("error: %v", err), true, metrics.ClassifyError(err)
	}
	involvedObject, _ := args["involved_object"].(string)
	limit := int64(50)
	if v, ok := args["limit"].(float64); ok {
		limit = int64(v)
	}

	listOpts := metav1.ListOptions{
		FieldSelector: "type=Warning",
		Limit:         limit,
	}

	events, errMsg, isErr, errKind := d.ListEventsForCluster(ctx, cluster, namespace, listOpts)
	if isErr {
		return errMsg, true, errKind
	}

	var sb strings.Builder
	count := 0

	for _, event := range events.Items {
		// Filter by involved object if specified
		if involvedObject != "" && event.InvolvedObject.Name != involvedObject {
			continue
		}

		count++
		age := ""
		if event.LastTimestamp.Time.IsZero() {
			age = "unknown"
		} else {
			age = formatAge(event.LastTimestamp.Time)
		}

		_, _ = fmt.Fprintf(&sb, "⚠️  [%s] %s/%s\n", age, event.InvolvedObject.Kind, event.InvolvedObject.Name)
		_, _ = fmt.Fprintf(&sb, "   %s: %s\n", event.Reason, event.Message)
		if event.Count > 1 {
			_, _ = fmt.Fprintf(&sb, "   (occurred %d times)\n", event.Count)
		}
		sb.WriteString("\n")
	}

	if count == 0 {
		return "✅ No warning events found", false, ""
	}

	header := fmt.Sprintf("Found %d warning events:\n\n", count)
	return header + sb.String(), false, ""
}

func formatAge(t time.Time) string {
	d := time.Since(t)
	if d < time.Minute {
		return fmt.Sprintf("%ds", int(d.Seconds()))
	}
	if d < time.Hour {
		return fmt.Sprintf("%dm", int(d.Minutes()))
	}
	if d < 24*time.Hour {
		return fmt.Sprintf("%dh", int(d.Hours()))
	}
	return fmt.Sprintf("%dd", int(d.Hours()/24))
}
