#!/bin/bash
# scripts/__tests__/stuck-inprogress-wiring-doc-drift.test.sh
#
# Drift tests for the wiring state of the `stuck-inprogress-count`
# mode (kubestellar-mcp#1853's script half). The mode detects the
# finished-jobs residue class - a workflow run whose jobs ran and
# completed while the run-level record never closed, so it sits
# `status=in_progress`, `conclusion=null` forever - and it is
# CI-tested dead code from the workflow layer's perspective until a
# workflow step invokes it.
#
# The runbook's manual safeguard item 15 is the one paragraph that
# records which of the two states the repository is in: unwired ("No
# workflow invokes the detector mode yet ... until then this
# paragraph and the mode are the coverage") or wired (the caveat
# flipped to name the `Check for stuck in_progress runs` step).
# Neither state is wrong on its own; what is wrong is the two halves
# disagreeing, in either direction:
#
#   - a canary carrying the step while item 15 still says nothing
#     invokes the mode tells a responder there is no automated
#     detection when there is, so they keep hand-running a count the
#     canary already takes;
#   - a runbook that flips its caveat to name the step before the
#     step lands (or after a refactor silently drops it) documents
#     coverage that does not exist - the exact false-coverage shape
#     safeguard 8's own history (#1444) and the #1546 stale-sentence
#     fix both paid for, and the #1557 lineage paid twice on the
#     stuck-queued sibling (two trackers closed while the half
#     stayed unlanded).
#
# These pins are source-driven in both directions, the same shape
# the stuck-queued-wiring-doc-drift suite uses: the wired state is
# read from `.github/workflows/alert-canary.yml` (does it carry a
# step invoking the mode?), and the documented state from item 15's
# paragraph (does it still carry the unwired caveat sentence?). A
# mismatch fails with the PR that causes it, so the workflow half of
# #1853 cannot land without its runbook flip (which is why the
# wiring PR carries both files), and a future refactor cannot drop
# the step and leave the runbook claiming coverage.
#
# The step-detection anchor is the mode invocation itself
# (`stuck-inprogress-count`) anywhere in the canary file, not the
# step's `- name:` line: the name is presentation, the invocation is
# the wiring, and a renamed step that still invokes the mode is
# wired while a same-named step that does not is not.
#
# The item-15 anchor is the caveat sentence's stable fragment, not
# its line numbers: the paragraph wraps, and the caveat is what
# flips when the wiring lands, so both directions of the flip are
# pinned by one fragment each ("No workflow invokes the detector
# mode yet" for unwired, the step-name fragment `Check for stuck
# in_progress runs` for wired).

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/stuck-run-detectors.md"
CANARY="$ROOT/.github/workflows/alert-canary.yml"
# Since the #1796 patrol split the mode bodies and shared constants
# live in the family modules the entry sources. PATROL_SCRIPT stays
# the entry path (existence checks keep their original shape);
# PATROL_TEXT is the concatenated source of the entry plus every
# module it sources, so the content pins below keep reading the same
# text the pre-split monolith held.
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
PATROL_TEXT="$(cat "$PATROL_SCRIPT" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/patrol-common.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/modes.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/burst.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/liveness.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/stuck.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/stuck-inprogress.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/dedup.sh" \
)"

if [ ! -f "$RUNBOOK" ]; then
  echo "stuck-inprogress-wiring-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "stuck-inprogress-wiring-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "stuck-inprogress-wiring-doc-drift (runbook item 15 vs alert-canary.yml wiring)"
echo ""

# The wired state: any canary step invoking the mode. The mode
# prints a run_count line, so a workflow that merely mentions the
# mode in a comment without invoking it would still match a looser
# grep; the anchor is the invocation text
# `startup_failure_patrol.sh stuck-inprogress-count`, which no
# comment carries (the file's comments name the mode as
# `stuck-inprogress-count` alone).
CANARY_INVOKE="$(grep -c 'startup_failure_patrol\.sh stuck-inprogress-count' "$CANARY" || true)"

# The documented state, sliced to item 15's paragraph so a stale
# caveat sentence elsewhere in the runbook cannot satisfy the pin
# (the #1546 lesson: a claim phrase in the wrong paragraph reads as
# coverage). The slice runs from item 15's stable opening to the
# next section heading (item 15 is the last item in the manual
# safeguards list, so the next `## ` heading closes it).
ITEM15_START="$(grep -nF 'A run whose jobs completed while the run-level record never' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$ITEM15_START" ]; then
  echo "stuck-inprogress-wiring-doc-drift.test.sh: manual safeguard item 15 not found in $RUNBOOK" >&2
  exit 2
fi
ITEM15_END="$(awk -v s="$ITEM15_START" 'NR > s && (/^ [0-9]+\. \*\*/ || /^## / || /^### /){print NR; exit}' "$RUNBOOK")"
if [ -z "$ITEM15_END" ]; then ITEM15_END="$(wc -l < "$RUNBOOK")"; fi
ITEM15="$(sed -n "${ITEM15_START},${ITEM15_END}p" "$RUNBOOK")"

