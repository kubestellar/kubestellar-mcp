#!/bin/bash
# scripts/__tests__/dependency-audit-liveness-wiring-doc-drift.test.sh
#
# Drift tests for the wiring state of the dependency-audit liveness leg
# (kubestellar-mcp#1575). The script half is LIVENESS_WORKFLOW on
# scripts/startup_failure_patrol.sh's patrol-liveness-count mode (the
# #1536 patrol-liveness shape, generalized so the audit can take the
# same watch without a second mode); the workflow half is a
# `Check dependency-audit ran in last 24h` step in alert-canary.yml
# that binds LIVENESS_WORKFLOW=dependency-audit.yml - and that step
# lives in .github/workflows/, so it needs a workflows-capable lane.
#
# The gap the issue filed: the runbook documents dependency-audit.yml
# as "self-signaling the same way the patrol is", but that
# self-signaling covers an audit run that FAILS (it reds its own job,
# it files its own issue on findings), not an audit that NEVER RUNS
# AGAIN - GitHub's 60-day scheduled-workflow inactivity auto-disable,
# a dropped or renamed `schedule:` block, a manual disable in the
# Actions UI. #1536 established exactly this distinction for the
# patrol and landed a liveness leg for it; the audit landed 2026-12-11
# (#1564, the option-A gate accepted on #1559) with no such leg, and
# nothing in the scheduled-workflow drift suite catches the missing
# watch (case 3 accepts "documented as not auto-alerted" as coverage
# for a no-notify workflow).
#
# Neither state is wrong on its own (the leg is unwired until a
# workflows-capable lane lands it); what is wrong is the two halves
# disagreeing, in either direction:
#
#   - a canary carrying the step while the runbook still says the
#     audit has no liveness watch tells a responder to check by hand
#     what the canary already checks;
#   - a runbook that documents a liveness leg the canary does not
#     carry documents coverage that does not exist - the exact
#     false-coverage shape the #1546 stale-sentence fix paid for.
#
# The pins are source-driven in both directions, the same shape the
# stuck-queued-wiring-doc-drift suite (#1567) uses: the wired state is
# read from alert-canary.yml (does it invoke the mode with
# LIVENESS_WORKFLOW bound to dependency-audit.yml?), and the
# documented state from the runbook's dependency-audit paragraph (does
# it carry the unwired caveat, or the wired step name?). The step
# detection anchors on the env binding, not the step's `- name:`
# line: the name is presentation, the binding is the wiring.
#
# The runbook anchor is the paragraph's stable tenth-workflow opening
# ("A tenth, `dependency-audit.yml`"), sliced to the next sentence
# break ("For the seven auto-alerted workflows"), so a stale caveat
# elsewhere in the section cannot satisfy the pin (the #1546 lesson).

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"
CANARY="$ROOT/.github/workflows/alert-canary.yml"
# Since the #1796 patrol split the mode bodies and shared constants
# live in the family modules the entry sources. PATROL_SCRIPT stays
# the entry path (existence checks and suite-invocation reads keep
# their original shape); PATROL_TEXT is the concatenated source of
# the entry plus every module it sources, so the content pins below
# keep reading the same text the pre-split monolith held.
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
PATROL_TEXT="$(cat "$PATROL_SCRIPT" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/patrol-common.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/modes.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/burst.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/liveness.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/stuck.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/dedup.sh" \
)"
AUDIT_WF="$ROOT/.github/workflows/dependency-audit.yml"

if [ ! -f "$RUNBOOK" ]; then
  echo "dependency-audit-liveness-wiring-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "dependency-audit-liveness-wiring-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "dependency-audit-liveness-wiring-doc-drift (runbook paragraph vs alert-canary.yml wiring)"
echo ""

# The wired state: a canary step binding the audit's file into the
# mode. The anchor is the binding itself; a comment naming the mode
# without the binding is not wiring (the same rule the stuck-queued
# suite's invocation anchor carries). Both binding forms match: the
# workflow's env-map form `LIVENESS_WORKFLOW: dependency-audit.yml`
# and the by-hand inline form `LIVENESS_WORKFLOW=dependency-audit.yml`
# (the backstop command), so a reformat of the env map cannot read as
# an unwired canary.
CANARY_WIRED="$(grep -cE 'LIVENESS_WORKFLOW[=:][[:space:]]*dependency-audit\.yml' "$CANARY" || true)"

# The runbook's dependency-audit paragraph, sliced from the stable
# tenth-workflow opening to the seven-workflows sentence break, then
# newline-joined and squeezed the way the sibling wiring suite joins
# item 12 (a wrapped fragment split across lines must still match).
TENTH_START="$(grep -nF 'A tenth, `dependency-audit.yml`' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$TENTH_START" ]; then
  echo "dependency-audit-liveness-wiring-doc-drift.test.sh: the tenth-workflow paragraph not found in $RUNBOOK" >&2
  exit 2
fi
TENTH_END="$(awk -v s="$TENTH_START" 'NR > s && /For the seven/{print NR; exit}' "$RUNBOOK")"
if [ -z "$TENTH_END" ]; then TENTH_END="$(wc -l < "$RUNBOOK")"; fi
TENTH="$(sed -n "${TENTH_START},${TENTH_END}p" "$RUNBOOK")"
TENTH_JOINED="$(printf '%s' "$TENTH" | tr '\n' ' ' | tr -s ' ')"

