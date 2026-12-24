#!/bin/bash
# scripts/__tests__/pr-target-burst-chronology-drift.test.sh
#
# Drift tests for the DATED RECORD of the "Incident class: correlated
# startup_failure bursts across all pull_request_target workflows"
# incident: runbooks/mcp-server-operations/pr-target-burst-chronology.md,
# the chronology split out of ci-incidents-and-escalation.md so the
# class description stays inside its file-size-ratchet ceiling while
# the dated record grows one landing at a time. Every case here was
# sourced verbatim from pr-target-burst-doc-drift.test.sh's chronology
# cases at the split (cases 6-11, 17 and the 18 family) - no pin was
# added, dropped or reworded by the move; only the RUNBOOK variable
# each block reads was repointed at the chronology file the content
# moved to. The class-level contract pins (the workflow set, the
# no-alert claim, the close condition, the audit wiring) stayed in
# pr-target-burst-doc-drift.test.sh.
#
# The chronology this suite pins:
#   - the observed-instance table (the four pinned workflow names) and
#     the recurrence record (kubestellar-mcp#1405): its heading slug,
#     its all-day count (82 of 82 runs, zero successes), its
#     last-observed bound (16:12:26Z);
#   - the Dec 5-7 extension (kubestellar-mcp#1463): heading slug,
#     verified sizing (199 further runs across 33 branches through
#     2026-12-07T00:18:59Z), the patrol first-run note;
#   - the patrol's first firing (kubestellar-mcp#1472): heading slug,
#     verified sizing (83 in-window runs across 15 branches, newest
#     observed 47777105791 at 2026-12-07T08:04:50Z), its citations of
#     the patrol run (47779949761) and the auto-filed tracker (#1472);
#   - the collateral-close history (the 17:16 UTC re-verification, the
#     Dec 7 evening through Dec 9 closes, the fourth and fifth
#     collateral closes with their distinct vectors);
#   - the window-end record's two clocks, the Dec-10 observation
#     record, and the terminal record (the owner's close of #1502
#     ahead of the clean window, the audit's fifteenth verdict).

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/pr-target-burst-chronology.md"

if [ ! -f "$RUNBOOK" ]; then
  echo "pr-target-burst-chronology-drift.test.sh: chronology not found at $RUNBOOK" >&2
  exit 2
fi

echo ""
echo "pr-target-burst-chronology-drift (dated record vs repository facts)"
echo ""

# Case 6: the runbook's observed-instance table names all four pinned
# workflows, so a rename of any of them is caught as a doc drift too.
table_ok=1
for w in "PR Verifier" "Greetings" "Copilot PR Automation" "AI Fix with Copilot"; do
  if ! grep -qF "$w" "$RUNBOOK"; then
    table_ok=0
  fi
done
if [ "$table_ok" -eq 1 ]; then
  pass "observed-instance table still names all four workflows"
else
  fail "one or more workflow display names vanished from the runbook" \
    "the observed-instance table and the pinned list must stay consistent"
fi

# Case 7: the recurrence-record heading keeps its exact slug, because the
# section's "Current status" paragraph cross-links it (kubestellar-mcp#1405).
RECURRENCE_HEADING='#### The day did not stop there (recurrence record)'
if grep -qF "$RECURRENCE_HEADING" "$RUNBOOK"; then
  pass "recurrence-record heading is intact (slug preserved for cross-links)"
else
  fail "recurrence-record heading not found verbatim" \
    "the heading was renamed or re-leveled; update the cross-link in the 'Current status' paragraph that points at its slug"
fi

# Case 8: the recurrence record keeps the all-day count. The 2026-12-04
# event was 82 of 82 pull_request_target runs with zero successes; a
# regression to a smaller, first-window framing understates the incident
# class the escalation criterion is judged against.
if grep -qF '**82 of 82 runs, zero successes**' "$RUNBOOK"; then
  pass "recurrence record still carries the 82/82 all-day count"
else
  fail "recurrence record's 82/82 count vanished or was rewritten" \
    "the verified all-day count is the sizing basis for the escalation criterion; update it only with re-verified API counts"
