#!/bin/bash
# scripts/__tests__/fold-cron-window-drift.test.sh
#
# Drift test pinning the changelog-unreleased-fold workflow's cron to
# run BEFORE the release cluster it exists to serve, and its own
# design comment to stop claiming the opposite of what the clock
# says.
#
# The defect this suite closes (the untracked half of the #1742/#1743/
# #1764 arming class): the fold workflow's header comment says "The
# cron is offset from the 05:00/08:00 release cluster so the fold
# lands well before any tag window and never contends the same
# minute", but 06:43 UTC is 1h43m AFTER the 05:00 UTC release crons
# (release.yml's nightly `0 5 * * *` and weekly `0 5 * * 0`), not
# before them. The fold is the automation that empties the
# [Unreleased] block the release's `Changelog pre-flight` gate reds
# on (#1596), so a fold that fires after the tag attempt cannot
# clear that gate for the window it is in: on every Sunday whose
# pre-Sunday merges armed the gate, the weekly reds at the
# pre-flight, and the remedy had to be delivered by hand (#1742,
# #1743 and #1764, three consecutive hand folds in the v0.9.28 and
# v0.9.29 windows, while the scheduled fold stood by until 06:43 -
# after the 05:00 tag attempt had already failed). Moving the cron
# ahead of the release cluster (before 05:00 UTC) makes the daily
# fold land before every nightly tag attempt and before the weekly
# stable's tag attempt alike, which is the only ordering in which
# "the automation empties the block the gate reds on" is true
# end-to-end. The #1740 App-token half (fold PRs held at
# action_required) is a separate defect with its own tracker: this
# suite does not pin the PR authorship, only the clock.
#
# What is wrong is not the offset itself (avoiding the same minute as
# another workflow is right); it is the DIRECTION of the offset
# relative to the consumer. The release cluster is the fold's
# deadline, not its neighbor to avoid.
#
# Cases:
#   1. the fold workflow's cron hour is strictly before release.yml's
#      release cron hour (a fold that fires at or after the tag
#      attempt cannot serve the gate; same-hour crons contend the
#      same minute the design comment says it avoids);
#   2. the fold cron's minute differs from the release cron's minute
#      (the no-contention half of the design comment, kept true in
#      the new ordering);
#   3. the fold workflow's header comment no longer carries the
#      false "lands well before any tag window" claim shape for a
#      post-release cron, and states the before-the-release ordering
#      instead - a comment that misstates the clock sends the next
#      reader of the design away from the arming class it names;
#   4. the two runbook surfaces that state the fold's run time
#      (release-rollback.md's fold paragraph and the CI-incidents
#      runbook's twelfth-workflow paragraph) name the same time the
#      workflow's cron actually fires, in HH:MM UTC form - a runbook
#      that names a time the workflow no longer fires is the exact
#      stale-claim class the scheduled-workflow doc-drift suites
#      exist for;
#   5. red-first documentation: the release-rollback.md paragraph
#      still records WHY the fold runs before the release cluster
#      (the arming class it exists to drain), so a responder reading
#      the remedy path knows the ordering is load-bearing, not
#      cosmetic.
#
# Extraction shape: the crons are read from the workflows' own
# `schedule:` blocks (the `cron: 'M H * * *'` line, single-quoted or
# double-quoted), and the runbook times from the HH:MM pattern
# nearest the fold workflow's name in each paragraph. Comment lines
# are NOT stripped for case 3 (the claim under test is itself a
# comment) and ARE the subject; for cases 1/2 only the executed
# `cron:` lines are read.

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
FOLD_WF="$ROOT/.github/workflows/changelog-unreleased-fold.yml"
RELEASE_WF="$ROOT/.github/workflows/release.yml"
ROLLBACK_RUNBOOK="$ROOT/runbooks/release-rollback.md"
CI_RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"

if [ ! -f "$FOLD_WF" ]; then
  echo "fold-cron-window-drift.test.sh: fold workflow not found at $FOLD_WF" >&2
  exit 2
fi
if [ ! -f "$RELEASE_WF" ]; then
  echo "fold-cron-window-drift.test.sh: release workflow not found at $RELEASE_WF" >&2
  exit 2
fi
if [ ! -f "$ROLLBACK_RUNBOOK" ]; then
  echo "fold-cron-window-drift.test.sh: release-rollback runbook not found at $ROLLBACK_RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CI_RUNBOOK" ]; then
  echo "fold-cron-window-drift.test.sh: CI-incidents runbook not found at $CI_RUNBOOK" >&2
  exit 2
