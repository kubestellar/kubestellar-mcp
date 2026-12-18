package metrics

import (
	"errors"
	"testing"
	"time"
)

// This file pins the recording-boundary cluster-label bound
// (kubestellar-mcp#1634): the cluster-labeled Record* functions map any
// name outside the set registered via SetDiscoveredClusters to the fixed
// "other" label, so no recording site can mint a per-name series by
// forgetting a per-caller bounding helper. The bound is enforced inside
// pkg/metrics itself - the fourth instance of the #790/#794/#815
// unbounded-cluster-label class (the executor and exec-fanout paths
// recorded caller-supplied fan-out target names verbatim) is the last one
// this shape allows.

// registerDiscoveredClustersForTest registers names as the discovered set
// and restores the previous set on cleanup, so a test's registration
// cannot leak into later tests in the package. Same-package access to the
// unexported state is intentional: the restore path must be able to
// reinstate the nil (never-registered) state the unregistered-fallback
// test depends on.
func registerDiscoveredClustersForTest(t *testing.T, names ...string) {
	t.Helper()

	discoveredClustersMu.RLock()
	prev := discoveredClusters
	discoveredClustersMu.RUnlock()

	SetDiscoveredClusters(names)

	t.Cleanup(func() {
		discoveredClustersMu.Lock()
		discoveredClusters = prev
		discoveredClustersMu.Unlock()
	})
}

// TestRecordMulticlusterOperationBoundsUnregisteredNameToOther is the
// red-first pin of the boundary on the counter half: with {"alpha"}
// registered, a caller-supplied "ghost" name must not mint a series of its
// own but land on cluster="other" with status="error" - before #1634 the
// executor's GetClient arm recorded the raw name, so a client sending
// clusters: ["garbage-<random>"] grew mcpserver_multicluster_operation_total
// by one series per distinct string with no bound.
func TestRecordMulticlusterOperationBoundsUnregisteredNameToOther(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	RecordMulticlusterOperation("ghost", errors.New("boom"))

	families := gather(t)
	for _, m := range families["mcpserver_multicluster_operation_total"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own series; expected the fixed 'other' label")
		}
	}
	found := false
	for _, m := range families["mcpserver_multicluster_operation_total"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster && labelValue(m, "status") == "error" {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_multicluster_operation_total series with cluster=other, status=error")
	}
}

// TestRecordMulticlusterOperationDurationBoundsUnregisteredNameToOther
// pins the duration twin: the counter and its histogram must never
// disagree on the label value for the same observation, so the ghost name
// maps to "other" here too.
func TestRecordMulticlusterOperationDurationBoundsUnregisteredNameToOther(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	RecordMulticlusterOperationDuration("ghost", 25*time.Millisecond)

	families := gather(t)
	for _, m := range families["mcpserver_multicluster_operation_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own duration series; expected the fixed 'other' label")
		}
	}
	found := false
	for _, m := range families["mcpserver_multicluster_operation_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster {
			found = true
		}
	}
	if !found {
		t.Fatal("expected mcpserver_multicluster_operation_duration_seconds series with cluster=other")
	}
}

// TestRecordExecFanoutBoundsUnregisteredNameToOther pins the boundary on
// the exec-fanout pair (helm/kustomize domains): the fan-out target lists
// are caller-supplied, so an unvalidated name maps to "other" on both the
// counter and the duration histogram.
func TestRecordExecFanoutBoundsUnregisteredNameToOther(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	RecordExecFanout(ExecFanoutHelm, "ghost", errors.New("boom"))
	RecordExecFanoutDuration(ExecFanoutKustomize, "ghost", 25*time.Millisecond)

	families := gather(t)
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own exec-fanout series; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_exec_fanout_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own exec-fanout duration series; expected the fixed 'other' label")
		}
	}
	foundCounter, foundDuration := false, false
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster && labelValue(m, "status") == "error" {
			foundCounter = true
		}
	}
	for _, m := range families["mcpserver_exec_fanout_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster {
			foundDuration = true
		}
	}
	if !foundCounter {
		t.Fatal("expected mcpserver_exec_fanout_total series with cluster=other, status=error")
	}
	if !foundDuration {
		t.Fatal("expected mcpserver_exec_fanout_duration_seconds series with cluster=other")
	}
}

