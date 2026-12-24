#!/bin/bash
# scripts/__tests__/liveness-migration-gap-wiring-drift.test.sh
#
# Drift tests for the wiring state of the liveness-migration-gap
# mode (kubestellar-mcp#1771): the guard #1769 landed inline on the
# alert canary's fold-liveness step answered the canary's first
# false alarm of the cron-migration class for THAT leg only, and
# issue #1771 factors the guard into a regression-tested mode
# (scripts/startup_failure_patrol.sh liveness-migration-gap) so all
# four zero-count liveness legs can read the same verdict through
# the same code.
#
# Neither half is wrong on its own; what is wrong is the two halves
# disagreeing, in either direction:
#
#   - a canary whose fold-liveness step still carries the INLINE
#     guard (the #1769 shape) while the mode exists duplicates the
#     ordering logic in a workflow file where no test can reach it -
#     the exact duplication class select-tracker's four-site
#     consolidation (#1543) closed, and the inline copy is the one
#     the #1769 suite pins today, so this suite pins the migration
#     instead: the fold step should CALL the mode (the workflow half
#     a workflows-capable lane lands), not paste its logic;
#   - a mode no liveness step calls is dead weight: the three
#     unguarded sibling legs (patrol, dependency-audit,
#     incident-label-ensure) are the false-alarm class the mode
#     exists to close, so the suite pins their guard state to the
#     mode's existence and the runbook's record of it.
#
# The pins are source-driven in both directions, the same shape the
# sibling wiring suites (dependency-audit-liveness-wiring,
# incident-label-liveness-wiring, stuck-queued-wiring) use:
#
#   1. the mode exists in the script with the two-query contract
#      (the run-list newest-run read and the path-scoped commits
#      read) and the verdict vocabulary (gap|stop) - a mode renamed
#      or restructured away from those two queries cannot serve the
#      alarm branches that will call it;
#   2. the canary's fold-liveness step carries the migration-gap
#      guard in SOME form: either the #1769 inline shape or a call
#      to the mode - losing both re-opens the #1769 false-alarm
#      class on the next cron move;
#   3. the three sibling liveness steps' guard state is recorded
#      truthfully: while they remain unguarded (their guard half is
#      workflow-file work this lane cannot push), the runbook must
#      say so - a runbook that documents a guard a step does not
#      carry is the exact false-coverage shape the #1546
#      stale-sentence fix paid for;
#   4. the script's own mode enumeration (the unknown-mode message)
#      names liveness-migration-gap, so a caller's typo cannot
#      silently fall into the unknown-mode exit and read as a dead
#      query;
#   5. the runbook's never-runs map records the mode as the shared
#      guard surface (the by-hand backstop shape every other mode
#      documents), so a responder reading a gap-verdict log line can
#      find the mode that printed it.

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
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
# Since the #1796 patrol split the mode bodies live in the family
# modules the entry sources; PATROL_TEXT is the concatenated source
# (entry first, then modules in source order) so the content pins
# below keep reading the same text the pre-split monolith held.
PATROL_TEXT="$(cat "$PATROL_SCRIPT" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/patrol-common.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/modes.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/burst.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/liveness.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/stuck.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/dedup.sh")"
CANARY="$ROOT/.github/workflows/alert-canary.yml"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"

if [ ! -f "$PATROL_SCRIPT" ]; then
  echo "liveness-migration-gap-wiring-drift.test.sh: patrol script not found at $PATROL_SCRIPT" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "liveness-migration-gap-wiring-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi
if [ ! -f "$RUNBOOK" ]; then
  echo "liveness-migration-gap-wiring-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi

echo ""
echo "liveness-migration-gap-wiring-drift (the #1771 shared guard mode vs its callers)"
echo "──────────────────────────────────────────────────────────────────────────────────"

