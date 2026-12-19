#!/bin/bash
# scripts/__tests__/alert-expr-runbook-coverage-drift.test.sh
#
# Drift test pinning every alert rule's expr metrics to the runbook section
# its own annotations link to: each mcpserver_* series an alert fires on
# must be greppable in the section a responder lands on when it fires.
#
# The repo's alert-side gates each cover a different half of this coupling:
# TestAlertRulesReferenceRegisteredMetrics / TestEveryCounterHasAlertCoverage
# (pkg/metrics/alert_rules_test.go) bind the exprs to metrics.go; make
# alert-lint's check-runbook-anchors.py binds the runbook links to real
# headings; metrics-inventory-doc-drift.test.sh binds the runbook's metric
# inventory to metrics.go. Nothing binds the expr's metric set to the linked
# section's content, which is the coupling the alert's description promises
# ("Follow <runbook anchor> to isolate..."). Two instances landed that way
# and shipped green through every existing gate:
#
# - MCPServerDiscoveryFailures (kubestellar-mcp#1736) fired on
#   mcpserver_discovery_failures_total while the linked
#   README.md#cluster-discovery-failures section named neither that counter
#   nor the gauge it is read against: the #1736 PR updated the inventory
#   runbook's row, the alerts README's row, the slo.md enumeration and the
#   alert yaml's own description, but the section the alert deep-links to -
#   the one a paged responder actually reads - still enumerated only the
#   kubeconfig/credential/context CLI steps.
# - MCPServerHighToolErrorRate's linked section (step 2) grepped the
#   numerator and the latency histograms but not mcpserver_tool_calls_total,
#   the denominator of the ratio the alert fires on: a responder following
#   the procedure saw the error count with no way to tell a small count over
#   a stalled call volume from a large one over healthy volume - both fire
#   the same 5% threshold.
#
# This suite extracts the mcpserver_* tokens from every alert expr
# (histogram _bucket/_sum/_count suffixes normalized to the base name, the
# same reduction alert_rules_test.go's tokenRE + histogramSuffixes perform),
# resolves every runbooks/<file>.md#<anchor> reference in the alert's
# annotations to its heading and section body, and requires each base metric
# to appear in that body. Mirror direction (a section naming metrics no
# alert fires on) is deliberately out of scope: the inventory runbook
# legitimately names every registered metric regardless of which alert links
# there.
#
# Cases:
#   1. every mcpserver_* base metric in every alert expr is greppable in
#      the runbook section that alert's annotations link to (fails red on
#      both filed instances);
#   2. every alert carries at least one resolvable runbook reference and
#      every reference resolves to a real heading with a non-empty section
#      (guards the extraction against a YAML/anchor restructure silently
#      turning this suite into a permanent pass);
#   3. mcpserver_discovery_failures_total is read against
#      mcpserver_active_clusters in the Cluster Discovery Failures section -
#      the alert's transient-vs-permanent reading needs both series, and a
#      future edit that greps only the counter silently drops half the
#      procedure the alert description states.
#   4. every mcpserver_* base metric in every alert expr is greppable in
#      that alert's own catalog row in docs/alerts/README.md - the README's
#      alert list is the index a responder reads before any firing alert's
#      description, and four of its rows (the file's four oldest alerts)
#      named none of their series while the other 18 carried them
#      (kubestellar-mcp#1752): MCPServerHighToolErrorRate /
#      MCPServerCriticalToolErrorRate (the SLO 1 ratio - a reader could not
#      tell the alert fires on a ratio over call volume at all),
#      MCPServerHighToolLatencyP95 and MCPServerHighAIQueryLatencyP95. A
#      row head naming more than one alert shares its block, so every alert
#      named in the head is checked against the whole block.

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
RUNBOOKS_DIR="$ROOT/runbooks"

if [ ! -f "$RULES" ]; then
  echo "alert-expr-runbook-coverage-drift.test.sh: rules file not found at $RULES" >&2
  exit 2
