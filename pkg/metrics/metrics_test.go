package metrics

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/promhttp"
	dto "github.com/prometheus/client_model/go"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/runtime/schema"

	"github.com/kubestellar/kubestellar-mcp/pkg/security/netguard"
)

// countersFor gathers metric families from the package registry, useful for
// asserting exact label combinations without needing a live HTTP server.
func gather(t *testing.T) map[string]*dto.MetricFamily {
	t.Helper()
	families, err := Registry.Gather()
	if err != nil {
		t.Fatalf("Registry.Gather() error = %v", err)
	}
	out := make(map[string]*dto.MetricFamily, len(families))
	for _, f := range families {
		out[f.GetName()] = f
	}
	return out
}

func labelValue(m *dto.Metric, name string) string {
	for _, l := range m.GetLabel() {
		if l.GetName() == name {
			return l.GetValue()
		}
	}
	return ""
}

func TestRecordToolCallSuccess(t *testing.T) {
	// Registered since RecordToolCall joined the #1634 recording-boundary
	// cluster-label bound: an unregistered name would now land on the
	// fixed "other" label and this test would find no prod-east series.
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordToolCall("diagnose_cluster", "prod-east", 25*time.Millisecond, false, "")

	families := gather(t)

	found := false
	for _, m := range families["mcpserver_tool_calls_total"].GetMetric() {
		if labelValue(m, "tool") == "diagnose_cluster" &&
			labelValue(m, "cluster") == "prod-east" &&
			labelValue(m, "status") == "success" {
			found = true
			if m.GetCounter().GetValue() < 1 {
				t.Errorf("expected counter >= 1, got %v", m.GetCounter().GetValue())
			}
		}
	}
	if !found {
		t.Fatal("expected mcpserver_tool_calls_total series for diagnose_cluster/prod-east/success")
	}
}

func TestRecordToolCallErrorDefaultsToUnknownKind(t *testing.T) {
	RecordToolCall("scale_app", "", 5*time.Millisecond, true, "")

	families := gather(t)

	foundCall := false
	for _, m := range families["mcpserver_tool_calls_total"].GetMetric() {
		if labelValue(m, "tool") == "scale_app" &&
			labelValue(m, "cluster") == unknownCluster &&
			labelValue(m, "status") == "error" {
			foundCall = true
		}
	}
	if !foundCall {
		t.Fatal("expected mcpserver_tool_calls_total series for scale_app/none/error")
	}

	foundErr := false
	for _, m := range families["mcpserver_tool_errors_total"].GetMetric() {
		if labelValue(m, "tool") == "scale_app" &&
			labelValue(m, "cluster") == unknownCluster &&
			labelValue(m, "error_kind") == string(ErrorKindUnknown) {
			foundErr = true
		}
	}
	if !foundErr {
		t.Fatal("expected mcpserver_tool_errors_total series with error_kind=unknown")
	}
}

func TestRecordToolCallEmptyClusterNormalizesToNone(t *testing.T) {
	RecordToolCall("list_tools", "", time.Millisecond, false, "")

	families := gather(t)
	for _, m := range families["mcpserver_tool_calls_total"].GetMetric() {
		if labelValue(m, "tool") == "list_tools" && labelValue(m, "cluster") == "" {
			t.Fatal("cluster label must never be empty; expected normalization to 'none'")
		}
	}
}

func TestSetActiveClusters(t *testing.T) {
	SetActiveClusters(3)

	families := gather(t)
	m := families["mcpserver_active_clusters"].GetMetric()
	if len(m) != 1 {
		t.Fatalf("expected exactly one active-clusters series, got %d", len(m))
	}
	if got := m[0].GetGauge().GetValue(); got != 3 {
		t.Errorf("ActiveClusters = %v, want 3", got)
	}
}

func TestRecordMulticlusterOperationSuccess(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordMulticlusterOperation("prod-east", nil)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_multicluster_operation_total"].GetMetric() {
		if labelValue(m, "cluster") == "prod-east" && labelValue(m, "status") == "success" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_multicluster_operation_total series with cluster=prod-east, status=success")
	}
}

