#!/bin/bash
# scripts/__tests__/error-kind-runbook-drift.test.sh
#
# Drift test pinning the error_kind label values the on-call runbook
# teaches to the closed ErrorKind enum that produces them
# (kubestellar-mcp#1784).
#
# The founding instance: mcpserver_tool_errors_total's error_kind label
# is a closed 7-value enum (pkg/metrics/metrics.go's ErrorKind consts:
# marshal, k8s_api, timeout, blocked_ip, auth_forbidden, ai_api,
# unknown), but "Diagnosing High Tool Error Rate or Latency" - the
# section MCPServerHighToolErrorRate / MCPServerCriticalToolErrorRate
# deep-link a paged responder to - taught branching on exactly 2 of the
# 7 (timeout step 5, auth_forbidden step 6). k8s_api, the expected kind
# for most cluster-side failures on a kubestellar-deploy target (every
# non-forbidden API error classifies there via metrics.ClassifyError
# since #881), appeared in zero runbook files, zero doc files, and zero
# dashboards; unknown was never explained as the classification-gap
# signal it is (the exact reading that diagnosed the pre-#1609
# all-unknown state, #859/#748); marshal had only an aside in the
# AI-provider section. The inventory row said "a closed error_kind
# enum" without enumerating it, while the protocol-errors row in the
# same file enumerates its four kind values - so the convention exists
# in place.
#
# Why no gate caught it: metrics-inventory-doc-drift.test.sh binds
# metric NAMES to metrics.go registrations; alert-expr-runbook-coverage
# -drift.test.sh binds alert expr METRICS to linked-section content;
# check-runbook-anchors.py binds links to headings;
# slo-tool-name-drift.test.sh binds tool names in the SLO docs to the
# registry. No gate bound a doc's literal label-value vocabulary to the
# closed enum producing those values - the exact seam k8s_api fell
# through.
#
# Cases:
#   1. every ErrorKind enum value extracted from pkg/metrics/
#      metrics.go's constant block appears in the tool-error section
#      (the ladder) OR in the section this suite's cross-reference map
#      names for it (blocked_ip and ai_api have their own dedicated
#      sections; the ladder step 10 cross-references them, and the
#      value must be greppable where the cross-reference points);
#   2. every enum value appears in the inventory row for
#      mcpserver_tool_errors_total (the row that names the enum);
#   3. every literal error_kind="X" value in the ops runbooks names a
#      real enum member (the mirror direction: a typo'd or removed kind
#      must not linger as a dead doc value);
#   4. the enum extraction actually found the expected shape (a
#      metrics.go restructure that breaks the extraction fails loudly,
#      never a silent pass - the same contract every source-driven gate
#      here carries);
#   5. the ladder and inventory anchors exist (guards against a
#      runbook restructure silently turning this suite into a
#      permanent pass);
#   6. the ladder's cross-reference for a kind with its own section
#      resolves (the blocked_ip / ai_api links in step 10 must point at
#      sections that themselves name the kind).
#
# Source-driven, the same shape the metrics inventory gate uses: the
# enum is read from metrics.go's own constant block, never from a
# hand-maintained list, so a future ErrorKind value must add its ladder
# branch and inventory mention in the same PR or this suite fails CI.
# Pure filesystem reads: no network, no GitHub API, no Go toolchain.
# Auto-discovered by scripts/run_shell_tests.sh (build-test.yml runs it
# on every PR and the daily 06:00 UTC schedule); no workflow edit.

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
METRICS_GO="$ROOT/pkg/metrics/metrics.go"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
NETWORKING_RUNBOOK="$ROOT/runbooks/mcp-server-operations/networking-and-protocol.md"

for f in "$METRICS_GO" "$RUNBOOK" "$NETWORKING_RUNBOOK"; do
  if [ ! -f "$f" ]; then
    echo "error-kind-runbook-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "error-kind-runbook-drift (runbook error_kind vocabulary vs the closed ErrorKind enum)"
echo ""

# The closed enum, read straight from the ErrorKind constant block in
# pkg/metrics/metrics.go. The block runs from the "Recognized error
# kinds" comment to the closing paren of the const group; the
# ErrorKindK8sAPI-style identifiers carry a line-wrapped comment between
# declarations, so the extraction matches the `ErrorKindX ErrorKind =
# "value"` declarations themselves and takes only the string literal.
# grep -o (not sed over the whole file) so a prose mention of a kind
# name in a comment can never register an enum value that is not
# actually defined.
enum_values="$(grep -oE 'ErrorKind[A-Za-z0-9]+[[:space:]]+ErrorKind[[:space:]]+=[[:space:]]+"[a-z0-9_]+"' "$METRICS_GO" \
  | grep -oE '"[a-z0-9_]+"' | tr -d '"' | sort -u)"

# Case 4 first: the extraction every other case depends on. The enum
# has carried seven values since #881/#1161; a count below that floor
# means the extraction regex broke on a metrics.go restructure (a
# rename of the type, a move of the block), which must fail loudly
# rather than silently shrink the checked set.
enum_count="$(grep -c . <<< "$enum_values")"
if [ "$enum_count" -ge 7 ]; then
  pass "the ErrorKind enum extraction found $enum_count values (floor 7)"
else
  echo "error-kind-runbook-drift.test.sh: extracted only $enum_count ErrorKind values from $METRICS_GO - the extraction regex is likely broken (the enum has carried >= 7 values since #881/#1161)" >&2
  exit 2
fi