fi
if [ ! -d "$RUNBOOKS_DIR" ]; then
  echo "alert-expr-runbook-coverage-drift.test.sh: runbooks directory not found at $RUNBOOKS_DIR" >&2
  exit 2
fi

echo ""
echo "alert-expr-runbook-coverage (alert expr metrics vs linked runbook sections)"
echo ""

# Cases 1 and 2 in one walk: the python below prints one line per failure
# prefixed "MISSING:" (case 1) or "UNRESOLVED:" (case 2), and exits 0 only
# when neither class occurred. Every alert must carry a reference (case 2's
# no-reference arm) and every referenced section must exist and be
# non-empty.
coverage_out=""
coverage_rc=0
coverage_out="$(python3 - "$RULES" "$RUNBOOKS_DIR" <<'PY'
import os
import re
import sys

import yaml

rules_path, runbooks_dir = sys.argv[1], sys.argv[2]

with open(rules_path) as f:
    rules = yaml.safe_load(f)

# The same reductions pkg/metrics/alert_rules_test.go applies: mcpserver_*
# tokens, histogram suffixes stripped to the base name, the bare prefix
# ignored. An mcpserver_ token in an expr that is not a metric name does not
# exist - the expr only names series.
token_re = re.compile(r"\bmcpserver_[a-zA-Z0-9_]*\b")
histogram_suffixes = ("_bucket", "_sum", "_count")

ref_re = re.compile(r"runbooks/([A-Za-z0-9._/-]+\.md)#([A-Za-z0-9-]+)")

# GitHub's heading slugifier, the same approximation
# scripts/check-runbook-anchors.py carries (lower-case, drop punctuation,
# whitespace to hyphens, collapse repeats).
def slugify(text):
    text = text.strip().lower()
    text = re.sub(r"[^\w\s-]", "", text)
    text = re.sub(r"\s+", "-", text)
    return re.sub(r"-+", "-", text).strip("-")

def section_of(md_lines, heading_line_index, level):
    body = []
    for line in md_lines[heading_line_index + 1:]:
        m = re.match(r"^(#{1,6})\s", line)
        if m and len(m.group(1)) <= level:
            break
        body.append(line)
    return "\n".join(body)

def resolve_section(md, anchor):
    lines = md.split("\n")
    in_fence = False
    headings = []  # (line_index, level, text)
    for i, line in enumerate(lines):
        stripped = line.rstrip("\n")
        if stripped.lstrip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = re.match(r"^(#{1,6})\s+(.+?)\s*#*\s*$", stripped)
        if m:
            headings.append((i, len(m.group(1)), m.group(2)))
    for i, level, text in headings:
        if slugify(text) == anchor:
            return section_of(lines, i, level)
    return None

failures = 0
alerts_seen = 0
refs_seen = 0
for group in rules.get("spec", {}).get("groups", []):
    for rule in group.get("rules", []):
        if "alert" not in rule:
            continue
        alerts_seen += 1
        alert = rule["alert"]

        expr_metrics = set()
        for tok in token_re.findall(str(rule.get("expr", ""))):
            base = tok
            for suf in histogram_suffixes:
                if base.endswith(suf):
                    base = base[: -len(suf)]
            if base and base != "mcpserver_":
                expr_metrics.add(base)

        refs = ref_re.findall(str(rule.get("annotations", {})))
        if not refs:
            print(f"UNRESOLVED: {alert}: annotations carry no runbooks/<file>.md#<anchor> reference")
            failures += 1
            continue

        for fname, anchor in refs:
            refs_seen += 1
            path = os.path.join(runbooks_dir, fname)
            if not os.path.isfile(path):
                print(f"UNRESOLVED: {alert}: runbook file not found: {fname}")
                failures += 1
                continue
            with open(path) as fh:
                md = fh.read()
            section = resolve_section(md, anchor)
            if section is None or not section.strip():
                print(f"UNRESOLVED: {alert}: anchor {fname}#{anchor} has no heading/section")
                failures += 1
                continue
            for metric in sorted(expr_metrics):
                if metric not in section:
                    print(f"MISSING: {alert} fires on {metric} but {fname}#{anchor} never mentions it")
                    failures += 1

