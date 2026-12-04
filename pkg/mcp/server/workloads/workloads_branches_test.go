package workloads

import (
	"errors"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/kubernetes"
	k8sfake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

// Closes the remaining dual-missed error/edge arms in
// pkg/mcp/server/workloads/workloads.go: every arm below was missed by both
// the unit suite and the envtest integration suite (the integration suite
// only drives get_pods for this package). Uses the same k8sfake +
// PrependReactor fixtures the package's other branch tests use.

// -----------------------------------------------------------------------
// toolGetPods: namespace validation error (line 30)
// -----------------------------------------------------------------------

// TestToolGetPodsInvalidNamespace covers the namespace-validation error
// return: a reserved namespace ("kube-system") must be rejected with the
// "error:" prefix rather than queried.
func TestToolGetPodsInvalidNamespace(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}
	result, rpcErr := callTool(t, server, "get_pods", map[string]interface{}{
		"namespace": "kube-system",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for reserved namespace, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "error:") {
		t.Fatalf("expected 'error:' prefix, got: %s", result.Content[0].Text)
	}
}

// -----------------------------------------------------------------------
// toolGetServices: all-namespaces list (line 118)
// -----------------------------------------------------------------------

// TestToolGetServicesAllNamespacesSuccess covers the `namespace == ""` arm:
// the tool must call Services("") (all namespaces) and render cross-
// namespace services. get_pods already had this arm covered; get_services'
// identical arm did not.
func TestToolGetServicesAllNamespacesSuccess(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(
				&corev1.Service{
					ObjectMeta: metav1.ObjectMeta{Name: "svc-a", Namespace: "ns-a"},
				},
				&corev1.Service{
					ObjectMeta: metav1.ObjectMeta{Name: "svc-b", Namespace: "ns-b"},
				},
			), nil
		},
	}
	// Omit namespace to drive the all-namespaces arm.
	result, rpcErr := callTool(t, server, "get_services", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success, got error: %s", result.Content[0].Text)
	}
	text := result.Content[0].Text
	if !strings.Contains(text, "Found 2 services") {
		t.Fatalf("expected 'Found 2 services' across namespaces, got: %s", text)
	}
	if !strings.Contains(text, "ns-a/svc-a") || !strings.Contains(text, "ns-b/svc-b") {
		t.Fatalf("expected cross-namespace service names in output, got: %s", text)
	}
}

// -----------------------------------------------------------------------
// toolGetNodes: client error, list error, empty list, no-role (lines
// 162, 167, 171, 197)
// -----------------------------------------------------------------------

// TestToolGetNodesClientError covers the "Failed to create client" arm: a
// clientFactory error must surface with IsError=true instead of an empty
// node report.
func TestToolGetNodesClientError(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return nil, errors.New("no kubeconfig")
		},
	}
	result, rpcErr := callTool(t, server, "get_nodes", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for client failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to create client") ||
		!strings.Contains(result.Content[0].Text, "no kubeconfig") {
		t.Fatalf("expected 'Failed to create client: no kubeconfig', got: %s", result.Content[0].Text)
	}
}

// TestToolGetNodesListError covers the "Failed to list nodes" arm via a
// PrependReactor that fails the node list. A regression that swallowed the
// error and rendered "No nodes found" would be caught here.
func TestToolGetNodesListError(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("list", "nodes",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, errors.New("node list failed")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "get_nodes", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for list failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to list nodes") ||
		!strings.Contains(result.Content[0].Text, "node list failed") {
		t.Fatalf("expected 'Failed to list nodes: node list failed', got: %s", result.Content[0].Text)
	}
}

// TestToolGetNodesEmptyListPins the exact "No nodes found" copy, mirroring
// TestToolGetServicesEmptyListReturnsFriendlyMessage (whose comment notes
// the copy is used in docs/screenshots).
func TestToolGetNodesEmptyList(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}
	result, rpcErr := callTool(t, server, "get_nodes", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success (IsError=false), got: %s", result.Content[0].Text)
	}
	if result.Content[0].Text != "No nodes found" {
		t.Fatalf("expected exactly 'No nodes found', got: %q", result.Content[0].Text)
	}
}

// TestToolGetNodesNoRoleLabels covers the `<none>` role fallback: a node
// with no node-role.kubernetes.io/* labels must render "<none>" in the
// roles column rather than an empty field.
func TestToolGetNodesNoRoleLabels(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(
				&corev1.Node{
					ObjectMeta: metav1.ObjectMeta{
						Name:   "bare-1",
						Labels: map[string]string{"kubernetes.io/os": "linux"},
					},
					Status: corev1.NodeStatus{
						Conditions: []corev1.NodeCondition{
							{Type: corev1.NodeReady, Status: corev1.ConditionTrue},
						},
					},
				},
			), nil
		},
	}
	result, rpcErr := callTool(t, server, "get_nodes", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success, got error: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "<none>") {
		t.Fatalf("expected '<none>' role fallback in output, got: %s", result.Content[0].Text)
	}
}

