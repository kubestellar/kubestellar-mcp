#!/bin/bash
# scripts/__tests__/metrics-inventory-doc-drift.test.sh
#
# Drift test pinning the ops runbook's operational metric inventory to the
# mcpserver_* metrics actually registered in pkg/metrics/metrics.go
# (kubestellar-mcp#1432, folded telemetry finding).
#
# "Using the Metrics Endpoint" -> "What to look for" in
# runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md is the inventory an on-call responder
# reads after enabling --metrics-addr: the only one of the repository's
# three metric inventories written for a human mid-incident
# (docs/slo.md and docs/dashboards/README.md are reference docs). It was
# written in #735 and grown through October, but every metric added since
# then (#1213's discovery latency, #1154's multicluster operation pair,
# #1426's response write failures) landed with dashboard panels, alert
# rules and slo.md rows while the inventory row never appeared, and
# nothing failed: at filing the list named 14 of the 18 registered
# metrics, and mcpserver_discovery_latency_seconds - the direct SLO 2 SLI,
# with its own alert - appeared nowhere in any runbook at all.
#
# The repository's two existing metric-drift gates are Go-side
# (pkg/metrics/alert_rules_test.go and dashboard_test.go pin the alert
# rules and the dashboard against metrics.go, in both directions); this is
# the missing third arm for the runbook. It follows the source-driven
# convention of those tests and of
# scripts/check_docs_tool_coverage.py: the expected set is extracted from
# metrics.go's own registration sites (the same
# `Name: "mcpserver_..."` literals), never from a hand-maintained list, so
# a future metric must add its inventory row in the same PR or this test
# fails CI (wired via the run_shell_tests.sh step build-test.yml already
# runs - no workflow edit needed).
#
# Cases:
#   1. every mcpserver_* metric registered in pkg/metrics/metrics.go has
#      at least one backticked mention in the runbook's "What to look
#      for" inventory (the source-driven direction; fails red on the four
#      gaps at filing);
#   2. every metric named in the inventory exists in metrics.go (the
#      reverse direction: a typo, or a metric renamed/removed without the
#      runbook following, must not linger as a dead inventory row);
#   3. the inventory section itself is found and non-trivial (guards the
#      extraction below against a runbook restructure silently turning
#      this test into a permanent pass);
#   4. the SLO 2 alert's linked runbook section greps its own metric:
#      MCPServerHighDiscoveryLatencyP95 links to
#      #diagnosing-high-tool-error-rate-or-latency, whose step 2 greps
#      only the tool-error metrics - an operator following the link during
#      an SLO 2 breach was never shown the dedicated metric (the sharpest
#      instance of case 1's class).
#   5. the same source-driven direction for docs/slo.md's "Prometheus
#      metrics (opt-in)" enumeration: every registered mcpserver_* metric
#      must appear backticked in that paragraph (kubestellar-mcp#1496:
#      mcpserver_deprecated_tool_calls_total landed with its runbook row,
#      alert rule and dashboard panel while the SLO reference's own
#      enumeration - which explicitly cross-references the alerts built on
#      the listed metrics - omitted it, and no gate noticed).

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
METRICS_GO="$ROOT/pkg/metrics/metrics.go"

if [ ! -f "$RUNBOOK" ]; then
  echo "metrics-inventory-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$METRICS_GO" ]; then
  echo "metrics-inventory-doc-drift.test.sh: metrics source not found at $METRICS_GO" >&2
  exit 2
fi

echo ""
echo "metrics-inventory-doc-drift (runbook \"What to look for\" vs pkg/metrics registrations)"
echo ""

# The registered metric set, read straight from the registration sites -
# the same `Name: "mcpserver_..."` literals metricNameRE in
# pkg/metrics/alert_rules_test.go extracts. One name per line, sorted,
# unique. grep -o (not sed) so a "Help:" prose mention of a metric name
# can never register a metric that is not actually defined.
registered_metrics="$(grep -oE 'Name:[[:space:]]*"mcpserver_[a-zA-Z0-9_]+"' "$METRICS_GO" \
  | sed -E 's/^Name:[[:space:]]*"//; s/"$//' | sort -u)"

