#!/bin/bash
# scripts/__tests__/fold-pr-strand-doc-drift.test.sh
#
# Drift test pinning the runbook's coverage of the fold PR's
# needs-rebase strand (kubestellar-mcp#1819) and holding the
# false reuse-safety claim out of the fold workflow's comments.
#
# The defect this suite closes (the recorded half of #1819): the daily
# fold workflow cuts its branch from the 04:12 UTC run's checkout, and
# any CHANGELOG.md merge landing after that moment conflicts with the
# fold PR (both sides move the same [Unreleased] bullets). A fold PR
# that misses its day's maintainer touch goes needs-rebase with its
# pull_request workflow runs held at action_required (no required
# check reporting), and the release pre-flight gate it exists to drain
# stays armed on main. The 2026-12-25 instance: fold PR #1817 (cut
# 04:18Z) conflicted with #1814's 06:20Z merge, prow labeled it
# needs-rebase at 09:57Z, the canary's fold-liveness leg read the
# workflow as healthy at 08:03Z (it counts runs, not merges), and
# TAG=v0.9.29 check-release-changelog.sh exited 1 on main all day -
# with the Sunday 05:00Z stable window two days out. Nothing in any
# runbook said what a stranded fold PR is or how to resolve one, and
# the only text that mentioned the reuse path claimed a safety
# property the fold script does not have.
#
# The false claim (the second defect): changelog-unreleased-fold.yml's
# reuse comments say "The fold script skips exact duplicate bullets,
# so stacking folds on one PR is safe" (at the publishing-path comment
# and again at the reuse probe). scripts/fold-unreleased-changelog.sh
# performs no duplicate-skip: it moves every [Unreleased] bullet into
# the staged section unconditionally, and its contract suite
# (fold-unreleased-changelog.test.sh case 15) pins the bullet multiset
# as preserved through a fold - moved, never deduped. Executed proof
# on the #1819 tree: two consecutive folds of the same four bullets on
# a stale-base simulation append them twice. Until either the script
# gains a real duplicate-skip or the workflow's comments and reuse
# path change, the claim must not stand in the file uncontradicted;
# this suite's workflow-side pins hold the comment to the truth the
# script implements (no skip), so the next reader of the reuse path
# does not stack folds believing a dedup exists.
#
# Cases:
#   1. the runbook's fold paragraph still covers the by-hand remedy
#      and the scheduled workflow's publishing model (the context the
#      strand section extends; a rewrite that drops either sends the
#      next reader of the strand section to a paragraph that no
#      longer exists);
#   2. the runbook carries the needs-rebase strand section: the
#      heading names the strand state, and the section exists after
#      the fold paragraph it extends (order matters - the strand is a
#      state OF the fold PR the paragraph introduces);
#   3. the strand section teaches the --check diagnosis (the gate,
#      not the Actions tab: run count 1 with the fold unmerged is the
#      strand's signature, and only --check reads it);
#   4. the strand section names both remedies (rebase-and-refold, or
#      a fresh fold branch) - a section that names one remedy half
#      leaves the responder to invent the other;
#   5. the strand section warns against both wrong resolutions: the
#      keep-both-sides conflict resolution and trusting the reuse
#      path's convergence, naming the no-dedup fact (the false-claim
#      antidote in the surface a responder actually reads);
#   6. the strand section names the deadline (the weekly stable
#      window, Sunday 05:00 UTC) so the responder triages by the
#      window the strand blocks, not by the PR's age;
#   7. the fold workflow no longer carries an unconditional
#      skips-exact-duplicate-bullets claim (either the claim is gone,
#      or it is contradicted in place by the no-dedup fact - a
#      maintainer landing a real duplicate-skip flips this pin in the
#      same PR);
#   8. the fold workflow's reuse path still exists (the probe and the
#      guarded force-push the forkguard suite pins): this suite must
#      not be satisfiable by deleting the reuse path it exists to
#      document the hazards of.
#   9. the runbook carries the authorship-hold strand (the
#      held-not-conflicting state, the 2026-12-30 PR #1877 class): a
#      MERGEABLE fold PR whose pull_request runs sit at
#      action_required with zero jobs is a different strand from the
#      needs-rebase state, and a runbook that documents only the
#      rebase strand sends the responder of a held PR looking for a
#      conflict that does not exist;
#  10. the authorship-hold strand names the discriminator (MERGEABLE
#      / clean merge-tree + action_required runs with zero jobs,
#      versus the merge conflict tide fails on) so the responder can
#      tell the two strands apart in one look at the PR;
#  11. the authorship-hold strand names the unhold remedy (the
#      maintainer touch: /ok-to-test or Approve and run, then
#      /lgtm + /approve; or a fresh fold PR from an identity whose
#      runs are not held) and states that a rebase changes nothing
#      about the hold - the strand's remedy is not the rebase
#      strand's remedy;
#  12. the authorship-hold strand names the cause (the App-token
#      mint's continue-on-error fallback to github-actions[bot]
#      authorship while the two App secrets are unset) and the
#      deadline (the weekly stable window, Sunday 05:00 UTC), so the
#      owner-facing fix and the triage window are both on the
#      surface a responder actually reads.
#  13. the fold-outcome ALARM BODY names both strand remedies
#      (kubestellar-mcp#1928): the alert canary's fold-outcome step
#      is the surface that files the tracker a responder reads first,
#      and its BODY asserted the needs-rebase conflict unconditionally
#      - while two of the step's first three live firings
#      (2026-12-30 #1880 and 2027-01-01 #1921, both against
#      MERGEABLE fold PRs held at action_required with zero jobs)
#      were authorship holds with no conflict to rebase. The runbook
#      strand cases 9-12 pin the hold strand in the runbook; this
#      case pins the alarm to teach both strands, so the runbook
#      cannot drift to a two-strand truth while the alarm keeps
#      filing one-strand trackers (the invisible-drift shape the
#      #1881 folded finding recorded, whose workflow half lost its
#      carrier when the checklist closed). Either surface satisfies
#      the pin while the workflow half waits on a workflows-capable
#      lane (the same either-surface shape case 7 uses for the
#      no-dedup fact): the alarm body naming both remedies, or the
#      runbook's hold strand carrying the explicit alarm-text warning
#      it already carries ("read the PR, not the alarm text") - a
#      responder who reads the strand is then inoculated against the
#      one-strand alarm. A workflows-capable lane landing the alarm
#      body's two-strand replacement (#1928 carries the exact text)
#      keeps the first arm green and the warning arm passes too.
#
# Extraction shape: prose pins read the runbook newline-joined (the
# fold paragraphs wrap mid-phrase); the workflow pins read the raw
# file, comments included (the claim under test is itself a comment).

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
ROLLBACK_RUNBOOK="$ROOT/runbooks/release-rollback.md"
FOLD_WF="$ROOT/.github/workflows/changelog-unreleased-fold.yml"
CANARY_WF="$ROOT/.github/workflows/alert-canary.yml"

