package rbac

import (
	"errors"
	"strings"
	"testing"
	"time"

	rbacv1 "k8s.io/api/rbac/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	k8sfake "k8s.io/client-go/kubernetes/fake"
)

// The 8 arms below are missed by both the unit suite and the envtest
// integration suite (kubestellar/kubestellar-mcp#1393): the integration
// suite only seeds non-empty objects and its RBAC bypass excludes the
// validation guards, and the existing branch files cover the error arms
// of the same tools but not the empty-list / validation / render arms.
//
//   toolGetClusterRoles         (line 88):  empty list "No cluster roles found"
//   toolGetRoleBindings         (line 114): empty list "No role bindings found"
//   toolGetClusterRoleBindings  (line 161): empty list "No cluster role bindings found"
//   toolAnalyzeSubjectPermissions (line 254): reserved-namespace validation error
//   toolDescribeRole            (line 350): reserved-namespace validation error
//   toolDescribeRole            (line 359): client-construction failure
//   toolDescribeRole            (line 408): empty APIGroup rendered as "core"
//   toolDescribeRole            (line 417): ResourceNames rendered in the table
//
// The empty-list arms pin user-facing copy (the same rationale as the
// workloads package's "No nodes found" pins); the validation arms are the
// same guard pattern the sibling *_branches_test.go files already pin for
// their tools.

// -----------------------------------------------------------------------
// Empty-list arms
// -----------------------------------------------------------------------

func TestToolGetClusterRolesEmptyList(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}

	result, rpcErr := callTool(t, server, "get_cluster_roles", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success on empty cluster, got error: %s", result.Content[0].Text)
	}
	if result.Content[0].Text != "No cluster roles found" {
		t.Fatalf("expected exact 'No cluster roles found' copy, got: %s", result.Content[0].Text)
	}
}

func TestToolGetRoleBindingsEmptyList(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}

	result, rpcErr := callTool(t, server, "get_role_bindings", map[string]interface{}{"namespace": "apps"})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success on empty cluster, got error: %s", result.Content[0].Text)
	}
	if result.Content[0].Text != "No role bindings found" {
		t.Fatalf("expected exact 'No role bindings found' copy, got: %s", result.Content[0].Text)
	}
}

func TestToolGetClusterRoleBindingsEmptyList(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}

	result, rpcErr := callTool(t, server, "get_cluster_role_bindings", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success on empty cluster, got error: %s", result.Content[0].Text)
	}
	if result.Content[0].Text != "No cluster role bindings found" {
		t.Fatalf("expected exact 'No cluster role bindings found' copy, got: %s", result.Content[0].Text)
	}
}

// -----------------------------------------------------------------------
// Namespace-validation arms (reserved system namespace)
// -----------------------------------------------------------------------

// TestToolAnalyzeSubjectPermissionsReservedNamespace covers the
// namespace-validation error arm: a reserved system namespace must be
// rejected with the "error:" prefix before any client is constructed.
func TestToolAnalyzeSubjectPermissionsReservedNamespace(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			t.Fatalf("clientFactory must not be called when namespace validation fails")
			return nil, nil
		},
	}

	result, rpcErr := callTool(t, server, "analyze_subject_permissions", map[string]interface{}{
		"subject_kind": "User",
		"subject_name": "alice",
		"namespace":    "kube-system",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for reserved namespace, got success: %s", result.Content[0].Text)
	}
	if !strings.HasPrefix(result.Content[0].Text, "error:") {
		t.Fatalf("expected 'error:' prefix, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "kube-system") {
		t.Fatalf("expected the rejected namespace named in the error, got: %s", result.Content[0].Text)
	}
}

// TestToolDescribeRoleReservedNamespace covers the namespace-validation
// error arm: a reserved system namespace must be rejected with the
// "error:" prefix before any client is constructed.
func TestToolDescribeRoleReservedNamespace(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			t.Fatalf("clientFactory must not be called when namespace validation fails")
			return nil, nil
		},
	}

	result, rpcErr := callTool(t, server, "describe_role", map[string]interface{}{
		"name":      "pod-reader",
		"namespace": "kube-system",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for reserved namespace, got success: %s", result.Content[0].Text)
	}
	if !strings.HasPrefix(result.Content[0].Text, "error:") {
		t.Fatalf("expected 'error:' prefix, got: %s", result.Content[0].Text)
	}
}

// -----------------------------------------------------------------------
// toolDescribeRole client-construction failure
// -----------------------------------------------------------------------

// TestToolDescribeRoleClientFactoryError covers the "Failed to create
// client" arm: the factory error must surface with IsError=true rather
// than a nil-client panic.
func TestToolDescribeRoleClientFactoryError(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return nil, errors.New("kubeconfig missing")
		},
	}

	result, rpcErr := callTool(t, server, "describe_role", map[string]interface{}{
		"name": "pod-reader",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true when client factory fails, got success: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to create client") {
		t.Fatalf("expected 'Failed to create client' in output, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "kubeconfig missing") {
		t.Fatalf("expected wrapped error text, got: %s", result.Content[0].Text)
	}
}

// -----------------------------------------------------------------------
// toolDescribeRole rules-table rendering
// -----------------------------------------------------------------------

// TestToolDescribeRoleClusterRoleRulesRendering covers the two render
// arms of the ClusterRole rules table: an empty APIGroup entry is
// displayed as "core", and non-empty ResourceNames are rendered as a
// "Resource Names:" row.
func TestToolDescribeRoleClusterRoleRulesRendering(t *testing.T) {
	now := metav1.NewTime(time.Date(2024, time.March, 15, 10, 0, 0, 0, time.UTC))
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(
				&rbacv1.ClusterRole{
					ObjectMeta: metav1.ObjectMeta{
						Name:              "secret-reader",
						CreationTimestamp: now,
					},
					Rules: []rbacv1.PolicyRule{
						{
							// Empty APIGroup must render as "core"; named
							// resources with ResourceNames must render the
							// "Resource Names:" row.
							APIGroups:     []string{""},
							Resources:     []string{"secrets", "configmaps"},
							ResourceNames: []string{"db-password", "cluster-ca"},
							Verbs:         []string{"get"},
						},
					},
				},
			), nil
		},
	}

	result, rpcErr := callTool(t, server, "describe_role", map[string]interface{}{
		"name": "secret-reader",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success, got error: %s", result.Content[0].Text)
	}

	text := result.Content[0].Text
	if !strings.Contains(text, "ClusterRole: secret-reader") {
		t.Fatalf("expected 'ClusterRole: secret-reader' header, got: %s", text)
	}
	if !strings.Contains(text, "API Groups: core") {
		t.Fatalf("expected empty APIGroup rendered as 'core', got: %s", text)
	}
	if strings.Contains(text, "API Groups: ,") {
		t.Fatalf("empty APIGroup must not render as an empty list entry, got: %s", text)
	}
	if !strings.Contains(text, "Resource Names: db-password, cluster-ca") {
		t.Fatalf("expected 'Resource Names: db-password, cluster-ca' row, got: %s", text)
	}
}