if [ -z "$registered_metrics" ]; then
  echo "metrics-inventory-doc-drift.test.sh: no mcpserver_* registrations found in $METRICS_GO - the extraction regex is likely broken" >&2
  exit 2
fi

# Case 3 first (the extraction every other case depends on): slice the
# "What to look for" inventory out of "Using the Metrics Endpoint". The
# section starts at its own ### heading and ends at the next ### or ##
# heading at the same-or-higher level. grep -n + awk rather than sed -n
# ranges piped into further greps, so nothing here can race SIGPIPE under
# set -euo pipefail (the SC2337 pattern #1382/#1431 swept out of this
# repository).
inventory_start="$(grep -n '^### What to look for$' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$inventory_start" ]; then
  echo "metrics-inventory-doc-drift.test.sh: '### What to look for' heading not found in $RUNBOOK" >&2
  exit 2
fi
section_end="$(awk -v s="$inventory_start" 'NR > s && /^#{2,3} /{print NR; exit}' "$RUNBOOK")"
if [ -z "$section_end" ]; then section_end="$(wc -l < "$RUNBOOK")"; fi
inventory="$(awk -v s="$inventory_start" -v e="$section_end" 'NR >= s && NR < e' "$RUNBOOK")"

# Every backticked metric token the inventory names. The rows are written
# as `metric{labels}` - sometimes `metrica{a}` / `metricb{b}` in one row -
# so the token is matched up to the closing backtick and then the
# `{labels}` suffix is stripped, leaving the bare registered name
# (histogram _bucket/_sum/_count suffixes never appear in the inventory;
# it names base metrics the way metrics.go registers them). Backticks are
# the list's own convention for a metric token, so a prose mention of a
# metric's alert cannot satisfy case 1 by accident.
inventory_metrics="$(printf '%s\n' "$inventory" | grep -oE '`mcpserver_[^`]+`' | tr -d '`' | sed -E 's/\{[^}]*\}$//' | sort -u)"

if [ -z "$inventory_metrics" ]; then
  echo "metrics-inventory-doc-drift.test.sh: no backticked mcpserver_* names found under 'What to look for' - the section was likely restructured; update this test's extraction in the same change" >&2
  exit 2
fi
if [ "$(printf '%s\n' "$inventory" | grep -c '^- `mcpserver_')" -lt 5 ]; then
  echo "metrics-inventory-doc-drift.test.sh: the 'What to look for' list has fewer than 5 inventory rows - the section was likely restructured; update this test's extraction in the same change" >&2
  exit 2
fi

# Case 1: every registered metric has an inventory row.
missing_from_inventory=""
while IFS= read -r m; do
  if ! grep -qxF "$m" <<< "$inventory_metrics"; then
    missing_from_inventory="$missing_from_inventory $m"
  fi
done <<< "$registered_metrics"
if [ -z "$missing_from_inventory" ]; then
  pass "every registered mcpserver_* metric has an inventory row"
else
  fail "registered metrics with no \"What to look for\" row:$missing_from_inventory" \
    "add an inventory row for each to the 'What to look for' list in runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md (same \`metric{labels}\` — description shape as the existing rows, citing its alert and symptom section), in the same PR that adds the metric to pkg/metrics/metrics.go"
fi

# Case 2: every inventory row names a registered metric (no dead rows).
dead_rows=""
while IFS= read -r m; do
  if ! grep -qxF "$m" <<< "$registered_metrics"; then
    dead_rows="$dead_rows $m"
  fi
done <<< "$inventory_metrics"
if [ -z "$dead_rows" ]; then
  pass "every inventory row names a registered metric"
else
  fail "inventory rows naming unregistered metrics:$dead_rows" \
    "the metric was renamed or removed in pkg/metrics/metrics.go without the runbook following; update or drop the row in the same change"
