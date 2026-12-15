package metrics

import (
	"errors"
	"testing"
	"time"
)

// This file covers the exec-based fan-out recording pair added for
// kubestellar-mcp#1397: mcpserver_exec_fanout_total and
// mcpserver_exec_fanout_duration_seconds, recorded by pkg/deploy/mcp/helm
// and pkg/deploy/mcp/kustomize for the fan-out tools that bypass
// multicluster.Executor. The tests mirror the
// TestRecordMulticlusterOperation* family that covers the equivalent
// Executor-recorded metrics.

func TestRecordExecFanoutSuccess(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordExecFanout(ExecFanoutHelm, "prod-east", nil)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "domain") == "helm" &&
			labelValue(m, "cluster") == "prod-east" &&
			labelValue(m, "status") == "success" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_exec_fanout_total series with domain=helm, cluster=prod-east, status=success")
	}
}

func TestRecordExecFanoutError(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-west")
	RecordExecFanout(ExecFanoutKustomize, "prod-west", errors.New("boom"))

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "domain") == "kustomize" &&
			labelValue(m, "cluster") == "prod-west" &&
			labelValue(m, "status") == "error" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_exec_fanout_total series with domain=kustomize, cluster=prod-west, status=error")
	}
}

// TestRecordExecFanoutDomainsAreDistinctSeries guards the closed domain
// enum: helm and kustomize outcomes must land on different series, so an
// operator can isolate a failing tool family rather than a merged
// exec-fan-out blob.
func TestRecordExecFanoutDomainsAreDistinctSeries(t *testing.T) {
	registerDiscoveredClustersForTest(t, "shared")
	RecordExecFanout(ExecFanoutHelm, "shared", nil)
	RecordExecFanout(ExecFanoutKustomize, "shared", nil)

	families := gather(t)
	seen := map[string]bool{}
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "cluster") == "shared" {
			seen[labelValue(m, "domain")] = true
		}
	}
	if !seen["helm"] || !seen["kustomize"] {
		t.Fatalf("expected distinct helm and kustomize series for cluster=shared, got %v", seen)
	}
}

func TestRecordExecFanoutEmptyClusterNormalizesToNone(t *testing.T) {
	RecordExecFanout(ExecFanoutHelm, "", nil)

	families := gather(t)
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "status") == "success" && labelValue(m, "cluster") == "" {
			t.Fatal("cluster label must never be empty; expected normalization to 'none'")
		}
	}
}

// TestRecordExecFanoutEmptyDomainIsDropped mirrors
// TestRecordProtocolErrorEmptyKindIsDropped: an empty domain would widen
// the label space with an unnamed series, so the recorder must reject it
// instead of recording.
func TestRecordExecFanoutEmptyDomainIsDropped(t *testing.T) {
	before := len(gather(t)["mcpserver_exec_fanout_total"].GetMetric())

	RecordExecFanout("", "prod-east", nil)

	after := len(gather(t)["mcpserver_exec_fanout_total"].GetMetric())
	if after != before {
		t.Fatalf("an empty domain must not create a new series; series before=%d after=%d", before, after)
	}
}

func TestRecordExecFanoutDuration(t *testing.T) {
	registerDiscoveredClustersForTest(t, "prod-east")
	RecordExecFanoutDuration(ExecFanoutKustomize, "prod-east", 25*time.Millisecond)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_exec_fanout_duration_seconds"].GetMetric() {
		if labelValue(m, "domain") == "kustomize" && labelValue(m, "cluster") == "prod-east" {
			found = true
			if m.GetHistogram().GetSampleCount() < 1 {
				t.Errorf("expected at least one observation, got %v", m.GetHistogram().GetSampleCount())
			}
		}
	}
	if !found {
		t.Fatal("expected mcpserver_exec_fanout_duration_seconds series with domain=kustomize, cluster=prod-east")
	}
}

func TestRecordExecFanoutDurationEmptyClusterNormalizesToNone(t *testing.T) {
	RecordExecFanoutDuration(ExecFanoutHelm, "", time.Millisecond)

	families := gather(t)
	found := false
	for _, m := range families["mcpserver_exec_fanout_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "" {
			t.Fatal("cluster label must never be empty; expected normalization to 'none'")
		}
		if labelValue(m, "cluster") == unknownCluster {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_exec_fanout_duration_seconds series with cluster=none")
	}
}

// TestRecordExecFanoutDurationEmptyDomainIsDropped mirrors
// TestRecordExecFanoutEmptyDomainIsDropped for the histogram half.
func TestRecordExecFanoutDurationEmptyDomainIsDropped(t *testing.T) {
	before := len(gather(t)["mcpserver_exec_fanout_duration_seconds"].GetMetric())

	RecordExecFanoutDuration("", "prod-east", time.Millisecond)

	after := len(gather(t)["mcpserver_exec_fanout_duration_seconds"].GetMetric())
	if after != before {
		t.Fatalf("an empty domain must not create a new series; series before=%d after=%d", before, after)
	}
}