if alerts_seen == 0:
    print("UNRESOLVED: no alert rules found - YAML parsing is likely broken")
    failures += 1

print(f"SUMMARY: alerts={alerts_seen} refs={refs_seen} failures={failures}")
sys.exit(0 if failures == 0 else 1)
PY
)" || coverage_rc=$?

# grep -c exits 1 on zero matches, which set -e would read as a test
# failure; command substitution swallows it under pipefail only when the
# pipeline is the whole substitution, so guard explicitly (the repo's own
# SC2317/SC2337 sweep shape).
case_line_count="$(printf '%s\n' "$coverage_out" | { grep -c 'MISSING:\|UNRESOLVED:' || true; })"
if [ "$coverage_rc" -eq 0 ] && [ "$case_line_count" -eq 0 ]; then
  pass "every alert's expr metrics are greppable in the runbook sections its annotations link to"
elif [ "$coverage_rc" -eq 0 ]; then
  fail "coverage walk reported failures but exited 0" \
    "the python walk's exit code and failure output disagree; fix the walk in the same PR"
else
  printf '%s\n' "$coverage_out" | grep 'MISSING:\|UNRESOLVED:' | sed 's/^/    /'
  fail "alert expr metrics missing from their linked runbook sections" \
    "each alert's description tells the responder to follow the linked section; the section must name every series the alert fires on - add the metric to the linked section in the same PR that adds it to the expr"
fi

# Case 2's structural half rides the same walk's SUMMARY line: a restructure
# that stops finding alerts or references must redden, not pass silently.
summary_line="$(printf '%s\n' "$coverage_out" | grep '^SUMMARY:')"
if [ -n "$summary_line" ]; then
  pass "extraction found the alert set and resolved every runbook reference ($summary_line)"
else
  fail "coverage walk produced no summary line" \
    "the python walk is likely broken; fix it in the same PR (a silent pass here is the permanent-pass failure mode the header warns about)"
fi

# Case 3: the discovery-failure alert's reading needs both series. The
# Cluster Discovery Failures section must grep the counter it fires on and
# the gauge the transient-vs-permanent reading is made against - one without
# the other leaves the responder half the procedure the alert description
# states ("read this against the active-clusters gauge").
readme_discovery_section="$(sed -n '/^## Cluster Discovery Failures$/,/^## /p' "$RUNBOOKS_DIR/mcp-server-operations/README.md" | sed '$d')"
if grep -q 'mcpserver_discovery_failures_total' <<< "$readme_discovery_section" \
  && grep -q 'mcpserver_active_clusters' <<< "$readme_discovery_section"; then
  pass "the Cluster Discovery Failures section reads mcpserver_discovery_failures_total against mcpserver_active_clusters"
else
  fail "the Cluster Discovery Failures section no longer carries both the counter and the gauge" \
    "MCPServerDiscoveryFailures' description reads the counter against the gauge; the linked procedure needs both series to tell the transient case from the permanent one"
fi

# Case 4 (kubestellar-mcp#1752): every alert's expr metrics must also be
# greppable in that alert's own catalog row in docs/alerts/README.md. The
# README's top-level alert bullets are the catalog index; a row head names
# one alert (or several, "- `A` / `B` — ..."), and the block runs to the
# next top-level bullet. The walk reuses the same rules file and the same
# histogram-suffix reduction as the coverage walk above, and exits non-zero
# naming each alert whose row omits a series it fires on. The no-row arm is
# also a failure: an alert with no catalog row at all is the loudest form
# of the same drift (and guards the extraction against a README restructure
# silently turning this case into a permanent pass).
ALERTS_README="$ROOT/docs/alerts/README.md"
if [ ! -f "$ALERTS_README" ]; then
  echo "alert-expr-runbook-coverage-drift.test.sh: alerts README not found at $ALERTS_README" >&2
  exit 2
