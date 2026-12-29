// Package policy provides the kubestellar-ops OPA Gatekeeper ownership
// policy MCP tool handlers (check_gatekeeper, get_ownership_policy_status,
// list_ownership_violations, install_ownership_policy,
// set_ownership_policy_mode, uninstall_ownership_policy). It was extracted
// from the flat pkg/mcp/server package as part of kubestellar-mcp#1027
// (per-domain sub-package decomposition), mirroring the pattern established
// for pkg/deploy/mcp in #983. It depends only on the leaf
// pkg/mcp/server/handlers package, never on pkg/mcp/server itself.
package policy

import (
	"context"
	"fmt"
	"strings"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime/schema"
)

// Constants for the OPA Gatekeeper ownership-labels policy. These moved here
// from tools_rbac_audit.go, where they had been misplaced (kubestellar-mcp#1027).
const (
	gatekeeperNamespace          = "gatekeeper-system"
	ownershipTemplateName        = "k8srequiredlabels"
	ownershipConstraintName      = "require-ownership-labels"
	constraintTemplateAPIVersion = "templates.gatekeeper.sh/v1"
	constraintAPIVersion         = "constraints.gatekeeper.sh/v1beta1"
)

// The two GVRs every ownership-policy tool reads and writes. Before
// #1836 these were hand-copied literal blocks at nine sites across the
// package (gatekeeper.go, lifecycle.go, status.go), each below jscpd's
// per-clone threshold, so nothing caught a copy that drifted from the
// API-version constants above. scripts/check_gvr_triplets.py now fails
// any second hand-built copy of the same triple; the constants are the
// one place the triple lives.
var (
	constraintTemplateGVR = schema.GroupVersionResource{
		Group:    "templates.gatekeeper.sh",
		Version:  "v1",
		Resource: "constrainttemplates",
	}
	constraintGVR = schema.GroupVersionResource{
		Group:    "constraints.gatekeeper.sh",
		Version:  "v1beta1",
		Resource: "k8srequiredlabels",
	}
)

func toolCheckGatekeeper(ctx context.Context, d *handlers.Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind) {
	cluster, _ := args["cluster"].(string)

	client, err := d.GetClientForCluster(cluster)
	if err != nil {
		return fmt.Sprintf("Failed to create client: %v", err), true, metrics.ClassifyError(err)
	}

	var sb strings.Builder
	sb.WriteString("# OPA Gatekeeper Status\n\n")

	// Check if gatekeeper-system namespace exists
	_, err = client.CoreV1().Namespaces().Get(ctx, gatekeeperNamespace, metav1.GetOptions{})
	if err != nil {
		sb.WriteString("**Status:** Not Installed\n\n")
		sb.WriteString("Gatekeeper namespace `gatekeeper-system` not found.\n\n")
		sb.WriteString("## Installation\n\n")
		sb.WriteString("To install Gatekeeper:\n")
		sb.WriteString("```bash\n")
		sb.WriteString("kubectl apply -f https://raw.githubusercontent.com/open-policy-agent/gatekeeper/master/deploy/gatekeeper.yaml\n")
		sb.WriteString("```\n\n")
		sb.WriteString("Or on OpenShift, install the Gatekeeper Operator from OperatorHub.\n")
		return sb.String(), false, ""
	}

	// Check pods in gatekeeper-system
	pods, err := client.CoreV1().Pods(gatekeeperNamespace).List(ctx, metav1.ListOptions{})
	if err != nil {
		return fmt.Sprintf("Failed to list Gatekeeper pods: %v", err), true, metrics.ClassifyError(err)
	}

	runningPods := 0
	totalPods := len(pods.Items)
	var podStatuses []string

	for _, pod := range pods.Items {
		status := string(pod.Status.Phase)
		ready := 0
		total := len(pod.Status.ContainerStatuses)
		for _, cs := range pod.Status.ContainerStatuses {
			if cs.Ready {
				ready++
			}
		}
		if pod.Status.Phase == corev1.PodRunning && ready == total {
			runningPods++
		}
		podStatuses = append(podStatuses, fmt.Sprintf("- %s: %s (%d/%d ready)", pod.Name, status, ready, total))
	}

	if runningPods == totalPods && totalPods > 0 {
		sb.WriteString("**Status:** Installed and Healthy ✓\n\n")
	} else if totalPods > 0 {
		sb.WriteString("**Status:** Installed but Degraded ⚠\n\n")
	} else {
		sb.WriteString("**Status:** Namespace exists but no pods found\n\n")
	}

	_, _ = fmt.Fprintf(&sb, "**Pods:** %d/%d running\n\n", runningPods, totalPods)
	for _, status := range podStatuses {
		sb.WriteString(status + "\n")
	}

	// Check for ConstraintTemplates
	dynClient, err := d.GetDynamicClientForCluster(cluster)
	if err != nil {
		sb.WriteString("\nFailed to check ConstraintTemplates\n")
		return sb.String(), false, ""
	}


	templates, err := dynClient.Resource(constraintTemplateGVR).List(ctx, metav1.ListOptions{})
	if err != nil {
		sb.WriteString("\n**ConstraintTemplates:** Unable to list (may need permissions)\n")
	} else {
		_, _ = fmt.Fprintf(&sb, "\n**ConstraintTemplates:** %d installed\n", len(templates.Items))
		if len(templates.Items) > 0 {
			for _, t := range templates.Items {
				_, _ = fmt.Fprintf(&sb, "- %s\n", t.GetName())
			}
		}
	}

	// Check if ownership policy is installed
	_, err = dynClient.Resource(constraintTemplateGVR).Get(ctx, ownershipTemplateName, metav1.GetOptions{})
	if err == nil {
		_, _ = fmt.Fprintf(&sb, "\n**Ownership Policy:** Installed (template: %s)\n", ownershipTemplateName)
	} else {
		sb.WriteString("\n**Ownership Policy:** Not installed\n")
		sb.WriteString("Use `install_ownership_policy` to set up ownership label enforcement.\n")
	}

	return sb.String(), false, ""
}
