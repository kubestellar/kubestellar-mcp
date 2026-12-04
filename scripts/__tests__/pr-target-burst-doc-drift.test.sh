#!/bin/bash
# scripts/__tests__/pr-target-burst-doc-drift.test.sh
#
# Drift tests for the "Incident class: correlated startup_failure bursts
# across all pull_request_target workflows" subsection of
# runbooks/mcp-server-operations.md (added with kubestellar-mcp#1380,
# after the 2026-12-04 burst). The runbook pins several repository-verifiable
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
#     Table of Contents above it.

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

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
