#!/bin/bash
# scripts/__tests__/ops-active-clusters-gauge-doc-drift.test.sh
#
# Drift test for the ops binary's reachable-cluster gauge publication
# (kubestellar-mcp#1721). mcpserver_active_clusters documents "Number
# of clusters reachable in the most recent multi-cluster discovery",
# but until #1721 its only writer was pkg/multicluster.Executor's
# publishDiscoveredClusterCount - a type only kubestellar-deploy
# constructs - so on a kubestellar-ops target the gauge sat at its zero
# default forever while pkg/cluster.Discoverer.DiscoverClusters ran the
# very discovery the gauge documents (at startup via
# registerDiscoveredClusters, and on every cluster-labeled tool call,
# list_clusters, and get_cluster_health). #1090 had scoped the gauge
# and MCPServerActiveClustersDroppedToZero away from kubestellar-ops
# as a stopgap precisely because no ops-side choke point existed;
# #1702/#1706 built it (Discoverer.DiscoverClusters registers the
# discovered set on every successful run, and Server.Run runs one
# discovery before the loop starts), and #1422 settled the semantics
# (publish the discovered count from the discovery operation itself,
# zero on empty discovery, nothing on failure).
#
# The contract lives in six places that must move together:
#
#   1. pkg/cluster/discovery.go - Discoverer.DiscoverClusters publishes
#      the discovered count beside the name-set registration;
#   2. docs/alerts/mcpserver-rules.yaml - the
#      MCPServerActiveClustersDroppedToZero comment and description
#      state the both-binaries scope (the pre-#1721 comment said
#      "kubestellar-deploy ONLY" and told operators not to apply the
#      alert to a kubestellar-ops target);
#   3. docs/alerts/README.md - the alert's row (same flip);
#   4. docs/slo.md - the scope note paragraph (same flip);
#   5. docs/severity-levels.md - the P1 row's qualifier (same flip);
#   6. the two runbook surfaces - the inventory row in
#      container-health-metrics-and-telemetry.md and the
#      connectivity-loss note in README.md (same flip).
#      docs/dashboards/README.md's row is pinned by
#      dashboard-job-scope-drift.test.sh case 4 (same PR).
#
# These pins are source-driven in both directions, the same shape the
# ops-drift-cluster-attribution suite (#1702) uses: the code state is
# read from discovery.go, the documented state from the five doc
# surfaces. A mismatch fails with the PR that causes it:
#
#   - a refactor that drops the SetActiveClusters call from
#     Discoverer.DiscoverClusters reverts the ops binary to the
#     always-zero gauge while the docs claim both binaries publish it -
#     the false-coverage shape;
#   - a doc edit that re-adds "never calls metrics.SetActiveClusters"
#     or the "kubestellar-deploy ONLY" alert comment while the code
#     publishes on both binaries documents a scope that no longer
#     exists, steering operators off a live signal.
#
# Cases:
#   1. Discoverer.DiscoverClusters publishes the discovered count (the
#      call site, not the deploy package's helper);
#   2. the publication sits after the name-set registration in the
#      same function, so the two writers cannot be split across
#      discovery arms that disagree (one arm registering the set
#      without publishing the count would re-create the #1721 gap for
#      that arm);
#   3. the alert yaml's MCPServerActiveClustersDroppedToZero comment
#      names the ops discovery path as a publisher;
#   4. the pre-#1721 "never calls metrics.SetActiveClusters" claim and
#      the "kubestellar-deploy ONLY" alert comment stay out of the
#      alert yaml (anchored on the alert's own block, not the sync
#      pair's legitimate deploy-only comments);
#   5. the alert's description no longer carries "Do not apply this
#      rule to a kubestellar-ops target";
#   6. the alerts README's MCPServerActiveClustersDroppedToZero row
#      names both binaries' wire points;
#   7. docs/slo.md's scope note names both wire points and drops the
#      "Do not scrape ... against a kubestellar-ops target" sentence;
#   8. docs/severity-levels.md's P1 row names both binaries;
#   9. the runbook inventory row names both wire points;
#  10. the connectivity-loss note names both wire points and drops the
#      "never populated for that binary" claim.
#
# Red-first verified: with discovery.go's publication stashed, checks
# 1 and 2 fail; with any one doc surface reverted to its pre-#1721
# text, that surface's checks fail; with the alert yaml's comment
# reverted to "kubestellar-deploy ONLY", check 4 fails.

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
ALERTS="$ROOT/docs/alerts/mcpserver-rules.yaml"
ALERTS_README="$ROOT/docs/alerts/README.md"
SLO_MD="$ROOT/docs/slo.md"
SEVERITY_MD="$ROOT/docs/severity-levels.md"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
RUNBOOK_README="$ROOT/runbooks/mcp-server-operations/README.md"