fi

# Case 9: the recurrence record keeps its last-observed lower bound. The
# bound is what makes the record falsifiable: a future editor checking the
# Actions API must be able to compare against it.
if grep -qF '16:12:26Z' "$RUNBOOK"; then
  pass "recurrence record still pins the 16:12:26Z last-observed bound"
else
  fail "recurrence record's last-observed bound vanished" \
    "the bound (PR #1406's four runs) is the record's falsifiable edge; re-verify before changing it"
fi

# Case 10: the burst-outlived-the-doc fact stays recorded - PR #1381
# (the PR that added this runbook section) merged 09:16:15Z mid-burst.
if grep -qF 'PR #1381 merged at' "$RUNBOOK"; then
  pass "recurrence record still records that the burst outlived PR #1381"
else
  fail "the burst-outlived-PR-#1381 fact vanished from the recurrence record" \
    "that fact is what distinguishes an ongoing external outage from a transient that cleared when noticed"
fi

# Case 10b: the Dec 5-7 extension of the recurrence record keeps its
# heading slug (cross-referenced from triage step 1's duration sentence)
# and its verified sizing: 199 further runs across 33 branches through
# 2026-12-07T00:18:59Z (kubestellar-mcp#1463). Without the extension the
# record's last-observed bound (16:12:26Z, case 9) reads as the end of
# the outage, understating a four-day external incident exactly the way
# the first-minute framing once did (kubestellar-mcp#1405).
EXTENSION_HEADING='#### The burst did not stop there either (Dec 5-7 extension)'
if grep -qF "$EXTENSION_HEADING" "$RUNBOOK"; then
  pass "Dec 5-7 extension heading is intact (slug preserved for cross-links)"
else
  fail "Dec 5-7 extension heading not found verbatim" \
    "the heading was renamed or re-leveled; update the triage-step-1 duration sentence that references the extension"
fi
if grep -qF '199 further `startup_failure` runs' "$RUNBOOK"; then
  pass "extension still carries the verified 199-run count"
else
  fail "extension's 199-run count vanished or was rewritten" \
    "the verified after-bound count is the extension's sizing basis; update it only with re-verified API counts"
fi
if grep -qF 'across 33 branches' "$RUNBOOK"; then
  pass "extension still carries the 33-branch count"
else
  fail "extension's 33-branch count vanished" \
    "the branch count is what distinguishes a multi-day burst from isolated PR events; re-verify before changing it"
fi
if grep -qF '2026-12-07T00:18:59Z' "$RUNBOOK"; then
  pass "extension still pins the 2026-12-07T00:18:59Z last-observed bound"
else
  fail "extension's 2026-12-07T00:18:59Z bound vanished" \
    "the bound (the four runs on telemetry/dashboard-job-scope-1461) is the extension's falsifiable edge; re-verify before changing it"
fi
if grep -qF 'first scheduled run is' "$RUNBOOK" && grep -qF '2026-12-07 08:13 UTC' "$RUNBOOK"; then
  pass "extension still records the patrol's first-run timing and the pre-patrol coverage gap"
else
  fail "the patrol first-run / pre-patrol coverage-gap note vanished" \
    "it is why the extension's counts were found only by running the patrol's query manually; dropping it misreads the patrol as having covered the window"
fi

# Case 10c: the patrol's first firing stays recorded (kubestellar-mcp#1472).
# The first-firing section is the hand-off point where the manual
# re-verification counts above stop and the patrol's own dated comments in
# its auto-filed tracker start; without it, a reader re-verifying the
# last-observed bound (00:18:59Z, case 9) cannot tell whether the patrol
# ever fired, and the 08:04:50Z runs it observed read as unrecorded.
FIRST_FIRING_HEADING='#### The patrol'"'"'s first firing (Dec 7, 08:13 UTC slot)'
if grep -qF "$FIRST_FIRING_HEADING" "$RUNBOOK"; then
  pass "first-firing heading is intact (slug preserved for cross-links)"
