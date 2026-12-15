#!/bin/bash
# scripts/__tests__/exec-fanout-duration-scope-doc-drift.test.sh
#
# Drift tests for the observation-scope contract of
# mcpserver_exec_fanout_duration_seconds on the helm domain
# (kubestellar-mcp#1657). The histogram's observation scope must stay
# the operation population its companion counter
# (mcpserver_exec_fanout_total) counts: the three release operations
# observe, the read-only probes (helm list, helm status release
# discovery) do not. Before #1657, execHelm observed every helm
# subprocess it ran, so MCPServerHighExecFanoutLatencyP95 and the
# "Exec fan-out latency" dashboard panel read a blended population -
# a slow release-discovery sweep could fire an alert whose annotation
# routes to hung-subprocess triage, and a fast probe sweep could
# dilute a genuinely stalled fan-out below the p95 threshold.
#
# The contract lives in three places that must move together:
#
#   1. pkg/deploy/mcp/helm/exec.go - the observe flag on execHelm and
#      the call sites' choices (install/rollback/uninstall true, list
#      and the status probe false);
#   2. runbooks/mcp-server-operations/container-health-metrics-and-
#      telemetry.md step 5 of "Diagnosing High Exec Fan-Out Failure
#      Rate or Latency" - the sentence that records the probes are
#      counted nowhere, duration included;
#   3. docs/alerts/mcpserver-rules.yaml - the scope comment on
#      MCPServerHighExecFanoutLatencyP95 (the alert's own contract
#      with the responder reading its annotation).
#
# These pins are source-driven in both directions, the same shape the
# canary-summary-wiring-doc-drift suite uses: the code state is read
# from exec.go and the probe call sites, the documented state from
# the runbook paragraph and the alert comment. A mismatch fails with
# the PR that causes it:
#
#   - a refactor that makes a probe observe again (or drops the flag
#     and the runbook sentence together) leaves the runbook claiming
#     an exclusion the code no longer provides - the false-coverage
#     shape the #1546 stale-sentence fix paid for;
#   - a runbook edit that re-adds "(only the duration histogram
#     observes it)" while the code excludes the probes documents a
#     blended population that no longer exists.
#
# Red-first verified: with exec.go reverted to the pre-#1657 shape
# (no observe flag, every invocation observing), the code-side checks
# below fail; with the runbook step-5 sentence reverted to the old
# parenthetical, the runbook-side check fails.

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
EXEC_GO="$ROOT/pkg/deploy/mcp/helm/exec.go"
INSTALL_GO="$ROOT/pkg/deploy/mcp/helm/install.go"
ROLLBACK_GO="$ROOT/pkg/deploy/mcp/helm/rollback.go"
UNINSTALL_GO="$ROOT/pkg/deploy/mcp/helm/uninstall.go"
LIST_GO="$ROOT/pkg/deploy/mcp/helm/list.go"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
ALERTS="$ROOT/docs/alerts/mcpserver-rules.yaml"

for f in "$EXEC_GO" "$INSTALL_GO" "$ROLLBACK_GO" "$UNINSTALL_GO" "$LIST_GO" "$RUNBOOK" "$ALERTS"; do
  if [ ! -f "$f" ]; then
    echo "exec-fanout-duration-scope-doc-drift.test.sh: $f not found" >&2
    exit 2
  fi
done

echo ""
echo "exec-fanout-duration-scope-doc-drift (execHelm observe flag vs runbook step 5 vs alert scope comment)"
echo ""

# ── The code side: the observe flag exists and gates the recording ──

# Case 1: execHelm's signature carries the observe flag and the
# recording call requires it. The anchor is the gated condition
# itself, not the flag's name: any spelling that observes
# unconditionally (the pre-#1657 `if cluster != ""`) fails here.
EXEC_JOINED="$(printf '%s' "$(cat "$EXEC_GO")" | tr '\n' ' ' | tr -s ' ')"
if grep -qF 'cluster != "" && observe' <<< "$EXEC_JOINED"; then
  pass "execHelm gates the duration observation on the observe flag"
else
  fail "execHelm does not gate the duration observation on the observe flag" \
    "pkg/deploy/mcp/helm/exec.go must record only when cluster != \"\" && observe (kubestellar-mcp#1657); an unconditional observation blends probe latency into the operation population MCPServerHighExecFanoutLatencyP95 reads"
fi

# Case 2: the three release operations observe. Each call site's
# invocation carries true - these are the operations
# aggregateHelmResults counts into mcpserver_exec_fanout_total.
for site in "install.go:helmInstall:true" "rollback.go:helmRollback:true" "uninstall.go:helmUninstall:true"; do
  file="${site%%:*}"
  rest="${site#*:}"
  handler="${rest%:*}"
  want="${rest##*:}"
  LINE="$(grep -nF 'execHelm(ctx' "$ROOT/pkg/deploy/mcp/helm/$file" | head -1 || true)"
  if [ -n "$LINE" ] && grep -qF "cluster, $want," <<< "$LINE"; then
    pass "$handler passes observe=$want to execHelm"
  else
    fail "$handler does not pass observe=$want to execHelm" \
      "pkg/deploy/mcp/helm/$file must pass observe=$want (the ${handler#helm} operation is in the counter's population; kubestellar-mcp#1657)"
  fi
