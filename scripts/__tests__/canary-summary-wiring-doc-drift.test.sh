#!/bin/bash
# scripts/__tests__/canary-summary-wiring-doc-drift.test.sh
#
# Drift tests for the wiring state of the `canary-summary` mode
# (kubestellar-mcp#1572's both halves, landed together: the mode in
# scripts/startup_failure_patrol.sh and the `Write canary outcome
# record` step in .github/workflows/alert-canary.yml). The mode emits
# the alert canary's own outcome record - one leg per detector window
# a canary run measures (the patrol-liveness
# window #1536, the stuck-queued window #1551/#1557, the seven-
# workflow notify-job health window) - and the drift contract below
# holds the workflow layer to the runbook's recorded state so the
# wiring cannot be dropped by a refactor without a failing check.
#
# The runbook's manual safeguard item 13 is the one paragraph that
# records which of the two states the repository is in: unwired ("No
# workflow invokes the mode yet ... until then this paragraph and the
# mode are the coverage") or wired (the caveat flipped to name the
# `Write canary outcome record` step). Neither state is wrong on its
# own; what is wrong is the two halves disagreeing, in either
# direction - the same contract the stuck-queued wiring suite
# (stuck-queued-wiring-doc-drift.test.sh) holds for item 12, the
# homebrew-tap #978 / console-kb #4183 sibling shape:
#
#   - a canary carrying the step while item 13 still says nothing
#     invokes the mode tells a responder there is no automated
#     record when there is one, so they keep hand-running a record
#     the canary already emits;
#   - a runbook that flips its caveat to name the step before the
#     step lands (or after a refactor silently drops it) documents
#     coverage that does not exist - the exact false-coverage shape
#     safeguard 8's own history (#1444) and the #1546 stale-sentence
#     fix both paid for.
#
# These pins are source-driven in both directions, the same shape the
# scheduled-workflow-doc-drift and alert-canary-staleness-doc-drift
# suites use: the wired state is read from `.github/workflows/
# alert-canary.yml` (does it carry a step invoking the mode?), and the
# documented state from item 13's paragraph (does it still carry the
# unwired caveat sentence?). A mismatch fails with the PR that causes
# it, so the workflow half cannot land without its runbook flip
# (which is why the wiring PR carries both files), and a future
# refactor cannot drop the step and leave the runbook claiming
# coverage.
#
# The step-detection anchor is the mode invocation itself
# (`canary-summary`) on an executed line of the canary file, not the
# step's `- name:` line: the name is presentation, the invocation is
# the wiring. A comment-only mention counts for nothing (the runbook
# and this suite both name the mode in prose).
#
# The item-13 anchor is the caveat sentence's stable fragment, not its
# line numbers: the paragraph wraps, and the caveat is what flips when
# the wiring lands, so both directions of the flip are pinned by one
# fragment each ("No workflow invokes the mode yet" for unwired, the
# step-name fragment `Write canary outcome record` for wired).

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
  echo "canary-summary-wiring-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "canary-summary-wiring-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "canary-summary-wiring-doc-drift (runbook item 13 vs alert-canary.yml wiring)"
echo ""

# The wired state: any EXECUTED canary line invoking the mode. A
# comment-only mention (the file's header comments name detector
# modes) must not count, so the anchor requires the invocation on a
# line that is not a comment: strip leading `#` comment lines first,
# then grep for the invocation. The invocation text
# `startup_failure_patrol.sh canary-summary` is what an executed run:
# line carries (the patrol workflow's own summary step carries the
# same shape for patrol-summary).
CANARY_NONCOMMENT="$(grep -v '^[[:space:]]*#' "$CANARY" || true)"
CANARY_INVOKE="$(printf '%s' "$CANARY_NONCOMMENT" | grep -c 'startup_failure_patrol\.sh canary-summary' || true)"

