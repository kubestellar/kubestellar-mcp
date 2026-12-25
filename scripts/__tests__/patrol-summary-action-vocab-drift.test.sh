#!/bin/bash
# scripts/__tests__/patrol-summary-action-vocab-drift.test.sh
#
# Drift tests for the patrol-summary mode's action-leg vocabulary
# (kubestellar-mcp#1818): the leg has three lockstep sites that
# drifted apart unnoticed for 12+ days of record emissions -
#
#   1. the workflow half (.github/workflows/startup-failure-patrol.yml's
#      summary step, the PATROL_ACTION binding) writes
#      commented|filed|clean-window-all-clear|clean-window-no-tracker|skipped;
#   2. the script's usage block (scripts/startup_failure_patrol.sh's
#      patrol-summary entry) documented none|issue|comment|clean_window|skipped
#      - four values no wiring ever emitted;
#   3. the mode itself (patrol_run_patrol_summary in
#      scripts/lib/startup-failure-patrol-modes/burst.sh) validated
#      nothing: any string passed into the record and exited 0.
#
# #1818 landed the fail-fast validation (the shared
# PATROL_ACTION_VOCABULARY constant in patrol-common.sh, plus the
# status/action coherence cross-checks, the same #1595/#1599 shape
# canary-summary carries) and corrected the usage block. This suite
# pins the three sites together in BOTH directions, so the fourth
# lockstep surface (a future workflow edit rebinding PATROL_ACTION)
# cannot drift from the script again without a red:
#
#   - the mode's case statement must carry exactly the constant's
#     members (a vocabulary the case does not spell mirrors is a
#     validation that silently passes values it names, or refuses
#     values the constant promises);
#   - the usage block's patrol-summary action enumeration must name
#     the constant's members (the doc drift this issue closed);
#   - the workflow's PATROL_ACTION expression must produce only
#     values in the constant (a rebind to a typo'd word emits a
#     corrupted record on every run - the exact hazard the
#     validation exists to catch, caught here at the source instead
#     of after a full day of red scheduled runs).
#
# The pins are source-driven, the same shape the canary-summary
# wiring suite uses: the texts are read from the files, not
# hand-copied, so a member added to the constant forces its case
# spelling, its usage-block line and (where the workflow can emit
# it) its workflow binding to move in the same PR.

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
ENTRY="$ROOT/scripts/startup_failure_patrol.sh"
COMMON="$ROOT/scripts/lib/startup-failure-patrol-modes/patrol-common.sh"
BURST="$ROOT/scripts/lib/startup-failure-patrol-modes/burst.sh"
WORKFLOW="$ROOT/.github/workflows/startup-failure-patrol.yml"

for f in "$ENTRY" "$COMMON" "$BURST" "$WORKFLOW"; do
  if [ ! -f "$f" ]; then
    echo "patrol-summary-action-vocab-drift.test.sh: $f not found" >&2
    exit 2
  fi
done

echo ""
echo "patrol-summary-action-vocab-drift (the action leg's three lockstep sites)"
echo ""

# The constant: one line in patrol-common.sh, the single source of
# truth the #1818 landing established.
CONSTANT_LINE="$(grep -E '^PATROL_ACTION_VOCABULARY=' "$COMMON" || true)"
if [ -z "$CONSTANT_LINE" ]; then
  fail "PATROL_ACTION_VOCABULARY exists in patrol-common.sh" \
    "the constant is the vocabulary's single source of truth; a rename or removal breaks the mode's validation message and this suite's derivation in the same PR"
else
  pass "PATROL_ACTION_VOCABULARY exists in patrol-common.sh"
fi
VOCAB="${CONSTANT_LINE#PATROL_ACTION_VOCABULARY=\"}"
VOCAB="${VOCAB%\"}"
MEMBERS="$(printf '%s' "$VOCAB" | tr '|' '\n')"
MEMBER_COUNT="$(printf '%s' "$MEMBERS" | grep -c . || true)"

# Guard the derivation itself: below the known member count means a
# broken parse, not a smaller vocabulary.
if [ "$MEMBER_COUNT" -lt 6 ]; then
  fail "the vocabulary derived fewer than the known six members (${MEMBER_COUNT})" \
    "the derivation reads the PATROL_ACTION_VOCABULARY constant's |-joined members; if the constant's shape changed, update the derivation in the same PR, never the minimum"
else
  pass "the vocabulary derived (${MEMBER_COUNT} members)"
