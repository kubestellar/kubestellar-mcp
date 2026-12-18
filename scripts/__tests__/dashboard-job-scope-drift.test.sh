#!/bin/bash
# scripts/__tests__/dashboard-job-scope-drift.test.sh
#
# Drift test pinning docs/dashboards/mcpserver-overview.json to the
# two-binary scrape topology every other metrics artifact in this
# repository already documents (kubestellar-mcp#1461).
#
# Both kubestellar-ops and kubestellar-deploy import the same pkg/metrics
# package and record into the identical mcpserver_* series with no
# binary-distinguishing label, so docs/alerts/README.md makes separation
# by `job` a MUST before applying the alert rules, and
# MCPServerScrapeTargetDown's `up{job=~"kubestellar-(ops|deploy)"}`
# selector is pinned to that README's two job_name values by
# scrape-down-job-drift.test.sh. The dashboard had none of it: all 33
# panel-target expressions over 19 panels used bare selectors or
# job-blind `sum by (...)` aggregation, so a Prometheus configured per
# the README's own scrape example blended both binaries into one series
# per panel - the exact "masking a real outage in one binary with healthy
# volume from the other" failure the alerts README, docs/slo.md's scope
# note and the runbook's "Using the Metrics Endpoint" section all warn
# about. The `Active clusters` stat was worse: a bare
# mcpserver_active_clusters selector also matches the kubestellar-ops
# job, where the gauge never leaves its zero default (kubestellar-ops
# never calls metrics.SetActiveClusters; see #1090), so the panel showed
# a 0 next to the real kubestellar-deploy value with no way to tell them
# apart. No existing gate could catch any of this: make dashboard-lint
# checks JSON syntax and title/panels presence, and
# pkg/metrics/dashboard_test.go cross-checks metric NAMES only - the same
# gate blindness that let the alert's job matcher rot from #848 to #1420.
#
# Cases:
#   1. every panel-target expr carries a job=~"$job" matcher, so no panel
#      can blend the two binaries' series again (a new panel added
#      without the matcher fails here);
#   2. every aggregate expr groups by job (sum by (..., job, ...)), so a
#      multi-value $job selection renders one series per binary instead
#      of silently re-blending them;
#   3. the templating list defines a `job` query variable whose label
#      values regex matches the README scrape example's job_name set
#      (the same coupling direction scrape-down-job-drift.test.sh pins
#      for the alert: if the README example changes, this must follow);
#   4. the `Active clusters` stat's expr selects
#      mcpserver_active_clusters{job=~"$job"} and its README row
#      keeps the both-binaries publication wording (kubestellar-mcp
#      #1721: the ops discovery path publishes the gauge too, so an
#      ops-only job selection reads a real count, not the zero default
#      the pre-#1721 deploy-only caveat explained away);
#   5. docs/dashboards/README.md still documents the two-binary scoping
#      note (pointing at the alerts README's scrape example), so the
#      requirement the variable implements stays discoverable from the
#      dashboard's own entry point.
#
# Extraction is jq-based (dashboard-lint already requires jq on the Make
# target's PATH), never line-oriented grep over pretty-printed JSON, so a
# reformat of the JSON cannot silently turn a case into a permanent pass.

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
DASHBOARD="$ROOT/docs/dashboards/mcpserver-overview.json"
DASH_README="$ROOT/docs/dashboards/README.md"
ALERTS_README="$ROOT/docs/alerts/README.md"

for f in "$DASHBOARD" "$DASH_README" "$ALERTS_README"; do
  if [ ! -f "$f" ]; then
    echo "dashboard-job-scope-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done
if ! command -v jq >/dev/null 2>&1; then
  echo "dashboard-job-scope-drift.test.sh: jq is required (already a dashboard-lint dependency)" >&2
  exit 2
fi

echo ""
echo "dashboard-job-scope-drift (dashboard job scoping vs documented two-binary scrape topology)"
echo ""

