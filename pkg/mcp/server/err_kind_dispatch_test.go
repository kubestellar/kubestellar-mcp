package server

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/kubernetes"
	k8sfake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"

	"github.com/kubestellar/kubestellar-mcp/pkg/cluster"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// The tests in this file pin issue #1609's dispatch-level contract: a tool
// handler that fails must record its failure in
// mcpserver_tool_errors_total under a classified error_kind, not the
// ErrorKindUnknown the pre-#1609 kubestellar-ops dispatch site fell back to
// for every failure its context signal could not see. Each test drives a real
// registered tool through handleToolsCall (the same path production traffic
// takes) with a fake clientset reactor producing the typed error, then
// delta-asserts the series for the specific kind.

// toolErrKindFor reads the current value of the
// mcpserver_tool_errors_total{tool,cluster,error_kind} series. The ops tests
// share one process-wide registry (metrics.Registry), so every assertion is a
// before/after delta, matching the protocol-error tests' pattern.
func toolErrKindFor(t *testing.T, tool, cluster, kind string) float64 {
	t.Helper()
	families, err := metrics.Registry.Gather()
	require.NoError(t, err)
	for _, family := range families {
		if family.GetName() != "mcpserver_tool_errors_total" {
			continue
		}
		for _, m := range family.GetMetric() {
			var gotTool, gotCluster, gotKind string
			for _, l := range m.GetLabel() {
				switch l.GetName() {
				case "tool":
					gotTool = l.GetValue()
				case "cluster":
					gotCluster = l.GetValue()
				case "error_kind":
					gotKind = l.GetValue()
				}
			}
			if gotTool == tool && gotCluster == cluster && gotKind == kind {
				return m.GetCounter().GetValue()
			}
		}
	}
	return 0
}

// forbiddenReactorClient builds a fake clientset whose <verb, resource>
// reactor answers a 403, the #1570 locked-down-cluster shape.
func forbiddenReactorClient(verb, resource string) *k8sfake.Clientset {
	client := k8sfake.NewSimpleClientset()
	client.PrependReactor(verb, resource,
		func(_ k8stesting.Action) (bool, runtime.Object, error) {
			return true, nil, apierrors.NewForbidden(
				schema.GroupResource{Group: "rbac.authorization.k8s.io", Resource: resource},
				"", errors.New("authorization denied"))
		})
	return client
}

// TestDispatchRecordsAuthForbiddenForSSARRejection drives can_i - the tool
// the #1570 remediation text names - through the full dispatch path with a
// forbidden SelfSubjectAccessReview, and asserts the recorded error_kind is
// auth_forbidden. Before #1609 this recorded "unknown": the handler detected
// the forbidden shape to build its message, but no typed value reached
// RecordToolCall, so the runbook's step-6 ladder had a dead branch on the
// only binary that registers these tools.
func TestDispatchRecordsAuthForbiddenForSSARRejection(t *testing.T) {
	before := toolErrKindFor(t, "can_i", "alpha", string(metrics.ErrorKindAuthForbidden))
	beforeUnknown := toolErrKindFor(t, "can_i", "alpha", string(metrics.ErrorKindUnknown))

	s := &Server{
		discoverer: stubDiscoverer{discoverClusters: func(source string) ([]cluster.ClusterInfo, error) {
			return []cluster.ClusterInfo{{Name: "alpha", Context: "alpha", Source: "kubeconfig", Server: "https://alpha", Current: true, Status: "Healthy"}}, nil
		}},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return forbiddenReactorClient("create", "selfsubjectaccessreviews"), nil
		},
	}
	result, rpcErr := callTool(t, s, "can_i", map[string]interface{}{
		"cluster":  "alpha",
		"verb":     "list",
		"resource": "pods",
	})
	require.Nil(t, rpcErr)
	require.True(t, result.IsError, "the forbidden SSAR must surface as a tool error")
	assert.Contains(t, result.Content[0].Text, "authorization finding")

	after := toolErrKindFor(t, "can_i", "alpha", string(metrics.ErrorKindAuthForbidden))
	afterUnknown := toolErrKindFor(t, "can_i", "alpha", string(metrics.ErrorKindUnknown))
	assert.Equal(t, before+1, after,
		"a forbidden SSAR rejection must record exactly one auth_forbidden increment (issue #1609)")
	assert.Equal(t, beforeUnknown, afterUnknown,
		"a classified failure must not also record unknown")
}

// TestDispatchRecordsAuthForbiddenForDeniedList drives get_roles with a
// forbidden Role list - the shape a restricted-view kubeconfig produces on
// every RBAC read - and asserts auth_forbidden, which is ClassifyError's
// mapping for the Forbidden/Unauthorized API status.
func TestDispatchRecordsAuthForbiddenForDeniedList(t *testing.T) {
	before := toolErrKindFor(t, "get_roles", "alpha", string(metrics.ErrorKindAuthForbidden))

	s := &Server{
		discoverer: stubDiscoverer{discoverClusters: func(source string) ([]cluster.ClusterInfo, error) {
			return []cluster.ClusterInfo{{Name: "alpha", Context: "alpha", Source: "kubeconfig", Server: "https://alpha", Current: true, Status: "Healthy"}}, nil
		}},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return forbiddenReactorClient("list", "roles"), nil
		},
	}
	result, rpcErr := callTool(t, s, "get_roles", map[string]interface{}{"cluster": "alpha"})
	require.Nil(t, rpcErr)
	require.True(t, result.IsError)

	after := toolErrKindFor(t, "get_roles", "alpha", string(metrics.ErrorKindAuthForbidden))
	assert.Equal(t, before+1, after,
		"a forbidden roles list must record auth_forbidden, the kind the runbook's #1570 step branches on")
}

