package app

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/klog/v2"
)

func TestGetLogsFromCluster_InvalidNamespace(t *testing.T) {
	_, err := GetLogsFromCluster(context.Background(), nil, "c1", "demo", "kube-system", 10, "")
	require.Error(t, err)
}

func TestGetLogsFromCluster_ListError(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "boom", http.StatusInternalServerError)
	}))
	defer server.Close()

	_, err := GetLogsFromCluster(context.Background(), clientForServer(t, server), "c1", "demo", "", 10, "")
	require.Error(t, err)
}

func TestGetLogsFromCluster_AggregatesLinesAcrossPodsAndContainers(t *testing.T) {
	pods := []corev1.Pod{
		mkPod("demo-web-1", "app", "demo", "web", "sidecar"),
		mkPod("demo-web-2", "app", "demo", "web"),
		mkPod("other-1", "app", "other", "web"),
	}
	server := startPodsAndLogsServer(t, pods, map[string]map[string][]string{
		"demo-web-1": {"web": {"L1", "L2"}, "sidecar": {"S1"}},
		"demo-web-2": {"web": {"W1", "", "W2"}},
	})
	defer server.Close()

	got, err := GetLogsFromCluster(context.Background(), clientForServer(t, server), "cA", "demo", "app", 100, "")
	require.NoError(t, err)
	require.Len(t, got, 5)
	for _, entry := range got {
		assert.Equal(t, "cA", entry.Cluster)
	}
	messages := map[string]bool{}
	containers := map[string]bool{}
	for _, entry := range got {
		messages[entry.Message] = true
		if entry.Pod == "demo-web-1" {
			containers[entry.Container] = true
		}
	}
	for _, want := range []string{"L1", "L2", "S1", "W1", "W2"} {
		assert.True(t, messages[want], want)
	}
	assert.True(t, containers["web"])
	assert.True(t, containers["sidecar"])
}

func TestGetLogsFromCluster_SinceDurationAccepted(t *testing.T) {
	pods := []corev1.Pod{mkPod("demo-1", "app", "demo", "web")}
	server := startPodsAndLogsServer(t, pods, map[string]map[string][]string{"demo-1": {"web": {"hi"}}})
	defer server.Close()

	got, err := GetLogsFromCluster(context.Background(), clientForServer(t, server), "c1", "demo", "app", 50, "1h")
	require.NoError(t, err)
	require.Len(t, got, 1)
	assert.Equal(t, "hi", got[0].Message)

	got, err = GetLogsFromCluster(context.Background(), clientForServer(t, server), "c1", "demo", "app", 50, "not-a-duration")
	require.NoError(t, err)
	require.Len(t, got, 1)
}

func TestGetAppLogs_HappyPathAcrossClusters(t *testing.T) {
	srvA := startPodsAndLogsServer(t, []corev1.Pod{mkPod("demo-1", "app", "demo", "web")}, map[string]map[string][]string{"demo-1": {"web": {"A1", "A2"}}})
	defer srvA.Close()
	srvB := startPodsAndLogsServer(t, []corev1.Pod{mkPod("demo-2", "app", "demo", "web")}, map[string]map[string][]string{"demo-2": {"web": {"B1"}}})
	defer srvB.Close()

	executor := &fakeExecutor{
		order: []string{"cA", "cB"},
		clients: map[string]*kubernetes.Clientset{
			"cA": clientForServer(t, srvA),
			"cB": clientForServer(t, srvB),
		},
	}
	res, err := GetAppLogs(context.Background(), executor, mustMarshalJSON(t, map[string]interface{}{"app": "demo", "namespace": "app", "tail": 50}))
	require.NoError(t, err)

	decoded, ok := res.(map[string]interface{})
	require.True(t, ok)
	logs, ok := decoded["logs"].([]LogEntry)
	require.True(t, ok)
	assert.Equal(t, 3, decoded["logCount"])
	require.Len(t, logs, 3)
	clusters := []string{logs[0].Cluster, logs[1].Cluster, logs[2].Cluster}
	sort.Strings(clusters)
	assert.Equal(t, []string{"cA", "cA", "cB"}, clusters)
}

