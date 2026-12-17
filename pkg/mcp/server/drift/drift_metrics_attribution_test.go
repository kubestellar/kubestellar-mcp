package drift

import (
	"strings"
	"testing"

	"github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"k8s.io/client-go/rest"
)

// This file pins the ops drift handler's metrics attribution
// (kubestellar-mcp#1702, item 2 of the fix contract): the name that
// reaches DriftDetector.DetectDrift (and through it
// metrics.RecordGitOpsDrift, where the #1634 recording boundary bounds
// it against the discovered set) must be a resolvable kubeconfig context
// name, never the display sentinel "current-context". The sentinel is
// not a context name, so it can never be in the registered set, and
// before #1702 every current-context drift observation collapsed onto
// the fixed cluster="other" label forever - the runbook's
// cluster-isolation step could not isolate anything for the
// no-cluster-argument call shape the tool's own schema documents.

// registerDiscoveredForTest registers names as the discovered-cluster set
// for one test and clears it on cleanup (the set is process-global in
// pkg/metrics).
func registerDiscoveredForTest(t *testing.T, names ...string) {
	t.Helper()
	metrics.SetDiscoveredClusters(names)
	t.Cleanup(func() { metrics.SetDiscoveredClusters(nil) })
}

// TestToolDetectDriftNoClusterArgumentRecordsUnderCurrentContext is the
// red-first pin of the sentinel fix: a call that omits "cluster" (the
// schema documents "uses current context if not specified") records
// under the resolved current-context name's own series, not "other" and
// not a "current-context" sentinel series.
func TestToolDetectDriftNoClusterArgumentRecordsUnderCurrentContext(t *testing.T) {
	registerDiscoveredForTest(t, "beta")

	detector := &fakeDriftDetector{
		drifts: []gitops.DriftResult{{
			Cluster:     "beta",
			Kind:        "ConfigMap",
			Name:        "cfg",
			Namespace:   "apps",
			DriftType:   gitops.DriftTypeModified,
			Differences: []string{"spec.replicas: 2 -> 3"},
		}},
	}
	deps := &handlers.Deps{
		Kubeconfig: "unused",
		CurrentContextResolver: func() (string, error) {
			return "beta", nil
		},
		RESTConfigFactory: func(clusterName string) (*rest.Config, error) {
			return &rest.Config{Host: "https://beta.example"}, nil
		},
		ManifestReaderFactory: func() handlers.ManifestReader {
			return &fakeManifestReader{
				manifests: []gitops.Manifest{{
					APIVersion: "v1",
					Kind:       "ConfigMap",
					Metadata:   gitops.ManifestMetadata{Name: "cfg", Namespace: "apps"},
				}},
			}
		},
		DriftDetectorFactory: func(_ *rest.Config) (handlers.DriftDetector, error) {
			return detector, nil
		},
	}

	result, rpcErr := callTool(t, deps, "detect_drift", map[string]interface{}{
		"repo_url": "https://github.com/example/configs",
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	if result.IsError {
		t.Fatalf("expected success result, got error: %s", result.Content[0].Text)
	}

	// The resolved current-context name reached the detector - the
	// attribution name, not the display sentinel. The series the detector
	// then records through metrics.RecordGitOpsDrift is pinned by
	// pkg/cluster's registration tests and pkg/metrics's boundary tests;
	// a sentinel reaching the detector is the defect this test catches,
	// because the sentinel can never be in the registered discovered set.
	if detector.receivedCluster != "beta" {
		t.Fatalf("detector received cluster %q, want beta (the resolved current-context name, never the display sentinel)", detector.receivedCluster)
	}

	// The tool response keeps the display sentinel for the human reader.
	if !strings.Contains(result.Content[0].Text, "**Cluster:** current-context") {
		t.Fatalf("expected the current-context display sentinel in the tool response, got: %s", result.Content[0].Text)
	}
}