TENTH_UNWIRED_CAVEAT="$(printf '%s' "$TENTH_JOINED" | grep -cF 'no liveness watch' || true)"
TENTH_WIRED_CAVEAT="$(printf '%s' "$TENTH_JOINED" | grep -cF 'Check dependency-audit ran in last 24h' || true)"

# Case 1: the two states agree (the cross product is four states and
# two of them are drift). While the leg is unwired, the paragraph must
# carry the caveat naming the missing watch and the live tracker.
if [ "$CANARY_WIRED" -gt 0 ] && [ "$TENTH_WIRED_CAVEAT" -gt 0 ]; then
  pass "canary carries the dependency-audit liveness step and the runbook names it (states agree: wired)"
elif [ "$CANARY_WIRED" -eq 0 ] && [ "$TENTH_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary carries no dependency-audit liveness step and the runbook carries the unwired caveat (states agree: unwired, #1575's workflow half)"
elif [ "$CANARY_WIRED" -eq 0 ] && [ "$TENTH_WIRED_CAVEAT" -gt 0 ]; then
  fail "the runbook names a dependency-audit liveness step the canary does not carry" \
    "the runbook documents coverage that does not exist; either land the Check dependency-audit ran in last 24h step (#1575's workflow half carries the exact spec) or restore the unwired caveat, in the same PR as this test's expectations"
elif [ "$CANARY_WIRED" -gt 0 ] && [ "$TENTH_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary carries the dependency-audit liveness step but the runbook still says there is none" \
    "flip the tenth-workflow paragraph's caveat to name the Check dependency-audit ran in last 24h step in the same PR that lands the step"
else
  fail "the tenth-workflow paragraph carries neither the unwired caveat nor the wired step name" \
    "the paragraph no longer records the wiring state at all; restore one of the two caveat forms (#1575 records both) in the same PR as this test's expectations"
fi

# Case 2: the script half the caveat names exists. LIVENESS_WORKFLOW
# is the mechanism the workflow half will bind; if it vanished from
# the mode (a rename, a revert), the caveat's by-hand backstop command
# and the wired step both break at once. The anchor is the env read
# itself (`${LIVENESS_WORKFLOW:-...}`), which no comment-only mention
# satisfies.
if grep -qF '${LIVENESS_WORKFLOW:-' <<< "$PATROL_TEXT"; then
  pass "the patrol-liveness-count mode reads LIVENESS_WORKFLOW, as the unwired caveat's backstop names"
else
  fail "LIVENESS_WORKFLOW vanished from scripts/startup_failure_patrol.sh" \
    "the #1575 script half is the mechanism the workflow half binds; restore the override or repoint the paragraph and this pin in the same PR"
fi

# Case 3: the workflow file the leg will watch exists and is
# scheduled. A liveness step for a workflow with no cron never fires,
# and the caveat's premise (a daily audit) would silently rot.
if [ -f "$AUDIT_WF" ]; then
  pass "dependency-audit.yml exists, as the paragraph documents"
else
  fail "dependency-audit.yml not found" \
    "the tenth-workflow paragraph documents a daily audit; if the workflow was renamed or removed, update the paragraph and this pin in the same PR"
fi
if grep -Eq '^  schedule:' "$AUDIT_WF"; then
  pass "dependency-audit.yml still triggers on schedule"
else
  fail "dependency-audit.yml lost its schedule: trigger" \
    "a liveness watch on a workflow with no cron is a false all-clear; fix the workflow or flip this pin and the paragraph together"
fi

# Case 4: the audit has no notify job, the premise of the whole
# paragraph (and the reason the liveness leg is the right shape, not
# a WATCHED entry - the per-entry check reads a notify conclusion the
# audit does not have, the same reason the patrol cannot join WATCHED).
if grep -qE '^  notify:' "$AUDIT_WF"; then
  fail "dependency-audit.yml gained a notify job" \
    "the tenth-workflow paragraph documents it as having none; either flip the paragraph (and consider a WATCHED entry, which then covers it) in the same PR, or revert the notify job"
else
  pass "dependency-audit.yml carries no notify job, as the paragraph documents"
fi

# Case 5: while the leg is UNWIRED, the caveat cites the live tracker
# for the workflow half, so the gap is actionable rather than merely
# described. The citation retires with the caveat when the step lands
# (the mirror of citing a closed tracker for an open gap).
if [ "$CANARY_WIRED" -eq 0 ]; then
  if grep -qF 'issues/1575' <<< "$TENTH_JOINED"; then
    pass "the unwired caveat cites the live tracker #1575 for the workflow half"
  else
    fail "the unwired caveat no longer cites #1575 as the live tracker" \
      "the caveat sentence is where a reader lands when the watch is missing; repoint it at the live tracker (or flip it with the step) in the same PR"
  fi
else
  if grep -qF 'issues/1575' <<< "$TENTH_JOINED"; then
    fail "a wired paragraph still cites #1575 as the live tracker" \
      "the step landed; the citation should retire with the caveat it rides on, or it points a responder at a closed gap"
  else
    pass "the wired paragraph retired the #1575 citation with its caveat"
  fi
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