if [ ! -f "$ROLLBACK_RUNBOOK" ]; then
  echo "fold-pr-strand-doc-drift.test.sh: runbook not found at $ROLLBACK_RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$FOLD_WF" ]; then
  echo "fold-pr-strand-doc-drift.test.sh: fold workflow not found at $FOLD_WF" >&2
  exit 2
fi
if [ ! -f "$CANARY_WF" ]; then
  echo "fold-pr-strand-doc-drift.test.sh: canary workflow not found at $CANARY_WF" >&2
  exit 2
fi

echo ""
echo "fold-pr-strand (runbook strand coverage vs the fold workflow's reuse claims)"
echo "────────────────────────────────────────────────────────────────────────────"

RUNBOOK_JOINED="$(printf '%s' "$(cat "$ROLLBACK_RUNBOOK")" | tr '\n' ' ' | tr -s ' ')"

# Case 1: the fold paragraph still carries the by-hand remedy and the
# publishing model (the context the strand section extends).
if grep -qF 'The by-hand form of the promotion is' <<< "$RUNBOOK_JOINED" \
  && grep -qF 'publishes it through a PR' <<< "$RUNBOOK_JOINED"; then
  pass "the fold paragraph still covers the by-hand remedy and the PR publishing model"
else
  fail "the fold paragraph lost its by-hand remedy or PR publishing model" \
    "the strand section extends that paragraph; a rewrite must keep both anchors and update this suite in the same PR"
