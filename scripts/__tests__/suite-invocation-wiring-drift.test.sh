#!/bin/bash
# scripts/__tests__/suite-invocation-wiring-drift.test.sh
#
# Drift test pinning build-test.yml's two suite-invoking steps to the
# suites they run (kubestellar-mcp#1756).
#
# Why this exists: build-test.yml wires the shell battery and the
# inline-drift python suite into CI by hand - a `Run shell tests` step
# whose run line executes ./scripts/run_shell_tests.sh (auto-discovering
# the 43 *.test.sh files under scripts/__tests__/) and a `Check inline
# workflow-logic copies for drift` step whose run lines execute both
# python3 scripts/__tests__/check-workflow-inline-drift.test.py (the 28
# behavior checks) and python3 scripts/check_workflow_inline_drift.py
# (the enforcing gate). Nothing pins those wires. A workflow refactor
# that drops either step, renames either python file, or rewrites the
# run line lands green and silently stops running the whole battery:
# every drift suite this repository has landed (#1543's inline-drift
# gate, #1754's contributing count gate, the doc-drift family) would
# stop executing while CI stays green - the never-runs class the
# #1536 patrol and #1575 audit were filed against, found here at the
# wiring layer instead of the workflow-liveness layer. The python pair
# is wired by name precisely because run_shell_tests.sh discovers only
# *.test.sh (a python3 unittest file is invisible to it), so a rename
# of either file strands it: check-workflow-inline-drift.test.py alone
# is the behavior suite, check_workflow_inline_drift.py alone is the
# enforcement - both must run.
#
# The workflow's `on:` block is also pinned: push and pull_request to
# main carry NO `paths:` filter, so the shell battery gates every PR
# (plus the daily 06:00 UTC schedule). Adding a paths filter is a
# deliberate policy change; it must update this pin in the same PR,
# not land silently.
#
# Extraction shape follows scripts/__tests__/
# coverage-total-single-source.test.sh (the model): comment lines are
# stripped before matching, so prose that records the history cannot
# trip the pins; only executable lines can - except case 3, which
# greps the whole workflow file for `paths:` because a trigger filter
# is configuration, not an executed line.
#
# Cases:
#   1. the `Run shell tests` step still executes
#      ./scripts/run_shell_tests.sh (an executed run line, not a
#      comment-only mention);
#   2. the inline-drift step still executes BOTH python lines by
#      name (the suite is wired by name because run_shell_tests.sh
#      discovers only *.test.sh; a rename of either file strands the
#      other);
#   3. the workflow file carries no `paths:` filter (the unfiltered
#      push/pull_request shape plus the daily schedule is what makes
#      the shell battery a gate on every PR);
#   4. the two step names still exist (`- name: Run shell tests` and
#      `- name: Check inline workflow-logic copies for drift` - both
#      on executable lines, so a rename carries the pin edit).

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
BUILD_WF="$ROOT/.github/workflows/build-test.yml"

if [ ! -f "$BUILD_WF" ]; then
  echo "suite-invocation-wiring-drift.test.sh: build workflow not found at $BUILD_WF" >&2
  exit 2
fi

# The workflow's executable lines only: drop full-line comments and blank
# lines (a `#` inside a quoted shell string survives as a non-leading
# character, which is fine - the pins below match tool invocations, not
# prose).
WF_CODE="$(grep -v '^[[:space:]]*#' "$BUILD_WF" | grep -v '^[[:space:]]*$' || true)"

echo ""
echo "suite-invocation-wiring-drift (build-test.yml's suite-invoking steps)"
echo "──────────────────────────────────────────────────────────────────────────"

# Case 1: the `Run shell tests` step executes the runner script. The
# comment lines above the step mention run_shell_tests.sh too; WF_CODE
# strips them, so only the executed `run:` line can satisfy this.
if grep -q "^        run: ./scripts/run_shell_tests.sh$" <<< "$WF_CODE"; then
  pass "Run shell tests step executes ./scripts/run_shell_tests.sh"
else
  fail "Run shell tests step executes the runner" "build-test.yml no longer carries an executed \`run: ./scripts/run_shell_tests.sh\` line; restore it (or carry this pin's edit) so the scripts/__tests__ battery keeps gating every PR instead of silently stopping"
fi

# Case 2: the inline-drift step executes BOTH python lines. Wired by
# name: run_shell_tests.sh discovers only *.test.sh, so the python
# unittest file and the enforcing gate must be invoked verbatim; a
# rename of either strands it.
if grep -q "python3 scripts/__tests__/check-workflow-inline-drift\.test\.py" <<< "$WF_CODE" \
   && grep -q "python3 scripts/check_workflow_inline_drift\.py" <<< "$WF_CODE"; then
  pass "inline-drift step executes both python lines (behavior suite and enforcing gate)"
else
  fail "inline-drift step executes both python lines" "build-test.yml's Check inline workflow-logic copies for drift step no longer executes both \`python3 scripts/__tests__/check-workflow-inline-drift.test.py\` and \`python3 scripts/check_workflow_inline_drift.py\`; restore the missing invocation (or carry this pin's edit) so a renamed or dropped file cannot strand its half"
fi

# Case 3: no `paths:` filter anywhere in the workflow file. The
# push/pull_request triggers are unfiltered by design: every PR runs
# the shell battery (plus the daily 06:00 UTC schedule). A paths
# filter is a deliberate policy change and must update this pin in
# the same PR.
if grep -q "^[[:space:]]*paths:" "$BUILD_WF"; then
  fail "no paths: filter on the build workflow's triggers" "build-test.yml carries a \`paths:\` filter; the unfiltered push/pull_request shape is what makes the shell battery a gate on every PR - either drop the filter or update this pin (and the issue #1756 wiring contract) in the same PR"
else
  pass "no paths: filter - push and pull_request run the battery on every change"
fi

# Case 4: the two step names still exist. They sit on executable
# lines (a `- name:` key is YAML structure, not a comment), so WF_CODE
# matching works; a rename carries the pin edit.
if grep -q "^      - name: Run shell tests$" <<< "$WF_CODE" \
   && grep -q "^      - name: Check inline workflow-logic copies for drift$" <<< "$WF_CODE"; then
  pass "both suite-invoking step names present (Run shell tests; Check inline workflow-logic copies for drift)"
else
  fail "both suite-invoking step names present" "build-test.yml no longer carries \`- name: Run shell tests\` and \`- name: Check inline workflow-logic copies for drift\`; restore the names (or carry this pin's edit) so the steps stay identifiable and their wiring stays greppable"
fi

echo ""
echo "──────────────────────────────────────────────────────────────────────────"
echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
echo "──────────────────────────────────────────────────────────────────────────"
[ "$TESTS_FAILED" -eq 0 ]
