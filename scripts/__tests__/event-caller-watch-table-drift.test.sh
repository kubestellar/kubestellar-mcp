#!/bin/bash
# scripts/__tests__/event-caller-watch-table-drift.test.sh
#
# Drift tests pinning the event-caller-failure-count mode's
# EVENT_CALLER_WATCH_TABLE to the repository's actual workflow
# state, in both directions (kubestellar-mcp#1712, widened to the
# seven-member class by kubestellar-mcp#1715 and to eight by the
# tap-#1294-ported dispatch widening, the console-kb
# #4311 / kubestellar/console #26039 sibling class: the eight
# event-triggered reusable-caller workflows whose event runs no
# startup-failure detector this repository runs can see).
#
# The watch table is the mode's membership set: the count's --jq
# projection filters the window's startup_failure runs by workflow
# `name`, so a table entry whose workflow file no longer exists
# counts nothing (a stale entry, harmless but misleading), and an
# event-triggered reusable-caller workflow the table omits is as
# invisible as it was before the mode landed (the exact gap #1712
# files: assignment-helper's two Dec-7 startup_failure runs were
# found only because a person re-queried the API). Neither
# direction fails any behavior test on its own - the projection is
# a string built from the table, and no other suite compares it to
# the filesystem.
#
# Both directions are pinned:
#
#   - every table entry's file column must exist under
#     .github/workflows/ and the workflow's top-level `name:` must
#     equal the entry's name column (the projection filters on the
#     name the Actions API reports, which is the workflow file's
#     top-level `name:`, not the file name - a rename that leaves
#     the file name alone silently stops the entry from counting);
#   - every .github/workflows/*.yml that fires on one of the
#     event triggers the class covers (`issues`, `issue_comment`,
#     `pull_request`, or `workflow_dispatch` beside
#     `pull_request_target` - the #1294 boundary: a dispatched run
#     is an event run the burst projection drops, so prt+dispatch
#     is in class the same way a class trigger is), delegates its
#     job body to a `kubestellar/infra` reusable (the stale-pin shape that
#     produced both recorded incident classes, the #567/#877
#     nonexistent-callee startup failures and the Dec 5-7
#     org-wide burst), AND is not already covered by another
#     startup-failure detector must be in the table: a ninth
#     caller landing un-enumerated fails here.
#
# What "already covered by another detector" means in THIS
# repository (the four layers #1712's gap analysis names, with the
# #1715 correction: coverage is per EVENT, not per workflow):
#   - a workflow whose ONLY event triggers are
#     `pull_request_target` sits entirely inside the patrol's
#     burst projection (list-runs' server-side
#     event=pull_request_target filter) - pr-verifier.yml and
#     copilot-automation.yml live there;
#   - a workflow that ALSO fires on one of the three class
#     triggers is covered by the burst projection for its
#     pull_request_target runs ONLY - its `issues`/
#     `issue_comment`/`pull_request` runs are dropped by the same
#     server-side filter, so it BELONGS in the table: greetings.yml
#     and ai-fix.yml live there since #1715 (the founding class
#     exclusion keyed on any pull_request_target presence and left
#     their issues-event startup_failure runs - Greetings run
#     47900936443 and AI Fix with Copilot run 47900850232, both
#     2026-12-07T19:3xZ - in the exact four-layer blindness the
#     mode exists to close);
#   - a `schedule:` trigger puts the workflow inside the notify-job
#     health watch's WATCHED staleness set and its own notify-job
#     alert - stale.yml and scorecard.yml live there;
#   - a `push`-only trigger has no event-driven runs to lose.
#     A `workflow_dispatch` trigger is NOT in that set: the tap's
#     #1294 finding corrected this file's own earlier reasoning
#     ("a dispatch trigger produces no event-driven runs" is false
#     for a workflow that carries workflow_dispatch beside
#     pull_request_target - it produces dispatch runs, and the burst
#     projection's event filter drops them exactly like an `issues`
#     run), so copilot-automation.yml joined the watch table with
#     the #1294-ported widening and a prt-only exclusion now
#     requires the file to carry no class trigger AND no
#     workflow_dispatch trigger.
#
# The reusable-delegation test is deliberately structural (one of
# the three class triggers + a `uses: kubestellar/infra` line + not
# covered by another detector), not behavioural: the point is to
# force a decision (add the new caller or argue it out of the
# class) at the moment a new event-triggered infra caller lands,
# the same forcing function the canary's staleness table applies
# to scheduled workflows. A caller that gains a `schedule:`
# trigger, or drops its class triggers down to
# pull_request_target-only, leaves the class by gaining a detector
# for every event it can fire on, and the test follows it out.
#
# Pure filesystem reads: no network, no GitHub API calls, no
# workflow changes. The table itself is read from
# scripts/startup_failure_patrol.sh's EVENT_CALLER_WATCH_TABLE
# constant (the pipe-separated `file|name` lines), never
# hand-copied here, so this suite cannot drift from the constant it
# pins.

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
WORKFLOWS_DIR="$ROOT/.github/workflows"