done

# Case 3: the two probe sites do not observe. helmList's `helm list`
# and helmReleaseExists's `helm status` are the read-only probes
# whose outcomes the counter intentionally never counts (the runbook
# step 5 records that exclusion); their latency must not observe
# either.
LIST_CALLS="$(grep -cF 'execHelm(ctx, nil, cluster, false,' "$LIST_GO" || true)"
if [ "$LIST_CALLS" -ge 2 ]; then
  pass "helmList and helmReleaseExists pass observe=false (the probe sites)"
else
  fail "pkg/deploy/mcp/helm/list.go carries $LIST_CALLS observe=false execHelm calls, want at least 2" \
    "the helm list call and the helm status probe must pass observe=false (kubestellar-mcp#1657): a probe observing into the operation histogram is the finding's exact shape"
fi

# ── The runbook side: step 5 records the duration exclusion too ──

# The step-5 paragraph is sliced from its stable opening to the next
# numbered step, so a stale sentence elsewhere in the runbook cannot
# satisfy the pin (the #1546 lesson). The end anchor must match the
# runbook's flush-left numbered steps ('^[0-9]+\. ', the same form the
# alert-canary-staleness suite's item-8 anchor uses): the leading-space
# variant this suite first shipped with ('^ [0-9]+\. ') matched zero
# lines in this runbook, so the anchor never fired, the wc -l fallback
# silently sliced to EOF, and the containment this slice exists for was
# broken in both directions - an edit to an unrelated section could red
# check 5 on a passing tree (#1658 review).
STEP5_START="$(grep -nF 'A `helm list` / `helm status` failure (release discovery) is' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$STEP5_START" ]; then
  echo "exec-fanout-duration-scope-doc-drift.test.sh: runbook exec-fan-out step 5 not found in $RUNBOOK" >&2
  exit 2
fi
STEP5_END="$(awk -v s="$STEP5_START" 'NR > s && /^[0-9]+\. /{print NR; exit}' "$RUNBOOK")"
if [ -z "$STEP5_END" ]; then STEP5_END="$(wc -l < "$RUNBOOK")"; fi
STEP5_JOINED="$(sed -n "${STEP5_START},${STEP5_END}p" "$RUNBOOK" | tr '\n' ' ' | tr -s ' ')"

# Case 4: step 5 states the probes observe no duration either. The
# anchor is the scope sentence's stable fragment.
if grep -qF 'no `mcpserver_exec_fanout_total` increment and no `mcpserver_exec_fanout_duration_seconds` observation either' <<< "$STEP5_JOINED"; then
  pass "runbook step 5 records the probes observe neither counter nor duration"
else
  fail "runbook step 5 no longer states the duration exclusion for the probes" \
    "the step-5 sentence must keep the 'no mcpserver_exec_fanout_total increment and no mcpserver_exec_fanout_duration_seconds observation either' scope (kubestellar-mcp#1657), or the code flip landed without its doc flip"
fi

# Case 5: the pre-#1657 false claim stays out. The old parenthetical
# documented the asymmetry without naming its cost; if it returns
# while the code excludes the probes, the runbook documents a blended
# population that no longer exists.
if grep -qF '(only the duration histogram observes it)' <<< "$STEP5_JOINED"; then
  fail "runbook step 5 carries the pre-#1657 '(only the duration histogram observes it)' claim" \
    "the code no longer observes probe durations (kubestellar-mcp#1657); this parenthetical documents a blended population MCPServerHighExecFanoutLatencyP95 no longer reads"
else
  pass "the pre-#1657 '(only the duration histogram observes it)' claim stays out of step 5"
fi

# ── The alert side: the scope comment names the operation scope ──

# Case 6: MCPServerHighExecFanoutLatencyP95's comment states the
# operation-only scope (the alert's own contract with the responder
# reading its annotation). The anchor is the scope sentence fragment.
# YAML comment markers are stripped before joining, the same reason
# the runbook slice joins wrapped lines: the comment's sentence wraps
# across comment lines, each carrying its own `#`, so a raw join
# could never see the whole fragment.
ALERTS_JOINED="$(sed -e 's/^[[:space:]]*#[[:space:]]*//' "$ALERTS" | tr '\n' ' ' | tr -s ' ')"
if grep -qF 'the read-only probes (helm list / helm status release discovery) do not' <<< "$ALERTS_JOINED"; then
  pass "the latency alert's comment states the probes are out of scope"
else
  fail "the MCPServerHighExecFanoutLatencyP95 comment no longer states the probe exclusion" \
    "docs/alerts/mcpserver-rules.yaml must keep the operation-scope sentence (kubestellar-mcp#1657), or a reader of the alert's contract cannot tell probes from operations"
fi

echo ""
echo "Result: $TESTS_PASSED passed, $TESTS_FAILED failed, $TESTS_RUN total"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
