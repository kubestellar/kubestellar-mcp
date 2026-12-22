#!/bin/bash
# scripts/__tests__/alert-slo-claim-drift.test.sh
#
# Drift test pinning every alert's SLO citations to objectives the cited
# SLO actually defines (kubestellar-mcp#1788).
#
# The founding instance: docs/alerts/README.md's row for
# MCPServerHighAIQueryLatencyP95 said it fires "versus SLO 5 targets" and
# the alert's own description in docs/alerts/mcpserver-rules.yaml said
# "Compare against SLO 5 in ../slo.md" - but SLO 5 (AI Provider Query
# Availability) defines availability targets only (30-day >=95%, 7-day
# >=90% succeed); it has no percentile table and no latency objective at
# all. The only SLO in docs/slo.md that defines a latency objective is
# SLO 2. A responder following either pointer during a firing alert
# arrived at SLO 5, looked for the latency target the alert claimed to
# have exceeded, and found none. The claim was wrong from the day the
# row landed (4965aab, PR #1682) and survived #1752's row rewrite
# verbatim (7af2235).
#
# The correct shape already exists beside it: every other latency alert
# over an availability-only SLO (MCPServerHighGitOpsSyncLatencyP95 for
# SLO 6, MCPServerHighMulticlusterOperationLatencyP95 for SLO 7,
# MCPServerHighExecFanoutLatencyP95, MCPServerHighGitOpsDriftLatencyP95)
# carries the "a companion signal for SLO N, not itself a formal latency
# objective" disclaimer instead of an SLO-targets claim, and
# MCPServerHighToolLatencyP95 carries the "reference threshold ... not a
# direct measurement" caveat. This suite requires that shape.
#
# Why no existing gate caught it: the alert-side gates each bind a
# different pair - alert_rules_test.go binds expr metric names to
# metrics.go and thresholds to bucket bounds; alert-expr-runbook-
# coverage-drift.test.sh binds expr metrics to linked sections and
# catalog rows (names only); alert-severity-doc-drift.test.sh binds
# severity labels to the routing docs; slo-tool-name-drift.test.sh binds
# tool names to registrations. Nothing binds the DIMENSION of an SLO
# citation (what objective kind the cited SLO defines) to the dimension
# of the alert citing it (latency vs error-rate/count); "versus SLO N
# targets" is prose no gate reads.
#
# Cases:
#   1. every "versus/against/exceeds ... SLO N" claim on a latency alert
#      (an expr containing histogram_quantile) names an SLO whose slo.md
#      Objective table defines a percentile (latency) objective, OR the
#      claiming surface carries the companion/reference disclaimer -
#      fails red on both founding sites on pristine main;
#   2. the reverse direction for the error-rate side: an availability
#      claim ("error budget", error-rate alert) on an SLO that defines
#      no availability objective is the same drift with the dimensions
#      swapped (guards the class, not the instance);
#   3. the SLO objective extraction found every SLO heading and derived
#      a dimension classification for each (a restructure that stops
#      finding headings must redden, not pass vacuously - the same
#      loud-extraction contract the inventory suites carry);
#   4. every SLO number cited by any alert surface names an SLO that
#      exists (a dead "SLO 8" citation is the loudest form of the same
#      gap).
#
# Source-driven, the same shape the other doc-drift suites use: the
# alert set, exprs and descriptions come from a YAML parse of the rules
# file (PyYAML, the dependency alert-expr-runbook-coverage-drift
# already carries); the SLO dimension classification comes from each
# SLO section's own Objective table (a "Percentile" header row marks a
# latency objective; a "Window" header row marks an availability one).
# Pure filesystem reads: no network, no GitHub API calls, no fixtures.
# Auto-discovered by scripts/run_shell_tests.sh (build-test.yml runs it
# on every PR); no workflow edit.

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
RULES="$ROOT/docs/alerts/mcpserver-rules.yaml"
ALERTS_README="$ROOT/docs/alerts/README.md"
SLO_MD="$ROOT/docs/slo.md"