if [ ! -f "$PATROL_SCRIPT" ]; then
  echo "event-caller-watch-table-drift.test.sh: patrol script not found at $PATROL_SCRIPT" >&2
  exit 2
fi
if [ ! -d "$WORKFLOWS_DIR" ]; then
  echo "event-caller-watch-table-drift.test.sh: workflows directory not found at $WORKFLOWS_DIR" >&2
  exit 2
fi

echo ""
echo "event-caller-watch-table-drift (EVENT_CALLER_WATCH_TABLE vs .github/workflows/)"
echo ""

# The watch table, read from the script's own constant: slice the
# assignment block (a multi-line string), then take its pipe-
# separated `file|name` lines. Reading the constant - not a
# hand-copied list here - is the both-directions pin's other half:
# a table edit cannot leave this suite asserting the old set.
# Here-string, not printf|pipe: PATROL_TEXT is the entry-plus-modules
# concatenation the #1796 split built, and an early-exit awk reader on
# the write end of a pipe SIGPIPEs the printf builtin once more than a
# pipe buffer of text remains unread (set -euo pipefail turns that
# into the suite's own death); awk reading the here-string directly
# never has a writer to lose.
WATCH_TABLE="$(awk '/^EVENT_CALLER_WATCH_TABLE=/{inblock=1; sub(/^EVENT_CALLER_WATCH_TABLE="/, ""); if ($0 ~ /"$/) {sub(/"$/, ""); print; exit} print; next} inblock && /"$/{sub(/"$/, ""); print; exit} inblock{print}' <<< "$PATROL_TEXT")"
if [ -z "$WATCH_TABLE" ]; then
  echo "event-caller-watch-table-drift.test.sh: the EVENT_CALLER_WATCH_TABLE constant was not found in $PATROL_SCRIPT" >&2
  exit 2
fi
TABLE_ENTRY_COUNT="$(printf '%s\n' "$WATCH_TABLE" | grep -c .)"
if [ "$TABLE_ENTRY_COUNT" -lt 3 ]; then
  echo "event-caller-watch-table-drift.test.sh: implausibly few watch-table entries ($TABLE_ENTRY_COUNT) - the extraction is likely broken" >&2
  exit 2
fi

# The workflow's top-level `name:` value, or empty when absent.
workflow_name() {
  sed -n 's/^name:[[:space:]]*//p' "$1" | head -1 | sed 's/^"//; s/"$//'
}

# Whether the workflow carries one of the three class triggers
# (two-space indentation: the `on:` block's direct keys).
has_class_trigger() {
  grep -Eq '^  (issues|issue_comment|pull_request):' "$1"
}

# Whether the workflow triggers on pull_request_target (the burst
# projection's class - covered by list-runs for THAT event only;
# the #1715 rule: carrying pull_request_target does NOT remove a
# workflow from this class when it also fires on a class trigger,
# because the burst projection's server-side event filter still
# drops those runs).
has_pr_target_trigger() {
  grep -Eq '^  pull_request_target:' "$1"
}

# Whether the workflow's ONLY event triggers are
# pull_request_target (fully inside the burst projection: no
# `issues`/`issue_comment`/`pull_request` run can exist for it, so
# the class trigger is the only event-driven run class to lose).
# workflow_dispatch BREAKS prt-only the same way a class trigger
# does (the #1294 correction, ported from the tap): a dispatched
# run's event is `workflow_dispatch`, never `pull_request_target`,
# so the burst projection drops it - the pre-#1294 rule ignored
# the dispatch trigger on the false reasoning that it produces no
# event-driven runs, which left copilot-automation.yml's dispatched
# startup_failure runs in the same four-layer blindness the class
# exists to close.
prt_only_events() {
  grep -Eq '^  (issues|issue_comment|pull_request):' "$1" && return 1
  grep -Eq '^  workflow_dispatch:' "$1" && return 1
  grep -Eq '^  pull_request_target:' "$1"
}

# Whether the workflow runs on a schedule (the staleness set's
# class - covered by the notify-job health watch and the notify
# jobs themselves).
has_schedule() {
  grep -Eq '^  schedule:' "$1"
}

# Whether the workflow delegates to a kubestellar/infra reusable.
uses_infra_reusable() {
  grep -q 'uses: kubestellar/infra/' "$1"
}

