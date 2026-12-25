#!/bin/bash
# scripts/__tests__/pr-target-burst-doc-drift.test.sh
#
# Drift tests for the CLASS-LEVEL contract of the "Incident class:
# correlated startup_failure bursts" section of
# runbooks/mcp-server-operations/ci-incidents-and-escalation.md: the
# workflow set, the no-alert claim, the close condition and the audit
# wiring. The DATED RECORD pins (the observed instance, the recurrence
# and extension records, the collateral-close history, the two-clock
# window end, the Dec-10 observation and the terminal record) moved to
# pr-target-burst-chronology-drift.test.sh when the chronology split
# out of the runbook (the file-size-ratchet remedy); this file keeps
# every pin whose content stayed in the class runbook, sourced
# verbatim from the pre-split suite.
#
# Original header, retained for the class-level pins' provenance:
#
# Drift tests for the "Incident class: correlated startup_failure bursts
# across all pull_request_target workflows" subsection of
# runbooks/mcp-server-operations/ci-incidents-and-escalation.md (added with kubestellar-mcp#1380,
# after the 2026-12-04 burst, and recalibrated to the all-day facts with
# kubestellar-mcp#1405). The runbook pins several repository-verifiable
# facts about that class; these tests fail if the repository and the runbook
# drift apart, mirroring check-runbook-anchors.test.sh's role for alert
# deep-links. Specifically:
#
#   - the set of workflows triggering on pull_request_target must match the
#     four names the runbook's "Not covered by any alert" paragraph pins;
#     adding or removing a pull_request_target workflow changes the burst
#     signature and must update that paragraph in the same PR;
#   - the runbook must still claim no alert covers the startup_failure
#     conclusion, and that claim must stay true in its precise form:
#     alert-canary.yml's WATCHED notify-job list must not gain a
#     pull_request_target workflow and the canary must carry no
#     status=startup_failure gate over the BURST class. The one
#     exception (#1715's event-caller arm, the #1712 detector): the
#     canary's `Check for event-caller startup failures` step counts
#     two of the four prt workflows' startup_failure runs by NAME
#     (greetings.yml, ai-fix.yml - the two that also fire on `issues`
#     events, whose event runs the patrol's burst projection drops)
#     through the tested event-caller-failure-count mode. That arm is
#     a SECOND detector for those two workflows' prt runs, not an
#     alert gate on the burst class: it reds a scheduled canary run
#     and files the event-caller tracker, while the patrol remains
#     the detector that sizes and files the burst itself. The
#     no-duplication pin therefore walks the WATCHED staleness set's
#     declaration, not any mention of a prt file name anywhere in
#     the canary (a tracker body naming greetings.yml is not a
#     notify-job watch);
#   - the incident-class heading must keep its exact slug, because the
#     section is cross-linked from the PR-gating Diagnosis steps and the
#     Table of Contents above it;
#   - triage step 5 must keep pointing at a live tracker for the patrol gap
#     (#1440, which carries the workflow half's exact replacement text), not
#     the collateral-closed #1405, and must name the landed tested half
#     (scripts/startup_failure_patrol.sh) - the section must not cite a
#     closed issue for a live gap again (kubestellar-mcp#1440);
#   - the recurrence record (kubestellar-mcp#1405) must keep its heading
#     slug (cross-linked from the "Current status" paragraph), its all-day
#     count (82 of 82 runs, zero successes), its last-observed bound
#     (16:12:26Z), and the crossed escalation criterion with the
#     arm-cannot-fire constraint, so the record cannot silently regress to
#     the first-minute framing;
#   - the Dec 5-7 extension (kubestellar-mcp#1463) must keep its heading
#     slug, its verified sizing (199 further runs across 33 branches
#     through 2026-12-07T00:18:59Z), and the patrol first-run note, so the
#     record cannot regress to treating 16:12:26Z as the end of the burst;
#   - the patrol's first firing (kubestellar-mcp#1472) must keep its
#     heading slug, its verified sizing (83 in-window runs across 15
#     branches, newest observed 47777105791 at 2026-12-07T08:04:50Z), and
#     its citations of the patrol run (47779949761) and the auto-filed
#     tracker (#1472), so the hand-off from the manual counts to the
#     patrol's own record stays falsifiable.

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
WORKFLOWS_DIR="$ROOT/.github/workflows"

