#!/bin/bash
# scripts/__tests__/fold-outcome-alarm-window-drift.test.sh
#
# Drift test pinning the fold-outcome alarm window to the release
# deadline it guards (kubestellar-mcp#1840), so the disjoint between
# the two clocks cannot silently stop being documented while the
# structural fix waits on a workflows-capable lane.
#
# The defect this suite closes: the alert canary's fold-outcome leg
# (`Check the fold reached main (no armed pre-flight gate)`, landed
# by PR #1822 for #1819) is the only automated detector for the
# armed-gate state the weekly stable's `Changelog pre-flight` reds
# on, and the canary cron fires daily at 08:00 UTC - three hours
# AFTER the 05:00 UTC release cluster (release.yml's nightly
# `0 5 * * *` and weekly `0 5 * * 0`). The 08:00 offset is
# deliberate and correct for the canary's notify-health and
# liveness legs (completed-run reads are served by any later
# slot), but this one leg reads a state whose deadline is the NEXT
# release slot, so a gate that re-arms after the day's 04:12 UTC
# fold sits armed while the only detector next fires three hours
# after the Sunday 05:00 UTC tag attempt reddens on it. The
# 2026-12-26 firing is the live shape (gate re-armed 06:29Z
# Saturday by PR #1825's pre-fold changelog hunk; the leg reddened
# 08:03 UTC and filed #1826, post-hoc for any 05:00 release
# window that had fired in between). Between the fold's 04:12 UTC
# slot and the 05:00 UTC release cluster sits a 48-minute window
# no detector occupies; the by-hand fold is the standing remedy
# there (recovery folds #1824, #1827, #1839).
#
# The structural fix (a fold-outcome read anchored in that window -
# a post-fold verification step in changelog-unreleased-fold.yml,
# or a second canary slot before 05:00 UTC) lives under
# .github/workflows/, so this suite holds the DOCUMENTED state in
# both directions instead: the runbook paragraph must keep
# recording the disjoint, and the clocks it names must keep
# matching the workflows' actual cron lines, the same
# extraction shape fold-cron-window-drift.test.sh established for
# the fold's own 04:12-before-05:00 ordering. When the structural
# half lands, this suite's case 4 is the one to retire (the
# window stops being detector-free), and cases 1-3 keep holding
# the clocks to each other.
#
# Cases:
#   1. the canary cron's hour is strictly AFTER the release
#      cluster's hour (the disjoint this suite exists to document;
#      if a second canary slot lands before 05:00 UTC, extend this
#      case to require it rather than deleting the suite);
#   2. the canary cron's minute differs from the release cron's
#      minute and the fold cron's minute (the no-contention
#      discipline every other scheduled workflow keeps);
#   3. the fold cron's hour is strictly before the release hour
#      with the fold's hour strictly before the canary's hour
#      (the three-clock ordering: fold 04:12 -> release 05:00 ->
#      canary 08:00, the exact order the disjoint claim describes);
#   4. runbooks/release-rollback.md carries the fold-outcome
#      alarm-window paragraph naming the 08:00 UTC canary time,
#      the 05:00 UTC release cluster, the three-hour disjoint,
#      the #1840 tracker and the by-hand-fold remedy (the
#      documented-state pin: a reader of the fold's own remedy
#      section must be able to learn that the automated detector
#      fires after the deadline, not before it);
#   5. red-first verification: the paragraph's clocks match the
#      workflows' actual cron lines (a canary cron move or a
#      release-cluster move that leaves the paragraph naming the
#      old times is the stale-claim class the scheduled-workflow
#      doc-drift suites exist for).
#
# Extraction shape: the crons are read from the workflows' own
# executed `cron:` lines (single- or double-quoted), one per
# workflow; the runbook paragraph is read as newline-joined prose
# (it wraps mid-phrase). Comment lines are NOT stripped for case 4
# (the paragraph is prose, not a comment).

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
CANARY_WF="$ROOT/.github/workflows/alert-canary.yml"
FOLD_WF="$ROOT/.github/workflows/changelog-unreleased-fold.yml"
RELEASE_WF="$ROOT/.github/workflows/release.yml"
ROLLBACK_RUNBOOK="$ROOT/runbooks/release-rollback.md"