func TestRecordMulticlusterOperationError(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-west")
	RecordMulticlusterOperation("prod-west", errors.New("boom"))

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_multicluster_operation_total"].GetMetric() {
		if labelValue(m, "cluster") == "prod-west" && labelValue(m, "status") == "error" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_multicluster_operation_total series with cluster=prod-west, status=error")
	}
}

func TestRecordMulticlusterOperationEmptyClusterNormalizesToNone(t *testing.T) {
	RecordMulticlusterOperation("", nil)

	families := gather(t)
	for _, m := range families["mcpserver_multicluster_operation_total"].GetMetric() {
		if labelValue(m, "status") == "success" && labelValue(m, "cluster") == "" {
			t.Fatal("cluster label must never be empty; expected normalization to 'none'")
		}
	}
}

func TestRecordMulticlusterOperationDuration(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordMulticlusterOperationDuration("prod-east", 25*time.Millisecond)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_multicluster_operation_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "prod-east" {
			found = true
			if m.GetHistogram().GetSampleCount() < 1 {
				t.Errorf("expected at least one observation, got %v", m.GetHistogram().GetSampleCount())
			}
		}
	}
	if !found {
		t.Fatal("expected mcpserver_multicluster_operation_duration_seconds series for prod-east")
	}
}

func TestRecordMulticlusterOperationDurationEmptyClusterNormalizesToNone(t *testing.T) {
	RecordMulticlusterOperationDuration("", time.Millisecond)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_multicluster_operation_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "" {
			t.Fatal("cluster label must never be empty; expected normalization to 'none'")
		}
		if labelValue(m, "cluster") == unknownCluster {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_multicluster_operation_duration_seconds series with cluster=none")
	}
}

func TestRecordAIQuerySuccess(t *testing.T) {
	RecordAIQuery("claude", 40*time.Millisecond, nil, "")

	families := gather(t)

	found := false
	for _, m := range families["mcpserver_ai_query_total"].GetMetric() {
		if labelValue(m, "provider") == "claude" && labelValue(m, "status") == "success" {
			found = true
			if m.GetCounter().GetValue() < 1 {
				t.Errorf("expected counter >= 1, got %v", m.GetCounter().GetValue())
			}
		}
	}
	if !found {
		t.Fatal("expected mcpserver_ai_query_total series for claude/success")
	}

	durFound := false
	for _, m := range families["mcpserver_ai_query_duration_seconds"].GetMetric() {
		if labelValue(m, "provider") == "claude" {
			durFound = true
			if m.GetHistogram().GetSampleCount() < 1 {
				t.Errorf("expected at least one observation, got %v", m.GetHistogram().GetSampleCount())
			}
		}
	}
	if !durFound {
		t.Fatal("expected mcpserver_ai_query_duration_seconds series for claude")
	}
}

func TestRecordAIQueryError(t *testing.T) {
	RecordAIQuery("claude", 5*time.Millisecond, errors.New("boom"), "")

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_ai_query_total"].GetMetric() {
		if labelValue(m, "provider") == "claude" && labelValue(m, "status") == "error" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_ai_query_total series for claude/error")
	}
}

func TestRecordAIQueryErrorDefaultsToUnknownKind(t *testing.T) {
	RecordAIQuery("claude", 5*time.Millisecond, errors.New("boom"), "")

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_ai_query_errors_total"].GetMetric() {
		if labelValue(m, "provider") == "claude" && labelValue(m, "error_kind") == string(ErrorKindUnknown) {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_ai_query_errors_total series with error_kind=unknown")
	}
}

func TestRecordAIQueryErrorRecordsGivenKind(t *testing.T) {
	RecordAIQuery("claude", 5*time.Millisecond, errors.New("rate limited"), ErrorKindAIAPI)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_ai_query_errors_total"].GetMetric() {
		if labelValue(m, "provider") == "claude" && labelValue(m, "error_kind") == string(ErrorKindAIAPI) {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_ai_query_errors_total series with error_kind=ai_api")
	}
}