# Newline-joined before matching, the same shape the sibling drift
# suites use for wrapped sentences: the unwired caveat wraps
# mid-sentence, so a per-line record can never see both halves of
# the sentence it must judge. Joining on spaces (not removing them)
# keeps the fragment boundaries intact, and the follow-on squeeze
# collapses the runbook's hanging indentation so a fragment split
# by exactly one wrapped line still matches.
ITEM15_JOINED="$(printf '%s' "$ITEM15" | tr '\n' ' ' | tr -s ' ')"

ITEM15_UNWIRED_CAVEAT="$(printf '%s' "$ITEM15_JOINED" | grep -cF 'No workflow invokes the detector mode yet' || true)"
# The wired anchor is the FLIPPED caveat's opening (item 12's wired
# form: "The canary wires the detector mode"), NOT the step name:
# the unwired caveat's own spec sentence already names the
# `Check for stuck in_progress runs` step it describes (the wiring
# spec rides the caveat), so anchoring "wired" on the step name
# would match BOTH states and the third arm of case 1 could never
# fire. The flip phrase is what actually changes when the step
# lands.
ITEM15_WIRED_CAVEAT="$(printf '%s' "$ITEM15_JOINED" | grep -cF 'The canary wires the detector mode' || true)"

# Case 1: the two states agree. Exactly one of {canary wired,
# runbook wired} must hold; the cross product is four states and two
# of them are drift. This is the pin that makes the workflow half of
# #1853 carry its runbook flip in the same PR, and holds the wired
# state once it lands.
if [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM15_WIRED_CAVEAT" -gt 0 ]; then
  pass "canary invokes stuck-inprogress-count and item 15 names the wired step (states agree: wired)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM15_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary does not invoke the mode and item 15 carries the unwired caveat (states agree: unwired, kubestellar-mcp#1853's open half)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM15_WIRED_CAVEAT" -gt 0 ]; then
  fail "item 15 names a wired step but the canary does not invoke the mode" \
    "the runbook documents coverage that does not exist; either land the Check for stuck in_progress runs step (kubestellar-mcp#1853 carries the exact spec) or restore the unwired caveat, in the same PR as this test's expectations"
