#!/bin/bash
# scripts/__tests__/stuck-queued-wiring-doc-drift.test.sh
#
# Drift tests for the wiring state of the `stuck-queued-count` mode
# (kubestellar-mcp#1551's script half, landed PR #1552; the workflow
# half is specced on kubestellar-mcp#1567 after #1551 and #1557 each
# closed while the half stayed unlanded). The mode detects the
# run-that-never-starts class - a workflow run that enters `queued`
# and never starts has no conclusion, no jobs and no events, so the
# canary's notify-job reads, the patrol's `startup_failure` queries
# and every `notify` alert are blind to it - and it is CI-tested dead
# code from the workflow layer's perspective until a workflow step
# invokes it.
#
# The runbook's manual safeguard item 12 is the one paragraph that
# records which of the two states the repository is in: unwired ("No
# workflow invokes the detector mode yet ... until then this paragraph
# and the mode are the coverage") or wired (the caveat flipped to name
# the `Check for stuck queued runs` step). Neither state is wrong on
# its own; what is wrong is the two halves disagreeing, in either
# direction:
#
#   - a canary carrying the step while item 12 still says nothing
#     invokes the mode tells a responder there is no automated
#     detection when there is, so they keep hand-running a count the
#     canary already takes;
#   - a runbook that flips its caveat to name the step before the step
#     lands (or after a refactor silently drops it) documents
#     coverage that does not exist - the exact false-coverage shape
#     safeguard 8's own history (#1444) and the #1546 stale-sentence
#     fix both paid for.
#
# These pins are source-driven in both directions, the same shape the
# scheduled-workflow-doc-drift and alert-canary-staleness-doc-drift
# suites use: the wired state is read from `.github/workflows/
# alert-canary.yml` (does it carry a step invoking the mode?), and the
# documented state from item 12's paragraph (does it still carry the
# unwired caveat sentence?). A mismatch fails with the PR that causes
# it, so the workflow half of #1567 cannot land without its runbook
# flip (which is why the mode's wiring PR carries both files), and a
# future refactor cannot drop the step and leave the runbook claiming
# coverage (the #1557 lineage: two trackers closed over exactly this
# unheld state).
#
# The step-detection anchor is the mode invocation itself
# (`stuck-queued-count`) anywhere in the canary file, not the step's
# `- name:` line: the name is presentation, the invocation is the
# wiring, and a renamed step that still invokes the mode is wired
# while a same-named step that does not is not.
#
# The item-12 anchor is the caveat sentence's stable fragment, not its
# line numbers: the paragraph wraps, and the caveat is what flips when
# the wiring lands, so both directions of the flip are pinned by one
# fragment each ("No workflow invokes the detector mode yet" for
# unwired, the step-name fragment `Check for stuck queued runs` for
# wired).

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
# Since the #1796 patrol split the suite is nine family parts
# (startup-failure-patrol.<part>.test.sh) sharing one helpers
# scaffold. The existence pin matches the parts by their family glob
# (the pr-target-burst shape, quoted so shellcheck keeps it a literal
# pattern): any surviving part satisfies the pin, a deleted part is
# still caught by the mode-registry drift suite's case-3 corpus
# walk, and a suite wholly retired by a future split must repoint
# this glob in the same PR.

if [ ! -f "$RUNBOOK" ]; then
  echo "stuck-queued-wiring-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "stuck-queued-wiring-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "stuck-queued-wiring-doc-drift (runbook item 12 vs alert-canary.yml wiring)"
echo ""

# The wired state: any canary step invoking the mode. The mode prints
# one run_count line, so a workflow that merely mentions the mode in a
# comment without invoking it would still match a looser grep; the
# anchor is the invocation text `startup_failure_patrol.sh
# stuck-queued-count`, which no comment carries (the file's comments
# name the mode as `stuck-queued-count` alone).
CANARY_INVOKE="$(grep -c 'startup_failure_patrol\.sh stuck-queued-count' "$CANARY" || true)"

# The documented state, sliced to item 12's paragraph so a stale
# caveat sentence elsewhere in the runbook cannot satisfy the pin (the
# #1546 lesson: a claim phrase in the wrong paragraph reads as
# coverage). The slice runs from item 12's stable opening to the next
# list item or section heading, whichever comes first.
ITEM12_START="$(grep -nF 'A run that enters `queued` and never starts is invisible to every' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$ITEM12_START" ]; then
  echo "stuck-queued-wiring-doc-drift.test.sh: manual safeguard item 12 not found in $RUNBOOK" >&2
  exit 2