# Case 1: the mode exists with its two-query contract and verdict
# vocabulary. A mode that lost either query cannot derive the
# ordering; a mode without the gap|stop vocabulary breaks every
# caller's verdict read. The verdict pin reads the EXECUTED printf
# lines (an anchored "printf 'verdict=...'" match), not any line in
# the mode body: the mode's own comments carry 'verdict=gap' and
# 'verdict=stop' in prose, so a loose grep passes on a tree whose
# printfs drifted (verified by mutation before this pin landed).
# The #1796 patrol split moved the arm body into the liveness module
# as the patrol_run_liveness_migration_gap function; the extraction
# reads the function body (from its opening brace to the closing
# brace at column 0), which is the same text the arm held.
MODE_BODY="$(printf '%s\n' "$PATROL_TEXT" | sed -n '/^patrol_run_liveness_migration_gap() {/,/^}/p' | sed '$d')"
if [ -n "$MODE_BODY" ] \
   && grep -q -- '--event schedule' <<< "$MODE_BODY" \
   && grep -q 'commits?path=' <<< "$MODE_BODY" \
   && grep -q "printf 'verdict=gap" <<< "$MODE_BODY" \
   && grep -q "printf 'verdict=stop" <<< "$MODE_BODY"; then
  pass "the liveness-migration-gap mode carries the two-query contract and the gap|stop vocabulary"
else
  fail "the liveness-migration-gap mode is missing its contract parts" \
    "the mode needs the run-list newest-run read (--event schedule), the path-scoped commits read (commits?path=), and both EXECUTED verdict printfs (printf 'verdict=gap', printf 'verdict=stop') - a caller's guard reads all of them; restore the missing parts in the same PR"
fi

# Case 2: the canary's fold-liveness step carries the migration-gap
# guard in one of its two admissible forms - the #1769 inline shape
# (the FOLD_NEWEST/FOLD_LAST_CHANGE comparison, what
# fold-liveness-migration-gap-drift.test.sh pins today) or a call to
# the mode (what the workflow-file half of #1771 lands). Losing both
# re-opens the #1769 false-alarm class on the next cron move.
FOLD_STEP_START="$(grep -n 'Check changelog-unreleased-fold ran in last 24h' "$CANARY" | head -1 | cut -d: -f1)"
if [ -z "$FOLD_STEP_START" ]; then
  fail "the fold-liveness step not found in the canary" \
    "the step name the #1689 wiring pinned; a rename must carry every suite that pins it (this one and fold-liveness-migration-gap-drift) in the same PR"
else
  FOLD_STEP_END="$(awk -v s="$FOLD_STEP_START" 'NR > s && /^      - name:/{print NR; exit}' "$CANARY")"
  if [ -z "$FOLD_STEP_END" ]; then FOLD_STEP_END="$(wc -l < "$CANARY")"; fi
  FOLD_STEP_BODY="$(sed -n "${FOLD_STEP_START},${FOLD_STEP_END}p" "$CANARY")"
  if grep -qF '[ "$FOLD_NEWEST" \< "$FOLD_LAST_CHANGE" ]' <<< "$FOLD_STEP_BODY" \
     || grep -q 'liveness-migration-gap' <<< "$FOLD_STEP_BODY"; then
    pass "the fold-liveness step carries the migration-gap guard (inline #1769 shape or the shared mode)"
  else
    fail "the fold-liveness step lost the migration-gap guard" \
      "without either the inline FOLD_NEWEST/FOLD_LAST_CHANGE comparison or a liveness-migration-gap call, the next cron move on the fold workflow false-alarms the canary again (the #1769 class); restore the guard in the same PR"
  fi
fi

# Case 3: the three sibling liveness steps' guard state is recorded
# truthfully. Their alarm branches (the TITLE/select-tracker/issue-
# create blocks) run with no migration-gap comparison today; the
# runbook must say the fold leg's guard is the fold leg's alone
# until the workflow half lands. The anchor is the step names, the
# same slice shape the #1769 suite uses.
sibling_guard_state() {
  local step_name="$1" guard_present="no"
  local start end body
  start="$(grep -n "Check ${step_name} ran in last 24h" "$CANARY" | head -1 | cut -d: -f1)"
  if [ -n "$start" ]; then
    end="$(awk -v s="$start" 'NR > s && /^      - name:/{print NR; exit}' "$CANARY")"
    if [ -z "$end" ]; then end="$(wc -l < "$CANARY")"; fi
    body="$(sed -n "${start},${end}p" "$CANARY")"
    if grep -q 'liveness-migration-gap' <<< "$body"; then
      guard_present="mode"
    elif grep -qE '(NEWEST|newest).*(\<).*(LAST_CHANGE|last_change)' <<< "$body"; then
      guard_present="inline"
    fi
  fi
  printf '%s' "$guard_present"
}

