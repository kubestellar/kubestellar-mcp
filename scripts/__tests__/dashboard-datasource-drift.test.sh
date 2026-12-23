#!/bin/bash
# scripts/__tests__/dashboard-datasource-drift.test.sh
#
# Drift test pinning every dashboard panel's datasource binding to the
# dashboard's own datasource template variable (kubestellar-mcp#1794).
#
# The founding instance: docs/dashboards/mcpserver-overview.json panel 18
# ("Exec fan-out latency (p50 / p95 / p99)") shipped with no "datasource"
# key at all (PR #1732, 2026-12-18) and survived every later panel-adding
# PR, because no gate reads a panel's datasource wiring:
#   - make dashboard-lint (Makefile) checked JSON syntax and
#     title/panels presence only (this suite's filing extends it with the
#     per-panel datasource requirement, so both halves landed together);
#   - pkg/metrics/dashboard_test.go (TestDashboardReferencesRegisteredMetrics
#     / TestEveryMetricHasDashboardPanel) pins metric NAMES in both
#     directions, never the panel's datasource;
#   - dashboard-job-scope-drift.test.sh pins the job=~"$job" matcher and
#     the sum-by grouping, never the datasource binding.
# The dashboard defines a `datasource` template variable (its templating
# list's first entry) and no top-level default datasource, so a panel with
# no datasource key falls back to the Grafana workspace default instead of
# the operator-selected variable: selecting a non-default Prometheus in the
# variable applies to every panel except the unbound one, whose sibling
# panel beside it follows the selection - the exec fan-out row read
# inconsistent and the MCPServerHighExecFanoutLatencyP95 latency signal it
# mirrors became untrustworthy at read time.
#
# Cases:
#   1. every panel in every docs/dashboards/*.json carries a datasource
#      binding (fails red on panel 18 at filing);
#   2. every bound panel's datasource uid is the dashboard's own
#      datasource template variable reference ("${datasource}"), so a
#      panel cannot silently pin a literal uid the variable does not
#      control (the never-follows-the-selection direction);
#   3. every dashboard that has panels defines a `datasource` template
#      variable, so the ${datasource} uid the panels reference resolves
#      (a dropped variable leaves every panel's binding dangling);
#   4. the extraction found the dashboard file and its panels at all
#      (guards against a file rename or panels restructure silently
#      turning this suite into a permanent pass - the loud-extraction
#      contract the inventory suites carry).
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
DASHBOARDS_DIR="$ROOT/docs/dashboards"

if [ ! -d "$DASHBOARDS_DIR" ]; then
  echo "dashboard-datasource-drift.test.sh: dashboards directory not found at $DASHBOARDS_DIR" >&2
  exit 2
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "dashboard-datasource-drift.test.sh: jq is required (already a dashboard-lint dependency)" >&2
  exit 2
fi

echo ""
echo "dashboard-datasource-drift (panel datasource bindings vs the dashboard's datasource variable)"
echo ""

# Case 4 first, the extraction every other case depends on: at least one
# dashboard file, and its panel walk finds panels. A repo that renames
# docs/dashboards/ or restructures panels away must redden here, not pass
# vacuously (the same loud-extraction contract metrics-inventory-doc-drift
# carries).
dashboard_files="$(find "$DASHBOARDS_DIR" -maxdepth 1 -type f -name '*.json' | sort)"
if [ -z "$dashboard_files" ]; then
  echo "dashboard-datasource-drift.test.sh: no *.json dashboards found under $DASHBOARDS_DIR - extraction is likely broken or the directory moved" >&2
  exit 2
fi

total_panels=0
for f in $dashboard_files; do
  n="$(jq '.panels | length' "$f")"
  case "$n" in
    ''|*[!0-9]*) n=0 ;;
  esac
  total_panels=$((total_panels + n))
done
if [ "$total_panels" -lt 5 ]; then
  echo "dashboard-datasource-drift.test.sh: fewer than 5 panels found across docs/dashboards/*.json - the panel extraction is likely broken" >&2
  exit 2
fi
pass "the extraction found dashboards with $total_panels panels total"

# Case 1: every panel in every dashboard carries a datasource binding.
unbound=""
for f in $dashboard_files; do
  while IFS= read -r title; do
    [ -n "$title" ] || continue
    unbound="${unbound}\n  - $(basename "$f"): ${title}"
  done < <(jq -r '.panels[] | select(has("datasource") | not) | .title' "$f")
done
if [ -z "$unbound" ]; then
  pass "every dashboard panel carries a datasource binding"
else
  count="$(printf '%b' "$unbound" | grep -c '  - ' || true)"
  fail "$(printf '%b' "$count panel(s) carry no datasource binding:$unbound")" \
    "a panel with no datasource key ignores the dashboard's datasource variable and falls back to the Grafana workspace default, so an operator's variable selection applies to every panel except that one; add the binding (the sibling panels' shape: \"datasource\": {\"type\": \"prometheus\", \"uid\": \"\${datasource}\"}) in the same PR (make dashboard-lint enforces the same requirement since kubestellar-mcp#1794)"
fi

# Case 2: every bound panel's datasource uid references the dashboard's
# own datasource variable, not a literal uid the variable cannot control.
# The expected uid is the ${datasource} interpolation of the templating
# list's `datasource` entry; any other uid (a copied literal, a removed
# variable reference) means the panel does not follow the operator's
# selection even though it carries a binding.
wrong_uid=""
for f in $dashboard_files; do
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    wrong_uid="${wrong_uid}\n  - $(basename "$f"): ${line}"
  done < <(jq -r '.panels[] | select(has("datasource")) | select(.datasource.uid != "${datasource}") | "\(.title) (uid=\(.datasource.uid))"' "$f")
done
if [ -z "$wrong_uid" ]; then
  pass "every bound panel's datasource uid references the \${datasource} variable"
else
  count="$(printf '%b' "$wrong_uid" | grep -c '  - ' || true)"
  fail "$(printf '%b' "$count panel(s) bind a datasource uid the variable does not control:$wrong_uid")" \
    "a panel whose datasource uid is not the \${datasource} variable reference does not follow the operator's datasource selection even though it carries a binding; rebind it to the variable in the same PR"
fi

# Case 3: every dashboard with panels defines the `datasource` template
# variable the panels' ${datasource} uid references. A dashboard that
# drops the variable leaves every panel binding dangling (Grafana falls
# back to the workspace default for all of them, the same read defect
# case 1 files, now dashboard-wide).
no_variable=""
for f in $dashboard_files; do
  has_panels="$(jq -r 'if (.panels | length) > 0 then "yes" else "no" end' "$f")"
  [ "$has_panels" = "yes" ] || continue
  has_variable="$(jq -r 'if any(.templating.list[]?; .name == "datasource") then "yes" else "no" end' "$f")"
  if [ "$has_variable" != "yes" ]; then
    no_variable="${no_variable}\n  - $(basename "$f")"
  fi
done
if [ -z "$no_variable" ]; then
  pass "every dashboard with panels defines the datasource template variable its panels reference"
else
  count="$(printf '%b' "$no_variable" | grep -c '  - ' || true)"
  fail "$(printf '%b' "$count dashboard(s) with panels define no datasource template variable:$no_variable")" \
    "the panels' \${datasource} uid references the templating list's datasource variable; without the variable every panel binding dangles and the whole dashboard falls back to the workspace default. Re-add the variable (the mcpserver-overview.json templating list's first entry is the shape) in the same PR"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
