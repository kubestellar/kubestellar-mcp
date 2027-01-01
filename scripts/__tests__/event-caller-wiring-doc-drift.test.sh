#!/bin/bash
# scripts/__tests__/event-caller-wiring-doc-drift.test.sh
#
# Drift tests for the wiring state of the
# `event-caller-failure-count` mode (kubestellar-mcp#1712, the
# console-kb #4311 / console #26039 sibling class, both halves
# landed together: the mode in scripts/startup_failure_patrol.sh
# and the `Check for event-caller startup failures` step in
# .github/workflows/alert-canary.yml). The mode detects the
# event-triggered reusable-caller class - the eight workflows
# (five at #1712, #1715's widening to seven, the tap-#1294-ported
# dispatch widening to eight) that fire on
# `issues`/`issue_comment`/`pull_request` events or carry
# `workflow_dispatch` beside `pull_request_target`, and delegate to
# kubestellar/infra reusables, whose startup failures
# no other detector can see (four layers deep, per the issue) -
# and it is CI-tested dead code from the workflow layer's
# perspective until a workflow step invokes it.
#
# The runbook's manual safeguard item 14 is the one paragraph that
# records which of the two states the repository is in. Neither
# state is wrong on its own; what is wrong is the two halves
# disagreeing, in either direction - the same contract
# stuck-queued-wiring-doc-drift.test.sh holds for item 12 and
# canary-summary-wiring-doc-drift.test.sh holds for item 13:
#
#   - a canary carrying the step while item 14 still says nothing
#     invokes the mode tells a responder there is no automated
#     detection when there is, so they keep hand-running a count
#     the canary already takes;
#   - a runbook that names the step before it lands (or after a
#     refactor silently drops it) documents coverage that does not
#     exist - the exact false-coverage shape safeguard 8's own
#     history (#1444) and the #1546 stale-sentence fix both paid
#     for.
#
# These pins are source-driven in both directions: the wired state
# is read from .github/workflows/alert-canary.yml (does it carry a
# step invoking the mode?), and the documented state from item
# 14's paragraph. The step-detection anchor is the mode invocation
# itself on an executed (non-comment) line, not the step's
# `- name:` line: the name is presentation, the invocation is the
# wiring (the same rule the sibling wiring suites carry).
#
# Also pinned: the summary step's EVENT_CALLER_* bindings (the
# record's legs die without them - an unbound leg reads unknown
# forever, the tap #978 dead hand-off), the by-hand backstop
# command names the real mode, and the mode exists in the script
# the runbook cites.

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

for f in "$RUNBOOK" "$CANARY" "$PATROL_SCRIPT"; do
  if [ ! -f "$f" ]; then
    echo "event-caller-wiring-doc-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "event-caller-wiring-doc-drift (runbook item 14 vs alert-canary.yml wiring)"
echo ""

# The wired state: any EXECUTED canary line invoking the mode. A
# comment-only mention must not count, so the anchor requires the
# invocation on a line that is not a comment (the canary-summary
# wiring suite's shape).
CANARY_NONCOMMENT="$(grep -v '^[[:space:]]*#' "$CANARY" || true)"
CANARY_INVOKE="$(printf '%s' "$CANARY_NONCOMMENT" | grep -c 'startup_failure_patrol\.sh event-caller-failure-count' || true)"

# The documented state, sliced to item 14's paragraph so a stale
# sentence elsewhere in the runbook cannot satisfy the pin (the
# #1546 lesson). The slice runs from item 14's stable opening to
# the next section heading.
ITEM14_START="$(grep -nF 'Eight event-triggered reusable-caller workflows sat outside' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$ITEM14_START" ]; then
  echo "event-caller-wiring-doc-drift.test.sh: manual safeguard item 14 not found in $RUNBOOK" >&2
  exit 2
fi
ITEM14_END="$(awk -v s="$ITEM14_START" 'NR > s && (/^## / || /^### /){print NR; exit}' "$RUNBOOK")"
if [ -z "$ITEM14_END" ]; then ITEM14_END="$(wc -l < "$RUNBOOK")"; fi
ITEM14="$(sed -n "${ITEM14_START},${ITEM14_END}p" "$RUNBOOK")"

# Newline-joined before matching, the same shape the sibling drift
# suites use for wrapped sentences: the caveat wraps mid-sentence,
# so a per-line record can never see both halves of the sentence it
# must judge.
ITEM14_JOINED="$(printf '%s' "$ITEM14" | tr '\n' ' ' | tr -s ' ')"

ITEM14_WIRED_CAVEAT="$(printf '%s' "$ITEM14_JOINED" | grep -cF 'Check for event-caller startup failures' || true)"
ITEM14_UNWIRED_CAVEAT="$(printf '%s' "$ITEM14_JOINED" | grep -cF 'No workflow invokes the detector mode yet' || true)"

