package multicluster

import (
	"errors"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// errInBandMutationFailure is the sentinel passed to
// metrics.RecordMulticlusterOperation for an in-band per-cluster failure:
// fn returned a nil error and a result entry whose Status is "failed", so
// the Executor's own recording call already counted the cluster as
// status="success" and this observation is the only metrics-visible record
// of the failure (kubestellar-mcp#1577).
var errInBandMutationFailure = errors.New("mutation fan-out: in-band per-cluster result status is failed")

// otherInBandClusterLabel is the bounded label value used in place of a
// cluster name that is not among the targets the handler fanned out over
// when an in-band failure result is recorded.
const otherInBandClusterLabel = "other"

// RecordInBandMutationFailure records the per-cluster failure that the
// Executor-backed mutation tools (kubectl_apply / delete_resource,
// add_labels / remove_labels, deploy_app) report inside a successful tool
// response: fn returns a nil error and a result entry whose Status is
// "failed", so the Executor's own RecordMulticlusterOperation call - which
// sees only the nil error - has already recorded the cluster as
// status="success" (kubestellar-mcp#1577). This is the same in-band-failure
// class pkg/deploy/mcp/helm and pkg/deploy/mcp/kustomize close with
// metrics.RecordExecFanout (#1397), recorded into the
// mcpserver_multicluster_operation_total series the Executor already
// populates, so the SLO 7 SLI and
// MCPServerHighMulticlusterOperationFailureRate read the same series and
// no new metric, label, or series shape is introduced.
//
// Division of recording, so nothing double-counts: the Executor owns every
// Go-error outcome (ClusterResult.Error != "", its GetClient arm or fn's
// error return, both recorded there since #1153/#1467); the handler's
// result loop owns only the in-band failure entries whose fn returned nil.
// Callers must therefore not invoke this for a result whose ClusterResult
// carried an error.
//
// targets is the fan-out's target list (caller-supplied names included):
// the same slice the handler handed ExecuteOnSelected. A name not in it
// maps to the fixed "other" label - the same bounding
// boundedGitOpsClusterLabel applies to the gitops whole-cluster arms
// (#1549's review) - keeping pkg/metrics' "cluster names are capped by the
// discovered cluster set" invariant on handler-recorded labels: the name
// came from the handler's own target list or the discovered set, so this
// list bounds it without a second discovery pass. Target lists are cluster
// sets (small), so the linear scan is the right trade against rebuilding a
// map per call site. A nil list bounds every non-empty name to "other";
// the empty string is passed through so RecordMulticlusterOperation
// normalizes it to "none", exactly as the Executor's own calls do.
func RecordInBandMutationFailure(targets []string, cluster string) {
	if cluster == "" {
		metrics.RecordMulticlusterOperation(cluster, errInBandMutationFailure)
		return
	}
	for _, t := range targets {
		if t == cluster {
			metrics.RecordMulticlusterOperation(cluster, errInBandMutationFailure)
			return
		}
	}
	metrics.RecordMulticlusterOperation(otherInBandClusterLabel, errInBandMutationFailure)
}