fi

# Case 2: the strand section exists, names the state, and follows the
# fold paragraph. Order check: the strand heading's line number is
# greater than the publishing-model sentence's line number.
STRAND_HEADING_LINE="$(grep -n 'When the fold PR itself is the strand' "$ROLLBACK_RUNBOOK" | head -1 | cut -d: -f1 || true)"
PUBLISH_LINE="$(grep -n 'publishes it through a PR' "$ROLLBACK_RUNBOOK" | head -1 | cut -d: -f1 || true)"
if [ -n "$STRAND_HEADING_LINE" ] \
  && [ -n "$PUBLISH_LINE" ] \
  && [ "$STRAND_HEADING_LINE" -gt "$PUBLISH_LINE" ]; then
  pass "the needs-rebase strand section exists after the fold paragraph it extends"
else
  fail "the needs-rebase strand section is missing or misplaced" \
    "restore the 'When the fold PR itself is the strand (the needs-rebase state)' section in runbooks/release-rollback.md after the fold paragraph: it is the only coverage of the state where the fold PR exists, conflicts with main, and blocks the pre-flight gate it exists to drain"
fi

# Case 3: the strand section teaches the --check diagnosis.
STRAND_SECTION="$(awk '/When the fold PR itself is the strand/{f=1} /^\*\*Performing the promotion/{f=0} f' "$ROLLBACK_RUNBOOK")"
STRAND_SECTION_JOINED="$(printf '%s' "$STRAND_SECTION" | tr '\n' ' ' | tr -s ' ')"
if [ -n "$STRAND_SECTION" ] \
  && grep -qF 'fold-unreleased-changelog.sh --check' <<< "$STRAND_SECTION_JOINED" \
  && grep -q 'counts runs' <<< "$STRAND_SECTION_JOINED" \
  && grep -q 'not merges' <<< "$STRAND_SECTION_JOINED"; then
  pass "the strand section teaches the --check diagnosis and why the liveness leg cannot see the strand"
else
  fail "the strand section lost the --check diagnosis or the runs-not-merges blindness note" \
    "the diagnosis is the section's purpose: a stranded fold PR reads green on every run-count watch, and only --check reads the armed gate; keep both in the same PR as this pin"
fi

# Case 4: the strand section names both remedies.
if grep -q 'rebase the open fold PR' <<< "$STRAND_SECTION_JOINED" \
  && grep -q 'fresh `changelog/fold-' <<< "$STRAND_SECTION_JOINED"; then
  pass "the strand section names both remedies (rebase-and-refold, fresh fold branch)"
else
  fail "the strand section no longer names both strand remedies" \
    "a responder needs both: the rebase (keeps the PR and its review state) and the fresh branch (when the rebase is not worth it); name both or update this pin in the same PR"
fi

# Case 5: the strand section warns against both wrong resolutions and
# states the no-dedup fact.
if grep -qi 'do NOT' <<< "$STRAND_SECTION_JOINED" \
  && grep -q 'keeping both sides' <<< "$STRAND_SECTION_JOINED" \
  && grep -qi 'no duplicate-skip\|performs no duplicate-skip' <<< "$STRAND_SECTION_JOINED" \
  && grep -q 're-append' <<< "$STRAND_SECTION_JOINED"; then
  pass "the strand section warns against the keep-both-sides resolution and names the fold's no-dedup fact"