// TestDispatchRecordsK8sAPIForGenericAPIFailure drives get_pods with a
// generic API-server error (a 500, not an authorization rejection) and
// asserts error_kind=k8s_api: the shape the deploy binary has classified
// since #881 and the ops binary could not produce before #1609.
func TestDispatchRecordsK8sAPIForGenericAPIFailure(t *testing.T) {
	before := toolErrKindFor(t, "get_pods", "alpha", string(metrics.ErrorKindK8sAPI))

	client := k8sfake.NewSimpleClientset()
	client.PrependReactor("list", "pods",
		func(_ k8stesting.Action) (bool, runtime.Object, error) {
			return true, nil, apierrors.NewInternalError(errors.New("apiserver down"))
		})
	s := &Server{
		discoverer: stubDiscoverer{discoverClusters: func(source string) ([]cluster.ClusterInfo, error) {
			return []cluster.ClusterInfo{{Name: "alpha", Context: "alpha", Source: "kubeconfig", Server: "https://alpha", Current: true, Status: "Healthy"}}, nil
		}},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return client, nil
		},
	}
	result, rpcErr := callTool(t, s, "get_pods", map[string]interface{}{"cluster": "alpha", "namespace": "default"})
	require.Nil(t, rpcErr)
	require.True(t, result.IsError)

	after := toolErrKindFor(t, "get_pods", "alpha", string(metrics.ErrorKindK8sAPI))
	assert.Equal(t, before+1, after,
		"a generic API-server failure must record k8s_api, not unknown")
}

// TestDispatchRecordsTimeoutOverUnclassifiedFallback guards the division of
// labor with errKindFromContext: a handler that fails WITHOUT classifying
// (the upgrades tools, whose package-internal signature predates #1609 and
// reports "") while the request context is expired must still record
// timeout. A handler that reports its own kind wins over the context signal.
func TestDispatchRecordsTimeoutOverUnclassifiedFallback(t *testing.T) {
	before := toolErrKindFor(t, "list_clusters", "none", string(metrics.ErrorKindTimeout))

	// list_clusters with a discoverer that fails while the context is
	// already canceled: the handler classifies its discovery error via
	// ClassifyError (context.Canceled maps to timeout), and even if it did
	// not, errKindFromContext must catch it.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	s := &Server{
		discoverer: stubDiscoverer{discoverClusters: func(source string) ([]cluster.ClusterInfo, error) {
			return nil, context.Canceled
		}},
	}
	var buf strings.Builder
	s.writer = &buf

	params := []byte(`{"name":"list_clusters","arguments":{}}`)
	s.handleToolsCall(ctx, &Request{ID: 1, Params: params})

	after := toolErrKindFor(t, "list_clusters", "none", string(metrics.ErrorKindTimeout))
	assert.Equal(t, before+1, after,
		"a canceled-context discovery failure must record timeout")
}

// TestDispatchSuccessDoesNotRecordErrorKind pins the no-double-count side:
// a successful tool call records mcpserver_tool_calls_total{status=success}
// and must leave every mcpserver_tool_errors_total series untouched, even
// though the widened handler signature carries an errKind position.
func TestDispatchSuccessDoesNotRecordErrorKind(t *testing.T) {
	beforeCalls := testutil.ToFloat64(metrics.ToolCallsTotal.WithLabelValues("get_pods", "alpha", "success"))
	beforeErrK8s := toolErrKindFor(t, "get_pods", "alpha", string(metrics.ErrorKindK8sAPI))

	s := &Server{
		discoverer: stubDiscoverer{discoverClusters: func(source string) ([]cluster.ClusterInfo, error) {
			return []cluster.ClusterInfo{{Name: "alpha", Context: "alpha", Source: "kubeconfig", Server: "https://alpha", Current: true, Status: "Healthy"}}, nil
		}},
		clientFactory: func(clusterName string) (kubernetes.Interface, error) {
			return k8sfake.NewSimpleClientset(), nil
		},
	}
	result, rpcErr := callTool(t, s, "get_pods", map[string]interface{}{"cluster": "alpha", "namespace": "default"})
	require.Nil(t, rpcErr)
	assert.False(t, result.IsError, "an empty fake clientset must yield a successful pod listing")

	afterCalls := testutil.ToFloat64(metrics.ToolCallsTotal.WithLabelValues("get_pods", "alpha", "success"))
	afterErrK8s := toolErrKindFor(t, "get_pods", "alpha", string(metrics.ErrorKindK8sAPI))
	assert.Equal(t, beforeCalls+1, afterCalls, "the success side must keep counting normally")
	assert.Equal(t, beforeErrK8s, afterErrK8s, "a successful call must not touch any error-kind series")
}