# Case 1: the two states agree (the cross product is four states
# and two of them are drift). Both halves landed together in #1712,
# so the wired/wired pair is the state this suite holds.
if [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM14_WIRED_CAVEAT" -gt 0 ]; then
  pass "canary invokes event-caller-failure-count and item 14 names the wired step (states agree: wired)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM14_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary does not invoke the mode and item 14 carries the unwired caveat (states agree: unwired)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM14_WIRED_CAVEAT" -gt 0 ]; then
  fail "item 14 names a wired step but the canary does not invoke the mode" \
    "the runbook documents coverage that does not exist; either restore the Check for event-caller startup failures step or restore the unwired caveat, in the same PR as this test's expectations"
elif [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM14_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary invokes the mode but item 14 still says nothing invokes it" \
    "flip item 14's caveat to name the Check for event-caller startup failures step in the same PR that lands the step, so the runbook stops telling responders to hand-run a count the canary already takes"
else
  fail "item 14 carries neither the unwired caveat nor the wired step name" \
    "the paragraph no longer records the wiring state at all; restore one of the two caveat forms in the same PR as this test's expectations"
fi

# Case 2: the documented backstop command stays real. Item 14's
# by-hand count is the manual backstop between canary runs, so the
# command it prints must keep naming the mode that exists.
if grep -q 'event-caller-failure-count)' <<< "$PATROL_TEXT"; then
  pass "the event-caller-failure-count mode exists in the patrol script"
else
  fail "the event-caller-failure-count mode vanished from scripts/startup_failure_patrol.sh" \
    "item 14's by-hand count invokes it by name; repoint the paragraph (and the canary step, if wired) in the same PR"
fi
if grep -qF 'startup_failure_patrol.sh event-caller-failure-count' <<< "$ITEM14_JOINED"; then
  pass "item 14's by-hand backstop names the mode"
else
  fail "item 14's by-hand backstop no longer names the mode" \
    "the backstop command is what makes the gap actionable between canary runs; restore it in the same PR as this test's expectations"
fi
if ls "$ROOT"/scripts/__tests__/startup-failure-patrol.*.test.sh >/dev/null 2>&1; then
  pass "the patrol's regression suite exists beside its script"
else
  fail "no scripts/__tests__/startup-failure-patrol.*.test.sh part found" \
    "the patrol script is CI-gated only through its test; a missing suite means the tested half is unguarded"
fi

# Case 3: the summary step binds the record's event-caller legs.
# The mode validates and reads EVENT_CALLER_STATUS,
# EVENT_CALLER_RUN_COUNT and EVENT_CALLER_ACTION (the canary-summary
# wiring suite's binding-set walk pins the runbook side); a canary
# carrying the detector step without the record bindings leaves the
# legs reading their unknown defaults on every record - the tap
# #978 dead hand-off (a measured window the record cannot carry).
CANARY_BINDINGS="$(printf '%s' "$CANARY_NONCOMMENT" | grep -c 'steps\.event-caller\.outputs\.' || true)"
if [ "$CANARY_INVOKE" -gt 0 ]; then
  if [ "$CANARY_BINDINGS" -ge 3 ]; then
    pass "the summary step binds the record's three event-caller legs from the step's outputs"
  else
    fail "the summary step binds only $CANARY_BINDINGS event-caller output(s), expected the three record legs" \
      "EVENT_CALLER_STATUS, EVENT_CALLER_RUN_COUNT and EVENT_CALLER_ACTION must read steps.event-caller.outputs.* with the || 'unknown' defaults, or the record's legs read unknown on every run (the tap #978 dead hand-off)"
  fi
else
  pass "the event-caller output bindings are out of scope while the step is unwired"
fi

# Case 4: the record's leg names stay documented in item 14 (the
# mode reads them; the by-hand command and the wiring spec cannot
# silently lose a leg - the same rule canary-summary-wiring-doc-
# drift case 5 carries for item 13's legs).
for leg in EVENT_CALLER_STATUS EVENT_CALLER_RUN_COUNT EVENT_CALLER_ACTION; do
  if grep -qF "$leg" <<< "$ITEM14_JOINED" || grep -qF "${leg%%_*}_${leg#*_}" <<< "$ITEM14_JOINED"; then
    pass "item 14 names the $leg binding"
  else
    fail "item 14 lost the $leg binding" \
      "the mode validates and reads this leg; the by-hand record and the wiring spec in item 14 must keep naming it so a wiring PR binds every window"
  fi
done

# Case 5: the canary's CANARY_ACTION derivation keys on the
# event-caller step's outcome too (a detected window that files a
# tracker must read action "issue" even when every other window is
# clean - the #1573 rule extended one window later).
if [ "$CANARY_INVOKE" -gt 0 ]; then
  if grep -q "steps\.event-caller\.outcome == 'failure'" "$CANARY"; then
    pass "CANARY_ACTION keys on the event-caller step's outcome"
  else
    fail "CANARY_ACTION no longer keys on the event-caller step's outcome" \
      "a run whose event-caller alarm fired while every other window was clean must still read action issue (the #1573 rule, #1712's window)"
  fi
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