else
  fail "the strand section lost a wrong-resolution warning or the no-dedup fact" \
    "keep both warnings: the keep-both-sides conflict resolution duplicates bullets, and the reuse path's force-push from a stale base re-appends bullets main already merged - both are one-edit mistakes a responder can make while resolving the strand"
fi

# Case 6: the strand section names the deadline.
if grep -q 'weekly stable window' <<< "$STRAND_SECTION_JOINED" \
  && grep -q 'Sunday 05:00 UTC' <<< "$STRAND_SECTION_JOINED"; then
  pass "the strand section names the deadline (the weekly stable window, Sunday 05:00 UTC)"
else
  fail "the strand section no longer names the Sunday stable window as the strand's deadline" \
    "the responder triages by the window the strand blocks (the pre-flight reds at the Sunday 05:00 UTC tag attempt), not by the PR's age; restore the deadline statement with this pin"
fi

# Case 7: the fold workflow's skips-exact-duplicate-bullets claim does
# not stand uncontradicted in this repository: either the workflow file
# drops or contradicts it in place, or the runbook's strand section
# carries the no-dedup fact that corrects it. The claim WRAPS across
# comment lines in the file ("The fold script skips exact" ends one
# line, "# duplicate bullets, so stacking folds..." starts the next),
# so the comment markers are stripped before the newline-join
# (otherwise the "# " prefix between the wrapped words breaks the
# phrase). The either-surface form is deliberate: the workflow file is
# out of reach for some lanes (a contributor-tier token cannot push
# .github/workflows/**), so the correction a pushable surface CAN
# carry - the runbook a responder actually reads during the strand -
# satisfies the pin, while a workflows-capable lane landing the in-file
# contradiction or deletion satisfies it too. A maintainer who lands a
# real duplicate-skip in the fold script flips this pin in the same PR.
FOLD_WF_JOINED="$(sed -E 's/^[[:space:]]*#[[:space:]]?//' "$FOLD_WF" | tr '\n' ' ' | tr -s ' ')"
CLAIM_COUNT="$(grep -o 'skips exact duplicate bullets' <<< "$FOLD_WF_JOINED" | grep -c . || true)"
WF_CONTRA_COUNT="$(grep -o 'no duplicate-skip\|performs no duplicate-skip\|does NOT dedup' <<< "$FOLD_WF_JOINED" | grep -c . || true)"
RUNBOOK_CONTRA="$(grep -c 'performs no duplicate-skip' <<< "$STRAND_SECTION_JOINED" || true)"
if [ "$CLAIM_COUNT" -eq 0 ]; then
  pass "the fold workflow no longer claims the fold script skips exact duplicate bullets"
elif [ "$WF_CONTRA_COUNT" -ge "$CLAIM_COUNT" ]; then
  pass "every skips-exact-duplicate claim in the fold workflow is contradicted in place"
elif [ "$RUNBOOK_CONTRA" -ge 1 ]; then
  pass "the runbook's strand section contradicts the fold workflow's skips-exact-duplicate claim (the pushable surface)"
else
  fail "the fold workflow's skips-exact-duplicate claim stands uncontradicted" \
    "scripts/fold-unreleased-changelog.sh moves every [Unreleased] bullet unconditionally (its contract suite pins the multiset as preserved, never deduped; kubestellar-mcp#1819 executed the double-append proof). Contradict it in the workflow comment, or keep the no-duplicate-skip fact in the runbook's strand section - or land a real duplicate-skip in the script and flip this pin in the same PR"
fi

# Case 8: the reuse path still exists (this suite must not be
# satisfiable by deleting the path it documents the hazards of; the
# forkguard suite pins its guard, this pin pins its existence).
if grep -q 'EXISTING=$(gh pr list' "$FOLD_WF" \
  && grep -qF 'git push origin "HEAD:${EXISTING}" --force' "$FOLD_WF"; then
  pass "the fold workflow's PR-reuse path still exists (probe plus guarded force-push)"
