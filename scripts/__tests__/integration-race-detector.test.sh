#!/bin/bash
# scripts/__tests__/integration-race-detector.test.sh
#
# Drift test pinning the race-detector parity of the two Go test suites
# (kubestellar-mcp#1745).
#
# The class: build-test.yml's unit suite has always run `go test -race`
# while the Makefile's test-integration target (the single invocation
# site .github/workflows/integration-test.yml and local devs use) ran
# without it. The integration suite is the only place the concurrent
# production compositions run - the two server Run loops (rpcloop.Loop
# with the shared writeMu serialization, deploy's os.Pipe stdio swap and
# its drain goroutine), the real multicluster.ClientManager fan-out, and
# the gitops.Syncer round-trips against a live apiserver, the package
# #857's production race lived in. Both proven production races in this
# repository's history (#631 in multicluster dispatch, #857 in
# runGitOpsClusterTasks) were caught only because a *unit* test happened
# to drive the same interleaving under -race; nothing instrumented the
# integration suite.
#
# These tests hold the parity closed in both directions:
#   1. the Makefile test-integration recipe carries -race;
#   2. build-test.yml's unit invocation keeps its -race (dropping the
#      unit side re-opens the gap from the other side);
#   3. no second go test invocation under the Makefile or
#      integration-test.yml runs the integration package without -race.
#
# A WARNING: DATA RACE in either suite is a release blocker, not a flake
# to re-run past: see #631/#857 for the two instances this repository
# has already paid for.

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
MAKEFILE="${ROOT}/Makefile"
BUILD_WF="${ROOT}/.github/workflows/build-test.yml"
INTEG_WF="${ROOT}/.github/workflows/integration-test.yml"

for f in "$MAKEFILE" "$BUILD_WF" "$INTEG_WF"; do
  if [ ! -f "$f" ]; then
    echo "integration-race-detector.test.sh: required file not found at ${f}" >&2
    exit 2
  fi
done

echo ""
echo "integration-race-detector (Makefile test-integration and build-test.yml -race parity)"
echo "──────────────────────────────────────────────────────────────────────────────────────"

# 1. The Makefile's integration recipe carries -race. Match the recipe
# line (tab-indented, Makefile recipe form), not the whole file, so the
# explanatory comment block above the target (which names the flag in
# prose) cannot satisfy the pin.
INTEG_RECIPE="$(grep -E '^\s*\$\(GO\) test -tags integration .*test/integration/' "$MAKEFILE" || true)"
if grep -q -- '-race' <<< "$INTEG_RECIPE"; then
  pass "make test-integration recipe runs go test with -race"
else
  fail "make test-integration recipe runs go test with -race" \
    "the test-integration recipe runs the integration package without -race; the suite that runs the servers' concurrent wire loops and the real fan-out would be uninstrumented (kubestellar-mcp#1745, #631/#857)"
fi

# 2. The unit suite's -race survives in build-test.yml. Comments are
# stripped first so prose naming the flag cannot satisfy the pin; only
# the executable go test line counts.
BUILD_CODE="$(grep -v '^[[:space:]]*#' "$BUILD_WF" | grep -v '^[[:space:]]*$' || true)"
UNIT_INVOCATION="$(grep -E 'go test .*-coverprofile=coverage\.out' <<< "$BUILD_CODE" || true)"
if grep -q -- '-race' <<< "$UNIT_INVOCATION"; then
  pass "build-test.yml unit test invocation keeps -race"
else
  fail "build-test.yml unit test invocation keeps -race" \
    "the unit suite's go test lost -race; the suite that caught both production races so far (#631/#857) would stop instrumenting them"
fi

# 3. No go test over the integration package anywhere in the two
# invocation sites runs without -race. Scoped to lines that name
# ./test/integration/ (the Makefile recipe and, if one ever appears
# inline, the integration workflow's own steps); build-test.yml's unit
# line does not name the path and is covered by case 2.
UNRACED="$( { grep -E 'go test .*test/integration' "$MAKEFILE" "$INTEG_WF" 2>/dev/null || true; } | grep -v -- '-race' || true)"
if [ -z "$UNRACED" ]; then
  pass "no go test over test/integration runs without -race"
else
  fail "no go test over test/integration runs without -race" \
    "found an integration-package invocation without -race: ${UNRACED}"
fi

echo ""
echo "integration-race-detector: ${TESTS_PASSED}/${TESTS_RUN} passed, ${TESTS_FAILED} failed"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
exit 0
