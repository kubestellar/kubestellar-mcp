#!/bin/bash
# scripts/__tests__/pr-target-burst-doc-drift.test.sh
#
# Drift tests for the "Incident class: correlated startup_failure bursts
# across all pull_request_target workflows" subsection of
# runbooks/mcp-server-operations.md (added with kubestellar-mcp#1380,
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
#     conclusion, and that claim must stay true: alert-canary.yml's watched
#     workflow list must not gain a pull_request_target workflow or a
#     startup_failure gate;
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
#     the first-minute framing.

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations.md"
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
    "update the incident-class subsection of runbooks/mcp-server-operations.md (and this list) to match the repository"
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

# Case 5: the runbook still pins the not-covered claim, and the claim still
# holds against alert-canary.yml (the only scheduled detector watching the
# notify jobs).
if grep -q "Not covered by any alert in this repository" "$RUNBOOK"; then
  pass "runbook still states the startup_failure class has no alert coverage"
else
  fail "runbook's 'Not covered by any alert' claim was removed" \
    "if an alert now covers the class, update the incident-class subsection and this test together"
fi
if grep -q 'startup_failure' "$CANARY"; then
  fail "alert-canary.yml now references startup_failure" \
    "the runbook's no-alert-coverage claim is stale; update the incident-class subsection and this test together"
else
  pass "alert-canary.yml still gates on failure conclusions only, as the runbook claims"
fi
canary_watches_pr_target=""
for w in "${PINNED_PR_TARGET_WORKFLOWS[@]}"; do
  if grep -q "$w" "$CANARY"; then
    canary_watches_pr_target="$canary_watches_pr_target $w"
  fi
done
if [ -z "$canary_watches_pr_target" ]; then
  pass "alert-canary.yml watches none of the pull_request_target workflows"
else
  fail "alert-canary.yml now watches:$canary_watches_pr_target" \
    "the runbook's no-alert-coverage claim is stale; update the incident-class subsection and this test together"
fi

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
patrol_watchers=""
for f in "$WORKFLOWS_DIR"/*.yml; do
  if grep -q 'status=startup_failure' "$f"; then
    patrol_watchers="$patrol_watchers $(basename "$f")"
  fi
done
if [ -z "$patrol_watchers" ]; then
  pass "no workflow queries status=startup_failure yet (patrol unimplemented, docs honest)"
else
  fail "workflow(s) now query status=startup_failure:$patrol_watchers" \
    "a patrol exists; flip the 'Not covered by any alert' paragraph and this test in the same PR"
fi

# Case 15: triage step 5 points at the live tracker (#1440), not the
# collateral-closed #1405. PR #1406's 'Fixes #1405' keyword shut the whole
# issue while only its docs half landed, leaving the runbook citing a closed
# issue for a live gap (#1440's finding); this pin keeps the pointer honest.
if grep -qF 'issues/1440' "$RUNBOOK"; then
  pass "triage step 5 names #1440 as the live tracker for the patrol gap"
else
  fail "triage step 5 no longer names #1440 as the tracker" \
    "the patrol gap needs a live issue; point at the open tracker (or its replacement) and update this pin in the same PR"
fi
if grep -qF 'issues/1405)' "$RUNBOOK" && ! grep -qF 'supersedes the collateral-closed' "$RUNBOOK"; then
  fail "triage step 5 cites #1405 as if it were the open tracker" \
    "#1405 was auto-closed by PR #1406's closing keyword with the patrol unlanded; either drop the citation or keep it explicitly superseded-by, as the current text does"
else
  pass "no live-tracker citation of the closed #1405 without a superseded-by qualifier"
fi

# Case 16: the tested half the runbook names is real on disk. The runbook's
# step 5 cites scripts/startup_failure_patrol.sh as landed; if the script is
# removed or renamed, that citation (and the workflow it promises) rots
# silently, which is exactly how #1405's citation rotted.
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
if [ -f "$PATROL_SCRIPT" ]; then
  pass "scripts/startup_failure_patrol.sh exists, as the runbook's step 5 cites"
else
  fail "scripts/startup_failure_patrol.sh not found" \
    "the runbook's step 5 names it as the landed tested half; remove or repoint the citation and this pin in the same PR"
fi
if [ -f "$ROOT/scripts/__tests__/startup-failure-patrol.test.sh" ]; then
  pass "the patrol's regression suite exists beside its script"
else
  fail "scripts/__tests__/startup-failure-patrol.test.sh not found" \
    "the patrol script is CI-gated only through its test; a missing suite means the tested half is unguarded"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