else
  fail "the fold workflow's PR-reuse probe or guarded force-push is gone" \
    "this suite documents the reuse path's hazards; a decision to remove the path entirely must update this pin, the forkguard suite and the strand section together in the same PR"
fi

# --- the authorship-hold strand (cases 9-12) -----------------------------
# The held-not-conflicting state: a MERGEABLE fold PR whose runs sit at
# action_required with zero jobs. The needs-rebase section above ends at
# the "Performing the promotion" heading, and the hold strand follows
# the same boundary, so the extraction reuses the same awk fence with
# the hold heading as its start.
HOLD_HEADING_LINE="$(grep -n 'When the fold PR is held, not conflicting' "$ROLLBACK_RUNBOOK" | head -1 | cut -d: -f1 || true)"
REBASE_HEADING_LINE="$STRAND_HEADING_LINE"
HOLD_SECTION=""
if [ -n "$HOLD_HEADING_LINE" ] && [ -n "$REBASE_HEADING_LINE" ] \
  && [ "$HOLD_HEADING_LINE" -gt "$REBASE_HEADING_LINE" ]; then
  HOLD_SECTION="$(awk -v start="$HOLD_HEADING_LINE" 'NR>=start && /^\*\*Performing the promotion/{exit} NR>=start' "$ROLLBACK_RUNBOOK")"
fi
HOLD_SECTION_JOINED="$(printf '%s' "$HOLD_SECTION" | tr '\n' ' ' | tr -s ' ')"

# Case 9: the authorship-hold strand exists, after the needs-rebase
# strand it stands beside (both are states OF the same fold PR; a
# responder reading the rebase strand must meet the hold strand in the
# same read, or the one-strand runbook keeps sending them to rebase a
# PR that has nothing to rebase - the 2026-12-30 PR #1877 shape).
if [ -n "$HOLD_SECTION" ] && [ -n "$HOLD_HEADING_LINE" ] && [ "$HOLD_HEADING_LINE" -gt "$REBASE_HEADING_LINE" ]; then
  pass "the authorship-hold strand section exists after the needs-rebase strand"
else
  fail "the authorship-hold strand section is missing or misplaced" \
    "restore the 'When the fold PR is held, not conflicting (the authorship hold)' section in runbooks/release-rollback.md after the needs-rebase strand: a MERGEABLE fold PR held at action_required with zero jobs is a different strand with a different remedy, and the rebase section alone misdiagnoses it"
fi

# Case 10: the hold strand names the discriminator (how a responder
# tells the two strands apart in one look at the PR).
if [ -n "$HOLD_SECTION" ] \
  && grep -q 'MERGEABLE' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'action_required' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'zero jobs' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'merge-tree' <<< "$HOLD_SECTION_JOINED"; then
  pass "the authorship-hold strand names the discriminator (MERGEABLE + action_required with zero jobs)"
else
  fail "the authorship-hold strand lost its discriminator" \
    "the discriminator is the section's purpose: MERGEABLE with action_required runs and zero jobs is the hold, tide's merge-conflict failure is the rebase strand; a responder who cannot tell them apart applies the wrong remedy during the window"
fi

# Case 11: the hold strand names the unhold remedy and states a rebase
# changes nothing about it (the anti-misdiagnosis pin: the strand's
# remedy is NOT the rebase strand's remedy).
if [ -n "$HOLD_SECTION" ] \
  && grep -q 'ok-to-test' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'Approve and run' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'lgtm' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'nothing to rebase' <<< "$HOLD_SECTION_JOINED"; then
  pass "the authorship-hold strand names the unhold remedy and refuses the rebase remedy"
else
  fail "the authorship-hold strand lost the unhold remedy or the rebase-refusal" \
    "the remedy is one maintainer touch (/ok-to-test or Approve and run, then /lgtm + /approve, or a fresh fold PR from an unheld identity), and the section must say a rebase changes nothing about the hold - the blocker is the PR's authorship, not its base"