else
  fail "first-firing heading not found verbatim" \
    "the heading was renamed or re-leveled; the patrol-coverage hand-off it names must stay findable"
fi
if grep -qF '83 in-window runs across 15 branches' "$RUNBOOK"; then
  pass "first firing still carries the verified 83-run / 15-branch count"
else
  fail "the first firing's 83-run / 15-branch count vanished or was rewritten" \
    "the patrol issue's own table is the sizing basis; update it only with re-verified API counts"
fi
if grep -qF '47779949761' "$RUNBOOK" && grep -qF 'issues/1472' "$RUNBOOK"; then
  pass "first firing still cites the patrol run and its auto-filed issue"
else
  fail "the first firing no longer cites run 47779949761 and issue #1472" \
    "the citation is what makes the record falsifiable against the tracker's own table"
fi
if grep -qF '47777105791' "$RUNBOOK"; then
  pass "first firing still pins the 08:04:50Z newest-observed run"
else
  fail "the first firing's newest-observed run bound vanished" \
    "it is the post-patrol falsifiable edge extending the 00:18:59Z manual bound; re-verify before changing it"
fi

# Case 11: the greetings event-type discrimination stays recorded - the
# same workflow green on issues events and startup_failure on
# pull_request_target events the same day is the sharpest repo-side
# evidence that the cause is the dispatch path, not the files.
if grep -qF '14/14 `success` on `issues`' "$RUNBOOK"; then
  pass "greetings issues-green / prt-red discrimination still recorded"
else
  fail "the greetings event-type discrimination vanished from the recurrence record" \
    "it is the primary discriminator against repo-local file explanations; keep it with the verified run links"
fi

# Case 17: the 17:16 UTC re-verification stays recorded (kubestellar-mcp#1472,
# second reopen). The first-firing section (case 10c) hands the count record
# to the patrol's own dated comments in its tracker; this subsection is the
# manual 17:16 UTC entry that closed the Dec-7 gap between the patrol's first
# firing (08:23 UTC) and its next scheduled run (Dec 8, 08:13 UTC). Without
# it, a reader re-verifying the first firing's 83-run/15-branch sizing cannot
# tell the burst continued past 08:04:50Z, exactly the way the 16:12:26Z
# bound once understated a four-day outage (case 9's rationale).
REVERIF_HEADING='#### The tracker was collateral-closed three times on Dec 7 and the burst kept running (17:16 UTC re-verification)'
if grep -qF "$REVERIF_HEADING" "$RUNBOOK"; then
  pass "17:16 UTC re-verification heading is intact (slug preserved for cross-links)"
else
  fail "17:16 UTC re-verification heading not found verbatim" \
    "the heading was renamed or re-leveled; the count-record hand-off it carries must stay findable"
fi
if grep -qF '134 in-class runs across 24' "$RUNBOOK"; then
  pass "re-verification still carries the verified 134-run / 24-branch count"
else
  fail "the re-verification's 134-run / 24-branch count vanished or was rewritten" \
    "the patrol query's own output is the sizing basis; update it only with re-verified API counts"
fi
if grep -qF '47875125700' "$RUNBOOK"; then
  pass "re-verification still pins the 17:08:38Z newest-observed run"
else
  fail "the re-verification's newest-observed run bound vanished" \
    "it is the falsifiable edge extending the 08:04:50Z first-firing bound; re-verify before changing it"
fi

# Case 18: the fourth and fifth collateral closes stay recorded with their
# distinct vectors, so the tracker-state contract (stay open until a patrol
# window reports a clean pass) cannot silently lose its evidence base. The
# fifth close is NOT a PR-body keyword: the hive's PR-claim metadata sweep
# closed the tracker over an explicit reopen, which is a close vector review
# discipline alone cannot repair (#1483's Option B/C gap).
if grep -qF '12:24:27Z' "$RUNBOOK"; then
  pass "the metadata-sweep re-close (12:24:27Z) stays recorded"