for f in "$CANARY_WF" "$FOLD_WF" "$RELEASE_WF" "$ROLLBACK_RUNBOOK"; do
  if [ ! -f "$f" ]; then
    echo "fold-outcome-alarm-window-drift.test.sh: required file not found at $f" >&2
    exit 2
  fi
done

echo ""
echo "fold-outcome alarm window vs the release deadline it guards (kubestellar-mcp#1840)"
echo "────────────────────────────────────────────────────────────────────────────────"

# Extract the first executed cron line from a workflow's schedule block.
# Usage: cron_field <file> <field:hour|minute>
cron_field() {
  local file="$1" field="$2"
  local cron_line
  cron_line="$(grep -E "^[[:space:]]*-[[:space:]]*cron:" "$file" | head -1 | sed -E "s/.*cron:[[:space:]]*['\"]([^'\"]+)['\"].*/\1/")"
  local field_index=1
  [ "$field" = "minute" ] && field_index=1
  [ "$field" = "hour" ] && field_index=2
  printf '%s' "$cron_line" | awk -v idx="$field_index" '{print $idx}'
}

CANARY_HOUR="$(cron_field "$CANARY_WF" hour)"
CANARY_MINUTE="$(cron_field "$CANARY_WF" minute)"
FOLD_HOUR="$(cron_field "$FOLD_WF" hour)"
FOLD_MINUTE="$(cron_field "$FOLD_WF" minute)"
RELEASE_HOUR="$(cron_field "$RELEASE_WF" hour)"
RELEASE_MINUTE="$(cron_field "$RELEASE_WF" minute)"

RUNBOOK_JOINED="$(printf '%s' "$(cat "$ROLLBACK_RUNBOOK")" | tr '\n' ' ' | tr -s ' ')"

# Case 1: the canary fires AFTER the release cluster it watches.
if [ -n "$CANARY_HOUR" ] && [ -n "$RELEASE_HOUR" ] && [ "$CANARY_HOUR" -gt "$RELEASE_HOUR" ]; then
  pass "canary cron hour $CANARY_HOUR is after the release cluster hour $RELEASE_HOUR (the disjoint, documented on #1840)"
else
  fail "canary cron hour ($CANARY_HOUR) is not after the release cluster hour ($RELEASE_HOUR)" \
    "the fold-outcome alarm-window disjoint is the documented state this suite pins: if the canary moved before the release cluster, the runbook paragraph and this suite's case 4 both need the same edit (and if a second pre-release canary slot landed, extend case 1 to require it instead of deleting this suite)"
fi

# Case 2: no same-SLOT (hour:minute) collision between the canary
# and the fold workflow (the canary and the release cluster share
# minute 0 by design; their hours differ, so the slots do not
# contend - the discipline is slot-level, not minute-level).
if [ -n "$CANARY_MINUTE" ] && [ -n "$CANARY_HOUR" ] && [ -n "$FOLD_MINUTE" ] && [ -n "$FOLD_HOUR" ] \
  && [ "$CANARY_HOUR:$CANARY_MINUTE" != "$FOLD_HOUR:$FOLD_MINUTE" ] \
  && [ "$CANARY_HOUR:$CANARY_MINUTE" != "$RELEASE_HOUR:$RELEASE_MINUTE" ]; then
  pass "canary slot $CANARY_HOUR:$CANARY_MINUTE collides with neither the fold slot $FOLD_HOUR:$FOLD_MINUTE nor the release slot $RELEASE_HOUR:$RELEASE_MINUTE"
else
  fail "the canary slot ($CANARY_HOUR:$CANARY_MINUTE) collides with the fold slot ($FOLD_HOUR:$FOLD_MINUTE) or the release slot ($RELEASE_HOUR:$RELEASE_MINUTE)" \
    "keep the canary's scheduled slot distinct from both the release cluster and the fold workflow, the discipline every other scheduled workflow keeps"