if [ ! -f "$RUNBOOK" ]; then
  echo "pr-target-burst-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi

echo ""
echo "pr-target-burst-doc-drift (runbook vs repository facts)"
echo ""

# The exact set the runbook pins. Keep in sync with the "Not covered by any
# alert" paragraph in the incident-class subsection.
PINNED_PR_TARGET_WORKFLOWS=(pr-verifier.yml greetings.yml ai-fix.yml copilot-automation.yml)

# Case 1: every pinned workflow file exists.
missing=""
for w in "${PINNED_PR_TARGET_WORKFLOWS[@]}"; do
  if [ ! -f "$WORKFLOWS_DIR/$w" ]; then
    missing="$missing $w"
  fi
done
if [ -z "$missing" ]; then
  pass "all four pinned pull_request_target workflow files exist"
else
  fail "pinned workflow files missing:$missing" \
    "update the incident-class subsection of runbooks/mcp-server-operations/ci-incidents-and-escalation.md (and this list) to match the repository"
fi

# Case 2: every pinned workflow still triggers on pull_request_target.
not_triggering=""
for w in "${PINNED_PR_TARGET_WORKFLOWS[@]}"; do
  if [ -f "$WORKFLOWS_DIR/$w" ]; then
    if ! grep -Eq '^  pull_request_target:' "$WORKFLOWS_DIR/$w"; then
      not_triggering="$not_triggering $w"
    fi
  fi
done
if [ -z "$not_triggering" ]; then
  pass "every pinned workflow still triggers on pull_request_target"
else
  fail "pinned workflows no longer triggering on pull_request_target:$not_triggering" \
    "update the incident-class subsection and this list together"
fi