fi

echo ""
echo "fold-cron-window-drift (fold workflow cron vs the release cluster it serves)"
echo "──────────────────────────────────────────────────────────────────────────"

# The fold workflow's executed cron line, quote-insensitive (the file
# has used single quotes since it landed; a formatter could switch).
FOLD_CRON="$(grep -E "^[[:space:]]*-[[:space:]]*cron:" "$FOLD_WF" | head -1 | sed -E "s/^[[:space:]]*-[[:space:]]*cron:[[:space:]]*['\"]([^'\"]+)['\"].*$/\1/")"
if [ -z "$FOLD_CRON" ]; then
  echo "fold-cron-window-drift.test.sh: no cron: line found in $FOLD_WF" >&2
  exit 2
fi
FOLD_MINUTE="$(printf '%s' "$FOLD_CRON" | awk '{print $1}')"
FOLD_HOUR="$(printf '%s' "$FOLD_CRON" | awk '{print $2}')"

# release.yml's first scheduled cron (the nightly `0 5 * * *`; the
# weekly shares its 05:00 slot, so one read covers both tag
# attempts).
RELEASE_CRON="$(grep -E "^[[:space:]]*-[[:space:]]*cron:" "$RELEASE_WF" | head -1 | sed -E "s/^[[:space:]]*-[[:space:]]*cron:[[:space:]]*['\"]([^'\"]+)['\"].*$/\1/")"
if [ -z "$RELEASE_CRON" ]; then
  echo "fold-cron-window-drift.test.sh: no cron: line found in $RELEASE_WF" >&2
  exit 2
fi
RELEASE_MINUTE="$(printf '%s' "$RELEASE_CRON" | awk '{print $1}')"
RELEASE_HOUR="$(printf '%s' "$RELEASE_CRON" | awk '{print $2}')"

# Case 1: the fold fires strictly before the release cluster. The
# fold empties the [Unreleased] block the release's pre-flight gate
# reds on; a fold at or after the tag attempt (06:43 vs 05:00, the
# pre-fix state) cannot serve the window it is in, which is the
# three-hand-fold class (#1742/#1743/#1764). Strictly before on the
# hour is the pin: same-hour firing contends the release minute (and
# the fold's PR must clear CI before the tag attempt even on a fast
# merge, so more than the minute belongs to the release side).
if [ "$FOLD_HOUR" -lt "$RELEASE_HOUR" ]; then
  pass "fold cron hour $FOLD_HOUR is before the release cluster hour $RELEASE_HOUR"
else
  fail "fold cron hour $FOLD_HOUR is not before the release cluster hour $RELEASE_HOUR" \
    "the fold fires at or after the tag attempt (cron '$FOLD_CRON' vs release '$RELEASE_CRON'), so it cannot empty the [Unreleased] block the Changelog pre-flight gate reds on before the tag is attempted - the #1742/#1743/#1764 hand-fold class; move the fold cron to an hour strictly before the release cluster's and carry this pin in the same PR"
fi

# Case 2: the minute differs from the release minute (the
# no-contention half of the design comment, still true).
if [ "$FOLD_MINUTE" != "$RELEASE_MINUTE" ]; then
  pass "fold cron minute $FOLD_MINUTE differs from the release minute $RELEASE_MINUTE (no same-minute contention)"
else
  fail "fold cron minute equals the release minute ($FOLD_MINUTE)" \
    "the design comment's no-contention claim: keep the fold's minute offset from the release cluster's minute while moving its hour before the release hour"
fi

# Case 3: the design comment states the before-the-release ordering.
# The pre-fix comment claimed the cron was "offset from the
# 05:00/08:00 release cluster so the fold lands well before any tag
# window" while the clock said 06:43 (after, not before) - a comment
# that contradicts the clock sends the next reader away from the
# arming class it names. The pin holds the comment to the ordering
# the clock actually keeps: the stable fragment names the release
# cluster and lands-before.
COMMENT_JOINED="$(grep -v '^[[:space:]]*$' "$FOLD_WF" | tr '\n' ' ' | tr -s ' ')"
if printf '%s' "$COMMENT_JOINED" | grep -qiE 'lands (well )?before (any|the) (tag|release)' \
   && [ "$FOLD_HOUR" -lt "$RELEASE_HOUR" ]; then
  pass "the design comment's lands-before claim matches the clock (fold hour $FOLD_HOUR before release hour $RELEASE_HOUR)"
