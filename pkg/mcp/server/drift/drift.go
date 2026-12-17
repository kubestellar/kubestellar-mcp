// Package drift provides the kubestellar-ops detect_drift MCP tool handler,
// which compares Git-hosted manifests against live cluster state. It was
// extracted from the flat pkg/mcp/server package as part of
// kubestellar-mcp#1027 (per-domain sub-package decomposition), mirroring the
// pattern established for pkg/deploy/mcp in #983. It depends only on the
// leaf pkg/mcp/server/handlers package, never on pkg/mcp/server itself.
package drift

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

func toolDetectDrift(ctx context.Context, d *handlers.Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind) {
	repoURL, _ := args["repo_url"].(string)
	path, _ := args["path"].(string)
	branch, _ := args["branch"].(string)
	cluster, _ := args["cluster"].(string)

	namespace, err := handlers.ExtractAndValidateNamespace(args)
	if err != nil {
		return fmt.Sprintf("Invalid namespace: %v", err), true, metrics.ClassifyError(err)
	}

	if repoURL == "" {
		return "repo_url is required", true, ""
	}

	// Get REST config for the cluster
	restConfig, err := d.GetRESTConfigForCluster(cluster)
	if err != nil {
		return fmt.Sprintf("Failed to create client config: %v", err), true, metrics.ClassifyError(err)
	}

	// Determine cluster name for output. A caller that omits "cluster"
	// runs against the kubeconfig's current context; the tool response
	// keeps the display sentinel, while the metrics attribution below
	// resolves the real current-context name so the observation can land
	// on that cluster's own series (a registered kubeconfig context)
	// instead of permanently on the fixed cluster="other" label the
	// "current-context" sentinel maps to (kubestellar-mcp#1702).
	clusterName := cluster
	if clusterName == "" {
		clusterName = "current-context"
	}

	// metricsClusterName is the name handed to the drift detector (whose
	// DetectDrift passes it to metrics.RecordGitOpsDrift, where the
	// #1634 recording boundary bounds it against the registered
	// discovered set). It is the caller-supplied name when there was
	// one, else the resolved current-context name: the display sentinel
	// must not reach the recorder, because no kubeconfig context is ever
	// named "current-context", so it can never be in the registered set
	// and every current-context observation would collapse onto
	// cluster="other". A resolution failure hands the recorder "" (the
	// boundary normalizes that to "none") rather than the sentinel.
	metricsClusterName := cluster
	if metricsClusterName == "" {
		metricsClusterName = d.ResolveCurrentContextName()
	}

	// Read manifests from git
	reader := d.NewManifestReader()
	defer reader.Cleanup()

	source := gitops.ManifestSource{
		Repo:   repoURL,
		Path:   path,
		Branch: branch,
	}

	manifests, err := reader.ReadFromGit(ctx, source)
	if err != nil {
		return fmt.Sprintf("Failed to read manifests from git: %v", err), true, metrics.ClassifyError(err)
	}

	if len(manifests) == 0 {
		return fmt.Sprintf("No manifests found in %s (path: %s)", repoURL, path), false, ""
	}

	// Create drift detector
	detector, err := d.NewDriftDetector(restConfig)
	if err != nil {
		return fmt.Sprintf("Failed to create drift detector: %v", err), true, metrics.ClassifyError(err)
	}

	// Filter manifests by namespace if specified
	if namespace != "" {
		var filtered []gitops.Manifest
		for _, m := range manifests {
			if m.GetNamespace() == namespace || detector.IsManifestClusterScoped(m) {
				filtered = append(filtered, m)
			}
		}
		manifests = filtered
	}

	// Detect drift
	// metricsClusterName (not the display sentinel) is what reaches the
	// detector and through it metrics.RecordGitOpsDrift; see the
	// metricsClusterName block above.
	drifts, err := detector.DetectDrift(ctx, manifests, metricsClusterName)
	if err != nil {
		return fmt.Sprintf("Failed to detect drift: %v", err), true, metrics.ClassifyError(err)
	}

	// Build response
	var sb strings.Builder
	sb.WriteString("# GitOps Drift Detection\n\n")
	_, _ = fmt.Fprintf(&sb, "**Repository:** %s\n", repoURL)
	if path != "" {
		_, _ = fmt.Fprintf(&sb, "**Path:** %s\n", path)
	}
	if branch != "" {
		_, _ = fmt.Fprintf(&sb, "**Branch:** %s\n", branch)
	}
	_, _ = fmt.Fprintf(&sb, "**Cluster:** %s\n", clusterName)
	_, _ = fmt.Fprintf(&sb, "**Manifests Found:** %d\n\n", len(manifests))

	if len(drifts) == 0 {
		sb.WriteString("✅ **No drift detected** - cluster state matches Git manifests\n")

		// Also return JSON for programmatic parsing
		result := map[string]interface{}{
			"drifted":   false,
			"resources": []interface{}{},
			"summary": map[string]interface{}{
				"total":    len(manifests),
				"synced":   len(manifests),
				"drifted":  0,
				"missing":  0,
				"modified": 0,
				"error":    0,
			},
		}
		jsonBytes, _ := json.MarshalIndent(result, "", "  ")
		sb.WriteString("\n```json\n")
		sb.WriteString(string(jsonBytes))
		sb.WriteString("\n```\n")

		return sb.String(), false, ""
	}

	// Count by drift type. error counts resources whose check could not be
	// completed (API error, RBAC denial) - unknown state, not drift - so it
	// is surfaced as its own summary line instead of being counted as
	// missing (kubestellar-mcp#1490).
	missing := 0
	modified := 0
	checkErrors := 0
	for _, d := range drifts {
		switch d.DriftType {
		case gitops.DriftTypeMissing:
			missing++
		case gitops.DriftTypeModified:
			modified++
		case gitops.DriftTypeError:
			checkErrors++
		}
	}

	_, _ = fmt.Fprintf(&sb, "⚠️ **Drift detected**: %d resource(s) out of sync\n\n", len(drifts))
	sb.WriteString("## Summary\n\n")
	_, _ = fmt.Fprintf(&sb, "- Missing from cluster: %d\n", missing)
	_, _ = fmt.Fprintf(&sb, "- Modified in cluster: %d\n", modified)
	_, _ = fmt.Fprintf(&sb, "- Check errors (state unknown, not drift): %d\n", checkErrors)
	sb.WriteString("\n## Details\n\n")

	// Build JSON resources array
	resources := make([]map[string]interface{}, 0, len(drifts))

	for _, d := range drifts {
		icon := "📝"
		if d.DriftType == gitops.DriftTypeMissing {
			icon = "❌"
		}
		if d.DriftType == gitops.DriftTypeError {
			// Unknown state, not drift: a distinct icon so a check that
			// could not be completed (kubestellar-mcp#1490) reads
			// differently from both real drift kinds in the details list.
			icon = "⚠️"
		}

		_, _ = fmt.Fprintf(&sb, "### %s %s/%s\n", icon, d.Kind, d.Name)
		if d.Namespace != "" {
			_, _ = fmt.Fprintf(&sb, "**Namespace:** %s\n", d.Namespace)
		}
		_, _ = fmt.Fprintf(&sb, "**Type:** %s\n", d.DriftType)

		if len(d.Differences) > 0 {
			sb.WriteString("**Differences:**\n")
			for _, diff := range d.Differences {
				_, _ = fmt.Fprintf(&sb, "- %s\n", diff)
			}
		}
		sb.WriteString("\n")

		// Build resource for JSON output
		resource := map[string]interface{}{
			"kind":      d.Kind,
			"name":      d.Name,
			"namespace": d.Namespace,
			"driftType": string(d.DriftType),
		}
		if len(d.Differences) > 0 {
			resource["field"] = d.Differences[0]
			resource["differences"] = d.Differences
		}
		if d.GitValue != nil {
			resource["gitValue"] = fmt.Sprintf("%v", d.GitValue)
		}
		if d.ClusterValue != nil {
			resource["clusterValue"] = fmt.Sprintf("%v", d.ClusterValue)
		}
		resources = append(resources, resource)
	}

	// Add JSON for programmatic parsing
	result := map[string]interface{}{
		"drifted":   true,
		"resources": resources,
		"summary": map[string]interface{}{
			"total":    len(manifests),
			"synced":   len(manifests) - len(drifts),
			"drifted":  len(drifts),
			"missing":  missing,
			"modified": modified,
			"error":    checkErrors,
		},
	}
	jsonBytes, _ := json.MarshalIndent(result, "", "  ")
	sb.WriteString("\n```json\n")
	sb.WriteString(string(jsonBytes))
	sb.WriteString("\n```\n")

	return sb.String(), false, ""
}