// -----------------------------------------------------------------------
// toolDescribePod: namespace validation, default namespace, client error,
// pod-get error (lines 252, 260, 265, 270)
// -----------------------------------------------------------------------

// TestToolDescribePodInvalidNamespace covers the namespace-validation error
// return for describe_pod.
func TestToolDescribePodInvalidNamespace(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}
	result, rpcErr := callTool(t, server, "describe_pod", map[string]interface{}{
		"namespace": "kube-system",
		"name":      "web",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for reserved namespace, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "error:") {
		t.Fatalf("expected 'error:' prefix, got: %s", result.Content[0].Text)
	}
}

// TestToolDescribePodDefaultsNamespaceToDefault covers the omitted-
// namespace arm: the pod Get must be routed to namespace "default". The
// routing is asserted from the fake clientset's recorded actions, the same
// pattern TestToolGetPodLogs_SuccessDefaultsNamespaceAndTail uses.
func TestToolDescribePodDefaultsNamespaceToDefault(t *testing.T) {
	cs := k8sfake.NewSimpleClientset(&corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: "web", Namespace: "default"},
		Status:     corev1.PodStatus{Phase: corev1.PodRunning},
	})
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return cs, nil
		},
	}
	result, rpcErr := callTool(t, server, "describe_pod", map[string]interface{}{
		"name": "web",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success, got error: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Name: web") {
		t.Fatalf("expected pod name in describe output, got: %s", result.Content[0].Text)
	}
	var found bool
	for _, act := range cs.Actions() {
		if act.GetVerb() == "get" && act.GetResource().Resource == "pods" && act.GetSubresource() == "" {
			if act.GetNamespace() != "default" {
				t.Fatalf("expected namespace 'default', got %q", act.GetNamespace())
			}
			found = true
		}
	}
	if !found {
		t.Fatalf("expected a get pods action, actions=%v", cs.Actions())
	}
}

// TestToolDescribePodClientError covers the "Failed to create client" arm.
func TestToolDescribePodClientError(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return nil, errors.New("no kubeconfig")
		},
	}
	result, rpcErr := callTool(t, server, "describe_pod", map[string]interface{}{
		"namespace": "apps",
		"name":      "web",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for client failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to create client") ||
		!strings.Contains(result.Content[0].Text, "no kubeconfig") {
		t.Fatalf("expected 'Failed to create client: no kubeconfig', got: %s", result.Content[0].Text)
	}
}

// TestToolDescribePodGetError covers the "Failed to get pod" arm: a failed
// pod Get (here: pod does not exist) must surface with IsError=true rather
// than an empty describe report.
func TestToolDescribePodGetError(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset()
			client.PrependReactor("get", "pods",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, errors.New("pod get failed")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "describe_pod", map[string]interface{}{
		"namespace": "apps",
		"name":      "web",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for get failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to get pod") ||
		!strings.Contains(result.Content[0].Text, "pod get failed") {
		t.Fatalf("expected 'Failed to get pod: pod get failed', got: %s", result.Content[0].Text)
	}
}

// -----------------------------------------------------------------------
// toolGetPodLogs: DoRaw failure (line 341)
// -----------------------------------------------------------------------

// TestToolGetPodLogs_DoRawError covers the "Failed to get logs" arm: when
// the log request itself fails (apiserver rejects the subresource), the
// tool must surface the error with IsError=true. Until now only the
// success, validation, and client-factory arms had tests.
func TestToolGetPodLogs_DoRawError(t *testing.T) {
	server := &testServer{
		discoverer: stubDiscoverer{},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			client := k8sfake.NewSimpleClientset(&corev1.Pod{
				ObjectMeta: metav1.ObjectMeta{Name: "web", Namespace: "apps"},
			})
			client.PrependReactor("get", "pods",
				func(_ k8stesting.Action) (bool, runtime.Object, error) {
					return true, nil, errors.New("log request failed")
				})
			return client, nil
		},
	}
	result, rpcErr := callTool(t, server, "get_pod_logs", map[string]interface{}{
		"namespace": "apps",
		"name":      "web",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if !result.IsError {
		t.Fatalf("expected IsError=true for log failure, got: %s", result.Content[0].Text)
	}
	if !strings.Contains(result.Content[0].Text, "Failed to get logs") ||
		!strings.Contains(result.Content[0].Text, "log request failed") {
		t.Fatalf("expected 'Failed to get logs: log request failed', got: %s", result.Content[0].Text)
	}
}