fi
ITEM12_END="$(awk -v s="$ITEM12_START" 'NR > s && (/^ [0-9]+\. \*\*/ || /^## / || /^### /){print NR; exit}' "$RUNBOOK")"
if [ -z "$ITEM12_END" ]; then ITEM12_END="$(wc -l < "$RUNBOOK")"; fi
ITEM12="$(sed -n "${ITEM12_START},${ITEM12_END}p" "$RUNBOOK")"

# Newline-joined before matching, the same shape the sibling drift
# suites use for wrapped sentences (scheduled-workflow-doc-drift joins
# the section for cases 3/5/6, the #1546 fix): the unwired caveat
# wraps mid-sentence ("No workflow invokes the" ends one line,
# "detector mode yet" starts the next), so a per-line record can never
# see both halves of the sentence it must judge. Joining on spaces
# (not removing them) keeps the fragment boundaries intact, and the
# follow-on squeeze collapses the runbook's hanging indentation so a
# fragment split by exactly one wrapped line still matches (the raw
# join leaves the wrapped line's leading spaces between the halves:
# "invokes the    detector mode").
ITEM12_JOINED="$(printf '%s' "$ITEM12" | tr '\n' ' ' | tr -s ' ')"

ITEM12_UNWIRED_CAVEAT="$(printf '%s' "$ITEM12_JOINED" | grep -cF 'No workflow invokes the detector mode yet' || true)"
ITEM12_WIRED_CAVEAT="$(printf '%s' "$ITEM12_JOINED" | grep -cF 'Check for stuck queued runs' || true)"

# Case 1: the two states agree. Exactly one of {canary wired,
# runbook wired} must hold; the cross product is four states and two
# of them are drift. This is the pin that makes the workflow half of
# #1567 carry its runbook flip in the same PR, and holds the wired
# state once it lands.
if [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM12_WIRED_CAVEAT" -gt 0 ]; then
  pass "canary invokes stuck-queued-count and item 12 names the wired step (states agree: wired)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM12_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary does not invoke the mode and item 12 carries the unwired caveat (states agree: unwired, kubestellar-mcp#1567's open half)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM12_WIRED_CAVEAT" -gt 0 ]; then
  fail "item 12 names a wired step but the canary does not invoke the mode" \
    "the runbook documents coverage that does not exist; either land the Check for stuck queued runs step (kubestellar-mcp#1567 carries the exact spec) or restore the unwired caveat, in the same PR as this test's expectations"