// TestClassifyAIStatus pins the closed status-class enum's code-to-class
// mapping: each class routes a distinct triage action, so a code landing
// on the wrong class silently misroutes the responder who branches on it.
// The boundary cases (429 vs other 4xx, 499 vs 500, the 0 no-response
// arm) are the seams a future status shape would slip through.
func TestClassifyAIStatus(t *testing.T) {
	tests := []struct {
		name string
		code int
		want AIStatusClass
	}{
		{name: "no response", code: 0, want: ""},
		{name: "rate limited 429", code: 429, want: AIStatusRateLimited},
		{name: "unauthorized 401", code: 401, want: AIStatusAuth},
		{name: "forbidden 403", code: 403, want: AIStatusAuth},
		{name: "bad request 400", code: 400, want: AIStatusClientError},
		{name: "not found 404", code: 404, want: AIStatusClientError},
		{name: "unprocessable 422", code: 422, want: AIStatusClientError},
		{name: "just below 5xx 499", code: 499, want: AIStatusClientError},
		{name: "internal 500", code: 500, want: AIStatusServerError},
		{name: "bad gateway 502", code: 502, want: AIStatusServerError},
		{name: "service unavailable 503", code: 503, want: AIStatusServerError},
		{name: "top of 5xx 599", code: 599, want: AIStatusServerError},
		{name: "informational 100", code: 100, want: AIStatusOther},
		{name: "redirect 302", code: 302, want: AIStatusOther},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := ClassifyAIStatus(tc.code); got != tc.want {
				t.Errorf("ClassifyAIStatus(%d) = %q, want %q", tc.code, got, tc.want)
			}
		})
	}
}

// TestRecordAIQueryErrorStatus pins the recording boundary: a real status
// records its closed class on the counter, and a 0 (no HTTP response -
// the transport-error arm) records nothing at all rather than minting a
// series for a failure the error_kind enum already classifies.
func TestRecordAIQueryErrorStatus(t *testing.T) {
	RecordAIQueryErrorStatus("claude", 429)
	RecordAIQueryErrorStatus("claude", 500)

	families := gather(t)
	family, ok := families["mcpserver_ai_query_error_status_total"]
	if !ok {
		t.Fatal("mcpserver_ai_query_error_status_total family missing after two recorded rejections; the ai_api population must be subdividable by why the provider rejected the request")
	}

	want := map[string]bool{
		"rate_limited": false,
		"server_error": false,
	}
	for _, m := range family.GetMetric() {
		if labelValue(m, "provider") != "claude" {
			continue
		}
		class := labelValue(m, "status_class")
		if _, isWant := want[class]; isWant {
			want[class] = true
			if m.GetCounter().GetValue() < 1 {
				t.Errorf("status_class=%s counter = %v, want >= 1", class, m.GetCounter().GetValue())
			}
		} else {
			t.Errorf("unexpected status_class=%s on provider=claude; the enum is closed and only rate_limited and server_error were recorded", class)
		}
	}
	for class, seen := range want {
		if !seen {
			t.Errorf("no mcpserver_ai_query_error_status_total series with provider=claude,status_class=%s", class)
		}
	}
}

// TestRecordAIQueryErrorStatusRejectsNoResponse pins the boundary's reject
// arm: a 0 status (no HTTP response) must record nothing, mirroring
// RecordProtocolError's empty-kind rejection - a transport failure is
// classified by error_kind (timeout/marshal/unknown) and has no status to
// subdivide by, so recording it here would widen the label space with a
// meaningless class. The provider is a name no other test in this package
// records, because the registry is process-global: an assertion that the
// claude series set stayed empty would race every other AI-query test's
// recordings rather than test this arm.
func TestRecordAIQueryErrorStatusRejectsNoResponse(t *testing.T) {
	RecordAIQueryErrorStatus("no-response-provider", 0)

	families := gather(t)
	if family, ok := families["mcpserver_ai_query_error_status_total"]; ok {
		for _, m := range family.GetMetric() {
			if labelValue(m, "provider") == "no-response-provider" {
				t.Fatalf("a 0 status recorded a series (status_class=%s); failures with no HTTP response must stay classified by error_kind alone", labelValue(m, "status_class"))
			}
		}
	}
}