elif [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM15_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary invokes the mode but item 15 still says nothing invokes it" \
    "flip item 15's caveat to name the Check for stuck in_progress runs step in the same PR that lands the step, so the runbook stops telling responders to hand-run a count the canary already takes"
else
  fail "item 15 carries neither the unwired caveat nor the wired step name" \
    "the paragraph no longer records the wiring state at all; restore one of the two caveat forms (kubestellar-mcp#1853 records both) in the same PR as this test's expectations"
fi

# Case 2: the documented backstop command stays real. Item 15's
# by-hand count is the manual backstop while the mode is unwired
# (and the between-canary-runs backstop after it lands), so the
# command it prints must keep naming the script that exists. The
# patrol's own citation rotted exactly this way before (#1405's
# citation of an unlanded workflow).
if [ -f "$PATROL_SCRIPT" ]; then
  pass "scripts/startup_failure_patrol.sh exists, as item 15's backstop command cites"
else
  fail "scripts/startup_failure_patrol.sh not found" \
    "item 15's by-hand count names it as the backstop; remove or repoint the citation and this pin in the same PR"
fi

# Case 3: the mode the backstop invokes exists in the script it
# names, and its regression suite section beside it. A renamed or
# removed mode makes item 15's command fail with the script's
# unknown-mode message, and nothing else in this suite would catch
# that (case 1 reads only the wiring state, not the mode's
# existence).
if grep -q 'stuck-inprogress-count)' <<< "$PATROL_TEXT"; then
  pass "the stuck-inprogress-count mode exists in the patrol script"
else
  fail "the stuck-inprogress-count mode vanished from scripts/startup_failure_patrol.sh" \
    "item 15's backstop command invokes it by name; repoint the paragraph (and the canary step, if wired) in the same PR"
fi
if ls "$ROOT"/scripts/__tests__/startup-failure-patrol.*.test.sh >/dev/null 2>&1; then
  pass "the patrol's regression suite exists beside its script"
else
  fail "no scripts/__tests__/startup-failure-patrol.*.test.sh part found" \
    "the patrol script is CI-gated only through its test; a missing suite means the tested half is unguarded"
fi

# Case 4: while the mode is UNWIRED, item 15 keeps naming the live
# tracker for the workflow half (kubestellar-mcp#1853). The
# citation is what makes the gap actionable rather than merely
# described: a reader landing on the caveat finds the spec and the
# applying lane. The pin is conditional on the unwired state by
# design: once the step lands and case 1 flips to wired, the
# citation retires with the caveat it rides on, and a stale
# citation surviving into the wired state would point a responder
# at a closed gap - the mirror of citing a closed tracker for an
# open one. The citation greps use herestrings, not printf pipes
# into grep -q, the convention the sibling drift suites adopted
# for the same reason (scheduled-workflow-doc-drift's SC2337 note):
# under set -euo pipefail a pipe's exit code is subject to the
# SIGPIPE race.
if [ "$CANARY_INVOKE" -eq 0 ]; then
  if grep -qF 'kubestellar-mcp#1853' <<< "$ITEM15_JOINED"; then
    pass "item 15's caveat cites the live tracker #1853 for the unwired half"
  else
    fail "item 15 no longer cites #1853 as the live tracker for the unwired half" \
      "the caveat sentence is where a reader lands when the wiring is missing; repoint it at the live tracker (or flip it with the step, which retires the citation) in the same PR"
  fi
else
  if grep -qF 'kubestellar-mcp#1853' <<< "$ITEM15_JOINED"; then
    fail "item 15 still cites the wiring tracker #1853 after the step landed" \
      "the citation rides the unwired caveat it was cut from; retire it with the caveat flip in the same PR that lands the step, so the wired state does not point at a closed gap"
  else
    pass "the wiring citation retired with the caveat when the step landed"
  fi
fi

# Case 5: the query-text ratchet (the console #26612 regression
# class, the structural blindness this mode exists to close). The
# mode's defense is the server-side `status=in_progress` filter in
# its runs query: console's hourly stuck-detection patrol queried
# the runs endpoint WITHOUT the status filter and so only ever
# inspected the newest 30 runs, printing "No stuck workflow runs
# found" for five months over a live zombie that had sunk below
# the default page within hours. A refactor that drops the filter
# (or widens the query to an unfiltered list) restores exactly that
# blindness while every other test still passes - the count would
# read the newest page, not the class window. Pinned in both
# directions: the filter must stay in the mode's query, and the
# runbook's paragraph must keep documenting the filter as the
# structural defense (the sentence a future editor reads before
# touching the query).
INPROGRESS_QUERY="$(grep -c 'status=in_progress' <<< "$PATROL_TEXT" || true)"
if [ "$INPROGRESS_QUERY" -ge 1 ]; then
  pass "the mode's runs query keeps the server-side status=in_progress filter"
else
  fail "the stuck-inprogress-count query lost its status=in_progress filter" \
    "an unfiltered runs query reads the newest page only (per_page-set) and is structurally blind to the class - the exact console #26612 regression this mode closes; restore the server-side filter in the same PR"
fi
if grep -qF 'WITHOUT the status filter' <<< "$ITEM15_JOINED"; then
  pass "item 15 documents the unfiltered-query blindness the filter closes"
else
  fail "item 15 no longer documents the unfiltered-query blindness" \
    "the paragraph is where a future editor reads WHY the query filters server-side; dropping the sentence invites the console #26612 refactor to drop the filter with it"
fi

# Case 6: the jobs-endpoint discriminator stays in the runbook -
# the one instruction that keeps a responder from destroying
# legitimate work. A stuck `in_progress` run's jobs COMPLETED
# (often green); a runner-capacity wait still shows running jobs,
# and cancelling that run destroys work in flight. The mode counts
# both shapes (it counts the window, not the job states), so the
# discriminator belongs to the responder's reading, and item 15 is
# where it lives.
if grep -qF 'jobs are still running' <<< "$ITEM15_JOINED" && \
   grep -qF 'must NOT be cancelled' <<< "$ITEM15_JOINED"; then
  pass "item 15 carries the jobs-endpoint discriminator and the do-not-cancel rule"
else
  fail "item 15 lost the jobs-endpoint discriminator or the do-not-cancel rule" \
    "without the discriminator a responder facing a detected window cancels a runner-capacity wait and destroys legitimate work in flight; restore both fragments in the same PR"
fi

# Case 7: the mode's output vocabulary is pinned to the runbook's
# backstop description - `run_count=` and the `status=clean|
# detected` line (the two-line contract; the #1618 capture-defect
# lesson is why the status line exists, so a caller reading the
# count through an anchored line read cannot mistake a detected
# window for an ambiguous bare number).
if grep -qF 'run_count=' <<< "$PATROL_TEXT" && \
   grep -qF 'status=detected' <<< "$PATROL_TEXT" && \
   grep -qF 'status=clean' <<< "$PATROL_TEXT"; then
  pass "the mode prints the run_count line and the clean/detected status line"
else
  fail "the mode's two-line stdout contract lost a line" \
    "item 15's backstop description names run_count and the clean/detected status line; a removed line is a runbook/script split in the same change"
fi
if grep -qF '`run_count=<N>`' <<< "$ITEM15_JOINED" && \
   grep -qF '`status=clean|detected`' <<< "$ITEM15_JOINED"; then
  pass "item 15 documents the mode's two-line stdout contract"
else
  fail "item 15 no longer documents the two-line stdout contract" \
    "the backstop paragraph must keep naming run_count and the clean/detected status line so a responder reading the by-hand output knows what a detected window looks like"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