fi

# Case 1: the mode's case statement spells every member. The case is
# the validation; a member the case does not list is a value the
# constant names but the mode refuses, and a case arm the constant
# does not carry is a value the mode accepts but the constant (and
# the usage block, pinned on the constant) does not promise.
MODE_CASE_START="$(grep -n 'patrol_action="${PATROL_ACTION:-unknown}"' "$BURST" | head -1 | cut -d: -f1 || true)"
if [ -z "$MODE_CASE_START" ]; then
  fail "the patrol-summary action validation exists in burst.sh" \
    "patrol_run_patrol_summary must validate PATROL_ACTION against the closed vocabulary before any emission (mcp #1818); a removed validation is the unvalidated-leg drift this suite exists to catch"
else
  pass "the patrol-summary action validation exists in burst.sh"
fi
for member in $MEMBERS; do
  # The case arm spelling lives within the validation case block;
  # grep the whole function for the member as a case-arm token.
  if grep -qE "(^|[|])${member}(\)|[|])" "$BURST"; then
    pass "the mode's case spells the ${member} member"
  else
    fail "the mode's case does not spell the ${member} member" \
      "the constant names it but the validation case does not, so the mode refuses a value its own vocabulary promises; keep the case spelling and the constant in the same PR"
  fi
done

# Case 2: the usage block's patrol-summary entry names every member.
# The entry is the by-hand contract: a responder reading it learns
# what the record's action leg can carry. The pre-#1818 block named
# four dead values while the workflow emitted kebab-case words - the
# exact doc drift this pin holds closed. The entry is sliced from
# the patrol-summary usage paragraph (the mode's invocation line to
# the next mode's invocation), then newline-joined so a member split
# by a wrapped line still matches.
USAGE_START="$(grep -n 'startup_failure_patrol.sh patrol-summary$' "$ENTRY" | head -1 | cut -d: -f1 || true)"
if [ -z "$USAGE_START" ]; then
  fail "the patrol-summary usage entry exists in the entry script" \
    "the by-hand contract paragraph is where a responder learns the record's shape; repoint this pin in the same PR that moves it"
else
  pass "the patrol-summary usage entry exists in the entry script"
fi
USAGE_END="$(awk -v s="$USAGE_START" 'NR > s && /^#   startup_failure_patrol\.sh /{print NR; exit}' "$ENTRY")"
if [ -z "$USAGE_END" ]; then USAGE_END=$(grep -c "" "$ENTRY"); fi
USAGE_SLICE="$(sed -n "${USAGE_START},${USAGE_END}p" "$ENTRY")"
USAGE_JOINED="$(printf '%s' "$USAGE_SLICE" | tr '\n' ' ' | tr -s ' ')"
for member in $MEMBERS; do
  if grep -qF "$member" <<< "$USAGE_JOINED"; then
    pass "the usage block names the ${member} member"
  else
    fail "the usage block lost the ${member} member" \
      "the patrol-summary entry must keep naming every vocabulary member so the by-hand command and the record's readers agree on the closed set"
  fi
done

# Case 2b: the usage block carries the validation contract sentence
# (the #1818 landing's doc half), so a reader knows the leg is
# fail-fast, not free-form.
if grep -qF 'The action leg is VALIDATED' <<< "$USAGE_JOINED"; then
  pass "the usage block states the action-leg validation contract"
else
  fail "the usage block lost the action-leg validation sentence" \
    "the paragraph must keep telling a by-hand runner that an out-of-vocabulary action exits 1 before any emission, or the refusal reads as a script bug rather than the contract"
fi

# Case 3: the workflow's PATROL_ACTION binding emits only members.
# The expression's literal words are extracted from the binding line
# (quoted single-quoted tokens inside the ${{ }} expression); every
# extracted word must be a vocabulary member. A rebind to a typo
# (clean-window-notracker) or a new word fails here at the source,
# before the first scheduled run emits a corrupted record.
BINDING_LINE="$(grep -E '^ *PATROL_ACTION: ' "$WORKFLOW" || true)"
if [ -z "$BINDING_LINE" ]; then
  fail "the workflow carries a PATROL_ACTION binding" \
    "the summary step's env must keep binding PATROL_ACTION; a dropped binding leaves every record at the unknown default (the absent-measurement polarity), which the runbook records as a wiring regression"
else
  pass "the workflow carries a PATROL_ACTION binding"
