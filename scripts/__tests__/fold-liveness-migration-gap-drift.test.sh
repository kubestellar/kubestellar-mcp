#!/bin/bash
# scripts/__tests__/fold-liveness-migration-gap-drift.test.sh
#
# Drift tests for the cron-migration gap guard on the alert canary's
# fold-liveness leg (kubestellar-mcp#1769, migrated onto the shared
# mode by kubestellar-mcp#1776's workflow half). The zero-count alarm
# the #1689 wiring added is correct for every never-runs mode it names
# (GitHub's 60-day scheduled-workflow inactivity auto-disable, a
# dropped or renamed `schedule:` block, a manual disable in the
# Actions UI), but one legitimate shape also reads as a zero count:
# a cron MOVE that lands after the day's old slot has passed and
# before the new slot arrives. The live instance: 408f8ec moved the
# fold's cron from 06:43 to 04:12 UTC and landed at 04:14:17Z on
# Dec 21 2026 - two minutes after the new 04:12 slot had passed and
# ~90 minutes before the old 06:43 slot would have fired - so the
# Dec 21 window held zero runs by construction, and the canary's
# 08:04 firing filed "changelog-unreleased-fold stopped running"
# for a workflow that was active with its schedule block intact.
#
# The guard (landed inline with #1769, migrated to the shared mode
# by #1776): before alarming on a zero count, the step calls
# `scripts/startup_failure_patrol.sh liveness-migration-gap` (the
# regression-tested mode #1771 factored out of this step's inline
# copy, so all four zero-count liveness legs read the same verdict
# through the same code - the select-tracker consolidation shape,
# #1543). The mode compares the newest scheduled run's createdAt
# against the fold workflow file's last change on main and prints
# `verdict=gap` when the newest run PREDATES the change - the
# migration gap, informational, exit 0, the same shape the
# staleness leg uses for a notify job that predates its landing -
# and `verdict=stop` otherwise (the schedule had a window after the
# change and did not fire - the real never-runs class, and the
# alarm branch runs).
#
# These pins are source-driven in both directions, the same shape
# the sibling wiring suites (incident-label-liveness-wiring,
# dependency-audit-liveness-wiring) use:
#   1. the canary's fold-liveness step calls the mode with the
#      workflow bound: a liveness-migration-gap invocation whose
#      LIVENESS_WORKFLOW is the fold's own file (the step env's
#      binding) - losing the call, or pointing it at another
#      workflow, re-opens the false-alarm class on the next cron
#      move;
#   2. the guard's gap verdict exits 0 (informational), not exit 1
#      (alarm): a guard that fires the alarm anyway is a no-op
#      guard;
#   3. the guard runs BEFORE the alarm branch (the TITLE/select-
#      tracker/issue-create block), so the informational path can
#      actually preempt it;
#   4. the dead-query convention: the mode call is an unguarded
#      capture under set -euo pipefail with no || true, so the
#      mode's exit 1 on a dead query reds the canary run rather
#      than reading as a clean window - the same contract every
#      other leg carries;
#   5. the runbook's twelfth-workflow paragraph documents the guard
#      (the cron-migration gap class, the Dec 21 firing, and the
#      predates/informational semantics), so a responder reading a
#      green fold-liveness log line naming the gap knows it is the
#      known-benign shape, not a swallowed alarm.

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
CANARY="$ROOT/.github/workflows/alert-canary.yml"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"

if [ ! -f "$CANARY" ]; then
  echo "fold-liveness-migration-gap-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi
if [ ! -f "$RUNBOOK" ]; then
  echo "fold-liveness-migration-gap-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi

echo ""
echo "fold-liveness-migration-gap-drift (canary fold-liveness guard vs the #1769 class)"
echo "─────────────────────────────────────────────────────────────────────────────────"

# Slice the fold-liveness step's body out of the canary: from the
# step's `- name:` line to the next sibling step at the same indent
# (the `- name:` for the event-caller step). The slice is what every
# case below reads, so a guard moved into a different step does not
# satisfy these pins by adjacency.
STEP_START="$(grep -n 'Check changelog-unreleased-fold ran in last 24h' "$CANARY" | head -1 | cut -d: -f1)"
if [ -z "$STEP_START" ]; then
  echo "fold-liveness-migration-gap-drift.test.sh: the fold-liveness step not found in $CANARY" >&2
  exit 2
fi
STEP_END="$(awk -v s="$STEP_START" 'NR > s && /^      - name:/{print NR; exit}' "$CANARY")"
if [ -z "$STEP_END" ]; then STEP_END="$(wc -l < "$CANARY")"; fi
STEP_BODY="$(sed -n "${STEP_START},${STEP_END}p" "$CANARY")"

