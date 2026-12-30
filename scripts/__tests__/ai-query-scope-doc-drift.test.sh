#!/bin/bash
# scripts/__tests__/ai-query-scope-doc-drift.test.sh
#
# Drift test pinning the "mcpserver_ai_query_* has no producer behind
# the scrape endpoint" scope caveat to the four surfaces that describe
# those series as scrapeable (kubestellar-mcp#1881).
#
# The founding instance: the mcpserver_ai_query_* family
# (mcpserver_ai_query_total, mcpserver_ai_query_errors_total,
# mcpserver_ai_query_error_status_total,
# mcpserver_ai_query_duration_seconds) has exactly one recording site,
# pkg/ai/claude/client.go's sendRequest, and exactly one caller that
# constructs that client: pkg/cmd/ai/query.go, the one-shot
# `kubestellar-ops query "..."` CLI. The /metrics listener that would
# expose the series is started only on the --mcp-server code path
# (pkg/cmd/root.go, pkg/deploy/cmd/root.go), which the query CLI never
# runs - and no MCP tool on either binary constructs the client. So on
# any target configured exactly as the alert rules' own scope note
# instructs (an MCP server with --metrics-addr), the series never
# exist, MCPServerHighAIQueryErrorRate / MCPServerAIQueryRateLimited /
# MCPServerHighAIQueryLatencyP95 can never fire, the dashboard's four
# AI panels read empty, and SLO 5's SLI is unmeasurable - while every
# doc surface taught a responder to enable the endpoint and curl the
# series. The AI client predates the MCP server by seven minutes
# (d153032 12:12 vs 3cfd6a1 12:19, both 2026-01-14) and the two paths
# have never shared a process mode; the wiring PR (#787) landed the
# alerts, the SLO, the runbook section and the panels on the assumption
# that they did.
#
# Why no gate caught it: alert_rules_test.go binds expr metric names to
# metrics.go and thresholds to bucket bounds;
# alert-expr-runbook-coverage-drift binds expr metrics to linked
# sections; metric-label-enum-drift binds label values to enums;
# metrics-inventory-doc-drift binds metric names to inventory rows.
# Nothing binds a metric's recording site to a caller reachable from
# the process mode that serves /metrics - the process-mode seam every
# one of those gates treats as out of scope.
#
# Cases:
#   1. the scope caveat is present on every pinned surface (the four
#      doc surfaces that describe the AI series as scrapeable: the
#      runbook's Using-the-Metrics-Endpoint note, its inventory row and
#      its AI triage section intro; SLO 5's Measurement paragraph; the
#      alerts README's catalog; the dashboards README's panel list).
#      Each pinned sentence names the tracker issue, the CLI-only
#      producer, and the cannot-fire consequence, so the caveat cannot
#      rot into a vague "may be empty" while the gap stands;
#   2. the gap itself is still real in the code: the AI client's only
#      constructor remains pkg/cmd/ai/query.go and no MCP-side file
#      constructs it, AND the metrics listener is still started only
#      from the --mcp-server paths. The day a maintainer lands either
#      half of the fix (a query-path listener or an MCP-side AI tool),
#      this case REDDENS - the caveats must then be removed in the same
#      PR, which is exactly the both-directions contract the
#      wiring-doc-drift suites here carry;
#   3. the extraction found every pinned anchor (a doc restructure
#      that deletes or renames the pinned sentences fails loudly,
#      never a silent pass - the loud-extraction contract every
#      source-driven gate here carries).
#
# Source-driven: the gap verdict in case 2 reads the repository's own
# Go sources (the constructor scan and the listener scan), never a
# hand-maintained boolean. Pure filesystem reads: no network, no
# GitHub API, no Go toolchain. Auto-discovered by
# scripts/run_shell_tests.sh (build-test.yml runs it on every PR and
# the daily schedule); no workflow edit.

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
METRICS_RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
SLO_MD="$ROOT/docs/slo.md"
ALERTS_README="$ROOT/docs/alerts/README.md"
RULES="$ROOT/docs/alerts/mcpserver-rules.yaml"
DASH_README="$ROOT/docs/dashboards/README.md"
PKG_CMD_AI="$ROOT/pkg/cmd/ai"
PKG_MCP_DIR="$ROOT/pkg/mcp"
PKG_DEPLOY_MCP_DIR="$ROOT/pkg/deploy/mcp"

for f in "$METRICS_RUNBOOK" "$SLO_MD" "$ALERTS_README" "$RULES" "$DASH_README" "$PKG_CMD_AI"; do
  if [ ! -e "$f" ]; then
    echo "ai-query-scope-doc-drift.test.sh: required path not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "ai-query-scope-doc-drift (the CLI-only producer caveat vs the code that makes it true)"
echo ""

# --- Case 2 first: is the gap still real? Read from the sources.
# The AI client constructor: every Go file that references
# claude.NewClient outside pkg/ai itself and outside tests. The query
# CLI is expected; any MCP-side file (pkg/mcp/**, pkg/deploy/mcp/**)
# flips the gap to closed.
constructor_files="$(grep -rl "claude.NewClient\|ai/claude\"" \
  --include="*.go" "$PKG_CMD_AI" 2>/dev/null || true)"
mcp_side_constructors="$(grep -rl "ai/claude\"" \
  --include="*.go" "$PKG_MCP_DIR" "$PKG_DEPLOY_MCP_DIR" 2>/dev/null || true)"