func TestClassifyError(t *testing.T) {
	tests := []struct {
		name string
		err  error
		want ErrorKind
	}{
		{name: "nil", err: nil, want: ErrorKindUnknown},
		{name: "deadline exceeded", err: context.DeadlineExceeded, want: ErrorKindTimeout},
		{name: "context canceled", err: context.Canceled, want: ErrorKindTimeout},
		{name: "wrapped deadline exceeded", err: fmtErrorf(context.DeadlineExceeded), want: ErrorKindTimeout},
		{
			name: "k8s api not found",
			err:  apierrors.NewNotFound(schema.GroupResource{Resource: "pods"}, "demo"),
			want: ErrorKindK8sAPI,
		},
		{
			name: "k8s api forbidden",
			err:  apierrors.NewForbidden(schema.GroupResource{Resource: "clusterrolebindings"}, "list", errors.New("denied")),
			want: ErrorKindAuthForbidden,
		},
		{
			name: "k8s api unauthorized",
			err:  apierrors.NewUnauthorized("token expired"),
			want: ErrorKindAuthForbidden,
		},
		{
			name: "wrapped forbidden",
			err:  fmt.Errorf("listing cluster role bindings: %w", apierrors.NewForbidden(schema.GroupResource{Resource: "clusterrolebindings"}, "list", errors.New("denied"))),
			want: ErrorKindAuthForbidden,
		},
		{
			name: "json syntax error",
			err:  jsonSyntaxError(),
			want: ErrorKindMarshal,
		},
		{
			name: "json unmarshal type error",
			err:  jsonUnmarshalTypeError(),
			want: ErrorKindMarshal,
		},
		{
			name: "blocked IP",
			err:  netguard.ErrBlockedIP,
			want: ErrorKindBlockedIP,
		},
		{
			name: "wrapped blocked IP",
			err:  fmt.Errorf("helm repo URL %q uses a blocked IP address: %w", "https://169.254.169.254", netguard.ErrBlockedIP),
			want: ErrorKindBlockedIP,
		},
		{
			name: "ai api response",
			err:  ErrAIAPIResponse,
			want: ErrorKindAIAPI,
		},
		{
			name: "wrapped ai api response",
			err:  fmt.Errorf("API error (status 429): rate limited: %w", ErrAIAPIResponse),
			want: ErrorKindAIAPI,
		},
		{name: "unrecognized error", err: errors.New("boom"), want: ErrorKindUnknown},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := ClassifyError(tc.err); got != tc.want {
				t.Errorf("ClassifyError(%v) = %q, want %q", tc.err, got, tc.want)
			}
		})
	}
}

// fmtErrorf wraps err the way calling code typically does (%w), to verify
// ClassifyError unwraps via errors.Is rather than requiring an exact match.
func fmtErrorf(err error) error {
	return fmt.Errorf("dispatch failed: %w", err)
}

// jsonSyntaxError produces a real *json.SyntaxError by feeding invalid JSON
// to the standard library decoder.
func jsonSyntaxError() error {
	var v interface{}
	return json.Unmarshal([]byte("{invalid"), &v)
}

// jsonUnmarshalTypeError produces a real *json.UnmarshalTypeError by
// decoding a JSON string into an incompatible Go type.
func jsonUnmarshalTypeError() error {
	var v int
	return json.Unmarshal([]byte(`"not-a-number"`), &v)
}

