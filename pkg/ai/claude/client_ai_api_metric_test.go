package claude

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// TestQueryNon2xxRecordsAIApiErrorKind pins the production path that
// produces the ai_api error kind end to end (kubestellar-mcp#1786): a
// real non-2xx provider response driven through Query must increment
// mcpserver_ai_query_errors_total{provider="claude",error_kind="ai_api"}
// and must not record error_kind="unknown" for the same query. Before
// the sentinel moved below the classifier, this bridge was a two-line
// hand-off in sendRequest's defer with no test driving it, so a silent
// regression to unknown - the state the runbook defines as a
// classification gap - would shift the MCPServerHighAIQueryErrorRate
// triage split with no gate firing.
//
// Delta-style (the registry is process-global): the before/after
// difference is asserted, not absolute values, the same shape
// gitops_cluster_label_bounding_test.go and the discovery registration
// tests use with testutil.ToFloat64.
func TestQueryNon2xxRecordsAIApiErrorKind(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(`{"error":{"type":"rate_limit_error","message":"too many requests"}}`))
	}))
	defer server.Close()

	client := &Client{apiKey: "secret", baseURL: server.URL, model: "claude-test", httpClient: server.Client()}

	beforeAIAPI := testutil.ToFloat64(metrics.AIQueryErrorsTotal.WithLabelValues("claude", string(metrics.ErrorKindAIAPI)))
	beforeUnknown := testutil.ToFloat64(metrics.AIQueryErrorsTotal.WithLabelValues("claude", string(metrics.ErrorKindUnknown)))

	if _, err := client.Query(context.Background(), "system", "question"); err == nil {
		t.Fatal("Query() error = nil; want the non-2xx response to fail")
	}

	afterAIAPI := testutil.ToFloat64(metrics.AIQueryErrorsTotal.WithLabelValues("claude", string(metrics.ErrorKindAIAPI)))
	afterUnknown := testutil.ToFloat64(metrics.AIQueryErrorsTotal.WithLabelValues("claude", string(metrics.ErrorKindUnknown)))

	if afterAIAPI != beforeAIAPI+1 {
		t.Fatalf("mcpserver_ai_query_errors_total{provider=\"claude\",error_kind=\"ai_api\"} = %v after the query, want %v (before %v + 1)", afterAIAPI, beforeAIAPI+1, beforeAIAPI)
	}
	if afterUnknown != beforeUnknown {
		t.Fatalf("mcpserver_ai_query_errors_total{provider=\"claude\",error_kind=\"unknown\"} = %v after the query, want unchanged (%v): a provider rejection classified as unknown is the classification-gap reading, not a provider-side rejection", afterUnknown, beforeUnknown)
	}
}