# The listener: metrics.StartServer must still be referenced only from
# the two cmd roots' --mcp-server paths and pkg/metrics itself.
listener_refs="$(grep -rln "metrics.StartServer\|startMetricsServer" \
  --include="*.go" "$ROOT/pkg" "$ROOT/cmd" "$ROOT/internal" 2>/dev/null \
  | grep -v "_test.go" || true)"
query_path_listener=""
# shellcheck disable=SC2086  # the list is newline-separated paths with no spaces (repo layout), and each branch re-quotes "$f"
for f in $listener_refs; do
  case "$f" in
    */pkg/metrics/*) ;;
    */pkg/cmd/ai/*|*/pkg/cmd/root.go|*/pkg/deploy/cmd/root.go)
      # Only the root's --mcp-server arm counts as a listener start;
      # the query path (pkg/cmd/ai) would be the fix.
      case "$f" in
        */pkg/cmd/ai/*) query_path_listener="$f" ;;
      esac
      ;;
    *)
      # Any other non-test Go file starting the listener is also a
      # change in the direction of closing the gap.
      query_path_listener="${query_path_listener:-$f}"
      ;;
  esac
done

if [ -n "$mcp_side_constructors" ]; then
  GAP_STILL_REAL="false"
  GAP_CLOSED_BY="an MCP-side file now constructs the AI client: $mcp_side_constructors"
elif [ -n "$query_path_listener" ]; then
  GAP_STILL_REAL="false"
  GAP_CLOSED_BY="the query path now starts the metrics listener: $query_path_listener"
else
  GAP_STILL_REAL="true"
  GAP_CLOSED_BY=""
fi

# --- Case 1: every pinned surface carries the caveat sentence. Each
# pins a distinct factual anchor, so a rewrite that keeps the mood but
# drops the mechanism reddens.
check_sentence() {
  local file="$1" needle="$2" what="$3"
  if grep -qF "$needle" "$file"; then
    if [ "$GAP_STILL_REAL" = "true" ]; then
      pass "$what carries the CLI-only producer caveat"
    else
      fail "$what still carries the CLI-only producer caveat but the gap is closed" \
        "remove the caveat sentences on every pinned surface in the same PR that closed the gap ($GAP_CLOSED_BY)"
    fi
  else
    if [ "$GAP_STILL_REAL" = "true" ]; then
      fail "$what no longer carries the CLI-only producer caveat" \
        "restore the caveat naming the query CLI as the series' only producer and the cannot-fire consequence (kubestellar-mcp#1881), or close the gap in code first"
    else
      pass "$what dropped the caveat (the gap is closed in code)"
    fi
  fi
}

check_sentence "$METRICS_RUNBOOK" \
  "The \`mcpserver_ai_query_*\` family is CLI-only (kubestellar-mcp#1881)" \
  "the metrics runbook's Using-the-Metrics-Endpoint scope note"
check_sentence "$METRICS_RUNBOOK" \
  "no MCP tool on either binary does" \
  "the metrics runbook's scope-note mechanism sentence"
check_sentence "$METRICS_RUNBOOK" \
  "CLI-only: no MCP-tool producer" \
  "the metrics runbook's inventory row for the ai_query family"
check_sentence "$METRICS_RUNBOOK" \
  "These three alerts cannot fire on a target scraped per this" \
  "the metrics runbook's AI triage section intro"
check_sentence "$SLO_MD" \
  "Unmeasurable on a standard \`--metrics-addr\` target (kubestellar-mcp#1881)" \
  "SLO 5's Measurement paragraph"
check_sentence "$ALERTS_README" \
  "cannot fire on a target scraped per" \
  "the alerts README's catalog caveat"
check_sentence "$RULES" \
  "SCOPE CAVEAT (kubestellar-mcp#1881)" \
  "the alert rules file's AI alert comments"
check_sentence "$DASH_README" \
  "These four AI panels read empty on a target scraped per this repository's documented setup" \
  "the dashboards README's AI panel caveat"

# --- Case 2 verdict lines.
if [ "$GAP_STILL_REAL" = "true" ]; then
  pass "the gap is still real in code: the query CLI is the AI client's only constructor and no MCP-side file constructs it"
  if [ -z "$constructor_files" ]; then
    fail "the constructor scan found the query CLI" \
      "pkg/cmd/ai no longer references the AI client; if the client moved, update this suite's scan in the same PR"
  else
    pass "the constructor scan found the query CLI ($constructor_files)"
  fi
else
  fail "the gap this suite pins is closed in code" \
    "$GAP_CLOSED_BY - remove the doc caveats in the same PR (a caveat describing a closed gap is the same drift, the other direction)"
fi

# --- Case 3: the extraction found the pinned anchors (a restructure
# that renames every pinned sentence must redden above; this case
# guards the scan itself against a silent no-op).
if grep -qF "mcpserver_ai_query_total" "$METRICS_RUNBOOK" \
  && grep -qF "mcpserver_ai_query_total" "$SLO_MD" \
  && grep -qF "mcpserver_ai_query_total" "$ALERTS_README" \
  && grep -qF "mcpserver_ai_query_total" "$DASH_README"; then
  pass "every pinned surface still names the ai_query family (extraction is live)"
else
  fail "a pinned surface no longer names the ai_query family" \
    "the surface set moved; update this suite's pinned surfaces in the same PR"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
