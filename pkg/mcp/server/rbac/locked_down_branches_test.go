package rbac

import (
	"errors"
	"strings"
	"testing"

	rbacv1 "k8s.io/api/rbac/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/kubernetes"
	k8sfake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

// -----------------------------------------------------------------------
// RBAC tools on a locked-down kubeconfig (kubestellar-mcp#1570):
// authorization rejections must read as permission findings with a named
// next diagnostic step, not as tool defects, and the subject analysis must
// not discard the half it already computed when only one of the two list
// reads is denied.
// -----------------------------------------------------------------------

// forbiddenListError builds the API-server 403 the locked-down cluster
// returns for exactly the read the analysis needs.
func forbiddenListError(resource string) error {
	return apierrors.NewForbidden(schema.GroupResource{Group: "rbac.authorization.k8s.io", Resource: resource}, "", errors.New("authorization denied"))
}

// TestToolCanISSARForbidden covers the SelfSubjectAccessReview rejection:
// the SSAR endpoint answers "what can I do" for the caller's own identity
// and is allowed on nearly every cluster, so its rejection is an
// authorization finding the message must name, with the next diagnostic
// step (the kubeconfig's user vs the server's authorization mode) - not a
// bare "Failed to check access" tool error (#1570).
func TestToolCanISSARForbidden(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("create", "selfsubjectaccessreviews",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("selfsubjectaccessreviews")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "can_i", map[string]interface{}{
		"verb":     "list",
		"resource": "pods",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true, got success: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Failed to check access") {
		t.Fatalf("expected the failure prefix, got: %s", text)
	}
	if !strings.Contains(text, "authorization finding, not a tool failure") {
		t.Fatalf("expected the authorization-finding sentence, got: %s", text)
	}
	if !strings.Contains(text, "authorization mode") {
		t.Fatalf("expected the authorization-mode diagnostic, got: %s", text)
	}
	if !strings.Contains(text, "kubectl auth can-i --list") {
		t.Fatalf("expected the next-step command, got: %s", text)
	}
}

// TestToolAnalyzeSubjectPermissionsCRBDeniedPartial covers the
// locked-down shape where the cluster-scoped read is denied while the
// namespaced read still works: the computed namespaced half must be
// returned with a named gap, not discarded (#1570).
func TestToolAnalyzeSubjectPermissionsCRBDeniedPartial(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset(
				&rbacv1.RoleBinding{
					ObjectMeta: metav1.ObjectMeta{Name: "alice-rb", Namespace: "app"},
					Subjects: []rbacv1.Subject{
						{Kind: "User", Name: "alice"},
					},
					RoleRef: rbacv1.RoleRef{Kind: "Role", Name: "app-role"},
				},
			)
			client.PrependReactor("list", "clusterrolebindings",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("clusterrolebindings")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "analyze_subject_permissions", map[string]interface{}{
		"subject_kind": "User",
		"subject_name": "alice",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected the partial result to succeed (IsError=false), got: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "RBAC Analysis for User: alice") {
		t.Fatalf("expected the analysis header to survive, got: %s", text)
	}
	if !strings.Contains(text, "Namespace app: app-role (Role)") {
		t.Fatalf("expected the namespaced half to be returned, got: %s", text)
	}
	if !strings.Contains(text, "Gap in this analysis: cluster-wide permissions could not be read") {
		t.Fatalf("expected the cluster-scoped gap to be named, got: %s", text)
	}
	if !strings.Contains(text, "not allowed to read the RBAC data") {
		t.Fatalf("expected the remediation hint, got: %s", text)
	}
	if strings.Contains(text, "No RBAC bindings found for this subject") {
		t.Fatalf("a denied read must not read as no bindings, got: %s", text)
	}
}

// TestToolAnalyzeSubjectPermissionsRBDeniedPartial covers the mirrored
// locked-down shape: the namespaced read denied while the cluster-scoped
// read works. The cluster-wide half must survive with a named gap.
func TestToolAnalyzeSubjectPermissionsRBDeniedPartial(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset(
				&rbacv1.ClusterRoleBinding{
					ObjectMeta: metav1.ObjectMeta{Name: "alice-binding"},
					Subjects: []rbacv1.Subject{
						{Kind: "User", Name: "alice"},
					},
					RoleRef: rbacv1.RoleRef{Kind: "ClusterRole", Name: "reader"},
				},
			)
			client.PrependReactor("list", "rolebindings",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("rolebindings")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "analyze_subject_permissions", map[string]interface{}{
		"subject_kind": "User",
		"subject_name": "alice",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected the partial result to succeed (IsError=false), got: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Cluster-wide permissions via ClusterRoleBindings") {
		t.Fatalf("expected the cluster-wide half to be returned, got: %s", text)
	}
	if !strings.Contains(text, "Gap in this analysis: namespace-scoped permissions could not be read") {
		t.Fatalf("expected the namespaced gap to be named, got: %s", text)
	}
	if strings.Contains(text, "No RBAC bindings found for this subject") {
		t.Fatalf("a denied read must not read as no bindings, got: %s", text)
	}
}

// TestToolAnalyzeSubjectPermissionsBothDenied covers the fully
// locked-down shape: both list reads denied. The response still names
// both gaps and the remediation hint, so the caller can tell "cannot read
// the bindings" from "the subject has no bindings" (#1570).
func TestToolAnalyzeSubjectPermissionsBothDenied(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("list", "clusterrolebindings",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("clusterrolebindings")
				})
			client.PrependReactor("list", "rolebindings",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("rolebindings")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "analyze_subject_permissions", map[string]interface{}{
		"subject_kind": "User",
		"subject_name": "alice",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected the named-gap result (IsError=false), got: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Gap in this analysis: cluster-wide permissions could not be read") ||
		!strings.Contains(text, "Gap in this analysis: namespace-scoped permissions could not be read") {
		t.Fatalf("expected both gaps to be named, got: %s", text)
	}
	if strings.Contains(text, "No RBAC bindings found for this subject") {
		t.Fatalf("a denied read must not read as no bindings, got: %s", text)
	}
}

// TestToolAnalyzeSubjectPermissionsNonAuthListErrorKeepsAbort pins the
// boundary of the partial-result rule: a non-authorization failure on
// either list read keeps the original fail-the-whole-analysis behavior,
// because a transport or server error says nothing about permissions and
// a half-result would be misleading (#1570).
func TestToolAnalyzeSubjectPermissionsNonAuthListErrorKeepsAbort(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("list", "clusterrolebindings",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, errors.New("connection refused")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "analyze_subject_permissions", map[string]interface{}{
		"subject_kind": "User",
		"subject_name": "alice",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for a non-authorization list failure, got: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Failed to list cluster role bindings") {
		t.Fatalf("expected the original failure prefix, got: %s", text)
	}
	if strings.Contains(text, "Gap in this analysis") {
		t.Fatalf("a non-authorization failure must not read as a permission gap, got: %s", text)
	}
}

// TestToolDescribeRoleForbidden covers the describe_role read on a
// locked-down kubeconfig: the raw error stays, and the remediation hint
// routes the caller to the credential rather than reading as a tool
// defect (#1570).
func TestToolDescribeRoleForbidden(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("get", "clusterroles",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("clusterroles")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "describe_role", map[string]interface{}{
		"name": "reader",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true, got success: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Failed to get cluster role") {
		t.Fatalf("expected the failure prefix, got: %s", text)
	}
	if !strings.Contains(text, "not allowed to read the RBAC data") {
		t.Fatalf("expected the remediation hint, got: %s", text)
	}
}

// TestToolDescribeNamespacedRoleForbidden covers the namespaced Role arm
// of describe_role with the same hint contract.
func TestToolDescribeNamespacedRoleForbidden(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("get", "roles",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, forbiddenListError("roles")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "describe_role", map[string]interface{}{
		"name":      "app-role",
		"namespace": "app",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true, got success: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Failed to get role") {
		t.Fatalf("expected the failure prefix, got: %s", text)
	}
	if !strings.Contains(text, "not allowed to read the RBAC data") {
		t.Fatalf("expected the remediation hint, got: %s", text)
	}
}