fi

catalog_out=""
catalog_rc=0
catalog_out="$(python3 - "$RULES" "$ALERTS_README" <<'PY'
import re
import sys

import yaml

rules_path, readme_path = sys.argv[1], sys.argv[2]

with open(rules_path) as f:
    rules = yaml.safe_load(f)
with open(readme_path) as f:
    readme = f.read()

token_re = re.compile(r"\bmcpserver_[a-zA-Z0-9_]*\b")
histogram_suffixes = ("_bucket", "_sum", "_count")

# Top-level alert bullets only: an indented continuation line belongs to the
# row above it, so "^- " (column zero) bounds each row block. The row head
# is the first line up to the em/en dash; every backticked identifier in it
# is an alert name the block documents.
rows = []
for m in re.finditer(r"^- (.*?)(?=^- |\Z)", readme, re.M | re.S):
    block = m.group(0)
    head = re.split(r"[—–]", block.split("\n")[0])[0]
    names = re.findall(r"`([A-Za-z][A-Za-z0-9]*)`", head)
    if names:
        rows.append((names, block))

failures = 0
alerts_seen = 0
rows_seen = 0
for group in rules.get("spec", {}).get("groups", []):
    for rule in group.get("rules", []):
        if "alert" not in rule:
            continue
        alerts_seen += 1
        alert = rule["alert"]

        expr_metrics = set()
        for tok in token_re.findall(str(rule.get("expr", ""))):
            base = tok
            for suf in histogram_suffixes:
                if base.endswith(suf):
                    base = base[: -len(suf)]
            if base and base != "mcpserver_":
                expr_metrics.add(base)

        matching = [block for names, block in rows if alert in names]
        if not matching:
            print(f"NO-ROW: {alert}: no catalog row in docs/alerts/README.md names this alert")
            failures += 1
            continue
        rows_seen += 1
        for metric in sorted(expr_metrics):
            if metric not in matching[0]:
                print(f"ROW-MISSING: {alert}: fires on {metric} but its catalog row never mentions it")
                failures += 1

if alerts_seen == 0:
    print("NO-ROW: no alert rules found - YAML parsing is likely broken")
    failures += 1
if rows_seen == 0:
    print("NO-ROW: no alert catalog rows found in docs/alerts/README.md - the README restructure likely broke the extraction")
    failures += 1

print(f"SUMMARY: alerts={alerts_seen} rows={rows_seen} failures={failures}")
sys.exit(0 if failures == 0 else 1)
PY
)" || catalog_rc=$?

catalog_case_line_count="$(printf '%s\n' "$catalog_out" | { grep -c 'NO-ROW:\|ROW-MISSING:' || true; })"
catalog_summary_line="$(printf '%s\n' "$catalog_out" | grep '^SUMMARY:')"
if [ "$catalog_rc" -eq 0 ] && [ -n "$catalog_summary_line" ] && [ "$catalog_case_line_count" -eq 0 ]; then
  pass "every alert's expr metrics are greppable in its docs/alerts/README.md catalog row ($catalog_summary_line)"
elif [ "$catalog_rc" -eq 0 ]; then
  fail "catalog walk reported failures but exited 0" \
    "the python walk's exit code and failure output disagree; fix the walk in the same PR"
else
  printf '%s\n' "$catalog_out" | grep 'NO-ROW:\|ROW-MISSING:' | sed 's/^/    /'
  fail "alert expr metrics missing from their docs/alerts/README.md catalog rows" \
    "the README catalog is the index a responder reads before any firing alert's description; each row must name every series its alert fires on - add the metric to the row in the same PR that adds it to the expr"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
