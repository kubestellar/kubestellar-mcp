#!/bin/bash
# scripts/__tests__/fold-outcome-status-doc-drift.test.sh
#
# Drift test pinning the canary-summary record's fold-outcome legs
# (kubestellar-mcp#1830) to the mode that emits them and to the
# runbook's record of their wiring state, and holding the workflow
# half's CANARY_ACTION derivation to the fold-outcome term.
#
# The defect this suite closes: the fold-outcome canary step (the
# `Check the fold reached main (no armed pre-flight gate)` leg PR
# #1822 landed for #1819) is a filing step - it files or comments
# on the `Workflow failure: changelog fold armed the release
# pre-flight gate` tracker through the same select-tracker dedup
# every sibling filing step uses, and exits 1 on a pending gate -
# but its landing carried neither the record's legs for its window
# nor its term in the CANARY_ACTION disjunction. The live firing
# (2026-12-26 08:03 UTC run 51919155833): the step reddened, filed
# #1826 one second later, and the same run's CANARY_SUMMARY read
# "action":"none" - the invisible-action shape the record's own
# design comments name as the thing the record exists to prevent.
# Every prior filing leg carried its record legs and its
# disjunction term when it landed (the event-caller leg's #1714
# delivered seven files: workflow + mode + runbook + three
# suites); #1822 delivered only the workflow step and the fold
# workflow's comment corrections.
#
# Cases:
#   1. the mode reads both fold-outcome env legs (the reading side
#      of the hand-off; a mode that ignores the bindings is the
#      tap #978 class - a dead hand-off indistinguishable in the
#      record from a wired one);
#   2. the mode validates both legs' vocabularies fail-fast (the
#      status vocabulary is the fold script's own status set, with
#      NO query_error member - the fold script's --check is
#      offline and deterministic);
#   3. the mode's status/action cross-checks exist for the
#      fold-outcome pair (clean requires none; pending requires a
#      filing action, never none);
#   4. the record emission carries both legs after
#      event_caller_action and before the run-wide action (the
#      additive-not-rename shape every prior record extension
#      took);
#   5. the step-summary table row carries both legs (the
#      presentation surface rides the same emission);
#   6. the shared vocabulary constants exist in patrol-common.sh
#      (the mode's case spellings mirror the constants' members);
#   7. the runbook's item 13 carries the fold-outcome record-leg
#      paragraph (the wiring suite derives the leg set from the
#      mode, and item 13 is the runbook's own record of it);
#   8. the runbook's CANARY_ACTION enumeration names every filing
#      leg - fold-outcome AND event-caller (the enumeration went
#      stale when #1714 landed the event-caller leg without
#      touching it, nine days before #1830 filed);
#   9. the workflow half's CANARY_ACTION derivation carries the
#      fold-outcome term, OR the runbook names the gap in place
#      (the either-surface shape the fold-pr-strand suite's case 7
#      established: the workflow file is out of reach for
#      contributor-tier lanes, so the correction a pushable
#      surface CAN carry satisfies the pin while a
#      workflows-capable lane landing the one-term addition
#      satisfies it too);
#  10. the fold-outcome step itself still exists in the workflow
#      (this suite must not be satisfiable by deleting the step it
#      documents the record for).
#
# Extraction shape: the mode pins read the raw file (the shapes
# under test are executable lines); the runbook pins read the
# newline-joined prose (the paragraphs wrap mid-phrase); the
# workflow pins read the raw file, comments included.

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
CANARY_MODE="$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh"
PATROL_COMMON="$ROOT/scripts/lib/startup-failure-patrol-modes/patrol-common.sh"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/stuck-run-detectors.md"
CANARY_WF="$ROOT/.github/workflows/alert-canary.yml"

for f in "$CANARY_MODE" "$PATROL_COMMON" "$RUNBOOK" "$CANARY_WF"; do
  if [ ! -f "$f" ]; then
    echo "fold-outcome-status-doc-drift.test.sh: required file not found at $f" >&2
    exit 2
  fi
done

echo ""
echo "fold-outcome legs (the canary record vs the mode, runbook and workflow wiring)"
echo "────────────────────────────────────────────────────────────────────────────────"

RUNBOOK_JOINED="$(printf '%s' "$(cat "$RUNBOOK")" | tr '\n' ' ' | tr -s ' ')"

# Case 1: the mode reads both fold-outcome env legs.
if grep -qF 'canary_fold_outcome_status="${FOLD_OUTCOME_STATUS:-unknown}"' "$CANARY_MODE" \
  && grep -qF 'canary_fold_outcome_action="${FOLD_OUTCOME_ACTION:-unknown}"' "$CANARY_MODE"; then
  pass "the mode reads both fold-outcome env legs with unknown defaults"
