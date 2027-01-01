package policy

import (
	"errors"
	"strings"
	"testing"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic"
	dynfake "k8s.io/client-go/dynamic/fake"
	"k8s.io/client-go/kubernetes"
	k8sfake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

// The six arms in this file are missed by BOTH suites: the unit branch files
// (install_branches_test.go, set_mode_branches_test.go) stop at the
// happy update paths, and the envtest lifecycle integration test drives a
// healthy apiserver where Create, Get, Update and Delete on the two gatekeeper
// GVRs never fail. Every arm here is a mid-install/mid-uninstall failure:
// the tool has already reported half of its work in the string builder when
// the arm fires, so a regression would surface as a truncated success
// message rather than an error the caller can act on.

// newLifecycleServer wires a testServer at a dynamic fake whose reactors are
// left to the caller, matching the pattern in install_branches_test.go.
func newLifecycleServer(fakeDyn *dynfake.FakeDynamicClient) *testServer {
	return &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
		dynamicClientFactory: func(string) (dynamic.Interface, error) {
			return fakeDyn, nil
		},
	}
}

// newAlreadyExistsOnCreate forces the "already exists" branch of the install
// tool for one resource by failing Create with an error whose message carries
// the "already exists" substring the production code checks for.
func newAlreadyExistsOnCreate(fakeDyn *dynfake.FakeDynamicClient, resource string) {
	fakeDyn.PrependReactor("create", resource, func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, apierrors.NewAlreadyExists(
			schema.GroupResource{Group: "gatekeeper.sh", Resource: resource},
			"seeded",
		)
	})
}

// TestToolInstallOwnershipPolicy_ConstraintTemplateUpdateError covers the
// Update arm after the "already exists" branch: the seeded template makes
// Create fail with AlreadyExists, the Get reactor serves it with a resource
// version, and the Update reactor fails: the tool must bail out with
// "Failed to update ConstraintTemplate" instead of printing the truncated
// success banner.
func TestToolInstallOwnershipPolicy_ConstraintTemplateUpdateError(t *testing.T) {
	skipOwnershipCRDSettleWait(t)
	existing := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": constraintTemplateAPIVersion,
			"kind":       "ConstraintTemplate",
			"metadata": map[string]interface{}{
				"name":            ownershipTemplateName,
				"resourceVersion": "42",
			},
		},
	}
	fakeDyn := dynfake.NewSimpleDynamicClient(dynamicScheme, existing)
	newAlreadyExistsOnCreate(fakeDyn, "constrainttemplates")
	// Serve the preloaded template deterministically, matching the
	// constraint-side pattern in install_branches_test.go: the dynamic
	// fake's resource-scope mapping for a preloaded object is fragile.
	fakeDyn.PrependReactor("get", "constrainttemplates", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, existing, nil
	})
	fakeDyn.PrependReactor("update", "constrainttemplates", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, errors.New("optimistic lock failure")
	})
	server := newLifecycleServer(fakeDyn)
	result, rpcErr := callTool(t, server, "install_ownership_policy", map[string]interface{}{
		"cluster": "test",
		"mode":    "dryrun",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected tool error on ConstraintTemplate update failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to update ConstraintTemplate: optimistic lock failure") {
		t.Errorf("unexpected error message: %s", result.Content[0].Text)
	}
}

// TestToolInstallOwnershipPolicy_ConstraintGetError covers the Get arm after
// the constraint's Create reports "already exists": the follow-up Get fails
// and the tool must bail out with "Failed to get existing constraint".
func TestToolInstallOwnershipPolicy_ConstraintGetError(t *testing.T) {
	skipOwnershipCRDSettleWait(t)
	fakeDyn := dynfake.NewSimpleDynamicClient(dynamicScheme)
	newAlreadyExistsOnCreate(fakeDyn, "k8srequiredlabels")
	fakeDyn.PrependReactor("get", "k8srequiredlabels", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, errors.New("etcd unavailable")
	})
	server := newLifecycleServer(fakeDyn)
	result, rpcErr := callTool(t, server, "install_ownership_policy", map[string]interface{}{
		"cluster": "test",
		"mode":    "dryrun",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected tool error on constraint get failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to get existing constraint: etcd unavailable") {
		t.Errorf("unexpected error message: %s", result.Content[0].Text)
	}
}

