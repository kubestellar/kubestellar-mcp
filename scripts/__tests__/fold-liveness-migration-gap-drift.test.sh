#!/bin/bash
# scripts/__tests__/fold-liveness-migration-gap-drift.test.sh
#
# Drift tests for the cron-migration gap guard on the alert canary's
# fold-liveness leg (kubestellar-mcp#1769). The zero-count alarm the
# #1689 wiring added is correct for every never-runs mode it names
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
# The guard (landed with this suite): before alarming on a zero
# count, the step compares the newest scheduled run's createdAt
# against the fold workflow file's last change on main (the commits
# API, path-scoped). A newest run that PREDATES the change means the
# zero count is the migration gap - informational, exit 0, the same
# shape the staleness leg uses for a notify job that predates its
# landing. A newest run that POSTDATES the change (or an empty
# newest-run read on an unchanged file) means the schedule had a
# full window to fire and did not - the real never-runs class, and
# the alarm branch runs.
#
# These pins are source-driven in both directions, the same shape
# the sibling wiring suites (incident-label-liveness-wiring,
# dependency-audit-liveness-wiring) use:
#   1. the canary's fold-liveness step carries the guard: a
#      newest-run query, a last-change query, and the string
#      comparison that orders them - losing any one re-opens the
#      false-alarm class on the next cron move;
#   2. the guard exits 0 (informational), not exit 1 (alarm): a
#      guard that fires the alarm anyway is a no-op guard;
#   3. the guard runs BEFORE the alarm branch (the TITLE/select-
#      tracker/issue-create block), so the informational path can
#      actually preempt it;
#   4. the dead-query convention: both queries run under
#      set -euo pipefail with no || true, so a failed query reds
#      the canary run rather than reading as a clean window - the
#      same contract every other leg carries;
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

# Case 1: the guard's three load-bearing parts are all present in
# the step - the newest-run query (a schedule-event run list), the
# last-change query (the path-scoped commits API call), and the
# ordering comparison between them. Any one missing re-opens the
# class: without the newest-run read there is nothing to compare;
# without the last-change read every zero count looks like a gap;
# without the comparison the two reads are dead weight.
MISSING=""
printf '%s' "$STEP_BODY" | grep -q -- '--workflow changelog-unreleased-fold.yml --event schedule' \
  || MISSING="$MISSING newest-run-query"
printf '%s' "$STEP_BODY" | grep -q 'commits?path=.github/workflows/changelog-unreleased-fold.yml' \
  || MISSING="$MISSING last-change-query"
printf '%s' "$STEP_BODY" | grep -qF '[ "$FOLD_NEWEST" \< "$FOLD_LAST_CHANGE" ]' \
  || MISSING="$MISSING ordering-comparison"
if [ -z "$MISSING" ]; then
  pass "the fold-liveness step carries the migration-gap guard's three parts"
else
  fail "the fold-liveness step is missing the guard's parts:$MISSING" \
    "the #1769 cron-migration gap class: a cron move landing between the day's old and new slots leaves the 24h count at zero while the workflow is healthy, and the guard (newest-run query + last-change query + ordering comparison) is what tells that shape from a real stop; restore the missing parts in the same PR"
fi

# Case 2: the guard's gap verdict exits 0 (informational), not 1
# (alarm). A guard whose gap branch still exits 1 fires the alarm
# anyway and is a no-op; the informational line is the log evidence
# a responder reads.
GAP_VERDICT="$(printf '%s' "$STEP_BODY" | sed -n '/migration gap: newest scheduled run/,+2p')"
if printf '%s' "$GAP_VERDICT" | grep -q 'exit 0'; then
  pass "the migration-gap verdict is informational (exit 0)"
else
  fail "the migration-gap verdict does not exit 0" \
    "the gap branch must exit 0 (informational until the next scheduled slot carries a run, the staleness leg's predates-landing shape); an exit 1 there fires the alarm the guard exists to suppress"
fi

# Case 3: the guard runs BEFORE the alarm branch. The alarm branch
# starts at the TITLE assignment; the guard's comparison must appear
# earlier in the step body, or the informational path can never
# preempt the alarm.
GUARD_LINE="$(printf '%s\n' "$STEP_BODY" | grep -n 'FOLD_LAST_CHANGE' | head -1 | cut -d: -f1)"
TITLE_LINE="$(printf '%s\n' "$STEP_BODY" | grep -n 'TITLE="Workflow failure: changelog-unreleased-fold stopped running"' | head -1 | cut -d: -f1)"
if [ -n "$GUARD_LINE" ] && [ -n "$TITLE_LINE" ] && [ "$GUARD_LINE" -lt "$TITLE_LINE" ]; then
  pass "the guard runs before the alarm branch"
else
  fail "the guard does not run before the alarm branch (guard line $GUARD_LINE, alarm TITLE line $TITLE_LINE)" \
    "the informational path must preempt the alarm: move the guard's comparison above the TITLE/select-tracker/issue-create block"
fi

# Case 4: the dead-query convention. Both queries must run under the
# step's set -euo pipefail with no || true on their capture lines,
# so a failed query reds the canary run instead of reading as a
# clean window (the same contract list-runs and the run-count query
# carry). A guard whose queries are silently swallowed converts a
# dead API into a permanent false informational.
if printf '%s' "$STEP_BODY" | grep -q 'FOLD_NEWEST=$(gh run list' \
   && printf '%s' "$STEP_BODY" | grep -q 'FOLD_LAST_CHANGE=$(gh api' \
   && ! printf '%s' "$STEP_BODY" | grep -qE '(FOLD_NEWEST|FOLD_LAST_CHANGE)=.*\|\| (true|echo)'; then
  pass "the guard's queries fail loudly (no swallow fallback)"
else
  fail "the guard's queries are not both unguarded captures" \
    "under set -euo pipefail an unguarded capture reds the canary on a dead query; a || true fallback on either query converts a dead API into a permanent false informational - the exact false-all-clear class the exit-1 contract exists to prevent"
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