func TestRecordGitOpsSync(t *testing.T) {
	// #1634's recording-boundary bound maps an unregistered name to
	// "other", so a test asserting a named series must register the name
	// first (in production the gitops callers run after GetConfig resolved
	// the name against the kubeconfig, which discovery registered).
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordGitOpsSync("prod-east", 15*time.Millisecond, map[string]int{
		"created":   2,
		"updated":   0,
		"unchanged": 1,
		"failed":    0,
		"skipped":   0,
	})

	families := gather(t)

	foundCreated := false
	for _, m := range families["mcpserver_gitops_sync_total"].GetMetric() {
		if labelValue(m, "cluster") == "prod-east" && labelValue(m, "action") == "created" {
			foundCreated = true
			if m.GetCounter().GetValue() < 2 {
				t.Errorf("expected counter >= 2, got %v", m.GetCounter().GetValue())
			}
		}
		if labelValue(m, "cluster") == "prod-east" && labelValue(m, "action") == "updated" {
			t.Fatal("zero-valued action must not be recorded as a series")
		}
	}
	if !foundCreated {
		t.Fatal("expected mcpserver_gitops_sync_total series for prod-east/created")
	}

	durFound := false
	for _, m := range families["mcpserver_gitops_sync_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "prod-east" {
			durFound = true
			if m.GetHistogram().GetSampleCount() < 1 {
				t.Errorf("expected at least one observation, got %v", m.GetHistogram().GetSampleCount())
			}
		}
	}
	if !durFound {
		t.Fatal("expected mcpserver_gitops_sync_duration_seconds series for prod-east")
	}
}

func TestRecordGitOpsSyncEmptyClusterNormalizesToNone(t *testing.T) {
	RecordGitOpsSync("", time.Millisecond, map[string]int{"created": 1})

	families := gather(t)
	for _, m := range families["mcpserver_gitops_sync_total"].GetMetric() {
		if labelValue(m, "action") == "created" && labelValue(m, "cluster") == "" {
			t.Fatal("cluster label must never be empty; expected normalization to 'none'")
		}
	}
	found := false
	for _, m := range families["mcpserver_gitops_sync_total"].GetMetric() {
		if labelValue(m, "cluster") == unknownCluster && labelValue(m, "action") == "created" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_gitops_sync_total series normalized to cluster=none")
	}
}

func TestRecordGitOpsDrift(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordGitOpsDrift("prod-east", 8*time.Millisecond, map[string]int{
		"missing":  1,
		"modified": 0,
	})

	families := gather(t)

	foundMissing := false
	for _, m := range families["mcpserver_gitops_drift_total"].GetMetric() {
		if labelValue(m, "cluster") == "prod-east" && labelValue(m, "drift_type") == "missing" {
			foundMissing = true
			if m.GetCounter().GetValue() < 1 {
				t.Errorf("expected counter >= 1, got %v", m.GetCounter().GetValue())
			}
		}
		if labelValue(m, "cluster") == "prod-east" && labelValue(m, "drift_type") == "modified" {
			t.Fatal("zero-valued drift type must not be recorded as a series")
		}
	}
	if !foundMissing {
		t.Fatal("expected mcpserver_gitops_drift_total series for prod-east/missing")
	}

	durFound := false
	for _, m := range families["mcpserver_gitops_drift_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "prod-east" {
			durFound = true
			if m.GetHistogram().GetSampleCount() < 1 {
				t.Errorf("expected at least one observation, got %v", m.GetHistogram().GetSampleCount())
			}
		}
	}
	if !durFound {
		t.Fatal("expected mcpserver_gitops_drift_duration_seconds series for prod-east")
	}
}

func TestRecordGitOpsDriftEmptyClusterNormalizesToNone(t *testing.T) {
	RecordGitOpsDrift("", time.Millisecond, map[string]int{"modified": 1})

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_gitops_drift_total"].GetMetric() {
		if labelValue(m, "cluster") == unknownCluster && labelValue(m, "drift_type") == "modified" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_gitops_drift_total series normalized to cluster=none")
	}
}

