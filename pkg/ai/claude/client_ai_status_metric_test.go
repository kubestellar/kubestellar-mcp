package claude

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// TestQueryNon2xxRecordsStatusClass pins the production path that
// subdivides the ai_api error population by why the provider rejected the
// request (metrics.RecordAIQueryErrorStatus): a real non-2xx provider
// response driven through Query must increment
// mcpserver_ai_query_error_status_total{provider="claude",status_class=...}
// with the class its status code maps to, and must not record any other
// class for the same query. Before this recording call existed, the status
// code was in the error message text and nowhere else on the error path -
// the sentinel the defer classifies on carries no code - so a 429 (back
// off and retry), a 401 (fix the credential) and a 5xx (provider outage,
// read the status page) all landed on the single error_kind="ai_api"
// series with nothing to branch the AI-provider triage step's readings on.
//
// Delta-style (the registry is process-global): the before/after
// difference is asserted, not absolute values, the same shape
// client_ai_api_metric_test.go uses.
func TestQueryNon2xxRecordsStatusClass(t *testing.T) {
	tests := []struct {
		name       string
		statusCode int
		wantClass  metrics.AIStatusClass
	}{
		{name: "429 rate limit", statusCode: http.StatusTooManyRequests, wantClass: metrics.AIStatusRateLimited},
		{name: "401 unauthorized", statusCode: http.StatusUnauthorized, wantClass: metrics.AIStatusAuth},
		{name: "500 server error", statusCode: http.StatusInternalServerError, wantClass: metrics.AIStatusServerError},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(tc.statusCode)
				_, _ = w.Write([]byte(`{"error":{"type":"api_error","message":"rejected"}}`))
			}))
			defer server.Close()

			client := &Client{apiKey: "secret", baseURL: server.URL, model: "claude-test", httpClient: server.Client()}

			before := map[metrics.AIStatusClass]float64{}
			for _, class := range []metrics.AIStatusClass{
				metrics.AIStatusRateLimited,
				metrics.AIStatusAuth,
				metrics.AIStatusClientError,
				metrics.AIStatusServerError,
				metrics.AIStatusOther,
			} {
				before[class] = testutil.ToFloat64(metrics.AIQueryErrorStatusTotal.WithLabelValues("claude", string(class)))
			}

			if _, err := client.Query(context.Background(), "system", "question"); err == nil {
				t.Fatal("Query() error = nil; want the non-2xx response to fail")
			}

			for _, class := range []metrics.AIStatusClass{
				metrics.AIStatusRateLimited,
				metrics.AIStatusAuth,
				metrics.AIStatusClientError,
				metrics.AIStatusServerError,
				metrics.AIStatusOther,
			} {
				after := testutil.ToFloat64(metrics.AIQueryErrorStatusTotal.WithLabelValues("claude", string(class)))
				want := before[class]
				if class == tc.wantClass {
					want++
				}
				if after != want {
					t.Fatalf("mcpserver_ai_query_error_status_total{provider=\"claude\",status_class=%q} = %v after a %d response, want %v (only the mapped class may move)", class, after, tc.statusCode, want)
				}
			}
		})
	}
}

// TestQueryTransportErrorRecordsNoStatusClass pins the boundary's reject
// arm end to end: a transport failure never reaches the non-2xx branch,
// so no status class may be recorded for it - it stays classified by
// error_kind alone (timeout/marshal/unknown), where the runbook's
// local-vs-provider-side reading already lives.
func TestQueryTransportErrorRecordsNoStatusClass(t *testing.T) {
	client := &Client{
		apiKey:     "secret",
		baseURL:    "http://example.invalid",
		model:      "claude-test",
		httpClient: &http.Client{Transport: errRoundTripper{err: errors.New("boom")}},
	}

	before := 0.0
	for _, class := range []metrics.AIStatusClass{
		metrics.AIStatusRateLimited,
		metrics.AIStatusAuth,
		metrics.AIStatusClientError,
		metrics.AIStatusServerError,
		metrics.AIStatusOther,
	} {
		before += testutil.ToFloat64(metrics.AIQueryErrorStatusTotal.WithLabelValues("claude", string(class)))
	}

	if _, err := client.Query(context.Background(), "system", "question"); err == nil {
		t.Fatal("Query() error = nil; want the transport failure to fail")
	}

	after := 0.0
	for _, class := range []metrics.AIStatusClass{
		metrics.AIStatusRateLimited,
		metrics.AIStatusAuth,
		metrics.AIStatusClientError,
		metrics.AIStatusServerError,
		metrics.AIStatusOther,
	} {
		after += testutil.ToFloat64(metrics.AIQueryErrorStatusTotal.WithLabelValues("claude", string(class)))
	}

	if after != before {
		t.Fatalf("total mcpserver_ai_query_error_status_total{provider=\"claude\"} moved from %v to %v on a transport failure; failures with no HTTP response must record no status class", before, after)
	}
}
