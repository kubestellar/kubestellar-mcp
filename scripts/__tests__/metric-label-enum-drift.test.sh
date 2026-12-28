#!/bin/bash
# scripts/__tests__/metric-label-enum-drift.test.sh
#
# Drift test pinning every mcpserver_* label-value literal to the closed
# Go enum that produces it, across every surface an operator reads or an
# alert fires on.
#
# The founding seam (the error_kind half is kubestellar-mcp#1784's
# error-kind-runbook-drift.test.sh; this suite is its completion to the
# other five enums and the docs/ surfaces that gate never scanned):
# the mcpserver_* metrics carry six closed label enums -
#
#   error_kind   pkg/metrics/metrics.go    ErrorKind        (7 values)
#   status_class pkg/metrics/metrics.go    AIStatusClass    (5 values)
#   kind         pkg/metrics/metrics.go    ProtocolErrorKind (4 values)
#   domain       pkg/metrics/metrics.go    ExecFanoutDomain (2 values)
#   drift_type   pkg/gitops/drift.go       DriftType        (3 values)
#   action       pkg/gitops/sync.go        SyncAction       (5 values)
#
# - and their values are quoted as literals in five prose/selector
# surfaces: the alert rules' exprs and comments
# (docs/alerts/mcpserver-rules.yaml), the alerts catalog
# (docs/alerts/README.md), the SLO reference (docs/slo.md), the
# dashboards catalog (docs/dashboards/README.md), and the runbooks. A
# literal that names a value the enum no longer defines is a dead
# selector: MCPServerGitOpsDriftCheckErrors' expr
# increase(...{drift_type="error"}[15m]) matches zero series the day
# DriftTypeError is renamed, every runbook curl grep returns nothing,
# and nothing in CI reddens - exactly the silent-dead-alert shape
# scrape-down-job-drift.test.sh (#1420) filed for the job label, one
# label family over. The existing gates each bind a different pair:
# TestAlertRulesReferenceRegisteredMetrics binds expr metric NAMES to
# metrics.go; alert-expr-runbook-coverage-drift binds expr metric names
# to linked sections and catalog rows; metrics-inventory-doc-drift binds
# metric names to the runbook inventory and slo.md enumeration;
# error-kind-runbook-drift binds the error_kind enum to the ladder, the
# inventory row and the runbooks' own literals. No gate reads a label
# VALUE literal - only #1784's, and only for error_kind, and only under
# runbooks/.
#
# The concrete near-miss that motivates the wider scope: the #1848
# landing added status_class="rate_limited" to the new alert's expr, the
# catalog row, the runbook step and the dashboards row in the same PR -
# four hand-copied spellings of one closed-enum value with no gate
# holding any of them to ClassifyAIStatus's const block, the exact
# lockstep-site shape patrol-summary-action-vocab-drift.test.sh
# (#1818) filed for the patrol record's action leg.
#
# Cases:
#   1. every label literal (label="value") in every pinned surface names
#      a value that enum actually defines (the dead-literal direction;
#      a renamed or removed enum value must not linger in any selector
#      or prose example);
#   2. every enum's values are enumerated on the runbook surface that
#      names the enum - the inventory row or per-enum step that says "a
#      closed <label> enum" must list every value, the same contract
#      error-kind-runbook-drift's case 2 carries for error_kind (a
#      naming-without-enumerating row is how k8s_api stayed
#      undocumented through four landings);
#   3. the extraction found every enum and its floor count of values
#      (a source restructure that breaks an extraction fails loudly,
#      never a silent pass - the loud-extraction contract every
#      source-driven gate here carries);
#   4. every enum value that any pinned surface mentions at all is
#      grep-able in the runbook (the responder-coverage direction: a
#      value an alert or catalog names but no runbook section teaches
#      strands the responder one link short of the triage branch -
#      the #1750 class generalized from metrics to label values).
#
# Source-driven, the same shape the other enum gate uses: every enum is
# read from its own const block via the `Ident Type = "value"`
# declaration shape, never from a hand-maintained list, so a value
# added to any of the six enums must carry its runbook enumeration (and
# any selector it appears in) in the same PR or this suite fails CI.
# Pure filesystem reads: no network, no GitHub API, no Go toolchain.
# Auto-discovered by scripts/run_shell_tests.sh (build-test.yml runs it
# on every PR and the daily schedule); no workflow edit.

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
DRIFT_GO="$ROOT/pkg/gitops/drift.go"
SYNC_GO="$ROOT/pkg/gitops/sync.go"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
RULES="$ROOT/docs/alerts/mcpserver-rules.yaml"
ALERTS_README="$ROOT/docs/alerts/README.md"
SLO_MD="$ROOT/docs/slo.md"
DASH_README="$ROOT/docs/dashboards/README.md"

