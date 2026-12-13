//go:build integration

package integration

import (
	"context"
	"strings"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/workloads"
)

// TestWorkloadsGetPods exercises pkg/mcp/server/workloads's get_pods MCP
// tool end-to-end against a real kube-apiserver (envtest): a Pod is created
// directly through a typed clientset, then the tool is invoked exactly as
// the real protocol server dispatches it — via workloads.Register into a
// handlers.Registry and handlers.Registry.Find("get_pods") — to confirm the
// handler's List call and output formatting work against a real API server
// rather than the fake.NewSimpleClientset the package's own unit tests use
// (get_pods_branches_test.go).
func TestWorkloadsGetPods(t *testing.T) {
	ctx := context.Background()

	clientset, err := kubernetes.NewForConfig(testCfg)
	if err != nil {
		t.Fatalf("kubernetes.NewForConfig: %v", err)
	}

	const namespace = "mcp-integration-workloads"
	const podName = "mcp-integration-pod"

	if _, err := clientset.CoreV1().Namespaces().Create(ctx, &corev1.Namespace{
		ObjectMeta: metav1.ObjectMeta{Name: namespace},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create namespace: %v", err)
	}

	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:      podName,
			Namespace: namespace,
		},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{
				{Name: "app", Image: "registry.k8s.io/pause:3.9"},
			},
		},
	}
	if _, err := clientset.CoreV1().Pods(namespace).Create(ctx, pod, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create pod: %v", err)
	}

	reg := handlers.NewRegistry()
	workloads.Register(reg)

	handler := reg.Find("get_pods")
	if handler == nil {
		t.Fatal("get_pods tool not found in registry after workloads.Register")
	}

	deps := &handlers.Deps{
		ClientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return clientset, nil
		},
	}

	output, isError, _ := handler(ctx, deps, map[string]interface{}{
		"namespace": namespace,
	})
	if isError {
		t.Fatalf("get_pods returned an error result: %s", output)
	}
	if !strings.Contains(output, podName) {
		t.Fatalf("get_pods output does not mention pod %q: %s", podName, output)
	}
	if !strings.Contains(output, "Found 1 pods") {
		t.Fatalf("get_pods output does not report 1 pod found: %s", output)
	}
}