fi

# Case 12: the hold strand names the cause (the mint fallback) and the
# deadline (the weekly stable window), so the owner-facing fix and the
# triage window are both on the surface a responder reads.
if [ -n "$HOLD_SECTION" ] \
  && grep -q 'KUBESTELLAR_MCP_APP_ID' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'github-actions\[bot\]' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'continue-on-error' <<< "$HOLD_SECTION_JOINED" \
  && grep -q 'Sunday 05:00 UTC' <<< "$HOLD_SECTION_JOINED"; then
  pass "the authorship-hold strand names the mint-fallback cause and the Sunday deadline"
else
  fail "the authorship-hold strand lost the mint-fallback cause or the Sunday deadline" \
    "keep both: the cause (the App-token mint's continue-on-error fallback to github-actions[bot] while the two App secrets are unset) names the owner fix, and the deadline (the weekly stable window the armed gate blocks) sets the triage urgency"
fi

# --- the fold-outcome alarm body (case 13, kubestellar-mcp#1928) ----------
# The alarm IS the first responder-facing surface: the fold-outcome
# step's filing body lands on the tracker before any runbook section
# is opened. Cases 9-12 pin the runbook's hold strand; this pins the
# alarm to teach both strands, because the step fires on both (two of
# its first three firings were holds misdiagnosed as rebase strands).
# The body is one long line in the workflow file, so the pin reads it
# as a single line and joins nothing - but the greps below are the
# same phrase pins the runbook cases use, so a body edit that keeps
# the phrases passes wherever the text lives.
ALARM_BODY_LINE="$(grep -n 'BODY="The daily changelog fold did not reach main' "$CANARY_WF" | head -1 | cut -d: -f1 || true)"
if [ -z "$ALARM_BODY_LINE" ]; then
  fail "the fold-outcome alarm BODY line is gone from alert-canary.yml" \
    "the fold-outcome step's filing body moved or was renamed; update this pin in the same PR (the alarm it pins is the surface that files the armed-gate tracker)"
else
  ALARM_BODY="$(sed -n "${ALARM_BODY_LINE}p" "$CANARY_WF")"
  ALARM_BODY_JOINED="$(printf '%s' "$ALARM_BODY" | tr '\n' ' ' | tr -s ' ')"
  ALARM_BOTH_STRANDS=0
  if grep -q 'rebase-and-refold or a fresh fold branch' <<< "$ALARM_BODY_JOINED" \
    && grep -q 'authorship hold' <<< "$ALARM_BODY_JOINED" \
    && grep -q 'ok-to-test' <<< "$ALARM_BODY_JOINED"; then
    ALARM_BOTH_STRANDS=1
  fi
  # The either-surface arm (the case-7 shape): while the workflow
  # half waits on a workflows-capable lane, the runbook's hold
  # strand carries the explicit alarm-text warning that inoculates
  # a responder against the one-strand alarm. Either surface
  # satisfies the pin; neither alone is required.
  RUNBOOK_ALARM_WARNING="$(grep -c 'read the PR, not the alarm text' <<< "$HOLD_SECTION_JOINED" || true)"
  if [ "$ALARM_BOTH_STRANDS" -eq 1 ]; then
    pass "the fold-outcome alarm body names both strand remedies"
  elif [ "$RUNBOOK_ALARM_WARNING" -ge 1 ]; then
    pass "the runbook's authorship-hold strand warns against the one-strand alarm text (the pushable surface)"
  else
    fail "the fold-outcome alarm teaches one strand and the runbook does not warn against it" \
      "the alarm fires on both the needs-rebase and the authorship-hold strand (two of its three live firings were holds: #1880, #1921); either land the alarm body's two-strand replacement (kubestellar-mcp#1928 carries the exact text; a workflows-capable lane must push it), or keep the 'read the PR, not the alarm text' warning in the runbook's authorship-hold strand - without one of the two, every future firing misdiagnoses the hold"
  fi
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