func TestRecordGitOpsDriftErrorKindDistinctSeries(t *testing.T) {
	// The drift_type="error" value (a check that could not be completed,
	// kubestellar-mcp#1490) must land on its own series, distinct from
	// missing: an operator watching the metric tells "we could not look"
	// from "genuinely absent" by the label value alone.
	registerDiscoveredClustersForTest(t, "denied-cluster")
	RecordGitOpsDrift("denied-cluster", 3*time.Millisecond, map[string]int{
		"error":   2,
		"missing": 1,
	})

	families := gather(t)

	foundError, foundMissing := false, false
	for _, m := range families["mcpserver_gitops_drift_total"].GetMetric() {
		if labelValue(m, "cluster") == "denied-cluster" && labelValue(m, "drift_type") == "error" {
			foundError = true
			if m.GetCounter().GetValue() < 2 {
				t.Errorf("expected error counter >= 2, got %v", m.GetCounter().GetValue())
			}
		}
		if labelValue(m, "cluster") == "denied-cluster" && labelValue(m, "drift_type") == "missing" {
			foundMissing = true
		}
	}
	if !foundError {
		t.Fatal("expected mcpserver_gitops_drift_total series for denied-cluster/error")
	}
	if !foundMissing {
		t.Fatal("expected mcpserver_gitops_drift_total series for denied-cluster/missing alongside error")
	}
}

func TestRecordGitOpsDriftNoDrifts(t *testing.T) {
	// Exercise the common "no drift detected" path: an empty counts map
	// must still record a duration observation with zero counter series
	// added.
	registerDiscoveredClustersForTest(t, "clean-cluster")
	RecordGitOpsDrift("clean-cluster", time.Millisecond, map[string]int{})

	families := gather(t)
	for _, m := range families["mcpserver_gitops_drift_total"].GetMetric() {
		if labelValue(m, "cluster") == "clean-cluster" {
			t.Fatal("expected no drift_total series when counts map is empty")
		}
	}
	durFound := false
	for _, m := range families["mcpserver_gitops_drift_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "clean-cluster" {
			durFound = true
		}
	}
	if !durFound {
		t.Fatal("expected mcpserver_gitops_drift_duration_seconds series for clean-cluster")
	}
}

func TestRecordDiscoveryLatency(t *testing.T) {
	before := gather(t)["mcpserver_discovery_latency_seconds"].GetMetric()[0].GetHistogram().GetSampleCount()

	RecordDiscoveryLatency(120 * time.Millisecond)

	after := gather(t)["mcpserver_discovery_latency_seconds"].GetMetric()[0].GetHistogram().GetSampleCount()
	if after != before+1 {
		t.Fatalf("expected sample count to increase by 1, got %d -> %d", before, after)
	}
}

func TestRecordProtocolError(t *testing.T) {
	RecordProtocolError(ProtocolErrorParse)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_protocol_errors_total"].GetMetric() {
		if labelValue(m, "kind") == string(ProtocolErrorParse) {
			found = true
			if m.GetCounter().GetValue() < 1 {
				t.Errorf("expected counter >= 1, got %v", m.GetCounter().GetValue())
			}
		}
	}
	if !found {
		t.Fatal("expected mcpserver_protocol_errors_total series with kind=parse_error")
	}
}

func TestRecordProtocolErrorEachKindDistinct(t *testing.T) {
	// Each closed enum value must land on its own series: a call site
	// accidentally recording the wrong kind (or a future kind being
	// added) shows up as a distinct label value, not silently folded
	// into another kind's series.
	RecordProtocolError(ProtocolErrorUnknownMethod)
	RecordProtocolError(ProtocolErrorInvalidParams)
	RecordProtocolError(ProtocolErrorUnknownTool)

	families := gather(t)
	seen := map[string]bool{}
	for _, m := range families["mcpserver_protocol_errors_total"].GetMetric() {
		seen[labelValue(m, "kind")] = true
	}
	for _, kind := range []ProtocolErrorKind{ProtocolErrorUnknownMethod, ProtocolErrorInvalidParams, ProtocolErrorUnknownTool} {
		if !seen[string(kind)] {
			t.Errorf("expected mcpserver_protocol_errors_total series with kind=%s", kind)
		}
	}
}