else
  fail "the 12:24:27Z metadata-sweep re-close vanished" \
    "the fifth close's timestamp is what distinguishes it from the 11:22:16Z keyword close; re-verify the issue timeline before dropping it"
fi
if grep -qF '17:26:29Z' "$RUNBOOK"; then
  pass "the connection-triggered sweep close (17:26:29Z) stays recorded"
else
  fail "the 17:26:29Z connection-triggered sweep close vanished" \
    "the sixth close fired on a plain Refs mention with no closing keyword anywhere in the PR body - the evidence that the #1483 writing rule alone cannot prevent this vector; re-verify the issue timeline before dropping it"
fi
if grep -qF 'must say `Refs #1502`' "$RUNBOOK"; then
  pass "the Refs-not-Closes rule for burst-record PRs stays stated"
else
  fail "the Refs-not-Closes rule vanished from the subsection, or no longer names the live tracker" \
    "it is the writing convention that keeps future burst-record PRs from collateral-closing the live tracker (#1483); when the tracker number changes the rule must follow it in the same PR"
fi

# Case 18b: the Dec 7 evening through Dec 9 record (kubestellar-mcp#1502's
# reopen). The subsection recording #1472's seventh-through-ninth closes,
# the silent close shapes, the patrol's Dec-8 filing of #1502 (the
# orphaned-record consequence realized), and the burst's continuation
# through 2026-12-08 cannot silently vanish, because the count-record
# hand-off above names #1502 as the live tracker and a reader trusting
# that pointer needs the record of how the line got there.
DEC8_HEADING='#### The tracker line closed seven more times, two of them silently, and the burst outran the week (Dec 7 evening through Dec 9)'
if grep -qF "$DEC8_HEADING" "$RUNBOOK"; then
  pass "Dec 7 evening through Dec 9 heading is intact (slug preserved for cross-links)"
else
  fail "Dec 7 evening through Dec 9 heading not found verbatim" \
    "the heading was renamed or re-leveled; the count-record hand-off and close-vector record it carries must stay findable"
fi
if grep -qF '20:21:02Z' "$RUNBOOK"; then
  pass "the ninth close of #1472 (silent, 20:21:02Z) stays recorded"
else
  fail "the 20:21:02Z silent close of #1472 vanished" \
    "it is the close nobody reopened (a comments-list read shows nothing to react to) and the direct cause of the patrol filing #1502; re-verify the issue timeline before dropping it"
fi
if grep -qF '48018763178' "$RUNBOOK" && grep -qF 'issues/1502' "$RUNBOOK"; then
  pass "the patrol's Dec-8 filing of #1502 stays cited with its run"
else
  fail "the patrol's Dec-8 run / #1502 citation vanished" \
    "the citation is what makes the orphaned-record consequence falsifiable against the tracker's own table"
fi
if grep -qF '124 in-window runs across 22 branches' "$RUNBOOK"; then
  pass "the Dec-8 filing's 124-run / 22-branch count stays recorded"
else
  fail "the Dec-8 filing's 124-run / 22-branch count vanished or was rewritten" \
    "the patrol issue's own table is the sizing basis; update it only with re-verified API counts"
fi
if grep -qF 'silently at 11:55:20Z' "$RUNBOOK"; then
  pass "the silent close of #1502 (11:55:20Z) stays recorded"
else
  fail "the 11:55:20Z silent close of #1502 vanished" \
    "the silent shape is the one a comments-list read cannot see; the record is what makes the events-API rule below it checkable"
fi
if grep -qF '48190416711' "$RUNBOOK"; then
  pass "the 2026-12-08T23:49:58Z newest-observed run stays pinned"
else
  fail "the 23:49:58Z newest-observed run bound vanished" \
    "it is the falsifiable edge extending the 17:08:38Z re-verification bound; re-verify before changing it"
fi
if grep -qF '73 in-class runs' "$RUNBOOK" && grep -qF 'across 14 branches' "$RUNBOOK"; then
  pass "the Dec-8 continuation count (73 runs / 14 branches) stays recorded"