for f in "$DISCOVERY_GO" "$ALERTS" "$ALERTS_README" "$SLO_MD" "$SEVERITY_MD" "$RUNBOOK" "$RUNBOOK_README"; do
  if [ ! -f "$f" ]; then
    echo "ops-active-clusters-gauge-doc-drift.test.sh: $f not found" >&2
    exit 2
  fi
done

echo ""
echo "ops-active-clusters-gauge (ops gauge publication vs alert/slo/runbook scope)"
echo ""

# ── The code side: the publication ──

# Case 1: Discoverer.DiscoverClusters publishes the discovered count.
# The anchor is the call itself inside the ops discovery path; the
# deploy path's publisher (publishDiscoveredClusterCount) lives in
# pkg/multicluster/executor.go and is pinned by that package's own
# tests plus this file's doc-side scope claims.
if grep -qF 'metrics.SetActiveClusters(len(clusters))' "$DISCOVERY_GO"; then
  pass "Discoverer.DiscoverClusters publishes the discovered count"
else
  fail "Discoverer.DiscoverClusters no longer publishes the discovered count" \
    "pkg/cluster/discovery.go must call metrics.SetActiveClusters(len(clusters)) beside the SetDiscoveredClusters registration (kubestellar-mcp#1721); without it the gauge reads its zero default on every kubestellar-ops target while the docs claim both binaries publish it"
fi

# Case 2: the publication sits after the name-set registration within
# the same function body, so both writers observe the same discovery
# result. awk walks DiscoverClusters's body (the next top-level func
# closes it) and requires both calls, registration first.
discovery_body="$(awk '/^func \(d \*Discoverer\) DiscoverClusters\(/{in_fn=1} in_fn{print} in_fn && /^}$/{exit}' "$DISCOVERY_GO")"
if grep -qF 'metrics.SetDiscoveredClusters(discoveredNames)' <<< "$discovery_body" && \
   grep -qF 'metrics.SetActiveClusters(len(clusters))' <<< "$discovery_body"; then
  pass "the publication and the name-set registration share one discovery result"
else
  fail "the publication and the registration no longer share one discovery result" \
    "pkg/cluster/discovery.go's DiscoverClusters must keep SetDiscoveredClusters and SetActiveClusters in the same function body over the same clusters slice (kubestellar-mcp#1721); an arm that registers without publishing re-creates the gap for that arm"
fi

# ── The alert side: the MCPServerActiveClustersDroppedToZero scope ──

# Comment markers are stripped before joining, the same reason the
# #1702 suite does it: the scope sentences wrap across lines.
ALERTS_JOINED="$(sed -e 's/^[[:space:]]*#[[:space:]]*//' "$ALERTS" | tr '\n' ' ' | tr -s ' ')"

# Slice the MCPServerActiveClustersDroppedToZero alert's own block -
# its preceding comment lines included - out of the yaml, so the
# deploy-only checks cannot be satisfied or failed by the
# sync/multicluster alerts' legitimate deploy-only comments. The awk
# walk keeps every comment line it meets while hunting for the alert,
# drops them again if a different alert name arrives first, and stops
# at the next alert line after the target's block starts.
alert_block="$(awk '
  /- alert:/ {
    if (have_target) exit
    if ($0 ~ /- alert: MCPServerActiveClustersDroppedToZero/) { have_target = 1 }
    else { pending = "" }
    if (have_target) { print pending $0; next }
  }
  /^[[:space:]]*#/ { pending = pending $0 "\n"; next }
  { pending = "" }
  have_target { print }
' "$ALERTS")"
alert_block_joined="$(printf '%s' "$alert_block" | sed -e 's/^[[:space:]]*#[[:space:]]*//' | tr '\n' ' ' | tr -s ' ')"

# Case 3: the alert's comment names the ops discovery path.
if grep -qF 'pkg/cluster.Discoverer.DiscoverClusters' <<< "$alert_block_joined"; then
  pass "the active-clusters alert's comment names the ops discovery path"
else
  fail "the active-clusters alert's comment no longer names the ops discovery path" \
    "docs/alerts/mcpserver-rules.yaml's MCPServerActiveClustersDroppedToZero comment must name pkg/cluster.Discoverer.DiscoverClusters as a publisher (kubestellar-mcp#1721), or the both-binaries claim is unsourced"
fi

# Case 4: the pre-#1721 deploy-only scoping stays out of the alert's
# own block.
if grep -q 'kubestellar-deploy ONLY' <<< "$alert_block_joined" || \
   grep -qF 'kubestellar-ops never calls' <<< "$alert_block_joined"; then
  fail "the active-clusters alert carries the pre-#1721 deploy-only scoping" \
    "kubestellar-ops publishes the gauge from its discovery path (kubestellar-mcp#1721); the 'kubestellar-deploy ONLY' comment and the 'never calls' claim steer operators off a live signal class"