fi
# Extract the single-quoted literals the expression can EMIT. The
# binding line also carries outcome-comparison operands
# (steps.list.outcome == 'success', steps.check.outputs.exists ==
# 'true') that are conditions, not action values, so the slice drops
# everything before the first value-producing ternary arm (the first
# 'skipped' literal: the dead-query arm the expression opens with).
# Conditions read `== 'literal'` operands; value arms read bare
# `&& 'literal'` / `|| 'literal'` productions. Strip the == operands
# first, then extract what remains as the emittable words.
BINDING_EXPR="$(printf '%s' "$BINDING_LINE" | sed -e "s/[!=]= *'[a-z]*'//g")"
BINDING_WORDS="$(printf '%s' "$BINDING_EXPR" | grep -oE "'[a-z-]+'" | tr -d "'" | sort -u || true)"
for word in $BINDING_WORDS; do
  if grep -qxF "$word" <<< "$MEMBERS"; then
    pass "the workflow's ${word} literal is a vocabulary member"
  else
    fail "the workflow's ${word} literal is not a vocabulary member" \
      "the PATROL_ACTION binding can emit a word the mode's validation refuses, so every run carrying that arm reddens at the summary step; add the word to the vocabulary (constant, case spelling and usage block, in the same PR) or fix the binding"
  fi
done

# Case 4: the workflow binding's emitted words COVER the filing and
# clean-window arms (the derivation guard's inverse): a binding that
# stopped emitting clean-window words entirely would pass case 3
# while leaving the record's clean-window readings unreachable.
for required in commented filed clean-window-all-clear clean-window-no-tracker skipped; do
  if grep -qF "'$required'" <<< "$BINDING_LINE"; then
    pass "the workflow binding still carries the ${required} arm"
  else
    fail "the workflow binding lost the ${required} arm" \
      "the record's ${required} reading is no longer reachable from the workflow; if the arm was deliberately retired, remove it from the vocabulary (constant, case, usage block and this pin) in the same PR"
  fi
done

# Case 5: the burst-suite corpus binds only real values. The
# behavior suite is the fourth surface: pre-#1818 it pinned the
# wrong vocabulary (PATROL_ACTION=clean_window on a pass arm, a
# value the workflow cannot produce), so a green suite and a lying
# doc coexisted. The corpus's PATROL_ACTION values must all be
# vocabulary members (comment stays allowed on burst: the documented
# by-hand command's word).
BURST_SUITE="$ROOT/scripts/__tests__/startup-failure-patrol.burst.test.sh"
if [ -f "$BURST_SUITE" ]; then
  pass "the burst behavior suite exists beside its script"
else
  fail "the burst behavior suite is missing" \
    "the patrol script is CI-gated through its test; a missing suite means the validated half is unguarded"
fi
# The corpus walk reads only the EMIT-EXPECTING arms: a line that
# asserts the refusal (expects exit 1 and no PATROL_SUMMARY line)
# deliberately binds an out-of-vocabulary value - that is the
# red-first evidence for the validation itself, not a corpus pin of
# the wrong vocabulary. Such lines carry the refusal marker comment
# on the section header above them (19b/19c's shape), so the walk
# drops any PATROL_ACTION= assignment whose preceding 8 lines hold a
# refusal marker.
CORPUS_LINES="$(grep -nE 'PATROL_ACTION=[a-zA-Z_-]+' "$BURST_SUITE" || true)"
CORPUS_VALUES=""
while IFS= read -r match; do
  lineno="${match%%:*}"
  value="${match#*:}"
  value="${value#*PATROL_ACTION=}"
  value="${value%% *}"
  context="$(sed -n "$((lineno > 16 ? lineno - 16 : 1)),${lineno}p" "$BURST_SUITE")"
  if printf '%s' "$context" | grep -qE 'refuses an out-of-vocabulary|refuses an incoherent'; then
    continue
  fi
  CORPUS_VALUES="$CORPUS_VALUES $value"
done <<< "$CORPUS_LINES"
for value in $CORPUS_VALUES; do
  if grep -qxF "$value" <<< "$MEMBERS"; then
    pass "the burst suite's ${value} corpus value is in vocabulary"
  else
    fail "the burst suite binds ${value}, outside the vocabulary" \
      "the corpus pins a value the mode now refuses, so the suite's own arm reddens; re-point the arm at a real workflow value (mcp #1818's lesson: the tests must pin the drift, not the wrong vocabulary)"
  fi
done

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