# The documented state, sliced to item 13's paragraph so a stale
# caveat sentence elsewhere in the runbook cannot satisfy the pin (the
# #1546 lesson: a claim phrase in the wrong paragraph reads as
# coverage). The slice runs from item 13's stable opening to the next
# numbered safeguard item or section heading, whichever comes first.
ITEM13_START="$(grep -nF 'own run leaves no structured outcome record' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$ITEM13_START" ]; then
  echo "canary-summary-wiring-doc-drift.test.sh: manual safeguard item 13 not found in $RUNBOOK" >&2
  exit 2
fi
ITEM13_END="$(awk -v s="$ITEM13_START" 'NR > s && (/^ [0-9]+\. \*\*/ || /^## / || /^### /){print NR; exit}' "$RUNBOOK")"
if [ -z "$ITEM13_END" ]; then ITEM13_END="$(wc -l < "$RUNBOOK")"; fi
ITEM13="$(sed -n "${ITEM13_START},${ITEM13_END}p" "$RUNBOOK")"

# Newline-joined before matching, the same shape the sibling drift
# suites use for wrapped sentences: the unwired caveat wraps
# mid-sentence, so a per-line record can never see both halves of the
# sentence it must judge. Joining on spaces (not removing them) keeps
# the fragment boundaries intact, and the follow-on squeeze collapses
# the runbook hanging indentation so a fragment split by exactly
# one wrapped line still matches.
ITEM13_JOINED="$(printf '%s' "$ITEM13" | tr '\n' ' ' | tr -s ' ')"

ITEM13_UNWIRED_CAVEAT="$(printf '%s' "$ITEM13_JOINED" | grep -cF 'No workflow invokes the mode yet' || true)"
ITEM13_WIRED_CAVEAT="$(printf '%s' "$ITEM13_JOINED" | grep -cF 'Write canary outcome record' || true)"