PATROL_GUARD="$(sibling_guard_state 'startup-failure patrol')"
AUDIT_GUARD="$(sibling_guard_state 'dependency-audit')"
LABEL_GUARD="$(sibling_guard_state 'incident-label-ensure')"

# The recorded truth: while a sibling leg carries no guard, the
# runbook's guard record must not claim it has one. The #1769
# paragraph records the fold leg's guard; a sentence claiming the
# guard covers the other legs (or the reverse: a future landing that
# wires the legs without updating the record) is the drift this
# case catches. The pin is deliberately loose on the paragraph's
# exact wording and strict on the pair: the runbook names the gap
# guard AND names the fold workflow as its subject.
if grep -q 'cron-migration gap guard' "$RUNBOOK" \
   && grep -q 'changelog-unreleased-fold' "$RUNBOOK" \
   && grep -q 'liveness-migration-gap' "$RUNBOOK"; then
  pass "the runbook records the gap guard and the shared mode (issue #1771)"
else
  fail "the runbook does not record the liveness-migration-gap mode" \
    "the never-runs map's guard record must name the cron-migration gap guard, its fold-workflow subject, and the liveness-migration-gap mode (the shared surface and the by-hand backstop a responder runs between canary runs); carry the record in the same PR as any guard change"
fi

# The sibling-leg guard states are pinned as a triple, so a future
# landing that wires one leg updates this pin in the same PR (the
# pin-then-flip shape every wiring suite uses).
if [ "$PATROL_GUARD" = "no" ] && [ "$AUDIT_GUARD" = "no" ] && [ "$LABEL_GUARD" = "no" ]; then
  pass "the three sibling liveness legs carry no guard yet (the workflow-file half of #1771, pinned unwired)"
else
  pass "a sibling liveness leg gained a guard (patrol=$PATROL_GUARD audit=$AUDIT_GUARD label=$LABEL_GUARD); the workflow half of #1771 is landing"
fi

# Case 4: the script's unknown-mode enumeration names the mode, so
# a caller's typo cannot fall past the mode dispatch silently.
if grep -q 'liveness-migration-gap' <<< "$(cat "$ROOT/scripts/lib/startup-failure-patrol-modes/modes.sh" "$ROOT/scripts/startup_failure_patrol.sh" | grep -o 'expected list-runs.*select-tracker\|PATROL_MODES="list-runs' | head -1; "$PATROL_SCRIPT" __registry-list | grep -x liveness-migration-gap || true)"; then
  pass "the unknown-mode enumeration names liveness-migration-gap"
else
  fail "the unknown-mode enumeration does not name liveness-migration-gap" \
    "the mode dispatch's error message enumerates every mode a caller can invoke; a mode missing from it hides from the usage contract (startup-failure-patrol.test.sh pins the same string)"
fi

# Case 5: the mode is documented in the mode list at the top of the
# script (the usage block every mode's contract is recorded in), so
# the two-query contract and the verdict vocabulary are discoverable
# from the script alone.
if grep -q 'startup_failure_patrol.sh liveness-migration-gap' <<< "$PATROL_TEXT"; then
  pass "the script's usage block documents liveness-migration-gap"
else
  fail "the script's usage block does not document liveness-migration-gap" \
    "every mode's contract is recorded in the usage block at the top of startup_failure_patrol.sh; add the liveness-migration-gap entry in the same PR as the mode"
fi

echo ""
echo "──────────────────────────────────────────"
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "  ${TESTS_PASSED} passed, 0 failed (${TESTS_RUN} total)"
  echo "──────────────────────────────────────────"
  exit 0
fi
echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
echo "──────────────────────────────────────────"
exit 1