func TestGetAppLogs_ExecutorErrorPropagates(t *testing.T) {
	executor := &fakeExecutor{execErr: errors.New("executor unavailable")}

	_, err := GetAppLogs(context.Background(), executor, mustMarshalJSON(t, map[string]interface{}{"app": "demo"}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "executor unavailable")
}

func TestGetAppLogs_TailDefaultsTo100(t *testing.T) {
	srv := startPodsAndLogsServer(t, []corev1.Pod{mkPod("demo-1", "app", "demo", "web")}, map[string]map[string][]string{"demo-1": {"web": {"only"}}})
	defer srv.Close()

	executor := &fakeExecutor{order: []string{"c1"}, clients: map[string]*kubernetes.Clientset{"c1": clientForServer(t, srv)}}
	res, err := GetAppLogs(context.Background(), executor, mustMarshalJSON(t, map[string]interface{}{"app": "demo", "namespace": "app"}))
	require.NoError(t, err)

	decoded, ok := res.(map[string]interface{})
	require.True(t, ok)
	assert.Equal(t, 1, decoded["logCount"])
}

// TestGetAppLogs_BrokenClusterYieldsUnchecked (kubestellar-mcp#1828): a
// cluster whose fan-out leg fails must be named in the response's
// uncheckedClusters, not silently dropped. Before the fix the loop's
// bare `continue` produced a response with no trace of the failed
// cluster: a cluster hosting the only pods matching the app read as
// "the app has no logs", indistinguishable from an app genuinely
// logging nothing, while the Executor recorded the failure into
// mcpserver_multicluster_operation_total{status="error"} - metrics
// fired, the tool response stayed silent.
func TestGetAppLogs_BrokenClusterYieldsUnchecked(t *testing.T) {
	executor := &fakeExecutor{order: []string{"broken"}, errs: map[string]error{"broken": errors.New("boom")}}
	res, err := GetAppLogs(context.Background(), executor, mustMarshalJSON(t, map[string]interface{}{"app": "demo"}))
	require.NoError(t, err)

	decoded, ok := res.(map[string]interface{})
	require.True(t, ok)
	assert.Equal(t, 0, decoded["logCount"])
	assert.Equal(t, []string{"broken"}, decoded["uncheckedClusters"])
}

// TestGetAppLogs_MixedClustersReportsLogsPlusUnchecked (kubestellar-mcp#1828):
// the surviving clusters' logs and the failed cluster's name must both be
// in the response, mirroring GetAppInstances_MixedClustersReportsHealthyPlusUnchecked.
func TestGetAppLogs_MixedClustersReportsLogsPlusUnchecked(t *testing.T) {
	srv := startPodsAndLogsServer(t, []corev1.Pod{mkPod("demo-1", "app", "demo", "web")}, map[string]map[string][]string{"demo-1": {"web": {"A1"}}})
	defer srv.Close()

	executor := &fakeExecutor{
		order:   []string{"cGood", "cBroken"},
		clients: map[string]*kubernetes.Clientset{"cGood": clientForServer(t, srv)},
		errs:    map[string]error{"cBroken": errors.New("boom")},
	}
	res, err := GetAppLogs(context.Background(), executor, mustMarshalJSON(t, map[string]interface{}{"app": "demo", "namespace": "app"}))
	require.NoError(t, err)

	decoded, ok := res.(map[string]interface{})
	require.True(t, ok)
	assert.Equal(t, 1, decoded["logCount"])
	assert.Equal(t, []string{"cBroken"}, decoded["uncheckedClusters"])
}

// TestGetAppLogs_AllClustersHealthyOmitsUncheckedKey (kubestellar-mcp#1828):
// the key is present only on the failure path, the same omitempty shape
// GetAppInstances' response carries, so a healthy response stays
// byte-identical to the pre-fix shape.
func TestGetAppLogs_AllClustersHealthyOmitsUncheckedKey(t *testing.T) {
	srv := startPodsAndLogsServer(t, []corev1.Pod{mkPod("demo-1", "app", "demo", "web")}, map[string]map[string][]string{"demo-1": {"web": {"L1"}}})
	defer srv.Close()

	executor := &fakeExecutor{order: []string{"c1"}, clients: map[string]*kubernetes.Clientset{"c1": clientForServer(t, srv)}}
	res, err := GetAppLogs(context.Background(), executor, mustMarshalJSON(t, map[string]interface{}{"app": "demo", "namespace": "app"}))
	require.NoError(t, err)

	decoded, ok := res.(map[string]interface{})
	require.True(t, ok)
	assert.Equal(t, 1, decoded["logCount"])
	assert.NotContains(t, decoded, "uncheckedClusters")
}

// TestGetLogsFromCluster_StreamFailureIsLogged (kubestellar-mcp#1828): a
// pod-log stream that fails to open (or truncates mid-read) must leave a
// structured log record, because the goroutine swallows the error before
// fn returns: the overall call still succeeds and even the per-cluster
// multicluster series records status="success" for this cluster while its
// logs are missing. Capture follows the deprecated_alias_test.go pattern
// (klog.SetOutput with logtostderr disabled).
func TestGetLogsFromCluster_StreamFailureIsLogged(t *testing.T) {
	var buf strings.Builder
	fs := flag.NewFlagSet("test", flag.ContinueOnError)
	klog.InitFlags(fs)
	require.NoError(t, fs.Set("logtostderr", "false"))
	klog.SetOutput(&buf)
	defer klog.SetOutput(nil)

	// The pods list succeeds; every /log request 500s, so the goroutine's
	// Stream-error arm is exercised (the 500 fails the stream open before
	// io.Copy runs).
	pods := []corev1.Pod{mkPod("demo-1", "app", "demo", "web")}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path := r.URL.Path
		if strings.HasPrefix(path, "/api/v1/namespaces/") && strings.HasSuffix(path, "/log") {
			http.Error(w, "boom", http.StatusInternalServerError)
			return
		}
		if strings.HasSuffix(path, "/pods") {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(&corev1.PodList{TypeMeta: metav1.TypeMeta{Kind: "PodList", APIVersion: "v1"}, Items: pods})
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()

	got, err := GetLogsFromCluster(context.Background(), clientForServer(t, server), "c1", "demo", "app", 50, "")
	require.NoError(t, err)
	require.Empty(t, got)

	joined := buf.String()
	assert.Contains(t, joined, "app logs: failed to open pod log stream")
	assert.Contains(t, joined, "demo-1")
}