// TestWorkloadsRemainingTools dispatches the other six workloads MCP tools
// (get_deployments, get_services, get_nodes, get_events, describe_pod,
// get_pod_logs) the same way TestWorkloadsGetPods above dispatches get_pods,
// so every tool in pkg/mcp/server/workloads's Register has at least one
// real-apiserver round-trip (kubestellar-mcp#1470). The unit tests cover all
// seven against fake.NewSimpleClientset; what only envtest adds is the real
// List/Get response shape (a Service's ClusterIP defaulted by the apiserver,
// a Deployment's full metadata) and the real Get for describe_pod, including
// the namespace-empty-to-"default" defaulting the tool schema advertises.
//
// get_pod_logs is asserted only on its real-round-trip contract: a pod log
// requires a kubelet, which envtest does not run (the same reason app_test.go
// leaves get_app_logs out). Empirically the envtest apiserver answers the log
// subresource for a scheduled single-container pod with HTTP 200 and an empty
// body (there is no kubelet behind the node to proxy to), so the tool returns
// IsError=false with empty output — NOT the apiserver error the first version
// of this test assumed. The subtest pins that observed behavior: the request
// completes without crashing and the tool fabricates no log content. The
// DoRaw-error arm ("Failed to get logs") stays unit-covered by
// TestToolGetPodLogs_DoRawError in workloads_branches_test.go, which reaches
// it through the fake clientset's pod-expansion reactor.
func TestWorkloadsRemainingTools(t *testing.T) {
	ctx := context.Background()

	clientset, err := kubernetes.NewForConfig(testCfg)
	if err != nil {
		t.Fatalf("kubernetes.NewForConfig: %v", err)
	}

	const namespace = "mcp-integration-workloads-tools"
	const podName = "mcp-integration-tools-pod"
	const deploymentName = "mcp-integration-tools-deployment"
	const serviceName = "mcp-integration-tools-service"
	const eventName = "mcp-integration-tools-event"
	const nodeName = "mcp-integration-tools-node"

	if _, err := clientset.CoreV1().Namespaces().Create(ctx, &corev1.Namespace{
		ObjectMeta: metav1.ObjectMeta{Name: namespace},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create namespace: %v", err)
	}

	if _, err := clientset.CoreV1().Pods(namespace).Create(ctx, &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: podName, Namespace: namespace},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{
				{Name: "app", Image: "registry.k8s.io/pause:3.9"},
			},
		},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create pod: %v", err)
	}

	if _, err := clientset.AppsV1().Deployments(namespace).Create(ctx, &appsv1.Deployment{
		ObjectMeta: metav1.ObjectMeta{Name: deploymentName, Namespace: namespace},
		Spec: appsv1.DeploymentSpec{
			Selector: &metav1.LabelSelector{
				MatchLabels: map[string]string{"app": deploymentName},
			},
			Template: corev1.PodTemplateSpec{
				ObjectMeta: metav1.ObjectMeta{Labels: map[string]string{"app": deploymentName}},
				Spec: corev1.PodSpec{
					Containers: []corev1.Container{
						{Name: "app", Image: "registry.k8s.io/pause:3.9"},
					},
				},
			},
		},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create deployment: %v", err)
	}

	if _, err := clientset.CoreV1().Services(namespace).Create(ctx, &corev1.Service{
		ObjectMeta: metav1.ObjectMeta{Name: serviceName, Namespace: namespace},
		Spec: corev1.ServiceSpec{
			Selector: map[string]string{"app": deploymentName},
			Ports:    []corev1.ServicePort{{Port: 80}},
		},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create service: %v", err)
	}

	if _, err := clientset.CoreV1().Events(namespace).Create(ctx, &corev1.Event{
		ObjectMeta: metav1.ObjectMeta{Name: eventName, Namespace: namespace},
		InvolvedObject: corev1.ObjectReference{
			Kind:      "Pod",
			Namespace: namespace,
			Name:      podName,
		},
		Reason:         "Started",
		Message:        "integration event message",
		Type:           corev1.EventTypeNormal,
		Count:          1,
		FirstTimestamp: metav1.NewTime(time.Now()),
		LastTimestamp:  metav1.NewTime(time.Now()),
		Source:         corev1.EventSource{Component: "mcp-integration"},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create event: %v", err)
	}

	// The Node is the one object this suite seeds that changes state other
	// tests count: cluster_test.go asserts "Nodes Ready: 0/0" and
	// upgrades_test.go asserts "All nodes ready (0/0)" against the shared
	// apiserver's no-kubelet zero-node state. Both files sort before
	// workloads_test.go so they run first today, but the deletion cleanup
	// below keeps that from being load-bearing, and the conditions are left
	// empty (renders NotReady) so the Node is never counted ready even
	// while it exists.
	if _, err := clientset.CoreV1().Nodes().Create(ctx, &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{
			Name:   nodeName,
			Labels: map[string]string{"node-role.kubernetes.io/worker": ""},
		},
		Status: corev1.NodeStatus{
			NodeInfo: corev1.NodeSystemInfo{KubeletVersion: "v1.30.0"},
		},
	}, metav1.CreateOptions{}); err != nil {
		t.Fatalf("create node: %v", err)
	}
	t.Cleanup(func() {
		_ = clientset.CoreV1().Nodes().Delete(context.Background(), nodeName, metav1.DeleteOptions{})
	})

	reg := handlers.NewRegistry()
	workloads.Register(reg)

	deps := &handlers.Deps{
		ClientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return clientset, nil
		},
	}

	t.Run("get_deployments", func(t *testing.T) {
		handler := reg.Find("get_deployments")
		if handler == nil {
			t.Fatal("get_deployments tool not found in registry after workloads.Register")
		}
		output, isError, _ := handler(ctx, deps, map[string]interface{}{
			"namespace": namespace,
		})
		if isError {
			t.Fatalf("get_deployments returned an error result: %s", output)
		}
		if !strings.Contains(output, deploymentName) {
			t.Fatalf("get_deployments output does not mention deployment %q: %s", deploymentName, output)
		}
	})

	t.Run("get_services", func(t *testing.T) {
		handler := reg.Find("get_services")
		if handler == nil {
			t.Fatal("get_services tool not found in registry after workloads.Register")
		}
		output, isError, _ := handler(ctx, deps, map[string]interface{}{
			"namespace": namespace,
		})
		if isError {
			t.Fatalf("get_services returned an error result: %s", output)
		}
		if !strings.Contains(output, serviceName) {
			t.Fatalf("get_services output does not mention service %q: %s", serviceName, output)
		}
		if !strings.Contains(output, "Found 1 services") {
			t.Fatalf("get_services output does not report 1 service found: %s", output)
		}
		// The apiserver defaults ClusterIP on create; the fake clientset
		// keeps whatever the seed set (empty here, which renders as blank
		// padding in the %-20s column and collapses to 3 whitespace-split
		// fields). A real ClusterIP in the row is exactly the real-server
		// behavior this suite exists to pin (test/integration/README.md).
		foundServiceRow := false
		for _, line := range strings.Split(output, "\n") {
			if !strings.Contains(line, serviceName) {
				continue
			}
			foundServiceRow = true
			// Row format: "%-40s %-15s %-20s %s" = name, type, clusterIP, ports.
			fields := strings.Fields(line)
			if len(fields) < 4 {
				t.Fatalf("get_services row for %q has no ClusterIP column (apiserver defaulting did not round-trip): %q", serviceName, line)
			}
			if fields[2] == "<nil>" {
				t.Fatalf("get_services row for %q has no ClusterIP (apiserver defaulting did not round-trip): %q", serviceName, line)
			}
		}
		if !foundServiceRow {
			t.Fatalf("get_services output has no row for service %q: %s", serviceName, output)
		}
	})

	t.Run("get_nodes", func(t *testing.T) {
		handler := reg.Find("get_nodes")
		if handler == nil {
			t.Fatal("get_nodes tool not found in registry after workloads.Register")
		}
		output, isError, _ := handler(ctx, deps, map[string]interface{}{})
		if isError {
			t.Fatalf("get_nodes returned an error result: %s", output)
		}
		if !strings.Contains(output, "Found") {
			t.Fatalf("get_nodes output does not report the node count: %s", output)
		}
		if !strings.Contains(output, nodeName) {
			t.Fatalf("get_nodes output does not mention node %q: %s", nodeName, output)
		}
		if !strings.Contains(output, "worker") {
			t.Fatalf("get_nodes output does not render the worker role from the node-role label: %s", output)
		}
		if !strings.Contains(output, "v1.30.0") {
			t.Fatalf("get_nodes output does not render the kubelet version: %s", output)
		}
	})

	t.Run("get_events", func(t *testing.T) {
		handler := reg.Find("get_events")
		if handler == nil {
			t.Fatal("get_events tool not found in registry after workloads.Register")
		}
		output, isError, _ := handler(ctx, deps, map[string]interface{}{
			"namespace": namespace,
		})
		if isError {
			t.Fatalf("get_events returned an error result: %s", output)
		}
		if !strings.Contains(output, "Found 1 events") {
			t.Fatalf("get_events output does not report 1 event found: %s", output)
		}
		if !strings.Contains(output, "integration event message") {
			t.Fatalf("get_events output does not include the seeded event's message: %s", output)
		}
		if !strings.Contains(output, "Pod/"+podName) {
			t.Fatalf("get_events output does not render the involved object: %s", output)
		}
	})

	t.Run("describe_pod", func(t *testing.T) {
		handler := reg.Find("describe_pod")
		if handler == nil {
			t.Fatal("describe_pod tool not found in registry after workloads.Register")
		}
		output, isError, _ := handler(ctx, deps, map[string]interface{}{
			"namespace": namespace,
			"name":      podName,
		})
		if isError {
			t.Fatalf("describe_pod returned an error result: %s", output)
		}
		if !strings.Contains(output, "Name: "+podName) {
			t.Fatalf("describe_pod output does not name the pod: %s", output)
		}
		if !strings.Contains(output, "Namespace: "+namespace) {
			t.Fatalf("describe_pod output does not name the namespace: %s", output)
		}
		if !strings.Contains(output, "Containers:") {
			t.Fatalf("describe_pod output does not include the container section: %s", output)
		}
		if !strings.Contains(output, "registry.k8s.io/pause:3.9") {
			t.Fatalf("describe_pod output does not include the container image: %s", output)
		}
	})

	t.Run("describe_pod defaults an omitted namespace to default", func(t *testing.T) {
		handler := reg.Find("describe_pod")
		if handler == nil {
			t.Fatal("describe_pod tool not found in registry after workloads.Register")
		}
		// No namespace in args: the tool must query the "default" namespace
		// for real and surface the apiserver's not-found error, not panic
		// or return an empty success (kubestellar-mcp#1470's
		// namespace-defaulting arm).
		output, isError, _ := handler(ctx, deps, map[string]interface{}{
			"name": "no-such-pod-anywhere",
		})
		if !isError {
			t.Fatalf("describe_pod without a namespace should have failed against the default namespace: %s", output)
		}
		if !strings.Contains(output, "Failed to get pod") {
			t.Fatalf("describe_pod did not surface the get failure: %s", output)
		}
	})

	t.Run("get_pod_logs round-trips against the real apiserver", func(t *testing.T) {
		handler := reg.Find("get_pod_logs")
		if handler == nil {
			t.Fatal("get_pod_logs tool not found in registry after workloads.Register")
		}
		// envtest runs no kubelet. The observed apiserver behavior for the
		// log subresource of a scheduled single-container pod is HTTP 200
		// with an empty body (nothing is proxied to a node), so the tool
		// returns IsError=false with no content — the first version of
		// this subtest assumed an apiserver error and failed on exactly
		// that. What this pins instead: the real DoRaw round-trip
		// completes without crashing, and when it succeeds the tool
		// fabricates no log lines. If a future envtest or apiserver
		// change makes the request fail server-side, the error contract
		// (output carries "Failed to get logs") is asserted by
		// TestToolGetPodLogs_DoRawError against the fake clientset.
		output, isError, _ := handler(ctx, deps, map[string]interface{}{
			"namespace": namespace,
			"name":      podName,
		})
		if isError {
			// Not the observed envtest behavior; if this fires, the
			// apiserver changed to fail the subresource and the error
			// contract is now live here — assert it, do not ignore it.
			if !strings.Contains(output, "Failed to get logs") {
				t.Fatalf("get_pod_logs returned an error result without the log-failure prefix: %s", output)
			}
			return
		}
		if strings.TrimSpace(output) != "" {
			t.Fatalf("get_pod_logs returned log content from a pod no kubelet runs (no log lines can exist): %q", output)
		}
	})
}