else
  fail "the mode no longer reads the fold-outcome env legs" \
    "restore the canary_fold_outcome_status/canary_fold_outcome_action reads with their :-unknown defaults in the canary-summary mode: a mode that ignores the bindings is a dead hand-off indistinguishable in the record from a wired one (the tap #978 class)"
fi

# Case 2: both legs' vocabularies are validated fail-fast, and the
# status vocabulary carries no query_error member (the fold
# script's --check is offline and deterministic). The grep -A1
# context read pipes into grep -q, which under pipefail is the
# SC2337 race class the ced08f1 fix established the here-string
# shape for: read the context through a command substitution into
# a here-string instead.
if grep -qF 'FOLD_OUTCOME_STATUS must be one of ${FOLD_OUTCOME_STATUS_VOCABULARY}' "$CANARY_MODE" \
  && grep -qF 'FOLD_OUTCOME_ACTION must be one of ${FOLD_OUTCOME_ACTION_VOCABULARY}' "$CANARY_MODE" \
  && grep -qF 'case "$canary_fold_outcome_status" in' "$CANARY_MODE" \
  && grep -q 'unknown|clean|pending) ;;' <<< "$(grep -A1 'case "$canary_fold_outcome_status" in' "$CANARY_MODE")"; then
  pass "the mode validates both fold-outcome vocabularies, the status set without query_error"
else
  fail "a fold-outcome vocabulary validation is missing or carries a query_error member" \
    "keep both fail-fast case blocks in the canary-summary mode, the status vocabulary exactly unknown|clean|pending (the fold script's --check has no query path that could die) and the action vocabulary the shared arm-leg set; a partial record reads as a run that happened"
fi

# Case 3: the status/action cross-checks exist for both
# directions.
if grep -qF 'a clean FOLD_OUTCOME_STATUS requires FOLD_OUTCOME_ACTION none' "$CANARY_MODE" \
  && grep -qF 'a pending FOLD_OUTCOME_STATUS requires a filing FOLD_OUTCOME_ACTION, not none' "$CANARY_MODE"; then
  pass "the fold-outcome status/action cross-checks reject both broken pairs"
else
  fail "a fold-outcome status/action cross-check is missing" \
    "keep both coherence guards in the canary-summary mode: clean requires none, pending requires a filing action - a pending gate with no action is the invisible-action shape the 2026-12-26 run's record took run-wide"
fi

# Case 4: the record emission carries both legs, positioned after
# event_caller_action and before the run-wide action. The pin
# carried the emission's exact tail through the stuck-inprogress
# legs' landing (issue #1865): the additive extension sits AFTER
# fold_outcome_action, so the fold-outcome pair's own position
# (after event_caller_action, before the run-wide action) is
# unchanged and the pin's tail grew with the emission it reads
# (the additive-not-rename rule, applied to the pin itself).
if grep -qF '"event_caller_action":"%s","fold_outcome_status":"%s","fold_outcome_action":"%s","stuck_inprogress_status":"%s","stuck_inprogress_run_count":"%s","stuck_inprogress_action":"%s","action":"%s"' "$CANARY_MODE"; then
  pass "the CANARY_SUMMARY emission carries both fold-outcome legs in the additive position"
else
  fail "the CANARY_SUMMARY emission lost a fold-outcome leg or its position" \
    "the legs ride after event_caller_action and before the run-wide action, the additive-not-rename shape every prior record extension took; a rename or reposition breaks existing greps over the record's keys"
fi

# Case 5: the step-summary table row carries both legs (the pin's
# tail grew with the stuck-inprogress columns, issue #1865, the
# same additive extension case 4's pin took).
if grep -qF '| event_caller_action | fold_outcome_status | fold_outcome_action | stuck_inprogress_status | stuck_inprogress_run_count | stuck_inprogress_action | action |' "$CANARY_MODE"; then
  pass "the step-summary table carries both fold-outcome columns"
else
  fail "the step-summary table lost a fold-outcome column" \
    "the GITHUB_STEP_SUMMARY table rides the same emission as the record line; keep its header row in the same key order"
fi

# Case 6: the shared vocabulary constants exist in patrol-common.
if grep -qF 'FOLD_OUTCOME_STATUS_VOCABULARY="unknown|clean|pending"' "$PATROL_COMMON" \
  && grep -qF 'FOLD_OUTCOME_ACTION_VOCABULARY="none|issue|comment|cancel_clean|unknown"' "$PATROL_COMMON"; then
  pass "the shared fold-outcome vocabulary constants exist beside their siblings"