for f in "$METRICS_GO" "$DRIFT_GO" "$SYNC_GO" "$RUNBOOK" "$RULES" "$ALERTS_README" "$SLO_MD" "$DASH_README"; do
  if [ ! -f "$f" ]; then
    echo "metric-label-enum-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "metric-label-enum-drift (label-value literals vs the closed enums that produce them)"
echo ""

# One python walk produces every case's verdict lines: "DEAD:" per
# case-1 failure, "UNENUMERATED:" per case-2 failure, "UNTAUGHT:" per
# case-4 failure, "SUMMARY:" once, and "EXTRACTION:" when case 3's
# floors fail (exiting 1). `|| rc=$?` keeps set -e from killing the
# command substitution (the same shape alert-slo-claim-drift's walk
# carries).
walk_out=""
walk_rc=0
walk_out="$(python3 - "$METRICS_GO" "$DRIFT_GO" "$SYNC_GO" "$RUNBOOK" "$RULES" "$ALERTS_README" "$SLO_MD" "$DASH_README" <<'PY'
import re
import sys

metrics_path, drift_path, sync_path = sys.argv[1], sys.argv[2], sys.argv[3]
runbook_path, rules_path, alerts_readme_path, slo_path, dash_readme_path = (
    sys.argv[4], sys.argv[5], sys.argv[6], sys.argv[7], sys.argv[8],
)

def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()

metrics_src = read(metrics_path)

# --- The six closed enums, each read from its own const block. Every
# block declares values in the `Ident Type = "value"` shape; the regex
# matches the declarations themselves and keeps only the string literal,
# so a prose mention in a comment can never register a value that is
# not actually defined (the same guard error-kind-runbook-drift's
# extraction carries). The per-enum expected minimum is the floor the
# const block has carried since the enum's last widening, so a source
# restructure that shrinks an extraction fails loudly instead of
# silently shrinking the checked set.

def enum_from(src, ident_type):
    # `Ident <type> = "value"` - the ident prefix varies per enum
    # (ErrorKind*, AIStatus*, ProtocolError*, ExecFanout*, DriftType*,
    # SyncAction*), so the pattern anchors on the type token itself and
    # never assumes the ident shares a prefix with it.
    pattern = rf"[A-Za-z][A-Za-z0-9]*\s+{ident_type}\s+=\s+\"([a-z0-9_]+)\""
    return sorted(set(re.findall(pattern, src)))

enums = {
    "error_kind": enum_from(metrics_src, "ErrorKind"),
    "status_class": enum_from(metrics_src, "AIStatusClass"),
    "kind": enum_from(metrics_src, "ProtocolErrorKind"),
    "domain": enum_from(metrics_src, "ExecFanoutDomain"),
}
enums["drift_type"] = enum_from(read(drift_path), "DriftType")
enums["action"] = enum_from(read(sync_path), "SyncAction")

# Case 3's floors: the count each enum has carried since its last
# widening. An extraction returning fewer means the const block moved
# or the declaration shape changed - a broken extraction, which must
# redden here rather than pass vacuously.
floors = {
    "error_kind": 7,   # widened to 7 by #1161/#1570/#1786
    "status_class": 5, # founded at 5 by #1848
    "kind": 4,         # widened to 4 by #1643's unknown_tool
    "domain": 2,       # founded at 2 by #1397
    "drift_type": 3,   # widened to 3 by #1490's error value
    "action": 5,       # founded at 5
}

extraction_failures = 0
for label, values in enums.items():
    if len(values) < floors[label]:
        print(f"EXTRACTION: {label}: extracted only {len(values)} values (floor {floors[label]}) - the const block moved or the declaration shape changed; update this suite's extraction in the same PR")
        extraction_failures += 1
if extraction_failures:
    sys.exit(1)

# --- The pinned surfaces. `label="value"` literals are read from each
# whole file: exprs, YAML comments and prose all count, because a dead
# literal in a comment teaches a responder to grep for a series that
# no longer exists, the same way a dead selector never fires.
surfaces = {
    "alert rules": read(rules_path),
    "alerts README": read(alerts_readme_path),
    "slo.md": read(slo_path),
    "dashboards README": read(dash_readme_path),
    "runbook": read(runbook_path),
}

label_re = re.compile(r"\b(error_kind|status_class|drift_type|action|kind|domain)=\"([a-z0-9_]+)\"")

failures = 0
literals_seen = set()

for surface, text in surfaces.items():
    for m in label_re.finditer(text):
        label, value = m.group(1), m.group(2)
        literals_seen.add((label, value))
        if value not in enums[label]:
            print(f"DEAD: {surface}: {label}=\"{value}\" names no value the {label} enum defines ({'/'.join(enums[label])})")
            failures += 1