else
  pass "the pre-#1721 deploy-only scoping stays out of the active-clusters alert"
fi

# Case 5: the alert's description no longer tells operators not to
# apply the rule to a kubestellar-ops target.
if grep -qF 'Do not apply this rule to a kubestellar-ops target' <<< "$alert_block_joined"; then
  fail "the active-clusters alert's description still refuses ops targets" \
    "retired by kubestellar-mcp#1721; the alert applies to both binaries' gauge publications"
else
  pass "the 'Do not apply this rule to a kubestellar-ops target' sentence stays out"
fi

# ── The README side ──

README_JOINED="$(tr '\n' ' ' < "$ALERTS_README" | tr -s ' ')"

# Case 6: the alerts README's row names both wire points.
if grep -qF 'published by both binaries' <<< "$README_JOINED" && \
   grep -qF 'pkg/cluster.Discoverer.DiscoverClusters' <<< "$README_JOINED"; then
  pass "the alerts README's active-clusters row names both wire points"
else
  fail "the alerts README's active-clusters row lost the both-wire-points wording" \
    "docs/alerts/README.md's MCPServerActiveClustersDroppedToZero row must name multicluster.Executor (deploy) and pkg/cluster.Discoverer.DiscoverClusters (ops), kubestellar-mcp#1721"
fi

# ── The slo.md side ──

SLO_JOINED="$(tr '\n' ' ' < "$SLO_MD" | tr -s ' ')"

# Case 7: the scope note names both wire points and drops the do-not-
# scrape sentence.
if grep -qF 'published by both binaries' <<< "$SLO_JOINED" && \
   grep -qF 'pkg/cluster.Discoverer.DiscoverClusters' <<< "$SLO_JOINED"; then
  pass "docs/slo.md's scope note names both wire points"
else
  fail "docs/slo.md's scope note lost the both-wire-points wording" \
    "the mcpserver_active_clusters scope note must name both binaries' discovery publications (kubestellar-mcp#1721)"
fi
if grep -qF 'Do not scrape `mcpserver_active_clusters`' <<< "$SLO_JOINED"; then
  fail "docs/slo.md still tells operators not to scrape the gauge on ops targets" \
    "retired by kubestellar-mcp#1721; the ops binary publishes the gauge"
else
  pass "the pre-#1721 do-not-scrape sentence stays out of docs/slo.md"
fi

# ── The severity-levels side ──

SEVERITY_JOINED="$(tr '\n' ' ' < "$SEVERITY_MD" | tr -s ' ')"

# Case 8: the P1 row names both binaries.
if grep -qF 'both binaries publish the gauge' <<< "$SEVERITY_JOINED"; then
  pass "docs/severity-levels.md's P1 row names both binaries"
else
  fail "docs/severity-levels.md's P1 row lost the both-binaries wording" \
    "the P1 row must state both binaries publish the gauge (kubestellar-mcp#1721), or a P1 on an ops target reads as out of rubric"
fi

# ── The runbook side ──

RUNBOOK_JOINED="$(tr '\n' ' ' < "$RUNBOOK" | tr -s ' ')"

# Case 9: the inventory row names both wire points. The runbook row
# opens the clause with a capital ("Published by both binaries"), so
# the anchor is case-insensitive there.
if grep -qi 'published by both binaries' <<< "$RUNBOOK_JOINED" && \
   grep -qF 'pkg/cluster.Discoverer.DiscoverClusters' <<< "$RUNBOOK_JOINED"; then
  pass "the runbook inventory row names both wire points"
else
  fail "the runbook inventory row lost the both-wire-points wording" \
    "runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md's mcpserver_active_clusters row must name both publications (kubestellar-mcp#1721)"
fi

RUNBOOK_README_JOINED="$(tr '\n' ' ' < "$RUNBOOK_README" | tr -s ' ')"

# Case 10: the connectivity-loss note names both wire points and drops
# the never-populated claim.
if grep -qF 'both binaries' <<< "$RUNBOOK_README_JOINED" && \
   grep -qF 'pkg/cluster.Discoverer.DiscoverClusters' <<< "$RUNBOOK_README_JOINED"; then
  pass "the connectivity-loss note names both wire points"
else
  fail "the connectivity-loss note lost the both-wire-points wording" \
    "runbooks/mcp-server-operations/README.md's Multi-Cluster Connectivity Loss note must name both publications (kubestellar-mcp#1721)"
fi
if grep -qF 'the metric is never populated for that binary' <<< "$RUNBOOK_README_JOINED"; then
  fail "the connectivity-loss note still claims the metric is never populated on ops" \
    "retired by kubestellar-mcp#1721; the note must not steer ops operators off the gauge"
else
  pass "the pre-#1721 never-populated claim stays out of the connectivity-loss note"
fi

echo ""
echo "Result: $TESTS_PASSED passed, $TESTS_FAILED failed, $TESTS_RUN total"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