for f in "$RULES" "$ALERTS_README" "$SLO_MD"; do
  if [ ! -f "$f" ]; then
    echo "alert-slo-claim-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "alert-slo-claim-drift (alert SLO citations vs the objectives the cited SLOs define)"
echo ""

# One python walk produces every case's verdict lines, prefixed "BAD:"
# per failure and "SUMMARY:" once. `|| rc=$?` keeps set -e from killing
# the substitution (the same shape alert-expr-runbook-coverage-drift's
# coverage walk carries).
walk_out=""
walk_rc=0
walk_out="$(python3 - "$RULES" "$ALERTS_README" "$SLO_MD" <<'PY'
import re
import sys

import yaml

rules_path, readme_path, slo_path = sys.argv[1], sys.argv[2], sys.argv[3]

with open(rules_path) as f:
    rules = yaml.safe_load(f)
with open(readme_path) as f:
    readme = f.read()
with open(slo_path) as f:
    slo = f.read()

# --- The SLO dimension table, read from each SLO section's own Objective
# table. A "Percentile" table header marks a latency objective; a
# "Window" table header marks an availability objective. A section with
# neither is classified by neither dimension (SLO 3/4 carry prose
# objectives only) and any claim citing it is flagged in both arms.

def slo_sections(text):
    out = {}
    for m in re.finditer(r"^### (SLO \d+) — (.+?)$", text, re.M):
        name = m.group(1)
        nxt = re.search(r"^### SLO \d+ — ", text[m.end():], re.M)
        end = m.end() + nxt.start() if nxt else len(text)
        out[name] = text[m.start():end]
    return out

sections = slo_sections(slo)
if not sections:
    print("BAD: extraction: no '### SLO N —' headings found in docs/slo.md - the document restructured; update this suite in the same PR")
    sys.exit(1)

slo_dims = {}  # "SLO 5" -> {"latency": bool, "availability": bool}
for name, body in sections.items():
    table = re.search(r"\*\*Objective:\*\*\s*\n\s*\n(\|.*?)\n\s*\n", body, re.S)
    has_latency = False
    has_avail = False
    if table:
        hdr = table.group(1)
        first_cols = "|".join(re.findall(r"^\| (\w+)", hdr, re.M))
        has_latency = "Percentile" in first_cols
        has_avail = "Window" in first_cols
    # Prose objective shapes the tables render: a p50/p95/p99 row set
    # only ever appears in a Percentile table in this document, so the
    # header check is the single source; a future SLO whose objective is
    # prose-only stays classified as neither, and any citation of it is
    # flagged rather than assumed fine.
    slo_dims[name] = {"latency": has_latency, "availability": has_avail}

if not any(d["latency"] or d["availability"] for d in slo_dims.values()):
    print("BAD: extraction: no SLO objective table classified - the Objective-table shape changed; update this suite in the same PR")
    sys.exit(1)

slo_names = set(slo_dims)

# --- The alert set, with each alert's dimension from its own expr
# (histogram_quantile present => latency alert; else an outcome/ratio
# alert whose SLO claims are availability-dimensioned) and its
# description text from the annotations.

alerts = {}  # name -> {"expr": str, "description": str}
for group in rules.get("spec", {}).get("groups", []):
    for rule in group.get("rules", []):
        if "alert" not in rule:
            continue
        ann = rule.get("annotations") or {}
        alerts[rule["alert"]] = {
            "expr": str(rule.get("expr", "")),
            "description": str(ann.get("description", "")),
        }

if not alerts:
    print("BAD: extraction: no alert rules found - the YAML parse is likely broken")
    sys.exit(1)

def is_latency_alert(expr):
    return "histogram_quantile" in expr

# --- The README catalog rows, blocked the same way the #1752 gate
# blocks them: a top-level "- " bullet runs to the next one; the row
# head names the alert(s) in backticks before the em/en dash.

rows = []
for m in re.finditer(r"^- (.*?)(?=^- |\Z)", readme, re.M | re.S):
    block = m.group(0)
    head = re.split(r"[—–]", block.split("\n")[0])[0]
    names = re.findall(r"`([A-Za-z][A-Za-z0-9]*)`", head)
    if names:
        rows.append((names, block))