elif printf '%s' "$COMMENT_JOINED" | grep -qiE 'lands (well )?before (any|the) (tag|release)'; then
  fail "the design comment claims the fold lands before the tag window but the cron fires after it" \
    "the comment and the clock disagree (fold '$FOLD_CRON' vs release '$RELEASE_CRON'): either move the cron before the release cluster or rewrite the comment to state the actual ordering; a design comment that misstates the clock sends the next reader away from the arming class it names"
else
  fail "the design comment no longer states the lands-before-the-release ordering" \
    "restore the ordering statement (the fold fires before the release cluster so its fold reaches main before the tag attempt) in the same PR that sets the cron, so the comment and this pin cannot drift apart"
fi

# Case 4: the two runbook surfaces name the time the cron fires.
# Each runbook states the fold's run time in HH:MM form beside the
# workflow's name; after a cron move both must carry the new time in
# the same PR (the stale-claim class the scheduled-workflow
# doc-drift suite exists for, applied to the time itself).
fold_hhmm="$(printf '%02d:%02d' "$FOLD_HOUR" "$FOLD_MINUTE")"

# release-rollback.md's fold paragraph: the sentence naming the
# workflow and its daily time, newline-joined first because the
# sentence wraps mid-phrase ("runs" ends a line, "the fold daily at"
# starts the next - the same join the sibling drift suites use).
ROLLBACK_JOINED_PRE="$(printf '%s' "$(cat "$ROLLBACK_RUNBOOK")" | tr '\n' ' ' | tr -s ' ')"
ROLLBACK_TIME="$(printf '%s' "$ROLLBACK_JOINED_PRE" | grep -oE 'runs the fold daily at [0-9]{2}:[0-9]{2} UTC' | grep -oE '[0-9]{2}:[0-9]{2}' | head -1 || true)"
if [ "$ROLLBACK_TIME" = "$fold_hhmm" ]; then
  pass "release-rollback.md names the fold's actual run time ($fold_hhmm UTC)"
else
  fail "release-rollback.md names the fold time as ${ROLLBACK_TIME:-none} but the cron fires $fold_hhmm UTC" \
    "carry the runbook time in the same PR as the cron move: a remedy paragraph that names a time the workflow no longer fires sends the responder to the Actions tab at the wrong hour"
fi

# The CI-incidents runbook's twelfth-workflow paragraph: the same
# HH:MM beside changelog-unreleased-fold.yml. The paren group is not
# required to close after "UTC" (the twelfth-workflow sentence adds
# the ordering rationale inside the parens); only the HH:MM that
# follows the workflow's name in the "(daily, ...)" fragment counts.
CI_TIME="$(grep -oE 'changelog-unreleased-fold\.yml[^.]*\(daily,? [0-9]{2}:[0-9]{2} UTC' "$CI_RUNBOOK" | grep -oE '[0-9]{2}:[0-9]{2}' | head -1 || true)"
if [ "$CI_TIME" = "$fold_hhmm" ]; then
  pass "ci-incidents-and-escalation.md names the fold's actual run time ($fold_hhmm UTC)"
else
  fail "ci-incidents-and-escalation.md names the fold time as ${CI_TIME:-none} but the cron fires $fold_hhmm UTC" \
    "carry the twelfth-workflow paragraph's time in the same PR as the cron move (the scheduled-workflow doc-drift suite pins the enumeration; this pin adds the time)"
fi

# Case 5: the ordering is recorded as load-bearing in the rollback
# runbook. The remedy paragraph must still say the fold lands before
# the release window (the WHY of the cron move), not merely name the
# time; a future refactor that moves the cron back for cosmetic
# reasons then fails case 1 AND loses this record.
ROLLBACK_JOINED="$(printf '%s' "$(cat "$ROLLBACK_RUNBOOK")" | tr '\n' ' ' | tr -s ' ')"
if printf '%s' "$ROLLBACK_JOINED" | grep -qiE 'before (the|any|its) (Sunday |weekly |nightly )?(tag|release|05:00)'; then
  pass "release-rollback.md records the before-the-release ordering as the fold's purpose"
else
  fail "release-rollback.md no longer records the before-the-release ordering" \
    "the fold paragraph should state that the fold runs before the release window so its result reaches main before the tag attempt (the arming class it drains); restore the statement in the same PR as this pin"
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