elif [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM12_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary invokes the mode but item 12 still says nothing invokes it" \
    "flip item 12's caveat to name the Check for stuck queued runs step in the same PR that lands the step, so the runbook stops telling responders to hand-run a count the canary already takes"
else
  fail "item 12 carries neither the unwired caveat nor the wired step name" \
    "the paragraph no longer records the wiring state at all; restore one of the two caveat forms (kubestellar-mcp#1567 records both) in the same PR as this test's expectations"
fi

# Case 2: the documented backstop command stays real. Item 12's
# by-hand count is the manual backstop while the mode is unwired (and
# the between-canary-runs backstop after it lands), so the command it
# prints must keep naming the script that exists. The patrol's own
# citation rotted exactly this way before (#1405's citation of an
# unlanded workflow).
if [ -f "$PATROL_SCRIPT" ]; then
  pass "scripts/startup_failure_patrol.sh exists, as item 12's backstop command cites"
else
  fail "scripts/startup_failure_patrol.sh not found" \
    "item 12's by-hand count names it as the backstop; remove or repoint the citation and this pin in the same PR"
fi

# Case 3: the mode the backstop invokes exists in the script it names,
# and its regression suite beside it. A renamed or removed mode makes
# item 12's command fail with the script's unknown-mode message, and
# nothing else in this suite would catch that (case 1 reads only the
# wiring state, not the mode's existence).
if grep -q 'stuck-queued-count)' <<< "$PATROL_TEXT"; then
  pass "the stuck-queued-count mode exists in the patrol script"
else
  fail "the stuck-queued-count mode vanished from scripts/startup_failure_patrol.sh" \
    "item 12's backstop command invokes it by name; repoint the paragraph (and the canary step, if wired) in the same PR"
fi
if ls "$ROOT"/scripts/__tests__/startup-failure-patrol.*.test.sh >/dev/null 2>&1; then
  pass "the patrol's regression suite exists beside its script"
else
  fail "no scripts/__tests__/startup-failure-patrol.*.test.sh part found" \
    "the patrol script is CI-gated only through its test; a missing suite means the tested half is unguarded"
fi

# Case 4: while the mode is UNWIRED, item 12 keeps naming the live
# tracker for the workflow half. The half lost two trackers to closing
# keywords (#1551 via #1552's Fixes, #1557 via #1562's Closes while the
# half stayed unlanded); the re-filed #1567 is the live carrier of the
# wiring spec, and the paragraph's caveat sentence is where a reader
# lands when the wiring is missing, so the citation is what makes the
# gap actionable rather than merely described. The same rule the burst
# suite's case 15 holds for the patrol's own gap (#1405). The pin is
# conditional on the unwired state by design: once the step lands and
# case 1 flips to wired, the citation retires with the caveat it rides
# on (the spec on #1567 lands both edits in one PR), and a stale
# citation surviving into the wired state would point a responder at a
# closed gap - the mirror of citing a closed tracker for an open one.
# The citation greps use herestrings, not printf pipes into grep -q,
# the convention the sibling drift suites adopted for the same reason
# (scheduled-workflow-doc-drift's SC2337 note): under set -euo
# pipefail a pipe's exit code is subject to the SIGPIPE race.
if [ "$CANARY_INVOKE" -eq 0 ]; then
  if grep -qF 'issues/1567' <<< "$ITEM12_JOINED"; then
    pass "item 12's caveat cites the live tracker #1567 for the unwired half"
  else
    fail "item 12 no longer cites #1567 as the live tracker for the unwired half" \
      "the caveat sentence is where a reader lands when the wiring is missing; repoint it at the live tracker (or flip it with the step, which retires the citation) in the same PR"
  fi
else
  if grep -qF 'issues/1567' <<< "$ITEM12_JOINED"; then
    fail "item 12 still cites the wiring tracker #1567 after the step landed" \
      "the citation rides the unwired caveat it was cut from; retire it with the caveat flip in the same PR that lands the step, so the wired state does not point at a closed gap"
  else
    pass "the wiring citation retired with the caveat when the step landed"
  fi
fi

# Case 5: the sweep's 409 semantics stays corrected (#1599, the
# console #25804 sibling). The first record-bearing sweep (2026-12-13
# canary run 49085096806) answered 409 on its one zombie nobody else
# could have cancelled, and the run stayed queued: a 409 on a run the
# server still lists queued is terminal residue the endpoint cannot
# move, not a convergent re-run. The runbook's sweep paragraph and the
# mode's output vocabulary are pinned in BOTH directions: the
# falsified "409/404 answer counts as done" wording must stay out of
# the runbook, and the refusal reading (terminal residue, the
# refused_count leg, the manual-fallback limit) must stay in - a
# responder reading only item 12 needs to know the manual cancel
# returns the same 409 for refused residue.
if grep -qF 'a 409/404 answer counts as done' "$RUNBOOK"; then
  fail "item 12 no longer reads a 409 as already-done" \
    "the first record-bearing sweep (2026-12-13 run 49085096806, issue #1599) proved a 409 lands on a run nobody cancelled: no other identity could have (agent tokens get 403), and the run stayed queued; re-introducing that reading sends a responder to re-run the manual cancel over residue that cannot move"
else
  pass "item 12 no longer reads a 409 as already-done"
fi

if grep -qF 'terminal residue' "$RUNBOOK" && \
   grep -qF 'refused_count=' "$RUNBOOK" && \
   grep -qF 'cannot clear' "$RUNBOOK" && \
   grep -qF 'refused residue either' "$RUNBOOK"; then
  pass "item 12 records the 409-refusal reading, the refused_count leg and the manual-fallback limit"
else
  fail "item 12 records the 409-refusal reading, the refused_count leg and the manual-fallback limit" \
    "without the corrected 409 semantics (terminal residue, refused_count, the manual cancel returning the same 409), a responder facing the daily stuck tracker re-runs a cancel pass that cannot clear (issue #1599)"
fi

# The mode's own output vocabulary: the refused_count leg the runbook
# now documents must exist in the script that prints it (the
# both-direction rule case 3 carries for the mode's existence).
if grep -qF 'refused_count=' <<< "$PATROL_TEXT"; then
  pass "the stuck-queued-cancel mode prints the refused_count leg"
else
  fail "the refused_count leg vanished from scripts/startup_failure_patrol.sh" \
    "item 12 documents it as the sweep's refusal vocabulary; a removed leg is a runbook/script split in the same change (issue #1599)"
fi

# Case 6: the canary's stuck step carries the workflow half of the
# #1599 correction - the REFUSED capture beside the CANCELLED one, and
# a tracker body that reports refusals as terminal residue instead of
# folding them into the cancelled count with the falsified
# permissions guess. The script half (case 5) made refused_count
# readable; this pin holds the workflow actually reading it, so a
# refactor of the stuck step cannot drop the capture line and leave
# the body interpolating an empty ${REFUSED:-unknown} - the same
# both-direction rule the wiring cases above carry for the mode
# invocation.
if grep -qF 's/^refused_count=//p' "$CANARY"; then
  pass "the canary's stuck step captures the sweep's refused_count leg"
else
  fail "the canary's stuck step no longer captures refused_count" \
    "the tracker body interpolates \${REFUSED:-unknown}, which reads 'unknown' forever without the capture line; restore the sed capture beside the CANCELLED one (issue #1599)"
fi

if grep -qF 'terminal residue, issue #1599' "$CANARY" && \
   grep -qF 'the endpoint refused' "$CANARY" && \
   grep -qF 'A refused run cannot be cancelled by hand either' "$CANARY"; then
  pass "the canary's tracker body reports 409 refusals as terminal residue, not a permissions guess"
else
  fail "the canary's tracker body lost the 409-refusal reading" \
    "without the terminal-residue wording a responder hand-cancels refused residue the endpoint will not move and re-files the contradictory body (issue #1599)"
fi

if grep -qF 'most likely a permissions change on the GITHUB_TOKEN' "$CANARY"; then
  fail "the falsified permissions guess is back in the canary's tracker body" \
    "the first record-bearing sweep's refusals were 409s (a permission change shows as 403s in the sweep output); the guess sent responders hunting a non-existent token change (issue #1599)"
else
  pass "the falsified permissions guess stays out of the canary's tracker body"
fi

# Case 7: the residue re-measure mode exists in the script AND the
# runbook documents it (#1599, the console #25807 / docs #7947
# sibling port). The count-mode re-measure re-reads the list
# endpoint's stale status field by construction (the cancel POST is
# asynchronous and #1599's terminal residue keeps status=queued
# forever), so the tracker it files daily has no end state the
# canary can reach. The mode is the fix's script half; a mode that
# vanished or a runbook that stopped documenting it is a
# script/runbook split in the same change.
if grep -q 'stuck-queued-residue-count)' <<< "$PATROL_TEXT"; then
  pass "the stuck-queued-residue-count mode exists in the patrol script"
else
  fail "the stuck-queued-residue-count mode vanished from scripts/startup_failure_patrol.sh" \
    "item 12's re-measure paragraph documents it as the post-sweep re-measure; a removed mode is a runbook/script split in the same change (issue #1599)"
fi

if grep -qF 'stuck-queued-residue-count' <<< "$ITEM12_JOINED" && \
   grep -qF 'resolved residue' <<< "$ITEM12_JOINED" && \
   grep -qF 'already_refused' <<< "$ITEM12_JOINED" && \
   grep -qF 'jobs_waiting=' <<< "$ITEM12_JOINED"; then
  pass "item 12 records the residue re-measure mode, its resolved-residue vocabulary and its jobs-remaining arm"
else
  fail "item 12 records the residue re-measure mode, its resolved-residue vocabulary and its jobs-remaining arm" \
    "without the residue-mode paragraph (resolved residue, already_refused, jobs_waiting), a responder reading item 12 re-runs the count-mode re-measure that re-reads the pre-transition state and re-files the contradictory tracker daily (issue #1599)"
fi

# Case 8: the residue re-measure's workflow-half wiring state is
# recorded in BOTH directions, the same shape case 1 holds the
# count mode's wiring to. While the canary's stuck step still
# re-measures with stuck-queued-count, item 12 must SAY so and carry
# the applying lane's one-line replacement; the moment the step
# invokes the residue mode, the caveat must flip in the same PR.
# A runbook that flips its caveat before the step lands documents
# coverage that does not exist (the #1557 lineage case 1 names); a
# runbook that keeps the caveat after the step lands points a
# responder at a gap that is closed.
CANARY_RESIDUE_INVOKE="$(grep -c 'startup_failure_patrol\.sh stuck-queued-residue-count' "$CANARY" || true)"
if [ "$CANARY_RESIDUE_INVOKE" -gt 0 ]; then
  if grep -qF 'still re-measures with' <<< "$ITEM12_JOINED" || \
     grep -qF 'COUNT_AFTER=$(scripts/startup_failure_patrol.sh stuck-queued-count)' <<< "$ITEM12_JOINED"; then
    fail "the canary invokes the residue mode but item 12 still says the count mode runs the re-measure" \
      "flip item 12's residue caveat to name the wired step in the same PR that lands the COUNT_AFTER switch, so the runbook stops describing a re-measure the canary no longer takes (issue #1599)"
  else
    pass "the canary invokes the residue mode and item 12 does not claim the count mode still runs the re-measure"
  fi
else
  if grep -qF 'still re-measures with' <<< "$ITEM12_JOINED" && \
     grep -qF 'COUNT_AFTER=$(scripts/startup_failure_patrol.sh stuck-queued-residue-count)' <<< "$ITEM12_JOINED"; then
    pass "item 12 carries the unwired residue caveat with the applying lane's one-line replacement (states agree: unwired)"
  else
    fail "item 12 no longer records the residue re-measure's wiring state" \
      "the paragraph must say the canary still re-measures with stuck-queued-count and carry the COUNT_AFTER one-line replacement until a lane lands the switch, then flip with it in the same PR (issue #1599)"
  fi
fi

# Case 9: the sweep and the re-measure share ONE 409/404/other
# classification (the shared classify_cancel_status helper), so the
# two modes cannot disagree about what a cancel answer means - the
# anchored-rails rule (only an `HTTP 409` status line classifies as
# a refusal, only `HTTP 404` as gone; the unanchored /409|Conflict|
# already/ shape counted a live 500 whose hint mentioned Conflict as
# a refusal, the console #25788 optional step 4). Both modes must
# route through the helper; a mode restating the rails inline can
# drift from the other.
classify_uses="$(grep -c 'classify_cancel_status' <<< "$PATROL_TEXT" || true)"
if [ "$classify_uses" -ge 3 ]; then
  pass "the sweep and the residue re-measure classify cancel answers through one shared helper"
else
  fail "the shared cancel-status classification lost a caller" \
    "the cancel mode and the residue mode must both classify through classify_cancel_status; a restated copy can drift and let the sweep refuse a run the re-measure reads as actionable (issue #1599)"
fi

if grep -qE '\*"(409|Conflict|already)"\*|\*"409"\*\|\*"Conflict"' <<< "$PATROL_TEXT"; then
  fail "the unanchored cancel status rails are back in the patrol script" \
    "an unanchored /409|Conflict|already/ case pattern counts a live 500 whose hint mentions Conflict as a refusal; only the anchored HTTP status line classifies (the classify_cancel_status helper, issue #1599)"
else
  pass "the anchored cancel status rails stay anchored in the patrol script"
fi

# Case 10: the cancel loop's own summary comment reads the 409 the
# way the rails below it classify (#1599). The #1605 correction
# fixed the loop's arms, the runbook and the canary's tracker body
# but left the three-line comment ABOVE the zero-jobs guard saying
# "A 409/404 answer is already-done (the idempotence rail above)"
# - the exact falsified reading the arms had just stopped
# implementing, one screen above the classify_cancel_status helper
# and the #1599 refusal comment inside the loop. A maintainer
# editing the loop reads that comment first; re-teaching the
# falsified reading in the summary invites a future edit to fold
# refusals back into cancelled_count. Pinned in both directions:
# the falsified sentence must stay out of the script, and the
# corrected summary (404 alone is already-done; a 409 is terminal
# residue on its own refused_count leg) must stay in.
if grep -qF 'A 409/404 answer is already-done' <<< "$PATROL_TEXT"; then
  fail "the cancel loop's summary comment still reads a 409 as already-done" \
    "the arms below it classify a 409 through classify_cancel_status as a refusal on the refused_count leg (issue #1599); the summary comment re-teaching 'A 409/404 answer is already-done' invites a future edit to fold refusals back into cancelled_count"
else
  pass "the cancel loop's summary comment no longer reads a 409 as already-done"
fi

if grep -qF 'Only a 404 answer is already-done' <<< "$PATROL_TEXT" && \
   grep -qF 'terminal residue, counted on its own' <<< "$PATROL_TEXT"; then
  pass "the cancel loop's summary comment carries the 404-done / 409-refused split"
else
  fail "the cancel loop's summary comment lost the 404-done / 409-refused split" \
    "the summary above the zero-jobs guard must keep naming what the arms below do: only 404 is already-done, a 409 is terminal residue on its own refused_count leg (issue #1599)"
fi

# Case 11 (issue #1611, the workflow half): the canary's OWN
# self-heal comment block - the summary above the CANCEL_OUT
# invocation - carried the same falsified idempotence sentence the
# script half of this issue removed ("Idempotent per run (409/404
# count as done)"), ten lines above the refusal-leg comment #1605
# landed. Pinned in both directions, the same shape case 10 uses:
# the falsified sentence must stay out of the canary, and the
# corrected split (only a 404 is the already-done rail; a 409 is
# terminal residue on the refused_count leg) must stay in.
if grep -qF 'Idempotent per run (409/404' "$CANARY" || \
   grep -qF '409/404 count as' "$CANARY"; then
  fail "the canary's self-heal comment block still reads a 409 as already-done" \
    "the block above the CANCEL_OUT invocation re-teaches the reading the arms below it stopped implementing (issue #1611); only a 404 answer counts as done, a 409 is terminal residue counted on the refused_count leg"
else
  pass "the canary's self-heal comment block no longer reads a 409 as already-done"
fi

if grep -qF 'only a 404 answer counts as done' "$CANARY" && \
   grep -qF 'terminal residue counted on the' "$CANARY" && \
   grep -qF 'refused_count leg below (#1599)' "$CANARY"; then
  pass "the canary's self-heal comment block carries the 404-done / 409-refused split"
else
  fail "the canary's self-heal comment block lost the 404-done / 409-refused split" \
    "the summary above the CANCEL_OUT invocation must keep naming what the arms below do: only a 404 answer counts as done, a 409 is terminal residue counted on the refused_count leg below (#1599) (issue #1611)"
fi

# Case 12 (issue #1618, the live wiring defect of the #1614 switch):
# the residue mode's stdout is MULTI-LINE on any window it
# classifies - one `resolved=<id> already_refused` /
# `resolved=<id> gone` / `jobs_waiting=<id> jobs=<n>` line per run
# before the final `run_count=<N>` - so the canary's COUNT_AFTER
# capture must read the run_count line alone (the anchored
# `sed -n 's/^run_count=//p'` line read, the same shape the
# CANCELLED/REFUSED legs use on the cancel mode's multi-line
# stdout), never the whole stdout through the count mode's prefix
# strip. The prefix-strip shape served stuck-queued-count, whose
# stdout contract is one clean line, but on the residue mode's
# first live run against this repository's 409-refused zombie
# (canary run 49240910463) it left COUNT_AFTER holding
# `resolved=47900771092 already_refused\nrun_count=0`, the
# `[ ... -eq 0 ]` test died with `integer expected`, and the canary
# red on exactly the refused cohort the residue mode exists to
# stop redding on. Pinned in both directions: the whole-stdout
# prefix-strip capture must stay out of the canary, and the
# anchored line read must stay in.
if grep -qF 'COUNT_AFTER=${COUNT_AFTER#run_count=}' "$CANARY"; then
  fail "the canary still captures the residue re-measure through the count mode's prefix strip" \
    "the residue mode prints one classification line per run before run_count (multi-line stdout), so the whole-stdout prefix strip leaves a non-integer in COUNT_AFTER and reds the canary on resolved residue (issue #1618, canary run 49240910463); read the run_count line alone with the anchored sed line read"
else
  pass "the canary no longer captures the residue re-measure through the count mode's prefix strip"
fi

if grep -qF "COUNT_AFTER=\"\$(printf '%s\\n' \"\$RESIDUE_OUT\" | sed -n 's/^run_count=//p')\"" "$CANARY"; then
  pass "the canary captures the residue re-measure through the anchored run_count line read"
else
  fail "the canary lost the anchored run_count line read on the residue re-measure" \
    "COUNT_AFTER must be read from the residue mode's run_count line alone (the sed line read), never from the whole multi-line stdout (issue #1618)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
