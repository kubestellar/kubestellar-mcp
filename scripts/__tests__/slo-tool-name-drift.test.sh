#!/bin/bash
# scripts/__tests__/slo-tool-name-drift.test.sh
#
# Drift test pinning the tool names the SLO docs cite to the registered
# MCP surface (kubestellar-mcp#1780).
#
# The founding instance: docs/slo.md's SLO 4 defined its SLI as
# "Proportion of `check_cluster_health` tool calls that correctly
# reflect the actual cluster state" and docs/severity-levels.md's P1
# row carried the same `check_cluster_health` (SLO 4) criterion - but
# no such tool has ever been registered. The registered tool is
# `get_cluster_health` (pkg/mcp/server/cluster/register.go); git log
# -S '"check_cluster_health"' -- pkg/ is empty across the whole
# history. Both doc sites named the tool wrong from the day they
# landed (70a9e6c 2026-09-02 for slo.md, 07bc94c 2026-09-13 for
# severity-levels.md), and the operational consequence is not
# cosmetic: SLO 4 is the P1 escalation criterion for wrong
# cluster-health answers, and a responder triaging that P1 by the
# name in their escalation doc finds nothing in
# mcpserver_tool_calls_total{tool="..."}, in a session log, or in a
# client's tool list, because every one of those surfaces carries
# get_cluster_health. The SLI as written was also unmeasurable - a
# proportion over calls to a tool that is never called is vacuous.
#
# Why no existing gate caught it: scripts/check_docs_tool_coverage.py
# (#1400 Option A) pins the documented tool inventories in README.md
# and docs/index.md - only those two files. docs/slo.md and
# docs/severity-levels.md name tools in SLO definitions and P-row
# criteria, a surface no gate bound. The severity-label suite
# (alert-severity-doc-drift.test.sh, #1760) pins alert names in
# severity-levels.md to the rules file; tool names in the same table
# are outside its domain. metrics-inventory-doc-drift.test.sh pins
# metric names, not tool names.
#
# Cases:
#   1. every tool-shaped backticked token in docs/slo.md and
#      docs/severity-levels.md names a registered MCP tool, or is a
#      member of the docs' small closed non-tool vocabulary (metrics
#      mcpserver_*, metric labels like error_kind, workflow triggers,
#      PromQL/YAML keywords) - fails red on the founding instance's
#      two sites;
#   2. the registered-tool set was actually derived from the
#      registration sources (a usage-extraction failure fails loudly,
#      never a silent pass - the same contract every source-driven
#      gate here carries);
#   3. the SLO 4 SLI sentence names get_cluster_health, the tool the
#      integration suite actually exercises (the founding instance
#      pinned in place so a future rewrite back to a guessed name
#      cannot ship green);
#   4. the severity-levels P1 row names get_cluster_health for the
#      SLO 4 criterion (the second founding site, same pin);
#   5. the extraction found the SLO 4 heading and the P1 row (guards
#      against a docs restructure silently turning this suite into a
#      permanent pass).
#
# Source-driven, the same shape check_docs_tool_coverage.py uses: the
# registered set is read from the Go registration sites (the ops
# test map + the registrar files), never from a hand-maintained list,
# so a future tool added or renamed in the same PR as an SLO-doc edit
# stays checkable. Pure filesystem reads: no network, no GitHub API
# calls, no Go toolchain. Auto-discovered by scripts/
# run_shell_tests.sh (build-test.yml runs it on every PR and the
# daily 06:00 UTC schedule); no workflow edit.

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
SLO_MD="$ROOT/docs/slo.md"
SEVERITY_MD="$ROOT/docs/severity-levels.md"
OPS_TEST_MAP="$ROOT/pkg/mcp/server/tools_registry_validation_test.go"

# The ops registrar files, the same explicit list
# check_docs_tool_coverage.py pins (kept explicit rather than globbed
# so a registrar moving is a usage error, not a silently shrunk tool
# set - the exact drift this gate exists to catch).
OPS_REGISTRARS="
pkg/mcp/server/cluster/register.go
pkg/mcp/server/diagnostics/register.go
pkg/mcp/server/drift/register.go
pkg/mcp/server/policy/register.go
pkg/mcp/server/rbac/register.go
pkg/mcp/server/workloads/register.go
"
DEPLOY_REGISTRARS="
pkg/mcp/tools/upgrades/register.go
pkg/deploy/mcp/app/register.go
pkg/deploy/mcp/deploy/register.go
pkg/deploy/mcp/gitops/register.go
pkg/deploy/mcp/helm/register.go
pkg/deploy/mcp/kubectl/register.go
pkg/deploy/mcp/labels/register.go
pkg/deploy/mcp/kustomize/kustomize.go
"

for f in "$SLO_MD" "$SEVERITY_MD" "$OPS_TEST_MAP"; do
  if [ ! -f "$f" ]; then
    echo "slo-tool-name-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done
