#!/bin/bash
# scripts/__tests__/ops-drift-cluster-attribution-doc-drift.test.sh
#
# Drift test for the ops binary's gitops-drift cluster attribution
# (kubestellar-mcp#1702). Before #1702, a kubestellar-ops target with
# --metrics-addr set had NO per-cluster drift series at all, for two
# stacked reasons:
#
#   1. the ops binary never registered the discovered-cluster set
#      (metrics.SetDiscoveredClusters's only production caller was the
#      deploy binary's multicluster.ClientManager), so the #1634
#      recording boundary's conservative fallback mapped EVERY cluster
#      name - including a valid kubeconfig context a detect_drift call
#      named - onto the fixed cluster="other" label for the process's
#      whole life; and
#   2. a detect_drift call that omitted "cluster" handed the detector
#      the display sentinel "current-context", which is not a kubeconfig
#      context name and so can never be in any registered set - that
#      call shape landed on "other" forever even after a registration
#      fix.
#
# The collateral was five false scope sentences (four in
# docs/alerts/mcpserver-rules.yaml, two in docs/alerts/README.md, two in
# the runbook - overlapping counts by site) telling operators NOT to
# apply the drift alerts to a kubestellar-ops target because that binary
# "never calls the GitOps drift detector" - false since #1490-era: the
# ops binary registers detect_drift. An operator who believed the
# annotation lost that signal class entirely.
#
# The contract lives in four places that must move together:
#
#   1. pkg/cluster/discovery.go - Discoverer.DiscoverClusters registers
#      the discovered name set (the mirror of
#      multicluster.ClientManager.DiscoverClusters);
#   2. pkg/mcp/server/drift/drift.go - the handler resolves the real
#      current-context name for metrics attribution instead of passing
#      the display sentinel;
#   3. docs/alerts/mcpserver-rules.yaml - both drift alerts' scope
#      annotations and comments state the true scope (both binaries;
#      only the sync pair is deploy-only);
#   4. docs/alerts/README.md and the runbook - the same true scope.
#
# These pins are source-driven in both directions, the same shape the
# exec-fanout-duration-scope and canary-summary-wiring suites use: the
# code state is read from discovery.go and drift.go, the documented
# state from the alert rules, the alerts README, and the runbook. A
# mismatch fails with the PR that causes it:
#
#   - a refactor that drops the SetDiscoveredClusters call from
#     Discoverer.DiscoverClusters reverts the ops binary to the
#     everything-is-"other" state while the docs claim per-cluster
#     isolation works - the false-coverage shape;
#   - a refactor that passes the display sentinel back to the detector
#     re-creates the permanent-"other" current-context call shape;
#   - a doc edit that re-adds "never calls the GitOps drift detector"
#     while the code records the pair on both binaries documents a scope
#     that no longer exists.
#
# Red-first verified: with discovery.go's registration removed, checks 1
# and 2 fail; with drift.go's metricsClusterName reverted to pass the
# display sentinel, check 4 fails; with the alert yaml reverted to the
# pre-#1702 annotations, checks 5-7 fail; with the README/runbook rows
# reverted, checks 8-10 fail.

set -euo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  echo "  ✗ $1"
  echo "    → $2"
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DISCOVERY_GO="$ROOT/pkg/cluster/discovery.go"
DRIFT_GO="$ROOT/pkg/mcp/server/drift/drift.go"
DEPS_GO="$ROOT/pkg/mcp/server/handlers/deps.go"
ALERTS="$ROOT/docs/alerts/mcpserver-rules.yaml"
ALERTS_README="$ROOT/docs/alerts/README.md"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"

for f in "$DISCOVERY_GO" "$DRIFT_GO" "$DEPS_GO" "$ALERTS" "$ALERTS_README" "$RUNBOOK"; do
  if [ ! -f "$f" ]; then
    echo "ops-drift-cluster-attribution-doc-drift.test.sh: $f not found" >&2
    exit 2
  fi
done

echo ""
echo "ops-drift-cluster-attribution (ops discovered-set registration vs drift sentinel vs alert/runbook scope)"
echo ""

# ── The code side: the registration and the sentinel fix ──