# Case 5: the anchors. The ladder section and the inventory row must
# exist before their contents are sliced; a heading rename must fail
# here rather than turn the coverage walk into a permanent pass.
ladder_start="$(grep -n '^## Diagnosing High Tool Error Rate or Latency$' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -n "$ladder_start" ]; then
  pass "the tool-error ladder heading exists"
else
  echo "error-kind-runbook-drift.test.sh: '## Diagnosing High Tool Error Rate or Latency' heading not found in $RUNBOOK" >&2
  exit 2
fi
ladder_end="$(awk -v s="$ladder_start" 'NR > s && /^## /{print NR; exit}' "$RUNBOOK")"
if [ -z "$ladder_end" ]; then ladder_end="$(wc -l < "$RUNBOOK")"; fi
ladder_section="$(awk -v s="$ladder_start" -v e="$ladder_end" 'NR >= s && NR < e' "$RUNBOOK")"

inventory_row="$(grep '^- `mcpserver_tool_errors_total{tool,cluster,error_kind}`' "$RUNBOOK" | head -1)"
if [ -n "$inventory_row" ]; then
  pass "the mcpserver_tool_errors_total inventory row exists"
else
  echo "error-kind-runbook-drift.test.sh: the mcpserver_tool_errors_total inventory row not found in $RUNBOOK - the 'What to look for' list was likely restructured; update this suite's extraction in the same change" >&2
  exit 2
fi

# Case 1: every enum value is taught. blocked_ip and ai_api have their
# own dedicated runbook sections (the networking runbook's SSRF-guard
# section and the container-health AI section), so the ladder's step-10
# cross-reference is their home in the walk: the value must appear in
# the ladder (the cross-reference itself counts - it names the kind)
# AND be greppable in the section it points at, which case 6 checks
# separately. Everything else must appear in the ladder's own body.
missing_from_ladder=""
while IFS= read -r k; do
  if ! grep -q "\`$k\`" <<< "$ladder_section"; then
    missing_from_ladder="$missing_from_ladder $k"
  fi
done <<< "$enum_values"
if [ -z "$missing_from_ladder" ]; then
  pass "every ErrorKind enum value appears in the tool-error ladder (directly or as a cross-reference)"
else
  fail "ErrorKind values with no ladder branch or cross-reference:$missing_from_ladder" \
    "add a triage branch (or a cross-reference, for a kind with its own dedicated section) to 'Diagnosing High Tool Error Rate or Latency' in runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md, in the same PR that adds the ErrorKind value to pkg/metrics/metrics.go"
fi

# Case 6: the ladder's cross-referenced kinds resolve where they point.
# blocked_ip's home is the networking runbook's SSRF-guard section;
# ai_api's home is the AI-provider section in the same runbook. A
# cross-reference to a section that does not itself name the kind
# strands the responder one link short of the value they are triaging.
# Either form counts in the destination: the backticked token, or the
# error_kind="<value>" selector literal (the networking runbook's
# SSRF-guard section writes the kind only in selector form).
for k in blocked_ip ai_api; do
  if grep -q "\`$k\`" <<< "$ladder_section"; then
    if grep -q "\`$k\`" "$RUNBOOK" \
      || grep -q "error_kind=\"$k\"" "$RUNBOOK" \
      || grep -q "\`$k\`" "$NETWORKING_RUNBOOK" \
      || grep -q "error_kind=\"$k\"" "$NETWORKING_RUNBOOK"; then
      pass "the ladder's cross-reference for \`$k\` resolves to a section naming the kind"
    else
      fail "the ladder cross-references \`$k\` but neither runbook names it in a destination section" \
        "the cross-referenced section must itself name the kind (a link that strands the responder one step short of the value they are triaging is the coverage gap this suite exists to close)"
    fi
  fi
done

# Case 2: every enum value appears in the inventory row. The row names
# the enum; naming a closed enum without enumerating it is the shape
# that left k8s_api undocumented while the protocol-errors row in the
# same file enumerates its own kind values.
missing_from_row=""
while IFS= read -r k; do
  if ! grep -q "\`$k\`" <<< "$inventory_row"; then
    missing_from_row="$missing_from_row $k"
  fi
done <<< "$enum_values"
if [ -z "$missing_from_row" ]; then
  pass "every ErrorKind enum value appears in the inventory row"
else
  fail "ErrorKind values missing from the inventory row:$missing_from_row" \
    "the mcpserver_tool_errors_total row says 'a closed error_kind enum' - enumerate the value there (the protocol-errors row in the same file enumerates its four kind values), in the same PR that adds the ErrorKind value to pkg/metrics/metrics.go"
fi

# Case 3: every literal error_kind="X" value in the ops runbooks names
# a real enum member. The mirror direction: a typo, or a kind renamed/
# removed in metrics.go without the runbook following, must not linger
# as a dead doc value a responder will grep for and never find.
dead_literals=""
runbook_literals="$(grep -rhoE 'error_kind="[a-z0-9_]+"' "$ROOT/runbooks/mcp-server-operations/" | sed -E 's/^error_kind="//; s/"$//' | sort -u)"
while IFS= read -r lit; do
  [ -n "$lit" ] || continue
  if ! grep -qxF "$lit" <<< "$enum_values"; then
    dead_literals="$dead_literals $lit"
  fi
done <<< "$runbook_literals"
if [ -z "$dead_literals" ]; then
  pass "every literal error_kind value in the ops runbooks names a real enum member"
else
  fail "runbook error_kind literals naming non-enum values:$dead_literals" \
    "the kind was renamed or removed in pkg/metrics/metrics.go without the runbook following, or it is a typo; fix the literal in the same change"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