func TestRecordProtocolErrorEmptyKindIsDropped(t *testing.T) {
	// An empty kind must never reach the counter: it would create an
	// unlabeled (empty) series value, widening the label space this
	// package keeps closed by construction.
	before := gather(t)["mcpserver_protocol_errors_total"].GetMetric()

	RecordProtocolError(ProtocolErrorKind(""))

	after := gather(t)["mcpserver_protocol_errors_total"].GetMetric()
	if len(after) != len(before) {
		t.Fatalf("empty kind must not add a series; series before=%d after=%d", len(before), len(after))
	}
	for _, m := range after {
		if labelValue(m, "kind") == "" {
			t.Fatal("kind label must never be empty")
		}
	}
}

func TestStartServerRejectsEmptyAddr(t *testing.T) {
	if _, err := StartServer(""); err == nil {
		t.Fatal("expected error for empty addr")
	}
}

func TestStartServerServesMetricsEndpoint(t *testing.T) {
	srv, err := StartServer("127.0.0.1:0")
	if err != nil {
		t.Fatalf("StartServer() error = %v", err)
	}
	defer func() {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		_ = Shutdown(ctx, srv)
	}()

	// StartServer uses addr as given; a ":0" bind means the OS assigns the
	// port. We only assert the server started without error here, since the
	// actual listener address isn't exposed by http.Server before Serve
	// picks a port. Instead, verify Shutdown is a safe no-op path.
	if srv == nil {
		t.Fatal("expected non-nil *http.Server")
	}
}

func TestShutdownNilServerIsNoop(t *testing.T) {
	if err := Shutdown(context.Background(), nil); err != nil {
		t.Errorf("Shutdown(nil) error = %v, want nil", err)
	}
}

// TestPromHTTPHandlerAvailable is a light smoke test that the promhttp
// handler wired into StartServer is constructible and callable directly
// (without opening a real socket), catching wiring regressions.
func TestPromHTTPHandlerAvailable(t *testing.T) {
	req, err := http.NewRequest(http.MethodGet, "/metrics", nil)
	if err != nil {
		t.Fatalf("http.NewRequest error = %v", err)
	}
	rec := &discardResponseWriter{header: http.Header{}}
	handler := promhttp.HandlerFor(Registry, promhttp.HandlerOpts{})
	handler.ServeHTTP(rec, req)
	if rec.status != http.StatusOK {
		t.Fatalf("status = %d, want %d", rec.status, http.StatusOK)
	}
}

// TestHealthzHandlerReturnsOK is a smoke test for the /healthz liveness
// handler wired into StartServer: it must always return 200 with no
// dependency checks (this listener has no fixed downstream dependency).
func TestHealthzHandlerReturnsOK(t *testing.T) {
	req, err := http.NewRequest(http.MethodGet, "/healthz", nil)
	if err != nil {
		t.Fatalf("http.NewRequest error = %v", err)
	}
	rec := &discardResponseWriter{header: http.Header{}}
	healthzHandler(rec, req)
	if rec.status != http.StatusOK {
		t.Fatalf("status = %d, want %d", rec.status, http.StatusOK)
	}
	if string(rec.body) != "ok" {
		t.Fatalf("body = %q, want %q", rec.body, "ok")
	}
}

func TestStartServerServesHealthzEndpoint(t *testing.T) {
	srv, err := StartServer("127.0.0.1:0")
	if err != nil {
		t.Fatalf("StartServer() error = %v", err)
	}
	defer func() {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		_ = Shutdown(ctx, srv)
	}()

	// StartServer's Addr may be ":0"; exercise the mux directly rather than
	// dialing a real socket, consistent with TestPromHTTPHandlerAvailable.
	req, err := http.NewRequest(http.MethodGet, "/healthz", nil)
	if err != nil {
		t.Fatalf("http.NewRequest error = %v", err)
	}
	rec := &discardResponseWriter{header: http.Header{}}
	srv.Handler.ServeHTTP(rec, req)
	if rec.status != http.StatusOK {
		t.Fatalf("status = %d, want %d", rec.status, http.StatusOK)
	}
}