# Case 1: Discoverer.DiscoverClusters registers the discovered name set.
# The anchor is the call itself inside the ops discovery path (the
# deploy path's registration lives in pkg/multicluster/client.go and is
# already pinned by that package's own tests).
if grep -qF 'metrics.SetDiscoveredClusters(discoveredNames)' "$DISCOVERY_GO"; then
  pass "Discoverer.DiscoverClusters registers the discovered name set"
else
  fail "Discoverer.DiscoverClusters no longer registers the discovered name set" \
    "pkg/cluster/discovery.go must call metrics.SetDiscoveredClusters(discoveredNames) (kubestellar-mcp#1702); without it every cluster-labeled observation on a kubestellar-ops target collapses onto cluster=\"other\" for the process's whole life"
fi

# Case 2: discovery.go imports pkg/metrics (a registration call without
# the import is a compile error, but pinning the import keeps a moved
# call from silently targeting a different package).
if grep -qF '"github.com/kubestellar/kubestellar-mcp/pkg/metrics"' "$DISCOVERY_GO"; then
  pass "discovery.go imports pkg/metrics"
else
  fail "discovery.go no longer imports pkg/metrics" \
    "the registration call requires the pkg/metrics import (kubestellar-mcp#1702)"
fi

# Case 3: the drift handler computes a separate metrics attribution name
# that is NOT the display sentinel.
if grep -qF 'metricsClusterName := cluster' "$DRIFT_GO"; then
  pass "the drift handler computes a metrics attribution name"
else
  fail "the drift handler no longer computes a metrics attribution name" \
    "pkg/mcp/server/drift/drift.go must keep the metricsClusterName split (kubestellar-mcp#1702)"
fi

# Case 4: the handler resolves the real current-context name for the
# no-cluster-argument call shape, and the detector receives that name -
# never the display sentinel. The anchor is the DetectDrift call site.
if grep -qF 'detector.DetectDrift(ctx, manifests, metricsClusterName)' "$DRIFT_GO" && \
   grep -qF 'metricsClusterName = d.ResolveCurrentContextName()' "$DRIFT_GO"; then
  pass "the detector receives the resolved current-context name, not the display sentinel"
else
  fail "the display sentinel reaches the drift detector again" \
    "pkg/mcp/server/drift/drift.go must hand DetectDrift the resolved current-context name (kubestellar-mcp#1702); the sentinel \"current-context\" can never be in the registered discovered set, so it mints a permanent cluster=\"other\" series"
fi

# Case 4b: the resolution seam exists in handlers.Deps so tests can pin
# it and production falls back to the real Discoverer.
if grep -qF 'func (d *Deps) ResolveCurrentContextName() string' "$DEPS_GO"; then
  pass "handlers.Deps exposes the current-context resolution seam"
else
  fail "handlers.Deps lost the ResolveCurrentContextName seam" \
    "pkg/mcp/server/handlers/deps.go must keep ResolveCurrentContextName (kubestellar-mcp#1702); dropping it breaks the drift handler's attribution and its test"
fi

# ── The alert side: both drift alerts state the true scope ──

# Comment markers are stripped before joining, the same reason the
# exec-fanout suite does it: the scope sentences wrap across lines.
ALERTS_JOINED="$(sed -e 's/^[[:space:]]*#[[:space:]]*//' "$ALERTS" | tr '\n' ' ' | tr -s ' ')"

# Case 5: the MCPServerHighGitOpsDriftLatencyP95 annotation applies to
# both binaries.
if grep -qF 'Applies to kubestellar-ops and kubestellar-deploy targets' <<< "$ALERTS_JOINED"; then
  pass "the drift latency alert's annotation states the both-binaries scope"
else
  fail "the drift latency alert's annotation no longer states the both-binaries scope" \
    "docs/alerts/mcpserver-rules.yaml's MCPServerHighGitOpsDriftLatencyP95 must say it applies to kubestellar-ops and kubestellar-deploy targets (kubestellar-mcp#1702), or an operator reading it loses the ops signal class"
fi

# Case 6: the pre-#1702 false claim stays out of the alert file. Both
# drift alerts carried the same sentence.
if grep -qF 'binary never calls the GitOps drift detector' <<< "$ALERTS_JOINED"; then
  fail "the alert file carries the pre-#1702 'never calls the GitOps drift detector' claim" \
    "kubestellar-ops registers detect_drift and records the gitops drift pair (kubestellar-mcp#1702); this sentence steers operators away from a live signal class"