for f in $OPS_REGISTRARS $DEPLOY_REGISTRARS; do
  if [ ! -f "$ROOT/$f" ]; then
    echo "slo-tool-name-drift.test.sh: registration source not found: $ROOT/$f" >&2
    exit 2
  fi
done

echo ""
echo "slo-tool-name-drift (SLO/severity doc tool names vs the registered MCP surface)"
echo ""

# The registered tool set, read straight from the registration sites.
# The ops half is the expectedToolsByRegistry map (its value braces
# hold the tool list), cross-checked against the ops registrars'
# Name: literals the same way check_docs_tool_coverage.py does; the
# upgrades/deploy half is the registrars' Name: literals directly.
# Python does the brace walk; grep-only cannot parse the map body.
registered_tools="$(python3 - "$ROOT" <<'PY'
import re
import sys

root = sys.argv[1]

ops_registrar_files = [
    "pkg/mcp/server/cluster/register.go",
    "pkg/mcp/server/diagnostics/register.go",
    "pkg/mcp/server/drift/register.go",
    "pkg/mcp/server/policy/register.go",
    "pkg/mcp/server/rbac/register.go",
    "pkg/mcp/server/workloads/register.go",
]
deploy_registrar_files = [
    "pkg/mcp/tools/upgrades/register.go",
    "pkg/deploy/mcp/app/register.go",
    "pkg/deploy/mcp/deploy/register.go",
    "pkg/deploy/mcp/gitops/register.go",
    "pkg/deploy/mcp/helm/register.go",
    "pkg/deploy/mcp/kubectl/register.go",
    "pkg/deploy/mcp/labels/register.go",
    "pkg/deploy/mcp/kustomize/kustomize.go",
]

name_lit_re = re.compile(r'Name:\s*"([a-z][a-z0-9_]*)"')

ops_from_registrars = set()
for rel in ops_registrar_files:
    with open(f"{root}/{rel}", encoding="utf-8") as fh:
        ops_from_registrars |= set(name_lit_re.findall(fh.read()))

# The test map's value braces {"a", "b"} hold the tool names; the
# outer map braces are excluded by the [^{}] value pattern, and the
# domain keys ("cluster":) never appear inside a value brace.
body = open(f"{root}/pkg/mcp/server/tools_registry_validation_test.go", encoding="utf-8").read()
start = body.find("expectedToolsByRegistry")
if start == -1:
    sys.stderr.write("expectedToolsByRegistry not found\n")
    sys.exit(2)
open_brace = body.find("{", start)
depth = 0
end = -1
for i in range(open_brace, len(body)):
    if body[i] == "{":
        depth += 1
    elif body[i] == "}":
        depth -= 1
        if depth == 0:
            end = i
            break
if end == -1:
    sys.stderr.write("unbalanced braces in expectedToolsByRegistry\n")
    sys.exit(2)
inner = body[open_brace:end]
ops_from_map = set()
for value_body in re.findall(r"\{([^{}]*)\}", inner):
    ops_from_map |= set(re.findall(r'"([a-z][a-z0-9_]*)"', value_body))

# Cross-check the two ops derivations against each other (the same
# equality check_docs_tool_coverage.py enforces): a disagreement is a
# usage error, not a doc finding - the gate must never pin a stale
# list.
if ops_from_map != ops_from_registrars:
    sys.stderr.write(
        "ops test map and ops registrars disagree: "
        f"only in map: {sorted(ops_from_map - ops_from_registrars)}; "
        f"only in registrars: {sorted(ops_from_registrars - ops_from_map)}\n"
    )
    sys.exit(2)

registered = set(ops_from_registrars)
for rel in deploy_registrar_files:
    with open(f"{root}/{rel}", encoding="utf-8") as fh:
        registered |= set(name_lit_re.findall(fh.read()))

if not registered:
    sys.stderr.write("no tool names derived from registration sources\n")
    sys.exit(2)

for name in sorted(registered):
    print(name)
PY
)" || { echo "slo-tool-name-drift.test.sh: registered-tool derivation failed" >&2; exit 2; }

if [ -z "$registered_tools" ]; then
  echo "slo-tool-name-drift.test.sh: empty registered-tool set - extraction is likely broken" >&2
  exit 2
fi
registered_count="$(wc -l <<< "$registered_tools")"

# Case 2: the derivation found a non-trivial set (the structural
# guard; an empty or tiny set means the extraction broke, and every
# other case would then pass vacuously).
if [ "$registered_count" -ge 20 ]; then
  pass "registered-tool set derived from the registration sources ($registered_count tools)"
else
  fail "registered-tool set derived from the registration sources ($registered_count tools)" \
    "the derivation returned fewer than 20 tools; the registration sources or the map walker changed - update this suite in the same PR"
fi

