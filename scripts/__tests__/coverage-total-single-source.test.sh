#!/bin/bash
# scripts/__tests__/coverage-total-single-source.test.sh
#
# Drift test pinning build-test.yml's coverage gate to a single total-
# coverage number, computed by the enforcing script itself.
#
# Why this exists: build-test.yml used to carry two total-coverage
# computations over the same coverage.out - an inline "Check coverage
# threshold" step (`go tool cover -func=coverage.out | grep total`) and
# the enforcing scripts/check-go-coverage-ratchet.sh (its own awk over
# the profile). The two arithmetics disagreed: on every build since #1495
# the inline step printed 98.9% while the enforcing script printed
# 98.8%, so the inline step's "lock in gains" line named a floor the
# enforcing step rejects (98.9 > the script's measured 98.8) - following
# the inline advice broke the build (PR #1529's first revision failed
# `Go coverage 98.8% is below ratchet floor 98.9%`). The inline step was
# removed; the enforcing script (total + per-package in one invocation,
# already regression-tested by check-go-coverage-ratchet.test.sh) is the
# single source. This test fails if a second, differently-computed total
# reappears in the workflow.
#
# Comment lines are stripped before matching, so prose that records the
# history (why the inline step was removed) does not trip the pins; only
# executable lines can.
#
# Cases:
#   1. the workflow's coverage gate invokes the enforcing script with
#      the total and per-package threshold files (the gate exists and
#      passes both floors to the one enforcement path);
#   2. no `go tool cover -func` total computation remains in build-test.yml
#      (the divergent inline number cannot come back);
#   3. no second invocation of check-go-coverage-ratchet.sh exists in
#      build-test.yml (the gate runs once; a second run would re-print
#      a total and re-emit notices for the same profile);
#   4. the per-package threshold file's header still names build-test.yml
#      as where the enforcement runs, so an editor of the floors knows
#      where the gate lives.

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
PKG_FLOORS="$ROOT/.github/go-package-coverage-ratchet.txt"

if [ ! -f "$BUILD_WF" ]; then
  echo "coverage-total-single-source.test.sh: build workflow not found at $BUILD_WF" >&2
  exit 2
fi
if [ ! -f "$PKG_FLOORS" ]; then
  echo "coverage-total-single-source.test.sh: per-package floors not found at $PKG_FLOORS" >&2
  exit 2
fi

# The workflow's executable lines only: drop full-line comments and blank
# lines (a `#` inside a quoted shell string survives as a non-leading
# character, which is fine - the pins below match tool invocations, not
# prose).
WF_CODE="$(grep -v '^[[:space:]]*#' "$BUILD_WF" | grep -v '^[[:space:]]*$' || true)"

echo ""
echo "coverage-total-single-source (build-test.yml vs enforcing ratchet script)"
echo "──────────────────────────────────────────────────────────────────────────"

# Case 1: the coverage gate calls the enforcing script with both floor files.
if grep -q "check-go-coverage-ratchet.sh \\\\" <<< "$WF_CODE" \
   && grep -q "\.github/go-coverage-ratchet\.txt" <<< "$WF_CODE" \
   && grep -q "\.github/go-package-coverage-ratchet\.txt" <<< "$WF_CODE"; then
  pass "coverage gate invokes check-go-coverage-ratchet.sh with the total and per-package floor files"
else
  fail "coverage gate invokes the enforcing script" "build-test.yml's coverage step no longer hands both .github/go-coverage-ratchet.txt and .github/go-package-coverage-ratchet.txt to scripts/check-go-coverage-ratchet.sh; the gate may have been rewired away from the enforcing script"
fi

# Case 2: no `go tool cover -func` total remains in the build workflow. The
# integration-test.yml summary keeps its own `go tool cover -func` call over
# integration-coverage.out (a different profile, no ratchet, no floors), so
# this check scopes to build-test.yml only.
if grep -q "go tool cover -func" <<< "$WF_CODE"; then
  fail "no divergent inline total in build-test.yml" "build-test.yml computes a total via \`go tool cover -func\` again; that arithmetic disagrees with the enforcing script on the same profile (98.9 vs 98.8 since #1495), so its notices and summary numbers are untrustworthy - route any total through scripts/check-go-coverage-ratchet.sh instead"
else
  pass "no \`go tool cover -func\` total computation in build-test.yml"
fi

# Case 3: the enforcing script runs exactly once in the build workflow
# (a `chmod +x` companion line does not count; only execution does - the
# `./`-prefixed or `bash`-prefixed run line).
INVOCATIONS=$(grep -cE "(\./|bash )scripts/check-go-coverage-ratchet\.sh" <<< "$WF_CODE" || true)
if [ "$INVOCATIONS" -eq 1 ]; then
  pass "check-go-coverage-ratchet.sh runs exactly once in build-test.yml"
else
  fail "single enforcement invocation" "build-test.yml executes check-go-coverage-ratchet.sh ${INVOCATIONS} times on executable lines; one coverage.out needs one enforcement run whose total is the single number"
fi

# Case 4: the per-package floors file still says where enforcement runs.
if grep -q "run from build-test.yml" "$PKG_FLOORS"; then
  pass "per-package floors header still names build-test.yml as the enforcement site"
else
  fail "floors header names the enforcement site" "the go-package-coverage-ratchet.txt header no longer tells an editor that the floors are enforced from build-test.yml; restore the pointer so floor edits and gate edits are read together"
fi

echo ""
echo "──────────────────────────────────────────────────────────────────────────"
echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
echo "──────────────────────────────────────────────────────────────────────────"
[ "$TESTS_FAILED" -eq 0 ]