else
  fail "a fold-outcome vocabulary constant is missing from patrol-common.sh" \
    "the mode's error messages interpolate these constants; keep both beside STUCK_ACTION_VOCABULARY and EVENT_CALLER_ACTION_VOCABULARY so a vocabulary change updates the message and the case spelling together"
fi

# Case 7: the runbook's item 13 carries the fold-outcome
# record-leg paragraph.
if grep -q 'The fold-outcome legs (kubestellar-mcp#1830' <<< "$RUNBOOK_JOINED" \
  && grep -q 'FOLD_OUTCOME_STATUS` (vocabulary' <<< "$RUNBOOK_JOINED" \
  && grep -q 'FOLD_OUTCOME_ACTION`' <<< "$RUNBOOK_JOINED"; then
  pass "the runbook's item 13 records the fold-outcome record legs"
else
  fail "the runbook's item 13 lost the fold-outcome record-leg paragraph" \
    "the canary-summary wiring suite derives the record's leg set from the mode, and item 13 is the runbook's own record of that wiring; a paragraph dropped there sends the next reader to a record they cannot interpret"
fi

# Case 8: the runbook's CANARY_ACTION enumeration names every
# filing leg, fold-outcome and event-caller both. The pin reads
# the enumeration list's own phrase (the joined "every filing
# step's outcome - ... legs each file" sentence), not any
# fold-outcome mention in the wider window: the gap-naming
# paragraph below the enumeration also carries the word, so a
# loose pin would pass with the enumeration itself stale (verified
# by mutation: dropping fold-outcome from the list alone must fail
# this case).
CANARY_ACTION_PROSE="$(awk '/`CANARY_ACTION` from/{f=1} /\*\*The action legs/{f=0} f' "$RUNBOOK")"
CANARY_ACTION_PROSE_JOINED="$(printf '%s' "$CANARY_ACTION_PROSE" | tr '\n' ' ' | tr -s ' ')"
ENUMERATION_LIST="$(grep -o "every filing step's outcome - the [^.]*legs each file or comment on a tracker" <<< "$CANARY_ACTION_PROSE_JOINED" || true)"
if grep -q 'event-caller' <<< "$ENUMERATION_LIST" \
  && grep -q 'fold-outcome' <<< "$ENUMERATION_LIST"; then
  pass "the runbook's CANARY_ACTION enumeration names event-caller and fold-outcome"
else
  fail "the runbook's CANARY_ACTION enumeration is missing a filing leg" \
    "the enumeration went stale when #1714 landed the event-caller leg without touching it; every filing leg the workflow carries must appear in the enumeration, or the next leg lands missing its term the way the fold-outcome leg did (kubestellar-mcp#1830)"
fi

# Case 9: the workflow half's CANARY_ACTION derivation carries the
# fold-outcome term, or the runbook names the gap in place (the
# either-surface shape: a contributor-tier token cannot push
# .github/workflows/**, so the correction a pushable surface CAN
# carry satisfies the pin, while a workflows-capable lane landing
# the one-term addition satisfies it too).
WF_TERM_COUNT="$(grep -c "steps\.fold-outcome\.outcome == 'failure'" "$CANARY_WF" || true)"
RUNBOOK_GAP_NAMED="$(grep -c 'without its `steps.fold-outcome.outcome` term' <<< "$RUNBOOK_JOINED" || true)"
if [ "$WF_TERM_COUNT" -ge 1 ]; then
  pass "the workflow's CANARY_ACTION derivation carries the fold-outcome term"
elif [ "$RUNBOOK_GAP_NAMED" -ge 1 ]; then
  pass "the runbook names the CANARY_ACTION fold-outcome gap in place (the pushable surface)"
else
  fail "the CANARY_ACTION fold-outcome term is missing and unnamed" \
    "either add || steps.fold-outcome.outcome == 'failure' to the CANARY_ACTION derivation in .github/workflows/alert-canary.yml (a workflows-capable lane), or keep the runbook's item 13 naming the gap - the 2026-12-26 run filed #1826 while its record read action:none, and nothing else surfaces that mismatch"
fi

# Case 10: the fold-outcome step itself still exists (this suite
# must not be satisfiable by deleting the step it documents).
if grep -q 'id: fold-outcome' "$CANARY_WF" \
  && grep -qF 'Check the fold reached main (no armed pre-flight gate)' "$CANARY_WF"; then
  pass "the fold-outcome canary step still exists in the workflow"
else
  fail "the fold-outcome canary step is gone from the workflow" \
    "this suite documents the record for the fold-outcome window; a decision to remove the step must update this pin, the mode's legs and the runbook's paragraph together in the same PR"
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