# Every panel-target expr, one per line, with its panel title prefixed so a
# failure can name the panel. -r so exprs come out raw; --arg escapes are
# not needed because the exprs are read-only here.
exprs_with_panels="$(jq -r '.panels[] | .title as $t | .targets[].expr | "\($t)\t\(.)"' "$DASHBOARD")"
if [ -z "$exprs_with_panels" ]; then
  echo "dashboard-job-scope-drift.test.sh: no panel-target exprs found - extraction is likely broken or the dashboard lost every panel" >&2
  exit 2
fi

# Case 1: every panel-target expr carries a job matcher. `$job` is the
# Grafana variable interpolation; the matcher form is job=~"$job" (regex
# match, so the multi-value All selection expands to both jobs).
missing_matcher=""
while IFS="$(printf '\t')" read -r panel expr; do
  if ! grep -q 'job=~"\$job"' <<< "$expr"; then
    missing_matcher="$missing_matcher\n  - $panel: $expr"
  fi
done <<< "$exprs_with_panels"
if [ -z "$missing_matcher" ]; then
  pass "every panel-target expr carries job=~\"\$job\""
else
  count="$(printf '%b' "$missing_matcher" | grep -c '  - ' || true)"
  fail "$(printf '%b' "$count panel-target expr(s) carry no job=~\"\$job\" matcher:$missing_matcher")" \
    "an unscoped selector blends kubestellar-ops and kubestellar-deploy series on a two-job scrape (docs/alerts/README.md scope note); add job=~\"\$job\" to the expr in the same PR"
fi

# Case 2: every aggregating expr groups by job. Only exprs containing an
# aggregation (`sum by (...)`, `sum(rate(...))` over a vector, etc.) are
# checked for the grouping; a bare selector with just the matcher (the
# Active clusters stat, and any future stat panel) has nothing to group.
# The grouping check accepts `job` anywhere in the by-clause.
ungrouped=""
while IFS="$(printf '\t')" read -r panel expr; do
  if grep -qE 'sum by \(' <<< "$expr"; then
    if ! grep -qE 'sum by \([^)]*job' <<< "$expr"; then
      ungrouped="$ungrouped\n  - $panel: $expr"
    fi
  fi
done <<< "$exprs_with_panels"
if [ -z "$ungrouped" ]; then
  pass "every aggregating expr groups by job (one series per binary under a multi-value selection)"
else
  count="$(printf '%b' "$ungrouped" | grep -c '  - ' || true)"
  fail "$(printf '%b' "$count aggregating expr(s) do not group by job:$ungrouped")" \
    "without job in the by-clause a multi-value \$job selection re-blends the two binaries into one series; add job to the sum by (...) label list in the same PR"
fi

# Case 3: the templating list defines a `job` variable whose label_values
# query is pinned to the README scrape example's job_name set, the same
# coupling scrape-down-job-drift.test.sh pins for the alert selector.
# Both the variable's existence and its query's job regex are extracted
# from the dashboard; the expected job names are extracted from the
# README's fenced yaml scrape example with the same sed+grep the
# scrape-down test uses.
job_var_query="$(jq -r '.templating.list[] | select(.name == "job") | (if (.query | type) == "object" then .query.query else .query end) // empty' "$DASHBOARD")"
if [ -z "$job_var_query" ]; then
  echo "dashboard-job-scope-drift.test.sh: no 'job' template variable found in the dashboard - case 3 cannot run" >&2
  fail "templating defines a job variable" \
    "the job variable is what makes the per-binary scoping operator-selectable; re-add it (see #1461)"
