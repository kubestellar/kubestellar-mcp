package rbac

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/clientcmd"
)

// toolAuditKubeconfig implements the "audit_kubeconfig" MCP tool. It walks
// every context in the active kubeconfig, probes reachability with a
// lightweight discovery call, and reports accessible/inaccessible clusters
// plus consolidation and cleanup suggestions for duplicates and orphans.
func toolAuditKubeconfig(ctx context.Context, d *handlers.Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind) {
	timeoutSeconds := 5
	if v, ok := args["timeout_seconds"].(float64); ok {
		timeoutSeconds = int(v)
	}

	// Load kubeconfig
	loadingRules := clientcmd.NewDefaultClientConfigLoadingRules()
	if d.Kubeconfig != "" {
		loadingRules.ExplicitPath = d.Kubeconfig
	}

	config, err := loadingRules.Load()
	if err != nil {
		return fmt.Sprintf("Failed to load kubeconfig: %v", err), true, ""
	}

	if len(config.Contexts) == 0 {
		return "No contexts found in kubeconfig", false, ""
	}

	type clusterResult struct {
		Context    string
		Cluster    string
		Server     string
		User       string
		Accessible bool
		Error      string
		IsCurrent  bool
		ServerInfo string
	}

	results := make([]clusterResult, 0, len(config.Contexts))

	for contextName, contextInfo := range config.Contexts {
		result := clusterResult{
			Context:   contextName,
			Cluster:   contextInfo.Cluster,
			User:      contextInfo.AuthInfo,
			IsCurrent: contextName == config.CurrentContext,
		}

		// Get cluster info
		if clusterInfo, ok := config.Clusters[contextInfo.Cluster]; ok {
			result.Server = clusterInfo.Server
		}

		// Try to connect with timeout. Go through the shared handlers.Deps
		// seam (same as every other RBAC/workloads/drift handler) instead of
		// re-deriving a client config by hand: this keeps client
		// construction in one place and lets tests inject a fake
		// RESTConfigFactory instead of depending on real DNS resolution.
		restConfig, err := d.GetRESTConfigForCluster(contextName)
		if err != nil {
			result.Accessible = false
			result.Error = fmt.Sprintf("Config error: %v", err)
			results = append(results, result)
			continue
		}

		// Set timeout
		restConfig.Timeout = time.Duration(timeoutSeconds) * time.Second

		clientset, err := kubernetes.NewForConfig(restConfig)
		if err != nil {
			result.Accessible = false
			result.Error = fmt.Sprintf("Client error: %v", err)
			results = append(results, result)
			continue
		}

		// Try to get server version (lightweight API call)
		timeoutCtx, cancel := context.WithTimeout(ctx, time.Duration(timeoutSeconds)*time.Second)
		version, err := clientset.Discovery().ServerVersion()
		cancel()
		_ = timeoutCtx // avoid unused variable

		if err != nil {
			result.Accessible = false
			// Simplify common error messages. Classify on the *url.Error's
			// unwrapped cause, not err.Error() itself: discovery requests
			// carry a ?timeout=Ns query parameter (restConfig.Timeout
			// above), and net/http wraps transport failures in an
			// *url.Error whose text embeds the full URL, so matching on
			// the raw string would classify every transport error as a
			// timeout via the URL's query parameter.
			classified := err
			var urlErr *url.Error
			if errors.As(err, &urlErr) && urlErr.Err != nil {
				classified = urlErr.Err
			}
			errStr := classified.Error()
			switch {
			case strings.Contains(errStr, "certificate"):
				result.Error = "Certificate error (expired or invalid)"
			case strings.Contains(errStr, "connection refused"):
				result.Error = "Connection refused (cluster may be down)"
			case strings.Contains(errStr, "no such host"):
				result.Error = "DNS resolution failed (host not found)"
			case strings.Contains(errStr, "timeout") || strings.Contains(errStr, "deadline exceeded"):
				result.Error = "Connection timeout"
			// apimachinery's canonical 401 text (NewGenericServerResponse,
			// StatusUnauthorized) asks for credentials rather than saying
			// "unauthorized", so match it alongside the bare word.
			case strings.Contains(errStr, "unauthorized"), strings.Contains(errStr, "Unauthorized"),
				strings.Contains(errStr, "asked for the client to provide credentials"):
				result.Error = "Unauthorized (credentials may be expired)"
			case strings.Contains(errStr, "forbidden"), strings.Contains(errStr, "Forbidden"):
				result.Error = "Forbidden (insufficient permissions)"
			default:
				result.Error = err.Error()
			}
		} else {
			result.Accessible = true
			result.ServerInfo = fmt.Sprintf("v%s", version.GitVersion)
		}

		results = append(results, result)
	}

	// Build report
	var sb strings.Builder
	sb.WriteString("# Kubeconfig Cluster Audit\n\n")

	// Summary
	accessible := 0
	inaccessible := 0
	for _, r := range results {
		if r.Accessible {
			accessible++
		} else {
			inaccessible++
		}
	}

	_, _ = fmt.Fprintf(&sb, "**Total contexts:** %d\n", len(results))
	_, _ = fmt.Fprintf(&sb, "**Accessible:** %d\n", accessible)
	_, _ = fmt.Fprintf(&sb, "**Inaccessible:** %d\n\n", inaccessible)

	// Accessible clusters
	if accessible > 0 {
		sb.WriteString("## Accessible Clusters\n\n")
		for _, r := range results {
			if r.Accessible {
				current := ""
				if r.IsCurrent {
					current = " **(current)**"
				}
				_, _ = fmt.Fprintf(&sb, "- **%s**%s\n", r.Context, current)
				_, _ = fmt.Fprintf(&sb, "  - Server: %s\n", r.Server)
				_, _ = fmt.Fprintf(&sb, "  - Version: %s\n", r.ServerInfo)
			}
		}
		sb.WriteString("\n")
	}

	// Inaccessible clusters
	if inaccessible > 0 {
		sb.WriteString("## Inaccessible Clusters\n\n")
		for _, r := range results {
			if !r.Accessible {
				current := ""
				if r.IsCurrent {
					current = " **(current)**"
				}
				_, _ = fmt.Fprintf(&sb, "- **%s**%s\n", r.Context, current)
				_, _ = fmt.Fprintf(&sb, "  - Server: %s\n", r.Server)
				_, _ = fmt.Fprintf(&sb, "  - Error: %s\n", r.Error)
			}
		}
		sb.WriteString("\n")
	}

	// Find duplicate contexts (same server URL)
	serverToContexts := make(map[string][]string)
	for _, r := range results {
		if r.Server != "" {
			serverToContexts[r.Server] = append(serverToContexts[r.Server], r.Context)
		}
	}

	// Check for consolidation opportunities
	hasDuplicates := false
	for _, contexts := range serverToContexts {
		if len(contexts) > 1 {
			hasDuplicates = true
			break
		}
	}

	if hasDuplicates {
		sb.WriteString("## Consolidation Suggestions\n\n")
		sb.WriteString("The following contexts point to the same cluster and could be consolidated:\n\n")
		for server, contexts := range serverToContexts {
			if len(contexts) > 1 {
				_, _ = fmt.Fprintf(&sb, "**Server:** `%s`\n", server)
				sb.WriteString("- Contexts: ")
				for i, ctx := range contexts {
					if i > 0 {
						sb.WriteString(", ")
					}
					_, _ = fmt.Fprintf(&sb, "`%s`", ctx)
				}
				sb.WriteString("\n")
				_, _ = fmt.Fprintf(&sb, "- Consider keeping one and removing %d duplicate(s)\n\n", len(contexts)-1)
			}
		}
	}

	// Cleanup recommendations for inaccessible clusters
	if inaccessible > 0 {
		sb.WriteString("## Delete Inaccessible Contexts\n\n")
		sb.WriteString("These contexts are unreachable and should be removed:\n\n")
		sb.WriteString("```bash\n")
		for _, r := range results {
			if !r.Accessible {
				_, _ = fmt.Fprintf(&sb, "kubectl config delete-context %s\n", r.Context)
			}
		}
		sb.WriteString("```\n\n")

		// Collect unique clusters and users from inaccessible contexts
		clustersToDelete := make(map[string]bool)
		usersToDelete := make(map[string]bool)
		for _, r := range results {
			if !r.Accessible {
				clustersToDelete[r.Cluster] = true
				usersToDelete[r.User] = true
			}
		}

		// Check if clusters/users are used by accessible contexts
		for _, r := range results {
			if r.Accessible {
				delete(clustersToDelete, r.Cluster)
				delete(usersToDelete, r.User)
			}
		}

		if len(clustersToDelete) > 0 || len(usersToDelete) > 0 {
			sb.WriteString("Also remove orphaned clusters and users:\n")
			sb.WriteString("```bash\n")
			for cluster := range clustersToDelete {
				_, _ = fmt.Fprintf(&sb, "kubectl config delete-cluster %s\n", cluster)
			}
			for user := range usersToDelete {
				_, _ = fmt.Fprintf(&sb, "kubectl config delete-user %s\n", user)
			}
			sb.WriteString("```\n")
		}
	}

	// Summary
	if inaccessible == 0 && !hasDuplicates {
		sb.WriteString("## All Good!\n\n")
		sb.WriteString("All clusters are accessible and no duplicates found.\n")
	}

	return sb.String(), false, ""
}