# Case 3: no unpinned workflow triggers on pull_request_target (a new one
# widens the burst signature the runbook describes).
pinned_pattern=" $(printf '%s ' "${PINNED_PR_TARGET_WORKFLOWS[@]}") "
unpinned=""
for f in "$WORKFLOWS_DIR"/*.yml; do
  name="$(basename "$f")"
  case "$pinned_pattern" in
    *" $name "*) continue ;;
  esac
  if grep -Eq '^  pull_request_target:' "$f"; then
    unpinned="$unpinned $name"
  fi
done
if [ -z "$unpinned" ]; then
  pass "no workflow outside the pinned set triggers on pull_request_target"
else
  fail "unpinned pull_request_target workflows found:$unpinned" \
    "a new pull_request_target workflow changes the burst signature; add it to the runbook's pinned list and this test in the same PR"
fi

# Case 4: the incident-class heading keeps the exact slug the Diagnosis
# steps and Table of Contents link at.
HEADING='### Incident class: correlated `startup_failure` bursts across all `pull_request_target` workflows'
if grep -qF "$HEADING" "$RUNBOOK"; then
  pass "incident-class heading is intact (slug preserved for cross-links)"
else
  fail "incident-class heading not found verbatim" \
    "the heading was renamed or re-leveled; update the Diagnosis-steps and Table-of-Contents links that point at its slug"
fi

# Case 5: the runbook pins the landed patrol as the class's only coverage,
# and that claim holds against the repository: the patrol workflow exists
# and queries status=startup_failure. (Before the patrol landed, this case
# pinned the "Not covered by any alert" claim; the workflow half of #1440
# flipped it in the same PR that landed the workflow, per the failure
# message's own instruction.)
if grep -q "Covered only by the scheduled patrol" "$RUNBOOK"; then
  pass "runbook states the startup_failure class is covered by the scheduled patrol"
else
  fail "runbook's patrol-coverage claim was removed" \
    "if the patrol was removed, update the incident-class subsection and this test together; if it exists, the subsection must say so"
fi
PATROL_WF="$WORKFLOWS_DIR/startup-failure-patrol.yml"
if [ -f "$PATROL_WF" ]; then
  pass "startup-failure-patrol.yml exists"
else
  fail "startup-failure-patrol.yml not found" \
    "the runbook claims patrol coverage; the workflow that provides it must exist, or the claim (and this test) must be updated together"
fi
if grep -q 'startup_failure_patrol.sh list-runs' "$PATROL_WF" 2>/dev/null \
  && grep -q 'startup_failure_patrol.sh patrol-body' "$PATROL_WF" 2>/dev/null; then
  pass "the patrol workflow invokes the tested script's list-runs and patrol-body modes"
else
  fail "startup-failure-patrol.yml no longer invokes the tested script's modes" \
    "the query and body rendering live in scripts/startup_failure_patrol.sh precisely so they stay regression-tested; an inline rewrite unwires them from scripts/__tests__/startup-failure-patrol.test.sh"
fi
# The canary's startup_failure references are scoped to two non-burst
# arms: the patrol's own liveness leg (#1536), which is NOT a
# startup_failure gate (it counts the patrol workflow's own runs, any
# conclusion, and alarms on zero, so the class's only detector being
# dead is itself detected), and - since #1712, widened by #1715 - the
# `Check for event-caller startup failures` step, which counts the
# event-triggered reusable-caller class through the tested
# event-caller-failure-count mode of scripts/startup_failure_patrol.sh.
# The mode's query (status=startup_failure with the watch names riding
# a --jq projection and NO server-side event filter) does name-count
# greetings.yml and ai-fix.yml prt runs as a side effect, which is why
# the workflow-name walk below reads only the WATCHED staleness set's
# declaration line - the notify-job health watch's own membership -
# and not any mention of a prt file name anywhere in the canary: a
# tracker body or comment naming greetings.yml is not a notify-job
# watch, and the event-caller arm reds a scheduled canary run and
# files the event-caller tracker rather than gating the burst class,
# which the patrol alone sizes and files.
if grep -q 'status=startup_failure' "$CANARY"; then
  fail "alert-canary.yml now queries status=startup_failure" \
    "the runbook's patrol-only coverage claim is stale; update the incident-class subsection and this test together"
else
  pass "alert-canary.yml still gates on failure conclusions only (its startup_failure mentions are the patrol-liveness and event-caller legs, not a burst detection gate), as the runbook claims"
fi
# The WATCHED declaration line: the notify-job health watch's
# membership, the thing whose gaining a prt workflow would actually
# duplicate the patrol's detection of scheduled notify failures.
WATCHED_LINE="$(grep -n 'WATCHED=' "$CANARY" | head -1 | sed 's/^[0-9]*://')"
canary_watches_pr_target=""
for w in "${PINNED_PR_TARGET_WORKFLOWS[@]}"; do
  if grep -q "$w" <<< "$WATCHED_LINE"; then
    canary_watches_pr_target="$canary_watches_pr_target $w"
  fi
done
if [ -z "$canary_watches_pr_target" ]; then
  pass "alert-canary.yml's WATCHED notify-job set gains none of the pull_request_target workflows"
else
  fail "alert-canary.yml's WATCHED set now includes:$canary_watches_pr_target" \
    "the notify-job health watch gaining a pull_request_target workflow would duplicate the patrol's detection and stale the runbook's patrol-only claim; update the incident-class subsection and this test together"
fi

# Case 12: the escalation criterion is recorded as crossed for 2026-12-04,
# so the detection-proposal decision is decidable from the record.
if grep -qF 'The 2026-12-04 event crossed this criterion' "$RUNBOOK"; then
  pass "escalation criterion recorded as crossed for 2026-12-04"
else
  fail "the crossed-criterion statement vanished from triage step 5" \
    "without it the recurrence record documents the outage but leaves the escalation decision unexamined"
fi

# Case 13: the arm-cannot-fire constraint stays recorded next to the
# detection proposal, so nobody lands a dead workflow_run arm believing it
# covers the class (kubestellar/console-kb#3980's post-merge finding).
if grep -qF 'a `workflow_run`-triggered arm **cannot fire** for this class' "$RUNBOOK"; then
  pass "arm-cannot-fire constraint still recorded in triage step 5"
else
  fail "the arm-cannot-fire constraint vanished from triage step 5" \
    "a reader following step 5 without it could land a watch-list-plus-arm edit that provably cannot detect the class"
fi

# Case 14: the runbook names the only viable detector (a scheduled
# Actions-API patrol), and that detector claim stays consistent with the
# repository: no workflow may gain a startup_failure status query that
# would make the "not covered by any alert" paragraph stale without a
# matching doc update.
if grep -qF 'scheduled Actions-API patrol' "$RUNBOOK"; then
  pass "scheduled Actions-API patrol still named as the only viable detector"
else
  fail "the patrol proposal vanished from triage step 5" \
    "it is the actionable half of the crossed criterion; keep it (and issue #1440's link) with the constraint"
fi
# The patrol is the one workflow that runs the tested script; the
# status=startup_failure query itself lives inside
# scripts/startup_failure_patrol.sh (kept under test by its own suite),
# so detecting "a workflow queries the class" means detecting the
# invocation, the way tap's drift test does.
patrol_watchers=""
for f in "$WORKFLOWS_DIR"/*.yml; do
  if grep -q 'startup_failure_patrol.sh list-runs' "$f"; then
    patrol_watchers="$patrol_watchers $(basename "$f")"
  fi
done
if [ "$patrol_watchers" = " startup-failure-patrol.yml" ]; then
  pass "exactly one workflow (the patrol) runs the tested list-runs query"
else
  fail "unexpected set of workflows running the patrol script:${patrol_watchers:-none}" \
    "the patrol landed as startup-failure-patrol.yml; any other workflow running the class query, or the patrol being renamed/removed, must update the runbook's step 5 and this test in the same PR"
fi

# Case 15: triage step 5 names the landed patrol workflow and keeps the
# #1440 citation as history (not as an open tracker): the workflow half
# landed, so the gap #1440 tracked is closed. The #1405 citation must stay
# explicitly superseded-by (the collateral-shutdown record).
if grep -qF 'startup-failure-patrol.yml' "$RUNBOOK"; then
  pass "triage step 5 names the landed patrol workflow"
else
  fail "triage step 5 no longer names the landed patrol workflow" \
    "the runbook's step 5 must keep pointing at startup-failure-patrol.yml as the landed detector, or this test updated with a removal"
fi
if grep -qF 'issues/1405)' "$RUNBOOK" && ! grep -qF 'supersedes the collateral-closed' "$RUNBOOK"; then
  fail "triage step 5 cites #1405 as if it were the open tracker" \
    "#1405 was auto-closed by PR #1406's closing keyword with the patrol unlanded; either drop the citation or keep it explicitly superseded-by, as the current text does"
else
  pass "no live-tracker citation of the closed #1405 without a superseded-by qualifier"
fi
# Case 16: the tested half the runbook names is real on disk (a
# removal rots the runbook's step-5 citation, exactly as #1405's
# rotted). Post-#1796 split, PATROL_TEXT = entry + the seven family
# modules the entry sources, hard-listed NOT globbed - an unsourced
# module must not satisfy these pins.
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
PATROL_TEXT="$(cat "$PATROL_SCRIPT" "$ROOT"/scripts/lib/startup-failure-patrol-modes/{patrol-common,modes,burst,canary,liveness,stuck,dedup}.sh)"
if [ -f "$PATROL_SCRIPT" ]; then
  pass "scripts/startup_failure_patrol.sh exists, as the runbook's step 5 cites"
else
  fail "scripts/startup_failure_patrol.sh not found" \
    "the runbook's step 5 names it as the landed tested half; remove or repoint the citation and this pin in the same PR"
fi
if ls "$ROOT"/scripts/__tests__/startup-failure-patrol.*.test.sh >/dev/null 2>&1; then
  pass "the patrol's regression suite exists beside its script"
else
  fail "no scripts/__tests__/startup-failure-patrol.*.test.sh part found" \
    "the patrol script is CI-gated only through its test; a missing suite means the tested half is unguarded"
fi
# Case 19: the runbook's "Closing the loop" section states the burst
# tracker's close condition durably (burst clears AND a patrol window
# reports a clean pass; the close itself a human act). Before this
# section, the condition lived only in a closed issue's comments - the
# #1440/#1405 lesson: closed issues are not durable homes.
if grep -qF "#### Closing the loop: the tracker's close condition" "$RUNBOOK"; then
  pass "the Closing-the-loop section keeps its heading"
else
  fail "the Closing-the-loop section heading vanished" \
    "the tracker's close condition needs a durable home in the runbook, not a closed issue's comments"
fi
if grep -qF 'patrol window reports a clean pass' "$RUNBOOK"; then
  pass "the close condition still names the clean-pass half"
else
  fail "the clean-pass half of the close condition vanished" \
    "the condition has two halves (burst clears, patrol reports clean); dropping one un-ends incidents early"
fi
if grep -qF 'never closes the issue it files' "$RUNBOOK"; then
  pass "the human-closes-the-tracker rule stays stated"
else
  fail "the human-closes-the-tracker rule vanished" \
    "ending an incident stays a person's decision; the patrol posts evidence, a human closes"
fi

# Case 20: the clean-window-body and patrol-summary script modes the
# runbook names are real in the script (the runbook's triage step 5 says
# the workflow has not wired them yet, so the citation is the only thing
# keeping the modes discoverable; a removed mode must flip the runbook's
# not-yet-wired sentence in the same PR, the pin-then-flip convention
# case 16 uses for the script itself).
if grep -q 'clean-window-body)' -- <<< "$PATROL_TEXT"; then
  pass "clean-window-body mode exists in the patrol script"
else
  fail "clean-window-body mode vanished from scripts/startup_failure_patrol.sh" \
    "the runbook's Closing-the-loop section names it as the landed script half; remove the citation and this pin in the same PR"
fi
if grep -q 'patrol-summary)' -- <<< "$PATROL_TEXT"; then
  pass "patrol-summary mode exists in the patrol script"
else
  fail "patrol-summary mode vanished from scripts/startup_failure_patrol.sh" \
    "the runbook's triage step 5 names it as the landed outcome-record half; remove the citation and this pin in the same PR"
fi
if grep -q 'PATROL_SUMMARY' <<< "$PATROL_TEXT"; then
  pass "the PATROL_SUMMARY record name is stable in the script"
else
  fail "the PATROL_SUMMARY record name vanished from the script" \
    "the runbook's triage step 5 cites the record's key order as the grep marker; renaming it must update the runbook in the same PR"
fi

# Case 21: the wired workflow half stays pinned in BOTH directions.
# The runbook must say the workflow wires the two modes (a reader must
# know a clean window posts its all-clear on an open tracker, and that
# a dead query reds the job through the summary step), and the
# workflow must indeed wire them (the widened dedup check, the
# clean-window resolution step, and the if: always() patrol-summary
# step - if any is dropped, the runbook's wired sentence claims
# coverage the workflow lost, the exact silent-drift case this test
# exists to catch). The pre-wiring pins flipped when the workflows-
# capable lane landed the half - the both-directions pattern
# alert-canary-staleness-doc-drift.test.sh uses.
if grep -q 'has \*\*not' "$RUNBOOK" && grep -q 'wired yet' "$RUNBOOK"; then
  fail "the runbook still says the patrol modes are not wired" \
    "the workflow half landed; flip the runbook's not-yet-wired sentence (triage step 5 and the Closing-the-loop section) in the same PR as this flip"
else
  pass "the runbook no longer carries the not-yet-wired sentence for the patrol modes"
fi
if grep -q 'clean-window-body' "$PATROL_WF" && grep -q 'patrol-summary' "$PATROL_WF"; then
  pass "the patrol workflow wires clean-window-body/patrol-summary"
else
  fail "the patrol workflow lost its clean-window-body/patrol-summary wiring" \
    "restore the clean-window resolution step and the if: always() patrol-summary step, or update the runbook's wired wording and this case together"
fi
if grep -q "always() && steps.list.outcome == 'success'" "$PATROL_WF"; then
  pass "the patrol workflow widens the dedup check to clean windows"
else
  fail "the patrol workflow lost the widened dedup check" \
    "the clean-window resolution step needs the dedup step to run on a clean window too; restore the always() && steps.list.outcome == 'success' guard or the all-clear is never posted"
fi

# Case 22: the audit-tracker-closes mode the runbook's Closing the
# loop section names is wired into the workflow in BOTH directions.
# The runbook must say the audit step exists (a reader must know a
# collateral close is observed automatically, not only by a lane
# reading the tracker by hand), and the workflow must indeed wire it
# (the "Audit closed burst trackers" step after the patrol-summary
# step, guarded on the list step's success so a dead query never
# audits - if it is dropped, the runbook's audited-close sentence
# claims coverage the workflow lost). The same both-directions shape
# case 21 uses for the clean-window half.
if grep -q 'Audit closed burst trackers' "$PATROL_WF" \
  && grep -q 'audit-tracker-closes' "$PATROL_WF"; then
  pass "the patrol workflow wires the audit-tracker-closes mode"
else
  fail "the patrol workflow lost its audit-tracker-closes wiring" \
    "restore the Audit closed burst trackers step, or update the runbook's Closing the loop audit paragraph and this case together"
fi
if grep -qF 'Audit closed burst trackers' "$RUNBOOK"; then
  pass "the runbook names the wired audit step"
else
  fail "the runbook's audit paragraph no longer names the wired step" \
    "the Closing the loop section must name the Audit closed burst trackers step it says is wired, or flip both in the same PR"
fi
if grep -q 'audit-tracker-closes)' -- <<< "$PATROL_TEXT"; then
  pass "audit-tracker-closes mode exists in the patrol script"
else
  fail "audit-tracker-closes mode vanished from scripts/startup_failure_patrol.sh" \
    "the runbook's Closing the loop section names the wired audit step; removing the mode must flip the runbook and this pin in the same PR"
fi
if grep -q 'BURST_TRACKER_CLOSE_AUDIT_SUMMARY' <<< "$PATROL_TEXT"; then
  pass "the BURST_TRACKER_CLOSE_AUDIT_SUMMARY record name is stable in the script"
else
  fail "the BURST_TRACKER_CLOSE_AUDIT_SUMMARY record name vanished from the script" \
    "the audit's outcome record is the grep marker the workflow's step log carries; renaming it must update this pin in the same PR"
fi

# Case 23: the audit's full-page refusal (#1520, console-kb #4118's
# contract landed there as #4119). The refusal exists because the
# all-clear the classification keys on is the LAST comment on a
# correctly-closed tracker - the one most likely past page 1 - so a
# comment page that comes back exactly full must never be judged.
# The pin holds all three halves together: the constant, the refusal
# branch, and the runbook sentence, so the guard cannot silently
# un-land (the #1520 finding was a comment block claiming this exact
# refusal while the code did not implement it).
if grep -q 'COMMENTS_PAGE_SIZE=100' -- <<< "$PATROL_TEXT"; then
  pass "the audit carries the COMMENTS_PAGE_SIZE constant"
else
  fail "the audit lost its COMMENTS_PAGE_SIZE constant" \
    "the comment read and the full-page refusal must compare against one number; a loose 100 in the URL can drift from the refusal"
fi
if grep -qF 'possibly truncated: the page returned exactly' -- <<< "$PATROL_TEXT"; then
  pass "the audit refuses a possibly-truncated comment page"
else
  fail "the audit lost its full-comment-page refusal" \
    "a tracker whose comment page comes back exactly full must exit 1 unjudged (#1520); restoring a refusal must keep the diagnostic naming the tracker and the page size"
fi
if grep -q 'comments?per_page=${COMMENTS_PAGE_SIZE}' -- <<< "$PATROL_TEXT"; then
  pass "the comment read uses the COMMENTS_PAGE_SIZE constant"
else
  fail "the audit's comment read stopped using the COMMENTS_PAGE_SIZE constant" \
    "a loose per_page=100 in the URL drifts from the refusal's comparison constant (#1520)"
fi
if grep -q 'comes back exactly full (100 comments) is refused' "$RUNBOOK"; then
  pass "the runbook records the full-page refusal"
else
  fail "the runbook no longer records the full-page refusal" \
    "a responder reading a red audit must know the timeline needs a by-hand walk; flip the runbook sentence and this pin in the same PR"
fi

# Case 24: the per-close-event contract (#1533, the console-kb #4131
# port). The audit judges every close a tracker's event history
# carries, not only the finally-closed state, and discovers trackers
# in BOTH listing states - a collateral-closed tracker that a lane
# reopens returns to state=open and vanishes from a closed-only walk,
# taking its past closes with it. The pins hold the four halves
# together: the open-listing walk, the events read, the per-close
# verdict loop keyed on the events walk, and the runbook sentence
# that records the widened audit - so the widening cannot silently
# un-land the way #1520's refusal once did (a comment block claiming
# behavior the code did not implement).
if grep -q 'walk_state closed' -- <<< "$PATROL_TEXT" && grep -q 'walk_state open' -- <<< "$PATROL_TEXT"; then
  pass "the audit walks an open-state listing beside the closed one"
else
  fail "the audit lost its open-state listing walk" \
    "a reopened tracker carries its past closes in the events endpoint only; restore the second listing walk (#1533) or flip the runbook and these pins in the same PR"
fi
if grep -q 'issues/${tracker_number}/events?per_page=${EVENTS_PAGE_SIZE}' -- <<< "$PATROL_TEXT"; then
  pass "the audit reads each tracker's close-event history"
else
  fail "the audit lost its close-event history read" \
    "the events endpoint is the only read that carries a tracker's PAST closes; restore it (#1533) or flip the runbook and these pins in the same PR"
fi
if grep -q 'EVENTS_PAGE_CAP=20' -- <<< "$PATROL_TEXT"; then
  pass "the audit carries the EVENTS_PAGE_CAP constant"
else
  fail "the audit lost its EVENTS_PAGE_CAP constant" \
    "the events read and its loud cap must compare against one number; a loose per_page in the URL can drift from the refusal (#1533)"
fi
if grep -q '"trackers":%s,"closes":%s,"violations":%s' -- <<< "$PATROL_TEXT"; then
  pass "the audit's summary record counts trackers and closes separately"
else
  fail "the audit's summary record lost its closes field" \
    "the closes field keeps 'N trackers, M closes' distinguishable from 'N trackers, N closes' - the under-judging #1533 fixed read as complete (#1533)"
fi
if grep -q 'judges \*\*every close a tracker.s history carries, one verdict per close' "$RUNBOOK"; then
  pass "the runbook records the per-close-event contract"
else
  fail "the runbook no longer records the per-close-event contract" \
    "a responder reading the audit's per-close verdicts must know a reopened tracker's past closes are judged; flip the runbook sentence and this pin in the same PR"
fi

# Case 25: the burst cutoff the patrol script landed (the console
# #25668 canonical fix this shell copy ports) stays recorded in the
# runbook's triage step 5 AND pinned in the script: the cutoff drops
# pre-policy runs, so a settled burst's history cannot re-file an
# issue. The pins flip together with the script's cutoff (a removal
# from the script must remove the runbook's record in the same PR).
if grep -q 'drops every run created before the repository' "$RUNBOOK"; then
  pass "the runbook records the burst cutoff's contract"
else
  fail "the runbook's burst-cutoff record was removed" \
    "the patrol script drops pre-policy runs; the triage step 5 paragraph and this pin must flip together"
fi
if grep -q 'the recorded activation instant' "$RUNBOOK" \
  && grep -q '2026-12-09T15:27:20Z' "$RUNBOOK" \
  && grep -q '2026-12-09T15:27:20Z' <<< "$PATROL_TEXT"; then
  pass "the recorded activation instant stays pinned in both the runbook and the script"
else
  fail "the recorded activation instant drifted out of the runbook or the script" \
    "the fallback cutoff and its runbook record must stay in sync; update both in the same PR"
fi
if grep -q 'POLICY_CUTOFF' <<< "$PATROL_TEXT"; then
  pass "the patrol script carries the POLICY_CUTOFF override"
else
  fail "the patrol script lost the POLICY_CUTOFF override" \
    "the configurable-date fallback is the cutoff's second resolution arm; restoring it needs the runbook record and this pin flipped together"
fi
if grep -q 'policies' <<< "$PATROL_TEXT"; then
  pass "the patrol script reads the repository policies endpoint for the cutoff"
else
  fail "the patrol script no longer reads the policies endpoint" \
    "the policy-API arm is the cutoff's primary resolution; its removal changes the 2026-12-10 re-filing record's meaning"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