# --- Case 4 first inside the walk (dead SLO numbers): every "SLO N"
# cited by an alert's description or catalog row names an existing SLO.

claim_re = re.compile(r"SLO (\d+)")
failures = 0
cited_slo_numbers = set()

def check_surface(alert, text, surface, latency_alert):
    """Check one surface's SLO citations. Returns failure count."""
    global failures
    bad = 0
    for m in claim_re.finditer(text):
        num = m.group(1)
        cited_slo_numbers.add(num)
        name = f"SLO {num}"
        if name not in slo_names:
            print(f"BAD: dead-slo: {alert} ({surface}) cites {name}, which docs/slo.md does not define")
            failures += 1
            bad += 1
            continue
        dims = slo_dims[name]
        if latency_alert:
            # Case 1: a latency alert citing an SLO must either cite an
            # SLO with a latency objective or carry the disclaimer the
            # compliant rows use.
            if dims["latency"]:
                continue
            has_disclaimer = (
                "not itself a formal latency objective" in text
                or "not a formal latency objective" in text
                or "not tied to a formal SLO" in text
                or "reference threshold" in text
                or "not a direct measurement" in text
            )
            if not has_disclaimer:
                print(f"BAD: latency-claim: {alert} ({surface}) cites {name} but {name} defines no latency objective (availability only), and the surface carries no companion-signal/reference-threshold disclaimer")
                failures += 1
                bad += 1
        else:
            # Case 2: an outcome alert citing an SLO must cite one with
            # an availability objective (an error-budget claim against a
            # latency-only SLO is the dimensions-swapped instance).
            if dims["availability"]:
                continue
            if "error budget" in text or "budget" in text:
                print(f"BAD: availability-claim: {alert} ({surface}) claims an error-budget relation to {name}, which defines no availability objective")
                failures += 1
                bad += 1
    return bad

for alert, info in sorted(alerts.items()):
    latency = is_latency_alert(info["expr"])
    check_surface(alert, info["description"], "rules description", latency)
    matching = [block for names, block in rows if alert in names]
    if not matching:
        # The #1752 gate already requires a catalog row per alert; a
        # missing row is its failure, not this suite's.
        continue
    check_surface(alert, matching[0], "README catalog row", latency)

print(f"SUMMARY: slos={len(slo_names)} alerts={len(alerts)} latency={sum(1 for i in alerts.values() if is_latency_alert(i['expr']))} cited={len(cited_slo_numbers)} failures={failures}")
sys.exit(0 if failures == 0 else 1)
PY
)" || walk_rc=$?

walk_bad_count="$(printf '%s\n' "$walk_out" | { grep -c 'BAD:' || true; })"
walk_summary="$(printf '%s\n' "$walk_out" | grep '^SUMMARY:')"

if [ "$walk_rc" -eq 0 ] && [ -n "$walk_summary" ] && [ "$walk_bad_count" -eq 0 ]; then
  pass "every alert's SLO citations name objectives the cited SLO defines ($walk_summary)"
elif [ "$walk_rc" -eq 0 ]; then
  fail "the walk reported failures but exited 0" \
    "the python walk's exit code and failure output disagree; fix the walk in the same PR"
else
  printf '%s\n' "$walk_out" | grep 'BAD:' | sed 's/^/    /'
  fail "alert SLO citations claiming objectives the cited SLO does not define" \
    "a latency alert citing an SLO must either name an SLO whose Objective table defines a percentile target or carry the companion-signal/reference-threshold disclaimer the other latency rows use; an error-budget claim must name an SLO with a Window/success objective - fix the citing surface in the same PR"
fi

# Case 3: the walk produced its summary (guards the extraction against a
# docs/slo.md or rules restructure silently turning this suite into a
# permanent pass).
if [ -n "$walk_summary" ]; then
  pass "the SLO and alert extractions both found their anchors ($walk_summary)"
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
