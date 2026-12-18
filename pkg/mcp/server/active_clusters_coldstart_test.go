package server

import (
	"context"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// This file pins the ops server's startup reachable-cluster gauge
// publication (kubestellar-mcp#1721): the gauge must read the kubeconfig's
// context count after Run starts, not its zero default. #1706 taught
// Server.Run to run one kubeconfig discovery before the loop starts (the
// registration that keeps the #1634 recording boundary's cluster label
// bound from the first tool call); #1721 taught that same discovery -
// pkg/cluster.Discoverer.DiscoverClusters - to publish
// mcpserver_active_clusters. Together they mean an ops target's first
// scrape reads the discovered count, the same first-scape freshness
// SetBuildInfo gives the identity series. Before #1721 the gauge read 0
// forever on an ops target while every discovery ran, the exact gap
// #1090 documented and scoped away as a stopgap.
//
// The gauge is process-global in pkg/metrics: reset it to 0 first (the
// true cold-start state) and again on cleanup, so these tests neither
// depend on nor leak into sibling tests' publications.
func resetActiveClustersForColdStart(t *testing.T) {
	t.Helper()
	metrics.SetActiveClusters(0)
	t.Cleanup(func() { metrics.SetActiveClusters(0) })
}

// TestRunPublishesActiveClustersAtStartup is the red-first pin of the
// startup publication: after Run over a kubeconfig with three contexts,
// the gauge reads 3, not the zero default an unpublishing startup would
// leave. Red with the metrics.SetActiveClusters call removed from
// pkg/cluster.Discoverer.DiscoverClusters: the gauge stays 0.
func TestRunPublishesActiveClustersAtStartup(t *testing.T) {
	resetActiveClustersForColdStart(t)

	kubeconfig := writeColdStartKubeconfig(t, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
		"gamma": "https://gamma.example.com",
	}, "beta")

	s := NewServer(kubeconfig)
	s.SetTransport(strings.NewReader(`{"jsonrpc":"2.0","id":"ping-1","method":"ping"}`+"\n"), &strings.Builder{})
	if err := s.Run(context.Background()); err != nil {
		t.Fatalf("Run() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 3 {
		t.Fatalf("mcpserver_active_clusters = %v after Run over a 3-context kubeconfig, want 3 (the startup discovery must publish the discovered count before the first scrape; kubestellar-mcp#1721)", got)
	}
}

// TestRunLeavesGaugeAtZeroOnStartupDiscoveryFailure pins the degraded
// startup: a server whose kubeconfig cannot be loaded still serves (the
// #1706 contract) and the gauge keeps its prior value rather than being
// driven anywhere by the failure - a failed discovery publishes nothing,
// the same arm TestDiscoverClustersFailureLeavesGaugeUnchanged holds in
// pkg/cluster. Here the prior value is the fresh-process zero, so the
// assertion is that the failed startup left it untouched.
func TestRunLeavesGaugeAtZeroOnStartupDiscoveryFailure(t *testing.T) {
	resetActiveClustersForColdStart(t)

	s := NewServer("/nonexistent/kubeconfig-active-clusters-coldstart")
	s.SetTransport(strings.NewReader(`{"jsonrpc":"2.0","id":"ping-1","method":"ping"}`+"\n"), &strings.Builder{})
	if err := s.Run(context.Background()); err != nil {
		t.Fatalf("Run() error = %v", err)
	}

	if got := testutil.ToFloat64(metrics.ActiveClusters); got != 0 {
		t.Fatalf("mcpserver_active_clusters = %v after Run over an unreadable kubeconfig, want 0 (a failed startup discovery must publish nothing, leaving the prior value; kubestellar-mcp#1721)", got)
	}
}