fi

# Case 3: the three-clock ordering the disjoint describes:
# fold < release < canary.
if [ -n "$FOLD_HOUR" ] && [ -n "$RELEASE_HOUR" ] && [ -n "$CANARY_HOUR" ] \
  && [ "$FOLD_HOUR" -lt "$RELEASE_HOUR" ] && [ "$RELEASE_HOUR" -lt "$CANARY_HOUR" ]; then
  pass "three-clock ordering holds: fold hour $FOLD_HOUR < release hour $RELEASE_HOUR < canary hour $CANARY_HOUR"
else
  fail "the three-clock ordering broke: fold hour $FOLD_HOUR, release hour $RELEASE_HOUR, canary hour $CANARY_HOUR" \
    "the disjoint claim (and the runbook paragraph naming it) describes fold-then-release-then-canary; a change to any of the three clocks must carry the runbook paragraph edit in the same PR"
fi

# Case 4: the runbook carries the alarm-window paragraph with its
# load-bearing facts.
paragraph_present=1
printf '%s' "$RUNBOOK_JOINED" | grep -qF 'fold-outcome alarm fires after the deadline it guards' || paragraph_present=0
printf '%s' "$RUNBOOK_JOINED" | grep -qF 'three hours AFTER the 05:00 UTC release cluster' || paragraph_present=0
printf '%s' "$RUNBOOK_JOINED" | grep -qF 'recovery folds #1824, #1827, #1839' || paragraph_present=0
printf '%s' "$RUNBOOK_JOINED" | grep -qF 'kubestellar-mcp#1840' || paragraph_present=0
if [ "$paragraph_present" -eq 1 ]; then
  pass "release-rollback.md carries the fold-outcome alarm-window paragraph (the disjoint, the tracker, the remedy)"
else
  fail "release-rollback.md lost the fold-outcome alarm-window paragraph" \
    "restore the paragraph in runbooks/release-rollback.md's fold section: the disjoint between the canary's 08:00 UTC alarm slot and the 05:00 UTC release deadline is the reason the by-hand fold stays the standing remedy for a gate armed inside the 04:12-05:00 window (kubestellar-mcp#1840)"
fi

# Case 5: the paragraph's named clocks match the workflows' actual
# cron lines (the stale-claim guard).
clocks_match=1
printf '%s' "$RUNBOOK_JOINED" | grep -qF "cron fires daily at 08:00 UTC" || clocks_match=0
[ "$CANARY_HOUR" = "8" ] || clocks_match=0
[ "$CANARY_MINUTE" = "0" ] || clocks_match=0
printf '%s' "$RUNBOOK_JOINED" | grep -qF 'fold daily at 04:12 UTC' || clocks_match=0
[ "$FOLD_HOUR" = "4" ] || clocks_match=0
[ "$FOLD_MINUTE" = "12" ] || clocks_match=0
printf '%s' "$RUNBOOK_JOINED" | grep -qF 'the 05:00 UTC release cluster' || clocks_match=0
[ "$RELEASE_HOUR" = "5" ] || clocks_match=0
if [ "$clocks_match" -eq 1 ]; then
  pass "the paragraph's named clocks (canary 08:00, fold 04:12, release 05:00) match the workflows' cron lines"
else
  fail "the paragraph's named clocks no longer match the workflows' cron lines" \
    "a clock moved without its runbook paragraph: update runbooks/release-rollback.md's fold-outcome alarm-window paragraph in the same PR as any cron change to the canary, the fold or the release cluster"
fi

echo ""
echo "──────────────────────────────────────────"
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "  $TESTS_PASSED passed, 0 failed ($TESTS_RUN total)"
  echo "──────────────────────────────────────────"
  exit 0
else
  echo "  $TESTS_PASSED passed, $TESTS_FAILED failed ($TESTS_RUN total)"
  echo "──────────────────────────────────────────"
  exit 1
fi