# Case 1: the two states agree. Exactly one of {canary wired,
# runbook wired} must hold; the cross product is four states and two
# of them are drift. This is the pin that makes the workflow half
# carry its runbook flip in the same PR, and holds the wired state
# once it lands.
if [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM13_WIRED_CAVEAT" -gt 0 ]; then
  pass "canary invokes canary-summary and item 13 names the wired step (states agree: wired)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM13_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary does not invoke the mode and item 13 carries the unwired caveat (states agree: unwired, kubestellar-mcp#1572 open workflow half)"
elif [ "$CANARY_INVOKE" -eq 0 ] && [ "$ITEM13_WIRED_CAVEAT" -gt 0 ]; then
  fail "item 13 names a wired step but the canary does not invoke the mode" \
    "the runbook documents coverage that does not exist; either land the Write canary outcome record step (item 13 carries the exact replacement YAML) or restore the unwired caveat, in the same PR as this test expectations"
elif [ "$CANARY_INVOKE" -gt 0 ] && [ "$ITEM13_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary invokes the mode but item 13 still says nothing invokes it" \
    "flip the item 13 caveat to name the Write canary outcome record step in the same PR that lands the step, so the runbook stops telling responders to hand-run a record the canary already emits"
else
  fail "item 13 carries neither the unwired caveat nor the wired step name" \
    "the paragraph no longer records the wiring state at all; restore one of the two caveat forms in the same PR as this test expectations"
fi

# Case 2: the documented backstop command stays real. The item 13
# by-hand record is the manual backstop while the mode is unwired
# (and the between-canary-runs backstop after it lands), so the
# command it prints must keep naming the script that exists. The
# patrol citation rotted exactly this way before (the #1405
# citation of an unlanded workflow).
if [ -f "$PATROL_SCRIPT" ]; then
  pass "scripts/startup_failure_patrol.sh exists, as the item 13 backstop command cites"
else
  fail "scripts/startup_failure_patrol.sh not found" \
    "the item 13 by-hand record names it as the backstop; remove or repoint the citation and this pin in the same PR"
fi

# Case 3: the mode the backstop invokes exists in the script it names,
# and its regression suite beside it. A renamed or removed mode makes
# item 13 command fail with the script unknown-mode message,
# and nothing else in this suite would catch that (case 1 reads only
# the wiring state, not the mode existence).
if grep -q 'canary-summary)' <<< "$PATROL_TEXT"; then
  pass "the canary-summary mode exists in the patrol script"
else
  fail "the canary-summary mode vanished from scripts/startup_failure_patrol.sh" \
    "the item 13 backstop command invokes it by name; repoint the paragraph (and the canary step, if wired) in the same PR"
fi
if ls "$ROOT"/scripts/__tests__/startup-failure-patrol.*.test.sh >/dev/null 2>&1; then
  pass "the patrol regression suite exists beside its script"
else
  fail "no scripts/__tests__/startup-failure-patrol.*.test.sh part found" \
    "the patrol script is CI-gated only through its test; a missing suite means the tested half is unguarded"
fi

# Case 4: while the mode is UNWIRED, item 13 keeps citing the live
# tracker for the workflow half (#1572). The citation is what makes
# the gap actionable rather than merely described - the same rule the
# burst suite case 15 holds for the patrol own gap (#1405).
# The pin is conditional on the unwired state by design: once the
# step lands and case 1 flips to wired, the citation retires with the
# caveat it rides on, and a stale citation surviving into the wired
# state would point a responder at a closed gap - the mirror of
# citing a closed tracker for an open one.
if [ "$CANARY_INVOKE" -eq 0 ]; then
  if grep -qF 'issues/1572' <<< "$ITEM13_JOINED" || grep -qF '#1572' <<< "$ITEM13_JOINED"; then
    pass "the item 13 caveat cites the live tracker #1572 for the unwired half"
  else
    fail "item 13 no longer cites #1572 as the live tracker for the unwired half" \
      "the caveat sentence is where a reader lands when the wiring is missing; repoint it at the live tracker (or flip it with the step, which retires the citation) in the same PR"
  fi
else
  if grep -qF 'issues/1572' <<< "$ITEM13_JOINED" || grep -qF '#1572' <<< "$ITEM13_JOINED"; then
    fail "item 13 still cites the wiring tracker #1572 after the step landed" \
      "the citation rides the unwired caveat it was cut from; retire it with the caveat flip in the same PR that lands the step, so the wired state does not point at a closed gap"
  else
    pass "the wiring citation retired with the caveat when the step landed"
  fi
fi

# Case 5: the item 13 record contract names every leg the mode reads,
# so the by-hand command and the workflow-half spec cannot silently
# lose a window. The leg set is DERIVED from the canary-summary arm's
# own env reads (every `${<NAME>:-unknown}` line in that arm), not a
# hand-copied literal - the same source-driven shape the
# mode-registry derivation gate (#1691, PR #1692) uses for the
# dispatch's arm set, closing the mirror gap where a hand-copied list
# let the mode GAIN a leg with no failing check (the fold_liveness
# instance, PR #1690's script half landing while item 13 named ten
# legs and this loop pinned ten). A dropped name means a future wiring
# PR learns the binding set from a paragraph that lost one; an added
# name without its doc sentence means a responder greps a record whose
# shape the runbook does not explain.
# The #1796 patrol split moved the arm body into the canary module
# as the patrol_run_canary_summary function; the walk reads the
# function body instead (opening brace to closing brace at column 0).
CANARY_ARM_START="$(grep -n '^patrol_run_canary_summary() {' <<< "$PATROL_TEXT" | cut -d: -f1 || true)"
if [ -z "$CANARY_ARM_START" ]; then
  # The mode arm itself was not found: a renamed or removed mode is
  # case 3's territory, but reaching here with an empty start would
  # otherwise die inside the sed range below under set -e with an
  # unnamed error - name it instead, and count it as a shrunken set
  # so the minimum guard's failure shape is the one a reader sees.
  CANARY_ARM_START=0
  CANARY_ARM_END=0
else
  # Here-string, not printf|pipe: PATROL_TEXT is the entry-plus-modules
  # concatenation the #1796 split built, and an early-exit awk reader on
  # the write end of a pipe SIGPIPEs the printf builtin once more than a
  # pipe buffer of text remains unread (set -euo pipefail turns that
  # into the suite's own death); awk reading the here-string directly
  # never has a writer to lose.
  CANARY_ARM_END="$(awk -v s="$CANARY_ARM_START" 'NR > s && /^}/{print NR; exit}' <<< "$PATROL_TEXT")"
fi
if [ -z "$CANARY_ARM_END" ]; then CANARY_ARM_END="$(printf '%s\n' "$PATROL_TEXT" | wc -l)"; fi
CANARY_ARM=""
if [ "$CANARY_ARM_START" -gt 0 ] && [ "$CANARY_ARM_END" -ge "$CANARY_ARM_START" ]; then
  CANARY_ARM="$(printf '%s\n' "$PATROL_TEXT" | sed -n "${CANARY_ARM_START},${CANARY_ARM_END}p")"
fi
MODE_LEGS="$(printf '%s' "$CANARY_ARM" | sed -n 's/.*\${\([A-Z_]*\):-unknown}.*/\1/p' | sort -u)"
MODE_LEG_COUNT="$(printf '%s' "$MODE_LEGS" | grep -c . || true)"
if [ "$MODE_LEG_COUNT" -lt 8 ]; then
  # The derivation itself is guarded: a regex change in the mode's
  # env reads (or an arm-boundary edit) that leaves fewer than the
  # known-minimum legs read is a broken derivation, not a smaller
  # mode - fail rather than pinning a shrunken set.
  fail "the canary-summary arm's env reads fell below the known minimum (${MODE_LEG_COUNT} < 8)" \
    "the leg derivation reads \${NAME:-unknown} lines between the canary-summary arm and the next arm; if the mode's read shape changed, update the derivation in the same PR, never the minimum"
else
  pass "the canary-summary arm's env-read set derived (${MODE_LEG_COUNT} legs)"
fi
for leg in $MODE_LEGS; do
  if grep -qF "$leg" <<< "$ITEM13_JOINED"; then
    pass "item 13 names the $leg binding"
  else
    fail "item 13 lost the $leg binding" \
      "the mode validates and reads this leg; the by-hand command and the workflow-half spec in item 13 must keep naming it so a wiring PR binds every window"
  fi
done

# Case 5a (inverse): every leg the by-hand command binds is one the
# mode still reads. A mode edit that drops an env read while item 13
# keeps teaching the binding is the dead hand-off shape (the tap #978
# lesson: a bound env the mode never read) - a responder copies the
# command, sets the env, and the record silently carries the leg's
# unknown default as if the window were measured. The by-hand
# command's block is sliced from item 13's fenced bash block; its
# bindings are every NAME= token (REPOSITORY excluded: it is the
# API-target env every mode reads, not a record leg).
ITEM13_COMMAND="$(printf '%s' "$ITEM13" | sed -n '/^ *```bash/,/^ *```$/p' | grep -v '```')"
COMMAND_BINDINGS="$(printf '%s' "$ITEM13_COMMAND" | grep -oE '[A-Z_]+=' | tr -d '=' | sort -u | grep -v '^REPOSITORY$' || true)"
for binding in $COMMAND_BINDINGS; do
  if grep -qxF "$binding" <<< "$MODE_LEGS"; then
    pass "the by-hand command's $binding binding is a leg the mode reads"
  else
    fail "the by-hand command binds $binding but the mode reads no such leg" \
      "the mode's env-read set (derived from the canary-summary arm) no longer carries this leg; drop it from the command and the binding-set walk in the same PR that removes the read, or restore the read - a bound env the mode ignores reads as its unknown default on every record (the tap #978 dead hand-off)"
  fi
done

# Case 5b: the action legs' wiring state is pinned in both
# directions (mcp #1595, the console #25766 / docs #7932 sibling
# class). The script half reads STUCK_ACTION/UNVALIDATED_ACTION;
# the workflow half (the canary's Write canary outcome record step
# binding STUCK_ACTION from the stuck step's outputs) is the
# wired/unwired axis. The same both-directions contract as case 1:
# the canary carrying the binding while item 13 still says no
# action leg is bound tells a responder a leg is measured when it
# reads unknown, and the runbook flipping its caveat before the
# binding lands documents coverage that does not exist. The
# detection anchor is the executed STUCK_ACTION binding on the
# summary step's env (a `steps.stuck.outputs.stuck_action` read on
# a non-comment line), not a comment-only mention - the same
# invocation-over-name rule case 1 uses.
CANARY_ACTION_WIRED="$(printf '%s' "$CANARY_NONCOMMENT" | grep -c 'steps\.stuck\.outputs\.stuck_action' || true)"
ITEM13_ACTION_UNWIRED_CAVEAT="$(printf '%s' "$ITEM13_JOINED" | grep -cF 'The workflow half is not yet wired' || true)"
ITEM13_ACTION_WIRED_CAVEAT="$(printf '%s' "$ITEM13_JOINED" | grep -cF 'binds the stuck arm' || true)"
if [ "$CANARY_ACTION_WIRED" -gt 0 ] && [ "$ITEM13_ACTION_WIRED_CAVEAT" -gt 0 ]; then
  pass "canary binds stuck_action and item 13 names the wired binding (states agree: wired)"
elif [ "$CANARY_ACTION_WIRED" -eq 0 ] && [ "$ITEM13_ACTION_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary binds no stuck_action and item 13 carries the unwired caveat (states agree: unwired, kubestellar-mcp#1595 open workflow half)"
elif [ "$CANARY_ACTION_WIRED" -eq 0 ] && [ "$ITEM13_ACTION_WIRED_CAVEAT" -gt 0 ]; then
  fail "item 13 names a wired action-leg binding but the canary binds none" \
    "the runbook documents a measurement the record does not carry; land the STUCK_ACTION binding on the Write canary outcome record step (item 13 carries the exact additions) or restore the unwired caveat, in the same PR as this expectation"
elif [ "$CANARY_ACTION_WIRED" -gt 0 ] && [ "$ITEM13_ACTION_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary binds stuck_action but item 13 still says no action leg is bound" \
    "flip the item 13 action-leg caveat to the wired wording in the same PR that lands the binding, so the runbook stops reading both legs as unknown on every live record"
else
  fail "item 13 carries neither action-leg caveat form" \
    "the paragraph no longer records the action legs' wiring state; restore one of the two caveat forms in the same PR as this expectation"
fi

# Case 5c: the unwired caveat cites the live tracker (#1595) while
# it stands, the same rule case 4 holds for #1572's unwired half -
# the citation is what makes the gap actionable, and it retires
# with the caveat it rides when the binding lands.
if [ "$CANARY_ACTION_WIRED" -eq 0 ]; then
  if grep -qF 'issues/1595' <<< "$ITEM13_JOINED" || grep -qF '#1595' <<< "$ITEM13_JOINED"; then
    pass "the item 13 action-leg caveat cites the live tracker #1595 for the unwired half"
  else
    fail "item 13 no longer cites #1595 as the live tracker for the unwired action-leg half" \
      "repoint the caveat at the live tracker (or flip it with the binding, which retires the citation) in the same PR"
  fi
else
  if grep -qF 'issues/1595' <<< "$ITEM13_JOINED" || grep -qF '#1595' <<< "$ITEM13_JOINED"; then
    fail "item 13 still cites the action-leg tracker #1595 after the binding landed" \
      "retire the citation with the caveat flip in the same PR that lands the binding, so the wired state does not point at a closed gap"
  else
    pass "the action-leg citation retired with the caveat when the binding landed"
  fi
fi

# Case 6: the absent-measurement polarity stays stated in the
# runbook, not only in the script. The sentence is what tells a
# responder reading a record why a leg reads unknown and why that is
# not a clean reading - the exact trap the tap #978 dead hand-off
# (a bound env the mode never read) set. The pin is the
# never-clean fragment, which both the by-hand paragraph and the
# workflow spec rely on.
if grep -qF 'an absent measurement cannot' <<< "$ITEM13_JOINED"; then
  pass "item 13 states the absent-measurement polarity"
else
  fail "item 13 lost the absent-measurement polarity sentence" \
    "the paragraph must keep explaining that an unbound leg defaults to the literal unknown, never success/clean/pass, or a responder will read an unknown leg as clean"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