else
  readme_job_names="$(sed -n '/```yaml/,/```/p' "$ALERTS_README" | grep -oE 'job_name:[[:space:]]*[A-Za-z0-9_-]+' | awk '{print $2}' | sort -u)"
  if [ -z "$readme_job_names" ]; then
    echo "dashboard-job-scope-drift.test.sh: could not extract job_name values from docs/alerts/README.md" >&2
    exit 2
  fi
  # The variable's label_values(up{job=~"..."}, job) query must carry the
  # same anchored two-branch regex the alert uses, and that regex must
  # match every job_name the README example declares.
  var_regex="$(printf '%s' "$job_var_query" | sed -E 's/.*job=~"([^"]*)".*/\1/')"
  unmatched=""
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! grep -qE "^(${var_regex:-NOMATCH})\$" <<< "$name"; then
      unmatched="$unmatched $name"
    fi
  done <<< "$readme_job_names"
  if [ -z "$unmatched" ]; then
    pass "job variable's label_values query covers every README scrape-example job_name"
  else
    fail "job variable's query does not match README job_name(s):$unmatched" \
      "the dashboard's job variable and the alerts README scrape example must stay coupled; fix the variable's regex in the same PR as any README example change (scrape-down-job-drift.test.sh pins the alert side)"
  fi
fi

# Case 4: the Active clusters stat selects the gauge with the job
# matcher, and the README row for that metric keeps the both-binaries
# publication wording kubestellar-mcp#1721 landed (the ops discovery
# path publishes the gauge, so an ops-only selection reads a real
# count, and the pre-#1721 'never calls' claim must stay retired).
active_expr="$(jq -r '.panels[] | select(any(.targets[]; .expr | contains("mcpserver_active_clusters"))) | .targets[0].expr' "$DASHBOARD")"
if grep -q 'mcpserver_active_clusters{job=~"\$job"}' <<< "$active_expr"; then
  pass "Active clusters stat scopes mcpserver_active_clusters with job=~\"\$job\""
else
  fail "Active clusters stat does not select mcpserver_active_clusters{job=~\"\$job\"}" \
    "a bare selector also matches the kubestellar-ops job, where the gauge never leaves 0 (#1090); keep the job matcher so the scoping is at least operator-selectable"
fi
active_row="$(grep -m1 '^- .mcpserver_active_clusters.' "$DASH_README")"
if grep -q 'published by both binaries' <<< "$active_row" && grep -qF 'pkg/cluster.Discoverer.DiscoverClusters' <<< "$active_row"; then
  pass "dashboards README mcpserver_active_clusters row keeps the both-binaries publication wording"
else
  fail "dashboards README mcpserver_active_clusters row lost the both-binaries publication wording" \
    "the row must name both wire points (multicluster.Executor on deploy, pkg/cluster.Discoverer.DiscoverClusters on ops, kubestellar-mcp#1721); restore it in the same PR"
fi
if grep -q 'never calls .metrics.SetActiveClusters.' "$DASH_README"; then
  fail "dashboards README still claims kubestellar-ops never calls metrics.SetActiveClusters" \
    "retired by kubestellar-mcp#1721 (the ops discovery path publishes the gauge); the stale claim would keep operators off the signal"
else
  pass "the pre-#1721 'never calls metrics.SetActiveClusters' claim stays out of the dashboards README"
fi

# Case 5: the dashboards README documents the two-binary scoping
# requirement and points at the alerts README's scrape example, so the
# coupling is discoverable from the dashboard's own entry point.
if grep -q 'two binaries\|two jobs\|separate.*job\|job.*separate' "$DASH_README"; then
  pass "dashboards README documents the two-binary job-separation requirement"
else
  fail "dashboards README does not document the two-binary job-separation requirement" \
    "an operator importing the dashboard has no reason to know both binaries must be scraped as separate jobs; the note belongs next to the import instructions"
fi
if grep -q 'alerts/README' "$DASH_README"; then
  pass "dashboards README links the alerts README scrape example"
else
  fail "dashboards README does not link the alerts README scrape example" \
    "the copy-pasteable scrape_configs example is the authoritative shape the job variable's regex is pinned to; link it"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