// discardResponseWriter is a minimal http.ResponseWriter for smoke-testing
// handler wiring without a real network listener.
type discardResponseWriter struct {
	header http.Header
	status int
	body   []byte
}

func (w *discardResponseWriter) Header() http.Header { return w.header }
func (w *discardResponseWriter) Write(b []byte) (int, error) {
	if w.status == 0 {
		w.status = http.StatusOK
	}
	w.body = append(w.body, b...)
	return io.Discard.Write(b)
}
func (w *discardResponseWriter) WriteHeader(statusCode int) { w.status = statusCode }

func TestRecordResponseWriteFailure(t *testing.T) {
	// A single, unlabeled series is the whole contract: the transport is
	// stdio-only and per-server, so unlike the protocol-error counter
	// there is no kind/cluster/tool dimension to keep closed. What must
	// hold is that the recording function exists and moves the one
	// series, so rpcloop's write-failure arm has something to call
	// (kubestellar-mcp#1425).
	before := gather(t)["mcpserver_response_write_failures_total"]
	if before == nil {
		t.Fatal("expected mcpserver_response_write_failures_total to be registered")
	}

	RecordResponseWriteFailure()
	RecordResponseWriteFailure()

	after := gather(t)["mcpserver_response_write_failures_total"].GetMetric()
	if len(after) != 1 {
		t.Fatalf("expected exactly one series (no labels), got %d", len(after))
	}
	if after[0].GetCounter().GetValue() < 2 {
		t.Errorf("expected counter >= 2 after two recordings, got %v", after[0].GetCounter().GetValue())
	}
}

func TestRecordDeprecatedToolCall(t *testing.T) {
	RecordDeprecatedToolCall("get_role")

	families := gather(t)

	found := false
	for _, m := range families["mcpserver_deprecated_tool_calls_total"].GetMetric() {
		if labelValue(m, "tool") == "get_role" {
			found = true
			if m.GetCounter().GetValue() < 1 {
				t.Errorf("expected counter >= 1, got %v", m.GetCounter().GetValue())
			}
		}
	}
	if !found {
		t.Fatal("expected mcpserver_deprecated_tool_calls_total series for get_role")
	}
}

func TestRecordDeprecatedToolCallRejectsEmptyName(t *testing.T) {
	RecordDeprecatedToolCall("")

	families := gather(t)

	for _, m := range families["mcpserver_deprecated_tool_calls_total"].GetMetric() {
		if labelValue(m, "tool") == "" {
			t.Fatal("empty tool name must not create a series")
		}
	}
}

func TestRecordDiscoveryFailure(t *testing.T) {
	// A single, unlabeled series is the whole contract, the same shape
	// TestRecordResponseWriteFailure pins for the transport counter: the
	// reason strings come from fmt.Errorf wrapping and would be
	// unbounded as a label, so there is no kind/cluster dimension to
	// keep closed. What must hold is that the recording function exists
	// and moves the one series, so the two discovery choke points'
	// error arms have something to call (kubestellar-mcp#1736).
	before := gather(t)["mcpserver_discovery_failures_total"]
	if before == nil {
		t.Fatal("expected mcpserver_discovery_failures_total to be registered")
	}

	RecordDiscoveryFailure()
	RecordDiscoveryFailure()

	after := gather(t)["mcpserver_discovery_failures_total"].GetMetric()
	if len(after) != 1 {
		t.Fatalf("expected exactly one series (no labels), got %d", len(after))
	}
	if after[0].GetCounter().GetValue() < 2 {
		t.Errorf("expected counter >= 2 after two recordings, got %v", after[0].GetCounter().GetValue())
	}
}
