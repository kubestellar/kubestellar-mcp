package kustomize

import (
	"context"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// Metrics coverage for the kustomize domain's per-cluster fan-out recording
// (kubestellar-mcp#1397). handleKustomizeOperation's result loop is the
// single recording point: a per-cluster failure is a
// KustomizeResult{Status:"failed"} inside a successful tool response, so
// until mcpserver_exec_fanout_total existed a fully-failing fan-out still
// recorded mcpserver_tool_calls_total{status="success"} for the overall call
// and was invisible on /metrics. Mirrors the before/after assertion pattern
// of pkg/deploy/mcp/server_test.go's
// TestHandleToolCallInvalidParamsRecordsMetric and the helm domain's
// exec_fanout_metrics_test.go.

func execFanoutSeries(t *testing.T, cluster, status string) float64 {
	t.Helper()
	return testutil.ToFloat64(metrics.ExecFanoutTotal.WithLabelValues(string(metrics.ExecFanoutKustomize), cluster, status))
}

func execFanoutDurationCount(t *testing.T, cluster string) uint64 {
	t.Helper()
	families, err := metrics.Registry.Gather()
	if err != nil {
		t.Fatalf("Registry.Gather() error = %v", err)
	}
	for _, f := range families {
		if f.GetName() != "mcpserver_exec_fanout_duration_seconds" {
			continue
		}
		for _, m := range f.GetMetric() {
			domain, c := "", ""
			for _, l := range m.GetLabel() {
				switch l.GetName() {
				case "domain":
					domain = l.GetValue()
				case "cluster":
					c = l.GetValue()
				}
			}
			if domain == string(metrics.ExecFanoutKustomize) && c == cluster {
				return m.GetHistogram().GetSampleCount()
			}
		}
	}
	return 0
}

// TestHandleKustomizeDeleteRecordsExecFanoutMetric extends the delete
// arm: a failed per-cluster delete must increment
// mcpserver_exec_fanout_total{domain="kustomize",status="error"} for the
// failing cluster, complementing the apply-path coverage below.
func TestHandleKustomizeDeleteRecordsExecFanoutMetric(t *testing.T) {
	setupFakeKustomize(t)
	deps := newTestDeps(t, map[string]string{"alpha": "https://alpha.example.com"})
	dir := createTestKustomization(t, "kustomization.yaml")

	t.Setenv("FAKE_KUSTOMIZE_BUILD_STDOUT", "kind: ConfigMap\nmetadata:\n  name: demo\n")
	t.Setenv("FAKE_KUBECTL_DELETE_FAIL", "1")
	t.Setenv("FAKE_KUBECTL_DELETE_STDERR", "error: unable to delete")

	before := execFanoutSeries(t, "alpha", "error")

	got, err := deps.handleKustomizeDelete(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"path":     dir,
		"clusters": []string{"alpha"},
	}))
	if err != nil {
		t.Fatalf("handleKustomizeDelete() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 0 {
		t.Fatalf("successCount = %d, want 0 (fixture forces the failure arm)", result["successCount"])
	}

	after := execFanoutSeries(t, "alpha", "error")
	if after != before+1 {
		t.Fatalf("mcpserver_exec_fanout_total{domain=kustomize,cluster=alpha,status=error}: before=%v after=%v, want +1", before, after)
	}
}

// TestHandleKustomizeApplyRecordsExecFanoutMetrics verifies the recording
// through the full handler path: a failed cluster lands on the error series,
// a successful dry run on the success series, and both produce duration
// observations.
func TestHandleKustomizeApplyRecordsExecFanoutMetrics(t *testing.T) {
	setupFakeKustomize(t)
	deps := newTestDeps(t, map[string]string{"alpha": "https://alpha.example.com"})
	dir := createTestKustomization(t, "kustomization.yaml")

	t.Setenv("FAKE_KUSTOMIZE_BUILD_STDOUT", "kind: ConfigMap\nmetadata:\n  name: demo\n")
	t.Setenv("FAKE_KUBECTL_APPLY_FAIL", "1")
	t.Setenv("FAKE_KUBECTL_APPLY_STDERR", "namespaces \"missing\" not found")

	beforeErr := execFanoutSeries(t, "alpha", "error")
	beforeDur := execFanoutDurationCount(t, "alpha")

	got, err := deps.handleKustomizeApply(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"path":     dir,
		"clusters": []string{"alpha"},
	}))
	if err != nil {
		t.Fatalf("handleKustomizeApply() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 0 {
		t.Fatalf("successCount = %d, want 0 (fixture forces the failure arm)", result["successCount"])
	}

	afterErr := execFanoutSeries(t, "alpha", "error")
	if afterErr != beforeErr+1 {
		t.Fatalf("mcpserver_exec_fanout_total{domain=kustomize,cluster=alpha,status=error}: before=%v after=%v, want +1", beforeErr, afterErr)
	}
	afterDur := execFanoutDurationCount(t, "alpha")
	if afterDur <= beforeDur {
		t.Fatalf("mcpserver_exec_fanout_duration_seconds observations for alpha: before=%d after=%d, want an increase", beforeDur, afterDur)
	}
}

// TestHandleKustomizeApplyDryRunRecordsSuccessSeries guards the success
// mapping: a would-apply dry-run outcome counts as success (matching
// handleKustomizeOperation's success tally), so the counter tracks
// per-cluster volume the way mcpserver_multicluster_operation_total does.
func TestHandleKustomizeApplyDryRunRecordsSuccessSeries(t *testing.T) {
	setupFakeKustomize(t)
	deps := newTestDeps(t, map[string]string{"alpha": "https://alpha.example.com"})
	dir := createTestKustomization(t, "kustomization.yaml")

	t.Setenv("FAKE_KUSTOMIZE_BUILD_STDOUT", "kind: ConfigMap\nmetadata:\n  name: demo\n")

	before := execFanoutSeries(t, "alpha", "success")

	got, err := deps.handleKustomizeApply(context.Background(), mustMarshalJSON(t, map[string]interface{}{
		"path":     dir,
		"clusters": []string{"alpha"},
		"dry_run":  true,
	}))
	if err != nil {
		t.Fatalf("handleKustomizeApply() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 1 {
		t.Fatalf("successCount = %d, want 1 (dry run is a would-apply success)", result["successCount"])
	}

	after := execFanoutSeries(t, "alpha", "success")
	if after != before+1 {
		t.Fatalf("mcpserver_exec_fanout_total{domain=kustomize,cluster=alpha,status=success}: before=%v after=%v, want +1", before, after)
	}
}