else
  pass "the pre-#1702 'never calls the GitOps drift detector' claim stays out of the alert file"
fi

# Case 7: the MCPServerGitOpsDriftCheckErrors comment records the
# registration that makes per-cluster isolation work on an ops target.
if grep -qF 'since #1702 the ops' <<< "$ALERTS_JOINED"; then
  pass "the drift check-errors alert's comment names the ops registration"
else
  fail "the drift check-errors alert's comment no longer names the ops registration" \
    "docs/alerts/mcpserver-rules.yaml's MCPServerGitOpsDriftCheckErrors comment must keep the kubestellar-mcp#1702 registration note, so the per-cluster isolation claim in its annotation stays sourced"
fi

# ── The README side: both drift rows state the true scope ──

README_JOINED="$(tr '\n' ' ' < "$ALERTS_README" | tr -s ' ')"

# Case 8: the README's drift latency row says both binaries.
if grep -qF 'both binaries: `kubestellar-ops`' <<< "$README_JOINED"; then
  pass "the alerts README's drift rows state the both-binaries scope"
else
  fail "the alerts README's drift rows no longer state the both-binaries scope" \
    "docs/alerts/README.md's MCPServerHighGitOpsDriftLatencyP95 and MCPServerGitOpsDriftCheckErrors rows must say both binaries record the drift pair (kubestellar-mcp#1702)"
fi

# Case 9: the pre-#1702 deploy-only claim stays out of the drift rows.
# The sync rows legitimately carry "kubestellar-deploy-only", so the
# check anchors on the drift-pair phrasing that paired with it: a
# drift row saying deploy-only with the "does not register the gitops
# drift tools" justification.
if grep -qF 'does not register the gitops drift tools' <<< "$README_JOINED"; then
  fail "the alerts README carries the pre-#1702 drift-tools claim" \
    "kubestellar-ops registers detect_drift (kubestellar-mcp#1702); the drift rows must not claim it does not"
else
  pass "the pre-#1702 drift-tools claim stays out of the alerts README"
fi

# ── The runbook side: both drift sections state the true scope ──

RUNBOOK_JOINED="$(tr '\n' ' ' < "$RUNBOOK" | tr -s ' ')"

# Case 10: the drift check-failures section's symptom line says both
# binaries.
if grep -qF "record this series" <<< "$RUNBOOK_JOINED" && \
   grep -qF "both record this series" <<< "$RUNBOOK_JOINED"; then
  pass "the runbook's drift check-failures symptom states the both-binaries scope"
else
  fail "the runbook's drift check-failures symptom no longer states the both-binaries scope" \
    "runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md's 'Diagnosing GitOps Drift Check Failures' symptom must say both binaries record the series (kubestellar-mcp#1702)"
fi

# Case 11: the pre-#1702 claim stays out of the runbook.
if grep -qF 'does not register the gitops drift tools that record this series' <<< "$RUNBOOK_JOINED" || \
   grep -qF 'never calls the GitOps `Syncer` or drift detector' <<< "$RUNBOOK_JOINED"; then
  fail "the runbook carries a pre-#1702 drift-scope claim" \
    "the runbook must not claim kubestellar-ops never runs the drift detector (kubestellar-mcp#1702); the sync-only claim is fine, the drift half is not"
else
  pass "the pre-#1702 drift-scope claims stay out of the runbook"
fi

# Case 12: the latency section's symptom splits sync (deploy-only) from
# drift (both binaries) instead of claiming both alerts are deploy-only.
if grep -qF '`MCPServerHighGitOpsDriftLatencyP95` applies to both binaries' <<< "$RUNBOOK_JOINED"; then
  pass "the runbook's latency symptom splits sync from drift scope"
else
  fail "the runbook's latency symptom no longer splits sync from drift scope" \
    "the 'Diagnosing High GitOps Sync or Drift-Detection Latency' symptom must keep MCPServerHighGitOpsDriftLatencyP95 marked both-binaries (kubestellar-mcp#1702)"
fi

echo ""
echo "Result: $TESTS_PASSED passed, $TESTS_FAILED failed, $TESTS_RUN total"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