if not literals_seen:
    print("EXTRACTION: no label literals found in any pinned surface - the literal extraction is likely broken")
    sys.exit(1)

# --- Case 4: every enum value any surface mentions at all is
# grep-able in the runbook (backticked token or selector literal - the
# two forms the runbook writes). The runbook is the surface a paged
# responder lands on; a value the alert or a catalog names that no
# runbook row teaches strands them one link short of the triage branch.
mentioned = set()
for text in surfaces.values():
    for label, values in enums.items():
        for value in values:
            if f"`{value}`" in text or f"{label}=\"{value}\"" in text:
                mentioned.add((label, value))

runbook_text = surfaces["runbook"]
for label, value in sorted(mentioned):
    if f"`{value}`" not in runbook_text and f"{label}=\"{value}\"" not in runbook_text:
        print(f"UNTAUGHT: {label} value `{value}` is named by a pinned surface but never appears in the runbook")
        failures += 1

# --- Case 2: every enum is fully enumerated on the runbook surface
# that names it. The inventory row / per-enum step that says "a closed
# <label> enum" must carry every value on one line (the slash-joined
# list the rows already use, or a line that backticks every value) -
# the same contract error-kind-runbook-drift's case 2 holds for
# error_kind's row. A row that names an enum without enumerating it is
# the shape that left k8s_api undocumented (#1784's founding instance).
for label, values in enums.items():
    enumerated = False
    for line in runbook_text.splitlines():
        if f"`{values[0]}`" not in line:
            continue
        if all(f"`{v}`" in line for v in values):
            enumerated = True
            break
    if not enumerated:
        # The slash-joined form (no backticks, one string) also counts;
        # the dashboards README uses it.
        if "/".join(values) in runbook_text:
            enumerated = True
    if not enumerated:
        print(f"UNENUMERATED: the runbook never enumerates the full {label} enum ({'/'.join(values)}) on one line; a row that names a closed enum must list every value (the error_kind row's own shape)")
        failures += 1

print(f"SUMMARY: enums={len(enums)} values={sum(len(v) for v in enums.values())} literals={len(literals_seen)} mentioned={len(mentioned)} failures={failures}")
sys.exit(0 if failures == 0 else 1)
PY
)" || walk_rc=$?

# `|| true` guards the no-match exit 1: the walk's EXTRACTION path exits
# before printing a SUMMARY line, and an unguarded grep would kill this
# suite under set -e before the EXTRACTION branch below could report the
# broken extraction (the same guard shape the coverage suite's
# case_line_count carries).
walk_summary="$(printf '%s\n' "$walk_out" | grep '^SUMMARY:' || true)"

# Case 3 (loud extraction): the walk exits 1 with EXTRACTION lines when
# a floor fails; that is a broken-suite failure, distinct from a drift
# failure, and must fail the suite even though no DEAD line exists. The
# grep reads a herestring, never a pipe head: under pipefail a piped
# grep -q is subject to the SIGPIPE race (SC2337, the #1382/#1431 sweep
# class - the same reason error-kind-runbook-drift greps herestrings).
if grep -q '^EXTRACTION:' <<< "$walk_out"; then
  printf '%s\n' "$walk_out" | grep '^EXTRACTION:' | sed 's/^/    /'
  fail "an enum extraction broke" \
    "the const-block extraction returned fewer values than an enum's floor; update this suite's extraction in the same PR that moved the const block"
elif [ "$walk_rc" -eq 0 ] && [ -n "$walk_summary" ] \
  && [ "$(printf '%s\n' "$walk_out" | { grep -c 'DEAD:\|UNENUMERATED:\|UNTAUGHT:' || true; })" -eq 0 ]; then
  pass "every label literal names a real enum value, every enum is enumerated in the runbook, every mentioned value is taught ($walk_summary)"
elif [ "$walk_rc" -eq 0 ]; then
  fail "the walk reported failures but exited 0" \
    "the python walk's exit code and failure output disagree; fix the walk in the same PR"
else
  printf '%s\n' "$walk_out" | grep 'DEAD:\|UNENUMERATED:\|UNTAUGHT:' | sed 's/^/    /'
  fail "label-value drift between the pinned surfaces and the closed enums" \
    "a literal naming no enum value is a dead selector or a dead doc example (rename/remove it in the same PR as the enum change); a row naming a closed enum must enumerate it; a value a surface names must appear in the runbook the responder lands on"
fi

# The walk produced its summary (guards the extraction against a
# restructure silently turning this suite into a permanent pass).
if [ -n "$walk_summary" ]; then
  pass "the walk found the enum set and the literal set ($walk_summary)"
else
  fail "the walk produced no summary line" \
    "the extraction is likely broken; fix it in the same PR (a silent pass here is the permanent-pass failure mode the header warns about)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