# Case 1: every table entry names a real workflow file whose
# top-level name matches the entry's name column (the projection
# filters on the name the Actions API reports). The file column is
# read with `_name` as a placeholder for the unused second field
# (the pipe-separator read needs both columns named or the split
# drifts; only the first is consumed here, and the name column is
# Case 1b's read).
stale_entries=""
for entry in $(
  printf '%s\n' "$WATCH_TABLE" | while IFS='|' read -r file _name; do
    printf '%s\n' "$file"
  done
); do
  entry_file="$entry"
  if [ ! -f "$WORKFLOWS_DIR/$entry_file" ]; then
    stale_entries="$stale_entries $entry_file"
    continue
  fi
done
if [ -z "$stale_entries" ]; then
  pass "every watch-table entry names a workflow file that exists"
else
  fail "watch-table entries with no workflow file:$stale_entries" \
    "a deleted workflow leaves a stale entry that can never fire on the deleted callee; remove it from EVENT_CALLER_WATCH_TABLE in scripts/startup_failure_patrol.sh in the same change"
fi

# Case 1b: every entry's name column equals the workflow file's
# top-level name: (the --jq projection filters on the API-reported
# name; a rename that leaves the file name alone silently stops
# the entry from counting).
mismatched=""
while IFS='|' read -r entry_file entry_name; do
  [ -n "$entry_file" ] || continue
  [ -f "$WORKFLOWS_DIR/$entry_file" ] || continue
  actual_name="$(workflow_name "$WORKFLOWS_DIR/$entry_file")"
  if [ "$actual_name" != "$entry_name" ]; then
    mismatched="$mismatched $entry_file (table '$entry_name' vs workflow '$actual_name')"
  fi
done <<< "$WATCH_TABLE"
if [ -z "$mismatched" ]; then
  pass "every watch-table entry's name column matches its workflow's top-level name:"
else
  fail "watch-table entries whose name column drifted:$mismatched" \
    "the mode's --jq projection filters on the name the Actions API reports (the workflow's top-level name:), so a mismatched entry counts nothing; update EVENT_CALLER_WATCH_TABLE in the same change"
fi