else
  fail "the Dec-8 continuation count vanished or was rewritten" \
    "the patrol query's own output is the sizing basis; update it only with re-verified API counts"
fi
if grep -qF 'close-after-comment shape' "$RUNBOOK"; then
  pass "the close-after-comment reopen caveat stays stated"
else
  fail "the close-after-comment caveat vanished from the subsection" \
    "a reopen followed by a comment can be silently re-closed within a minute; without the caveat the next reopen is left unverified"
fi
if grep -qF 'read the issue'"'"'s' "$RUNBOOK" && grep -qF '**events**' "$RUNBOOK"; then
  pass "the events-not-comments verification rule stays stated"
else
  fail "the events-not-comments rule vanished from the subsection" \
    "the silent close shapes are invisible to a comments-list read; the rule is the only guard against trusting a comments read for tracker state"
fi

# Case 18c: the window-end record (kubestellar-mcp#1502's second
# reopen era). The subsection recording the burst's end by owner
# action - the policy, the boundary runs, the two close-condition
# clocks, and the corrected first-clean-window arithmetic - cannot
# silently vanish, because the tracker's residual note names Dec-10
# as the first fully post-fix window and a responder trusting that
# note would close the tracker on a burst comment. The Dec-11
# computation is the load-bearing correction.
if grep -qF '#### The window ended by owner action, and the close condition runs on two clocks (2026-12-09 evening)' "$RUNBOOK"; then
  pass "window-end heading is intact (slug preserved for cross-links)"
else
  fail "window-end heading not found verbatim"     "the heading was renamed or re-leveled; the boundary-run record and the two-clock close condition it carries must stay findable"
fi
if grep -qF '48253650433' "$RUNBOOK"; then
  pass "the last in-class run (48253650433, 07:38:05Z) stays pinned"
else
  fail "the 07:38:05Z last-in-class run bound vanished" \
    "it is the falsifiable edge every clean-window computation keys on; re-verify the Actions API before changing it"
fi
if grep -qF '48349854285' "$RUNBOOK"; then
  pass "the first healthy post-policy run (48349854285, 16:30:17Z) stays pinned"
else
  fail "the 16:30:17Z first-healthy-start bound vanished" \
    "it is the evidence the owner's stated close condition was satisfied; re-verify before changing it"
fi
if grep -qF 'policy id 28096' "$RUNBOOK"; then
  pass "the owner's Actions policy id stays cited"
else
  fail "the policy id vanished from the window-end record" \
    "the remedy is owner-side infrastructure; the id is what makes the fix verifiable outside the repo"
fi
if grep -qF '33 healthy `pull_request_target` starts, zero' "$RUNBOOK" && grep -qF '`startup_failure`, across 5 branches' "$RUNBOOK"; then
  pass "the post-policy healthy-start count stays recorded"
else
  fail "the post-policy healthy-start count vanished or was rewritten" \
    "the Actions API count is the sizing basis; update it only with re-verified API counts"
fi
if grep -qF '**2026-12-11 08:13 UTC**' "$RUNBOOK"; then
  pass "the corrected first-clean-window slot (2026-12-11 08:13 UTC) stays pinned"
else
  fail "the Dec-11 first-clean-window correction vanished" \
    "the tracker's residual note says Dec-10; without this pin a responder closes on a burst comment (the 26h lookback from Dec-10 08:13 still contains the 07:38:05Z runs)"
fi
if grep -qF 'reaches back only to 2026-12-09T06:13' "$RUNBOOK"; then
  pass "the Dec-10 lookback-edge arithmetic stays recorded"
else
  fail "the Dec-10 lookback-edge arithmetic vanished" \
    "the correction's falsifiability is the edge computation itself (2026-12-10T08:13 minus 26h = 2026-12-09T06:13, before the 07:38:05Z last in-class run)"
fi
if grep -qF 'both readings and picks neither' "$RUNBOOK"; then
  pass "the both-readings framing stays stated"
else
  fail "the both-readings framing vanished from the window-end record" \
    "the owner's stated clock and the runbook's clean-window contract disagree on timing; the record must keep both rather than silently pick one"
