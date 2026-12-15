package multicluster

import (
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// registerDiscoveredForTest registers names as the discovered-cluster set
// for the duration of one test, with cleanup restoring the previous set:
// since #1634 the cluster label is bounded at the recording boundary
// against the registered set, so a test asserting a named series must
// register the name first (the real wiring point is
// ClientManager.DiscoverClusters, which these tests bypass by calling the
// recorder directly).
func registerDiscoveredForTest(t *testing.T, names ...string) {
	t.Helper()
	metrics.SetDiscoveredClusters(names)
}

// This file covers RecordInBandMutationFailure (kubestellar-mcp#1577): the
// recording call the Executor-backed mutation tools' result loops make for
// an in-band per-cluster failure - fn returned nil error while the result
// entry's Status is "failed" - so the observation lands on the
// mcpserver_multicluster_operation_total series the Executor already
// records, instead of the failure being visible only inside the tool
// response. Delta-asserted against the process-global registry, the same
// before/after shape executor_test.go's metrics tests use.

// TestRecordInBandMutationFailureRecordsErrorStatus pins the core
// contract: a named target cluster's in-band failure records exactly one
// status="error" observation for that cluster. Before #1577 the handler
// result loops recorded nothing on this arm, so the series read a clean
// window while the response entry said failed.
func TestRecordInBandMutationFailureRecordsErrorStatus(t *testing.T) {
	registerDiscoveredForTest(t, "alpha")
	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error"))

	RecordInBandMutationFailure([]string{"alpha"}, "alpha")

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "error")); got != before+1 {
		t.Errorf("alpha error count = %v, want %v", got, before+1)
	}
}

// TestRecordInBandMutationFailureBoundsUnknownNameToOther pins the label
// bounding: a name that is not among the fan-out's targets must not mint a
// series of its own (unbounded cardinality), but map to the fixed "other"
// label - the same fallback boundedGitOpsClusterLabel applies to the gitops
// whole-cluster arms (#1549's review).
func TestRecordInBandMutationFailureBoundsUnknownNameToOther(t *testing.T) {
	registerDiscoveredForTest(t, "alpha")
	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues(otherInBandClusterLabel, "error"))

	RecordInBandMutationFailure([]string{"alpha"}, "ghost")

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues(otherInBandClusterLabel, "error")); got != before+1 {
		t.Errorf("other error count = %v, want %v", got, before+1)
	}
}

// TestRecordInBandMutationFailureNilTargetsBoundsToOther pins the nil-list
// fallback: a handler that cannot build the target set still gets bounded
// labels rather than raw names.
func TestRecordInBandMutationFailureNilTargetsBoundsToOther(t *testing.T) {
	registerDiscoveredForTest(t, "beta")
	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues(otherInBandClusterLabel, "error"))

	RecordInBandMutationFailure(nil, "alpha")

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues(otherInBandClusterLabel, "error")); got != before+1 {
		t.Errorf("other error count = %v, want %v", got, before+1)
	}
}

// TestRecordInBandMutationFailureEmptyClusterNormalizesToNone pins the
// empty-name passthrough: RecordMulticlusterOperation normalizes "" to
// "none", so the handler-recorded observation matches every
// Executor-recorded one and the label space is unchanged.
func TestRecordInBandMutationFailureEmptyClusterNormalizesToNone(t *testing.T) {
	registerDiscoveredForTest(t, "alpha")
	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("none", "error"))

	RecordInBandMutationFailure([]string{"alpha"}, "")

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("none", "error")); got != before+1 {
		t.Errorf("none error count = %v, want %v", got, before+1)
	}
}

// TestRecordInBandMutationFailureDoesNotRecordSuccess guards the division
// of recording: the helper exists to add the error-side observation the
// Executor's nil-error recording cannot make, and must never touch the
// success side of the series.
func TestRecordInBandMutationFailureDoesNotRecordSuccess(t *testing.T) {
	registerDiscoveredForTest(t, "alpha")
	before := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "success"))

	RecordInBandMutationFailure([]string{"alpha"}, "alpha")

	if got := testutil.ToFloat64(metrics.MulticlusterOperationTotal.WithLabelValues("alpha", "success")); got != before {
		t.Errorf("alpha success count = %v, want unchanged %v", got, before)
	}
}