// TestUnregisteredDiscoveredSetMapsEveryNameToOther pins the conservative
// fallback: before any SetDiscoveredClusters call (a process that never
// ran discovery, or discovery failed), every non-empty name maps to
// "other" rather than passing through - matching what pkg/mcp/server's
// boundedClusterLabel does when discovery fails. An unregistered process
// cannot grow the label space at all.
func TestUnregisteredDiscoveredSetMapsEveryNameToOther(t *testing.T) {
	discoveredClustersMu.Lock()
	prev := discoveredClusters
	discoveredClusters = nil
	discoveredClustersMu.Unlock()
	t.Cleanup(func() {
		discoveredClustersMu.Lock()
		discoveredClusters = prev
		discoveredClustersMu.Unlock()
	})

	RecordMulticlusterOperation("alpha", nil)
	RecordExecFanout(ExecFanoutHelm, "alpha", nil)

	families := gather(t)
	for _, m := range families["mcpserver_multicluster_operation_total"].GetMetric() {
		if labelValue(m, "cluster") == "alpha" {
			t.Fatal("with no registered discovered set, no name may pass through; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_exec_fanout_total"].GetMetric() {
		if labelValue(m, "cluster") == "alpha" {
			t.Fatal("with no registered discovered set, no name may pass through; expected the fixed 'other' label")
		}
	}
}

// TestSetDiscoveredClustersRegistersNameSet pins the registration contract
// itself: a registered name passes through verbatim, a re-registration
// replaces (not merges) the set, and empty names never enter it.
func TestSetDiscoveredClustersRegistersNameSet(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	if got := boundedClusterLabel("alpha"); got != "alpha" {
		t.Errorf("boundedClusterLabel(alpha) = %q, want pass-through for a registered name", got)
	}
	if got := boundedClusterLabel(""); got != unknownCluster {
		t.Errorf("boundedClusterLabel(\"\") = %q, want %q", got, unknownCluster)
	}

	SetDiscoveredClusters([]string{"beta"})
	if got := boundedClusterLabel("beta"); got != "beta" {
		t.Errorf("boundedClusterLabel(beta) = %q, want pass-through for a re-registered name", got)
	}
	if got := boundedClusterLabel("alpha"); got != otherCluster {
		t.Errorf("boundedClusterLabel(alpha) = %q, want %q after the set was replaced", got, otherCluster)
	}

	SetDiscoveredClusters([]string{"", "gamma"})
	if got := boundedClusterLabel("gamma"); got != "gamma" {
		t.Errorf("boundedClusterLabel(gamma) = %q, want pass-through for a registered non-empty name", got)
	}
	if got := boundedClusterLabel(""); got != unknownCluster {
		t.Errorf("boundedClusterLabel(\"\") = %q, want %q (empty names never register)", got, unknownCluster)
	}
}

// TestRecordGitOpsSyncAndDriftBoundsUnregisteredNameToOther pins the
// boundary on the gitops pair: the ops server's detect_drift handler and
// the deploy server's deploy_app/sync fan-outs pass their caller-supplied
// cluster name through to these recorders (pkg/gitops records whatever
// clusterName it was handed), so an unregistered name must land on the
// fixed "other" label on both the counters and the duration histograms,
// exactly as the multicluster and exec-fanout pairs already do.
func TestRecordGitOpsSyncAndDriftBoundsUnregisteredNameToOther(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	RecordGitOpsSync("ghost", 10*time.Millisecond, map[string]int{"created": 1})
	RecordGitOpsDrift("ghost", 5*time.Millisecond, map[string]int{"modified": 1})

	families := gather(t)
	for _, m := range families["mcpserver_gitops_sync_total"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own gitops sync series; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_gitops_sync_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own gitops sync duration series; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_gitops_drift_total"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own gitops drift series; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_gitops_drift_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own gitops drift duration series; expected the fixed 'other' label")
		}
	}
	foundSync, foundSyncDuration, foundDrift, foundDriftDuration := false, false, false, false
	for _, m := range families["mcpserver_gitops_sync_total"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster && labelValue(m, "action") == "created" {
			foundSync = true
		}
	}
	for _, m := range families["mcpserver_gitops_sync_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster {
			foundSyncDuration = true
		}
	}
	for _, m := range families["mcpserver_gitops_drift_total"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster && labelValue(m, "drift_type") == "modified" {
			foundDrift = true
		}
	}
	for _, m := range families["mcpserver_gitops_drift_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster {
			foundDriftDuration = true
		}
	}
	if !foundSync {
		t.Fatal("expected mcpserver_gitops_sync_total series with cluster=other, action=created")
	}
	if !foundSyncDuration {
		t.Fatal("expected mcpserver_gitops_sync_duration_seconds series with cluster=other")
	}
	if !foundDrift {
		t.Fatal("expected mcpserver_gitops_drift_total series with cluster=other, drift_type=modified")
	}
	if !foundDriftDuration {
		t.Fatal("expected mcpserver_gitops_drift_duration_seconds series with cluster=other")
	}
}