// TestToolInstallOwnershipPolicy_ConstraintUpdateError covers the Update arm
// after the constraint's "already exists" branch: Get succeeds with a
// resource version and Update fails: the tool must bail out with
// "Failed to update Constraint" rather than claim the constraint was updated.
func TestToolInstallOwnershipPolicy_ConstraintUpdateError(t *testing.T) {
	skipOwnershipCRDSettleWait(t)
	existing := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": constraintAPIVersion,
			"kind":       "K8sRequiredLabels",
			"metadata": map[string]interface{}{
				"name":            ownershipConstraintName,
				"resourceVersion": "42",
			},
		},
	}
	fakeDyn := dynfake.NewSimpleDynamicClient(dynamicScheme, existing)
	newAlreadyExistsOnCreate(fakeDyn, "k8srequiredlabels")
	fakeDyn.PrependReactor("get", "k8srequiredlabels", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, existing, nil
	})
	fakeDyn.PrependReactor("update", "k8srequiredlabels", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, errors.New("constraint version conflict")
	})
	server := newLifecycleServer(fakeDyn)
	result, rpcErr := callTool(t, server, "install_ownership_policy", map[string]interface{}{
		"cluster": "test",
		"mode":    "dryrun",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected tool error on constraint update failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to update Constraint: constraint version conflict") {
		t.Errorf("unexpected error message: %s", result.Content[0].Text)
	}
}

// TestToolSetOwnershipPolicyMode_SetNestedFieldError covers the SetNestedField
// error arm: a constraint whose spec is a string (not a map) makes
// unstructured.SetNestedField fail, and the tool must bail out with
// "Failed to set mode" before it ever reaches the Update call.
func TestToolSetOwnershipPolicyMode_SetNestedFieldError(t *testing.T) {
	existing := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": constraintAPIVersion,
			"kind":       "K8sRequiredLabels",
			"metadata": map[string]interface{}{
				"name": ownershipConstraintName,
			},
			// A malformed constraint: spec is a scalar, so descending into
			// spec.enforcementAction cannot succeed.
			"spec": "not-a-map",
		},
	}
	fakeDyn := dynfake.NewSimpleDynamicClient(dynamicScheme, existing)
	// Serve the malformed constraint deterministically so the test does not
	// depend on the dynamic fake's resource-scope mapping.
	fakeDyn.PrependReactor("get", "k8srequiredlabels", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, existing, nil
	})
	server := newLifecycleServer(fakeDyn)
	result, rpcErr := callTool(t, server, "set_ownership_policy_mode", map[string]interface{}{
		"cluster": "test",
		"mode":    "enforce",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected tool error on SetNestedField failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to set mode") {
		t.Errorf("unexpected error message: %s", result.Content[0].Text)
	}
}

// TestToolUninstallOwnershipPolicy_ConstraintDeleteError covers the
// non-"not found" Delete arm on the constraint: the delete fails with a
// plain error and the tool must bail out with "Failed to delete constraint"
// instead of continuing to the template deletion.
func TestToolUninstallOwnershipPolicy_ConstraintDeleteError(t *testing.T) {
	fakeDyn := dynfake.NewSimpleDynamicClient(dynamicScheme)
	fakeDyn.PrependReactor("delete", "k8srequiredlabels", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, errors.New("finalizer deadlock")
	})
	server := newLifecycleServer(fakeDyn)
	result, rpcErr := callTool(t, server, "uninstall_ownership_policy", map[string]interface{}{
		"cluster": "test",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected tool error on constraint delete failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to delete constraint: finalizer deadlock") {
		t.Errorf("unexpected error message: %s", result.Content[0].Text)
	}
}

// TestToolUninstallOwnershipPolicy_TemplateDeleteError covers the
// non-"not found" Delete arm on the ConstraintTemplate: the constraint
// deletes cleanly, the template delete fails, and the tool must bail out
// with the bare "Failed to delete ConstraintTemplate" error string; the
// string builder holding the constraint's "Deleted ✓" line is discarded,
// so the caller gets no partial-success banner.
func TestToolUninstallOwnershipPolicy_TemplateDeleteError(t *testing.T) {
	constraint := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": constraintAPIVersion,
			"kind":       "K8sRequiredLabels",
			"metadata": map[string]interface{}{
				"name": ownershipConstraintName,
			},
		},
	}
	template := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": constraintTemplateAPIVersion,
			"kind":       "ConstraintTemplate",
			"metadata": map[string]interface{}{
				"name": ownershipTemplateName,
			},
		},
	}
	fakeDyn := dynfake.NewSimpleDynamicClient(dynamicScheme, constraint, template)
	fakeDyn.PrependReactor("delete", "constrainttemplates", func(action k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, errors.New("crd still in use")
	})
	server := newLifecycleServer(fakeDyn)
	result, rpcErr := callTool(t, server, "uninstall_ownership_policy", map[string]interface{}{
		"cluster": "test",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected tool error on ConstraintTemplate delete failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to delete ConstraintTemplate: crd still in use") {
		t.Errorf("unexpected error message: %s", result.Content[0].Text)
	}
	// The mid-operation failure discards the string builder: the result is
	// the bare error string, with no partial-success banner at all. Pin
	// that contract too, so a future change that returns the accumulated
	// "Deleted ✓" banner alongside the error is a deliberate decision.
	if strings.Contains(result.Content[0].Text, "Deleted") {
		t.Errorf("expected the bare error string without the partial-success banner, got: %s", result.Content[0].Text)
	}
}