# The docs' closed non-tool vocabulary: backticked snake_case tokens
# that appear beside tool names in the SLO docs but name something
# else (a metric, a metric label value, a workflow trigger, a
# PromQL/YAML keyword). Kept explicit and closed, mirroring
# ErrorKind/ProtocolErrorKind: a new non-tool token needs a line here
# in the same PR, and a token that becomes a registered tool must be
# REMOVED from here (case 1's stale-vocabulary arm below enforces
# that direction).
non_tool_vocabulary="auth_forbidden error_kind invalid_params parse_error scrape_configs unknown_method unknown_tool workflow_dispatch"

# Case 1: every tool-shaped token in the two SLO docs is either a
# registered tool or a member of the non-tool vocabulary. Tool-shaped
# = backticked, starts lowercase, contains an underscore, no dots or
# slashes (metric names carry the mcpserver_ prefix and are matched by
# the metrics inventory gate, not this one; label values like
# kubestellar-ops contain a dash). Fenced code blocks are stripped
# first so a PromQL example cannot satisfy or violate the check.
unregistered_tokens=""
for doc in "$SLO_MD" "$SEVERITY_MD"; do
  doc_tokens="$(python3 - "$doc" <<'PY'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
text = re.sub(r"```.*?```", "", text, flags=re.S)
for tok in sorted(set(re.findall(r"`([a-z][a-z0-9]*(?:_[a-z0-9]+)+)`", text))):
    if "." in tok or "/" in tok or "-" in tok or tok.startswith("mcpserver_"):
        continue
    print(tok)
PY
)"
  while IFS= read -r tok; do
    [ -n "$tok" ] || continue
    if grep -qxF "$tok" <<< "$registered_tools"; then
      continue
    fi
    if grep -qw "$tok" <<< "$non_tool_vocabulary"; then
      continue
    fi
    unregistered_tokens="$unregistered_tokens $doc:$tok"
  done <<< "$doc_tokens"
done

if [ -z "$unregistered_tokens" ]; then
  pass "every tool-shaped token in docs/slo.md and docs/severity-levels.md names a registered tool or a closed non-tool term"
else
  fail "tool-shaped tokens naming unregistered tools:$unregistered_tokens" \
    "docs/slo.md and docs/severity-levels.md name MCP tools in SLO definitions and P-row criteria; a name that matches no registered tool makes the SLI unmeasurable and the escalation criterion untriageable (kubestellar-mcp#1780) - fix the name to the registered one, or add the term to non_tool_vocabulary in this suite if it is not a tool"
fi

# Case 1's mirror direction: a vocabulary entry that names a
# registered tool is stale (the vocabulary exists to exempt non-tools;
# a tool listed there escapes case 1's check by exemption).
stale_vocab=""
for tok in $non_tool_vocabulary; do
  if grep -qxF "$tok" <<< "$registered_tools"; then
    stale_vocab="$stale_vocab $tok"
  fi
done
if [ -z "$stale_vocab" ]; then
  pass "no non-tool vocabulary entry names a registered tool"
else
  fail "non-tool vocabulary entries that are registered tools:$stale_vocab" \
    "a registered tool exempted by the vocabulary escapes the coverage walk; remove it from non_tool_vocabulary in this suite in the same PR"
fi

# Case 3: the SLO 4 SLI sentence names the registered tool the
# integration suite exercises (test/integration/cluster_test.go,
# "get_cluster_health reports the current context as healthy").
BT='`'  # a literal backtick, kept out of the grep patterns (SC2006/SC2016)
if grep -q "Proportion of ${BT}get_cluster_health${BT} tool calls" "$SLO_MD"; then
  pass "SLO 4's SLI names get_cluster_health (the registered tool)"
else
  fail "SLO 4's SLI does not name get_cluster_health" \
    "the founding instance (kubestellar-mcp#1780): the SLI named check_cluster_health, a tool never registered; keep the registered name so the SLI is measurable and the P1 criterion triageable"
fi

# Case 4: the severity-levels P1 row's SLO 4 criterion names the same
# registered tool.
if grep -q "${BT}get_cluster_health${BT} (SLO 4) is giving materially wrong results" "$SEVERITY_MD"; then
  pass "the severity-levels P1 row names get_cluster_health for the SLO 4 criterion"
else
  fail "the severity-levels P1 row does not name get_cluster_health for the SLO 4 criterion" \
    "the second founding site (kubestellar-mcp#1780): a responder triaging this P1 looks for the tool the row names; keep the registered name"
fi

# Case 5: the anchors the pins above read were found (guards against
# a docs restructure silently turning this suite into a permanent
# pass - the same loud-extraction contract the inventory suites
# carry).
if grep -q '^### SLO 4 ' "$SLO_MD" && grep -q '^\| \*\*P1\*\* ' "$SEVERITY_MD"; then
  pass "the SLO 4 heading and the severity-levels P1 row exist"
else
  fail "the SLO 4 heading and the severity-levels P1 row exist" \
    "a docs restructure moved the anchors this suite pins; update cases 3-5 in the same PR, never let them pass vacuously"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