// TestRecordToolCallBoundsUnregisteredNameToOther extends the boundary to
// the tool-call family (mcpserver_tool_calls_total /
// mcpserver_tool_errors_total / mcpserver_tool_duration_seconds): the
// #1634/#1697 boundary passes had left this family bounded only by the
// ops server's per-caller Decode helper (boundedClusterLabel, #816), so a
// recording site that forgets that helper - or the deploy server's
// dispatch seam, which hands the boundary nothing but "" - would mint
// per-name series again. With the boundary here, an unregistered name
// lands on the fixed "other" label on all three series exactly as the
// multicluster, exec-fanout and gitops pairs do.
func TestRecordToolCallBoundsUnregisteredNameToOther(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	RecordToolCall("diagnose_cluster", "ghost", 10*time.Millisecond, true, "")

	families := gather(t)
	for _, m := range families["mcpserver_tool_calls_total"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own tool-call series; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_tool_errors_total"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own tool-error series; expected the fixed 'other' label")
		}
	}
	for _, m := range families["mcpserver_tool_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == "ghost" {
			t.Fatal("unregistered cluster name must not mint its own tool-duration series; expected the fixed 'other' label")
		}
	}

	foundCalls, foundErrors, foundDuration := false, false, false
	for _, m := range families["mcpserver_tool_calls_total"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster && labelValue(m, "status") == "error" {
			foundCalls = true
		}
	}
	for _, m := range families["mcpserver_tool_errors_total"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster && labelValue(m, "error_kind") == string(ErrorKindUnknown) {
			foundErrors = true
		}
	}
	for _, m := range families["mcpserver_tool_duration_seconds"].GetMetric() {
		if labelValue(m, "cluster") == otherCluster {
			foundDuration = true
		}
	}
	if !foundCalls {
		t.Fatal("expected mcpserver_tool_calls_total series with cluster=other, status=error")
	}
	if !foundErrors {
		t.Fatal("expected mcpserver_tool_errors_total series with cluster=other, error_kind=unknown")
	}
	if !foundDuration {
		t.Fatal("expected mcpserver_tool_duration_seconds series with cluster=other")
	}
}

// TestRecordToolCallRegisteredNamePassesThrough pins that the boundary
// keeps the registered-name passthrough and the "" -> "none"
// normalization the family's series shapes depend on: a discovered name
// keeps its own series, and a call with no cluster scope lands on "none",
// both unchanged from the pre-boundary behavior.
func TestRecordToolCallRegisteredNamePassesThrough(t *testing.T) {
	registerDiscoveredClustersForTest(t, "alpha")

	RecordToolCall("diagnose_cluster", "alpha", 5*time.Millisecond, false, "")
	RecordToolCall("list_tools", "", time.Millisecond, false, "")

	families := gather(t)
	foundAlpha, foundNone := false, false
	for _, m := range families["mcpserver_tool_calls_total"].GetMetric() {
		if labelValue(m, "cluster") == "alpha" && labelValue(m, "status") == "success" {
			foundAlpha = true
		}
		if labelValue(m, "cluster") == unknownCluster && labelValue(m, "status") == "success" {
			foundNone = true
		}
	}
	if !foundAlpha {
		t.Fatal("expected mcpserver_tool_calls_total series with cluster=alpha, status=success")
	}
	if !foundNone {
		t.Fatal("expected mcpserver_tool_calls_total series with cluster=none, status=success")
	}
}