# Case 1: the guard is a call to the shared mode with the fold's
# own workflow bound. The invocation names the mode; the binding is
# the step env's LIVENESS_WORKFLOW (the mode reads the same override
# patrol-liveness-count does), so the step's env block must carry
# the fold's file name. Losing the call re-opens the class on the
# next cron move; pointing the binding at another workflow judges
# the wrong workflow's runs.
MISSING=""
grep -q 'scripts/startup_failure_patrol.sh liveness-migration-gap' <<< "$STEP_BODY" \
  || MISSING="$MISSING mode-call"
grep -q 'LIVENESS_WORKFLOW: changelog-unreleased-fold.yml' <<< "$STEP_BODY" \
  || MISSING="$MISSING workflow-binding"
if [ -z "$MISSING" ]; then
  pass "the fold-liveness step calls the migration-gap mode bound to the fold's workflow"
else
  fail "the fold-liveness step is missing the guard's parts:$MISSING" \
    "the #1769 cron-migration gap class: a cron move landing between the day's old and new slots leaves the 24h count at zero while the workflow is healthy, and the shared-mode call (with LIVENESS_WORKFLOW bound to changelog-unreleased-fold.yml, which the mode reads for both its queries) is what tells that shape from a real stop; restore the missing parts in the same PR"
fi

# Case 2: the guard's gap verdict exits 0 (informational), not 1
# (alarm). A guard whose gap branch still exits 1 fires the alarm
# anyway and is a no-op; the informational line is the log evidence
# a responder reads.
GAP_VERDICT="$(printf '%s' "$STEP_BODY" | sed -n '/migration gap: newest scheduled run/,+2p')"
if grep -q 'exit 0' <<< "$GAP_VERDICT"; then
  pass "the migration-gap verdict is informational (exit 0)"
else
  fail "the migration-gap verdict does not exit 0" \
    "the gap branch must exit 0 (informational until the next scheduled slot carries a run, the staleness leg's predates-landing shape); an exit 1 there fires the alarm the guard exists to suppress"
fi

# Case 3: the guard runs BEFORE the alarm branch. The alarm branch
# starts at the TITLE assignment; the mode call must appear earlier
# in the step body, or the informational path can never preempt the
# alarm.
GUARD_LINE="$(printf '%s\n' "$STEP_BODY" | grep -n 'liveness-migration-gap' | head -1 | cut -d: -f1)"
TITLE_LINE="$(printf '%s\n' "$STEP_BODY" | grep -n 'TITLE="Workflow failure: changelog-unreleased-fold stopped running"' | head -1 | cut -d: -f1)"
if [ -n "$GUARD_LINE" ] && [ -n "$TITLE_LINE" ] && [ "$GUARD_LINE" -lt "$TITLE_LINE" ]; then
  pass "the guard runs before the alarm branch"
else
  fail "the guard does not run before the alarm branch (guard line $GUARD_LINE, alarm TITLE line $TITLE_LINE)" \
    "the informational path must preempt the alarm: move the mode call above the TITLE/select-tracker/issue-create block"
fi

# Case 4: the dead-query convention. The mode call must be an
# unguarded capture under the step's set -euo pipefail with no
# || true fallback, so the mode's exit 1 on a dead query (its own
# dead-query-reds-the-detector contract) reds the canary run
# instead of reading as a clean window (the same contract list-runs
# and the run-count query carry). A guard whose capture is silently
# swallowed converts a dead API into a permanent false
# informational.
if grep -q 'GAP_VERDICT="$(scripts/startup_failure_patrol.sh liveness-migration-gap)"' <<< "$STEP_BODY" \
   && ! grep -qE 'GAP_VERDICT=.*\|\| (true|echo)' <<< "$STEP_BODY"; then
  pass "the guard's mode call fails loudly (no swallow fallback)"
else
  fail "the guard's mode call is not an unguarded capture" \
    "under set -euo pipefail an unguarded capture reds the canary on the mode's dead-query exit 1; a || true fallback converts a dead API into a permanent false informational - the exact false-all-clear class the exit-1 contract exists to prevent"
fi

# Case 5: the runbook documents the guard. The twelfth-workflow
# paragraph must name the cron-migration gap class (the #1769
# citation and the informational semantics), so a responder reading
# a green fold-liveness log naming the gap knows it is the
# known-benign shape.
if grep -q 'cron-migration gap guard' "$RUNBOOK" \
   && grep -q '#1769' "$RUNBOOK" \
   && grep -q 'informational' "$RUNBOOK"; then
  pass "the runbook documents the cron-migration gap guard (issue #1769)"
else
  fail "the runbook no longer documents the cron-migration gap guard" \
    "the twelfth-workflow paragraph must name the guard, the #1769 firing, and the predates-change-is-informational semantics, in the same PR as any guard change"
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