fi

# Case 18d: the Dec-10 observation record. The window-end record
# (case 18c) predicted the Dec-10 patrol slot would comment the burst
# count again on the open tracker; the prediction came true on
# 2026-12-10 (run 48504575784, run_count 4, commented, no duplicate
# filing) and the observation subsection pins that outcome with its
# falsifiable specifics. Without the pin, the prediction record reads
# as untested theory and a future reader cannot tell whether the
# patrol's dedup design actually held under the residual-window
# condition it was built for.
if grep -qF '#### The Dec-10 patrol commented as predicted, and the tracker stayed open (2026-12-10 morning)' "$RUNBOOK"; then
  pass "the Dec-10 observation heading is intact (slug preserved for cross-links)"
else
  fail "the Dec-10 observation heading not found verbatim" \
    "the heading was renamed or re-leveled; the observation record (the predicted continuation, the audit's same-run report, the Dec-11 close evidence) must stay findable"
fi
if grep -qF '48504575784' "$RUNBOOK"; then
  pass "the Dec-10 patrol run id stays pinned"
else
  fail "the Dec-10 patrol run id vanished" \
    "it is the falsifiable anchor of the observation record; re-verify the Actions API before changing it"
fi
if grep -qF '"run_count":"4"' "$RUNBOOK"; then
  pass "the Dec-10 PATROL_SUMMARY run_count stays pinned"
else
  fail "the Dec-10 run_count 4 vanished" \
    "the count is the prediction's verification (the four 07:38:03-05Z residual runs, not a recurrence); update only with re-verified API counts"
fi
if grep -qF '"action":"commented"' "$RUNBOOK"; then
  pass "the Dec-10 action=commented outcome stays pinned"
else
  fail "the action=commented outcome vanished" \
    "commented (not filed) is the dedup design holding under the residual-window condition; a future 'filed' here would mean the open-tracker read broke"
fi
if grep -qF '"trackers":3,"closes":14,"violations":14' "$RUNBOOK"; then
  pass "the same-run close-audit summary stays pinned"
else
  fail "the Dec-10 audit summary vanished" \
    "the widened audit's same-run report (3 trackers / 14 closes / 14 violations) is the observation that the close-event history contract fires beside the patrol, not only by hand"
fi
if grep -qF 'zero** `startup_failure` - across 10 branches' "$RUNBOOK"; then
  pass "the post-policy inversion-through-patrol-moment count stays recorded"
else
  fail "the post-policy inversion count vanished or was rewritten" \
    "64 runs (35 success / 29 skipped) / zero startup_failure / 10 branches through the patrol moment is the burst-half-still-met evidence, queried as event=pull_request_target, created >= 2026-12-09T16:30:17Z; update only with re-verified API counts"
fi
if grep -qF 'Queried as `event =' "$RUNBOOK"; then
  pass "the inversion count records its query shape"
else
  fail "the inversion count's query shape is not recorded" \
    "a count without its query shape cannot be re-derived (the review finding on the first version of this record); the query line is what makes the count checkable next time"
fi

# Case 18e: the terminal record (kubestellar-mcp#1502's end). The
# window-end record (case 18c) waited for the Dec-11 clean window and
# the Dec-10 observation record (18d) confirmed the wait; the tracker
# actually ended when the owner closed it 3h38m ahead of that window,
# so the all-clear half of the close contract never fired and the
# close audit has read the terminal close as its fifteenth VIOLATION
# on every patrol run since. Without the terminal record the story
# stops at "wait for the Dec-11 slot" and a future responder reading
# the audit's warn output cannot tell the terminal close from the
# fourteen collateral ones (the verdict line alone carries no actor
# and no close class). The pins below hold the record and its triage
# rule in place; both directions are falsifiable against the issue
# timeline and the Dec-11 patrol run.
if grep -qF '#### The owner closed the tracker ahead of the clean window, and the all-clear half never fired (2026-12-11, the terminal record)' "$RUNBOOK"; then
  pass "the terminal-record heading is intact (slug preserved for cross-links)"