# Case 2: every unlisted event-triggered infra-delegating workflow
# is in the table (a ninth caller cannot land un-enumerated). A
# workflow already inside another startup-failure detector's class
# for EVERY event it can fire on (pull_request_target-only events,
# or a schedule with its own notify job) is covered and skipped.
# The #1715 rule: a workflow that fires on a class trigger stays
# in the class even when it also carries pull_request_target - the
# burst projection covers its prt runs only, never its
# issues/issue_comment/pull_request ones. The #1294 rule this
# suite's own review paid for: the admission gate must key on the
# same boundary prt_only_events does, or the enforcement arm is
# narrower than the rule it exists to force - the pre-fix gate
# required a class trigger before anything else, so an infra-
# delegating workflow carrying only prt+dispatch triggers
# (copilot-automation's exact shape) never entered the walk and
# the widened boundary had no forcing function. A file carrying
# pull_request_target beside workflow_dispatch is admitted by the
# has_dispatch_trigger arm below. That arm's boundary is the
# ported one and it is deliberately narrower than "any dispatch
# bearer": a workflow carrying ONLY workflow_dispatch (no prt, no
# class trigger, no schedule) is skipped by the gate before
# prt_only_events is ever consulted, so a hypothetical
# dispatch-only infra-delegating caller's dispatched
# startup_failure runs would sit in the same four-layer blindness
# with nothing forcing a table decision. No such workflow exists
# in the tree today (verified by trigger inventory: every
# dispatch-bearing infra caller - ai-fix, copilot-automation,
# scorecard, stale - also carries prt, a class trigger or a
# schedule), and the ported #1294 boundary scopes the dispatch
# arm to prt+dispatch because the tap's live instance was a
# prt+dispatch caller. Backlog note for the day a dispatch-only
# infra-delegating caller lands: widen this gate's admission
# condition by dropping the has_pr_target_trigger term so any
# dispatch bearer enters the walk (one line, the same arm the
# review-fix pass added for prt+dispatch files) - prt_only_events
# already treats any workflow_dispatch bearer as not-prt-only,
# so the rest of the walk needs no change.
has_dispatch_trigger() {
  grep -Eq '^  workflow_dispatch:' "$1"
}
unlisted=""
for wf in "$WORKFLOWS_DIR"/*.yml; do
  wf_name="$(basename "$wf")"
  if ! has_class_trigger "$wf" \
    && ! { has_dispatch_trigger "$wf" && has_pr_target_trigger "$wf"; }; then
    continue
  fi
  uses_infra_reusable "$wf" || continue
  prt_only_events "$wf" && continue
  has_schedule "$wf" && continue
  in_table="no"
  while IFS='|' read -r entry_file _unused_name; do
    [ -n "$entry_file" ] || continue
    if [ "$entry_file" = "$wf_name" ]; then
      in_table="yes"
      break
    fi
  done <<< "$WATCH_TABLE"
  if [ "$in_table" != "yes" ]; then
    unlisted="$unlisted $wf_name"
  fi
done
if [ -z "$unlisted" ]; then
  pass "every unlisted event-triggered infra-delegating workflow is in the table"
else
  fail "event-triggered infra-delegating workflows missing from the table:$unlisted" \
    "these fire on issues/issue_comment/pull_request events, or carry workflow_dispatch beside pull_request_target (whose dispatched runs the burst projection drops - the #1294 boundary), delegate to a kubestellar/infra reusable, and no other startup-failure detector covers those event runs (the #1712 class, #1715's and #1294's boundaries); add each to EVENT_CALLER_WATCH_TABLE in scripts/startup_failure_patrol.sh or record why it is out of class"
fi

# Case 3: no table entry duplicates another detector's class (a
# covered workflow needs no second detector): no entry's ONLY
# event triggers are pull_request_target, and no entry carries a
# schedule trigger. An entry that also carries
# pull_request_target beside its class triggers is NOT a
# duplicate: the burst projection counts its prt runs only, and
# the table is the only detector for its class-trigger runs (the
# #1715 correction - greetings.yml and ai-fix.yml legitimately
# carry both).
duplicate_class=""
while IFS='|' read -r entry_file _unused_name; do
  [ -n "$entry_file" ] || continue
  [ -f "$WORKFLOWS_DIR/$entry_file" ] || continue
  if prt_only_events "$WORKFLOWS_DIR/$entry_file"; then
    duplicate_class="$duplicate_class $entry_file(pull_request_target-only)"
  fi
  if has_schedule "$WORKFLOWS_DIR/$entry_file"; then
    duplicate_class="$duplicate_class $entry_file(schedule)"
  fi
done <<< "$WATCH_TABLE"
if [ -z "$duplicate_class" ]; then
  pass "no watch-table entry sits inside another startup-failure detector's class"
else
  fail "watch-table entries another detector already covers:$duplicate_class" \
    "a workflow whose only event triggers are pull_request_target sits inside the patrol's burst projection and a schedule: trigger inside the notify-job health watch; remove the duplicate entry from EVENT_CALLER_WATCH_TABLE in the same change"
fi

# Case 4: the projection's membership set (the jq JSON array the
# mode inlines) is derived from the table, not hand-copied beside
# it - the awk pipeline that builds EVENT_CALLER_WATCH_NAMES_JQ
# from EVENT_CALLER_WATCH_TABLE must still exist in the script, so
# the two cannot drift apart.
if grep -qF 'EVENT_CALLER_WATCH_NAMES_JQ="$(printf '"'"'%s\n'"'"' "$EVENT_CALLER_WATCH_TABLE"' <<< "$PATROL_TEXT"; then
  pass "the projection's membership set is derived from the watch table"
else
  fail "the projection's membership set is no longer derived from the watch table" \
    "EVENT_CALLER_WATCH_NAMES_JQ must be built from EVENT_CALLER_WATCH_TABLE (the awk pipeline), never hand-copied, or the projection's membership set can drift from the table this suite pins"
fi

# Case 5: the table names exactly the eight class members recorded
# in the runbook and the mode's header comment (add-help-wanted,
# ai-fix, assignment-helper, copilot-automation, copilot-dco,
# feedback, greetings, label-helper - the #1715 widening added
# ai-fix and greetings, whose issues-event startup_failure runs
# the burst projection's event filter drops, and the #1294-ported
# widening added copilot-automation, whose dispatched runs the
# same filter drops). A ninth member is Case 2's territory (the
# filesystem decides); this pin holds the KNOWN set so a wholesale
# table replacement cannot quietly drop a member the filesystem
# cannot restore (the file exists either way; only this count
# catches the omission).
if [ "$TABLE_ENTRY_COUNT" -eq 8 ]; then
  pass "the watch table carries the eight recorded class members"
else
  fail "the watch table carries $TABLE_ENTRY_COUNT entries, expected the eight recorded class members" \
    "the class this mode covers has eight members (add-help-wanted, ai-fix, assignment-helper, copilot-automation, copilot-dco, feedback, greetings, label-helper); a change to that set is a class change - update the runbook's manual safeguard item 14 and this pin in the same PR"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