fi

# Case 4: the runbook section MCPServerHighDiscoveryLatencyP95 links to
# greps the dedicated SLO 2 metric it fired on. The alert's description
# points at #diagnosing-high-tool-error-rate-or-latency; before this test
# that section's step 2 grepped only mcpserver_tool_errors_total and
# mcpserver_tool_duration_seconds, so the linked procedure never showed
# the reader the metric its own alert measures.
latency_section_start="$(grep -n '^## Diagnosing High Tool Error Rate or Latency$' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$latency_section_start" ]; then
  echo "metrics-inventory-doc-drift.test.sh: '## Diagnosing High Tool Error Rate or Latency' heading not found in $RUNBOOK" >&2
  exit 2
fi
latency_section_end="$(awk -v s="$latency_section_start" 'NR > s && /^## /{print NR; exit}' "$RUNBOOK")"
if [ -z "$latency_section_end" ]; then latency_section_end="$(wc -l < "$RUNBOOK")"; fi
latency_section="$(awk -v s="$latency_section_start" -v e="$latency_section_end" 'NR >= s && NR < e' "$RUNBOOK")"
if grep -q 'mcpserver_discovery_latency_seconds' <<< "$latency_section"; then
  pass "the SLO 2 latency section greps mcpserver_discovery_latency_seconds (the metric MCPServerHighDiscoveryLatencyP95 fires on)"
else
  fail "the SLO 2 latency section never mentions mcpserver_discovery_latency_seconds" \
    "MCPServerHighDiscoveryLatencyP95 links to this section; add the metric to its step-2 grep so the linked procedure shows the metric the alert fired on"
fi

# Case 5: docs/slo.md's "Prometheus metrics (opt-in)" enumeration names
# every registered mcpserver_* metric. The paragraph is the reference-doc
# enumeration an operator reads to learn what /metrics exposes and which
# alerts are built on it (#1496: the deprecation counter shipped with its
# runbook row and alert while this enumeration stayed silent). Extraction
# mirrors the runbook arm: backticked tokens, sorted unique - but the
# whole paragraph is one bullet, so the section slice is the bullet line
# starting at "- **Prometheus metrics (opt-in):**" (single physical line;
# the repo's markdown keeps it unwrapped).
SLO_MD="$ROOT/docs/slo.md"
if [ ! -f "$SLO_MD" ]; then
  echo "metrics-inventory-doc-drift.test.sh: docs/slo.md not found at $SLO_MD" >&2
  exit 2
fi
slo_enum="$(grep '^- \*\*Prometheus metrics (opt-in):\*\*' "$SLO_MD" | head -1)"
if [ -z "$slo_enum" ]; then
  echo "metrics-inventory-doc-drift.test.sh: 'Prometheus metrics (opt-in)' bullet not found in docs/slo.md - the paragraph was likely restructured; update this test's extraction in the same change" >&2
  exit 2
fi
slo_metrics="$(grep -oE '`mcpserver_[^`]+`' <<< "$slo_enum" | tr -d '`' | sort -u)"
if [ -z "$slo_metrics" ]; then
  echo "metrics-inventory-doc-drift.test.sh: no backticked mcpserver_* names found in the slo.md enumeration - the paragraph was likely restructured; update this test's extraction in the same change" >&2
  exit 2
fi

missing_from_slo=""
while IFS= read -r m; do
  if ! grep -qxF "$m" <<< "$slo_metrics"; then
    missing_from_slo="$missing_from_slo $m"
  fi
done <<< "$registered_metrics"
if [ -z "$missing_from_slo" ]; then
  pass "every registered mcpserver_* metric appears in the slo.md metrics enumeration"
else
  fail "registered metrics missing from the slo.md enumeration:$missing_from_slo" \
    "add the metric to the 'Prometheus metrics (opt-in)' bullet in docs/slo.md (same one-line framing the runbook and alerts README carry, citing the alert built on it), in the same PR that adds the metric to pkg/metrics/metrics.go"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