else
  fail "the terminal-record heading not found verbatim" \
    "the heading was renamed or re-levelled; the owner-close record, the clean-window-no-tracker outcome and the fifteenth-verdict triage rule it carries must stay findable"
fi
if grep -qF '2026-12-11T04:46:23Z' "$RUNBOOK" && grep -qF '3h38m22s' "$RUNBOOK"; then
  pass "the owner's terminal close timestamp and its lead over the clean window stay pinned"
else
  fail "the terminal close's timestamp or its 3h38m22s lead over the first fully-clean slot vanished" \
    "the lead is the whole finding: the close landed before the window the close contract waits for, which is why the audit reads it as a violation; re-verify the issue timeline and run 48744585630 before changing either"
fi
if grep -qF '48744585630' "$RUNBOOK" && grep -qF '"action":"clean-window-no-tracker"' "$RUNBOOK"; then
  pass "the Dec-11 clean-window run and its no-tracker action stay pinned"
else
  fail "the Dec-11 patrol run id or its clean-window-no-tracker action vanished" \
    "run 48744585630 is the verified clean window (run_count 0) that arrived after the close, and clean-window-no-tracker is the proof the all-clear step found no open tracker to comment on; re-verify the run log before changing it"
fi
if grep -qF '"closes":15,"violations":15' "$RUNBOOK"; then
  pass "the post-terminal audit count (15 closes / 15 violations) stays pinned"
else
  fail "the post-terminal close-audit count vanished or was rewritten" \
    "every patrol run since the terminal close reads 15/15 at warn level with the audit step succeeding; update only with re-verified patrol-run output"
fi
if grep -qF 'the fifteenth (`#1502 closed' "$RUNBOOK" && grep -qF '2026-12-11T04:46:23Z`) is the terminal owner close' "$RUNBOOK"; then
  pass "the triage rule names the fifteenth verdict as the terminal owner close"
else
  fail "the triage rule's terminal-verdict identification vanished" \
    "the verdict line alone carries no actor; without the rule a responder reading the audit's warn output cannot tell the terminal close from the fourteen collateral ones"
fi
if grep -qF 'terminal verdict for the life of the audit, and that is the contract' "$RUNBOOK" && grep -qF 'not a regression to repair' "$RUNBOOK"; then
  pass "the terminal record keeps the do-not-repair framing"
else
  fail "the do-not-repair framing vanished from the terminal record" \
    "the audit is right that the all-clear comment is absent; the record exists so a future responder reads the standing warn as expected, not as a defect to act on"
fi

# Case 18f: the class runbook's only present-tense statement of what
# the close audit reads must carry the post-terminal count, not the
# pre-terminal one. This pin reads the CLASS file (the Closing-the-loop
# section stayed behind in ci-incidents-and-escalation.md when the
# chronology split), so it greps that file directly.
CLASS_RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"
if grep -qF 'reads 3 trackers / 15 closes / 15 violations' "$CLASS_RUNBOOK" && grep -qF 'since the terminal owner close of #1502 at 2026-12-11T04:46:23Z' "$CLASS_RUNBOOK"; then
  pass "the Closing-the-loop count statement carries the post-terminal present tense"
else
  fail "the Closing-the-loop audit-count statement lost its post-terminal reading" \
    "the sentence is the class runbook's only present-tense statement of what the repository's audit reads; it must say 15/15 since the terminal close, not the pre-terminal 14/14"
fi
if grep -qF 'the fifteenth verdict is that close, not a collateral one' "$CLASS_RUNBOOK"; then
  pass "the Closing-the-loop count statement names the fifteenth verdict's class"
else
  fail "the Closing-the-loop count statement lost the fifteenth-verdict identification" \
    "a responder reading only the class runbook must be able to tell the standing 15/15 warn's fifteenth verdict from the fourteen collateral ones without opening the chronology"
fi

echo ""
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✓ $TESTS_RUN drift checks passed"
  exit 0
else
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
