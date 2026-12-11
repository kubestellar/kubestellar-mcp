#!/bin/bash
# scripts/__tests__/envtest-pin.test.sh
#
# Behavior tests for the integration workflow's setup-envtest pin
# (kubestellar/console#25319 ruling, the workflow-file instance the
# sec-check lane could not push: "unpinned npx is a supply-chain hole"
# applies equally to `go install ...@latest`, the Go-ecosystem channel
# of the same floating-tag fetch). Before the pin,
# .github/workflows/integration-test.yml installed
# sigs.k8s.io/controller-runtime/tools/setup-envtest@latest, which
# resolves whatever the module proxy serves as latest at run time: the
# job both executed unreviewed upstream code and could drift against
# the controller-runtime version go.mod pins (v0.25.3) with no diff.
#
# These tests hold the pinned form: an ENVTEST_VERSION named constant
# at an exact vX.Y.Z in the workflow's env block, an install line that
# interpolates the constant rather than the literal @latest, and no
# floating-tag go install anywhere else in the workflow set.
#
# Runner: ./scripts/run_shell_tests.sh auto-discovers this file.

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

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORKFLOW="${SCRIPT_DIR}/../.github/workflows/integration-test.yml"

if [ ! -f "$WORKFLOW" ]; then
  echo "envtest-pin.test.sh: workflow not found at ${WORKFLOW}" >&2
  exit 2
fi

# 1. The ENVTEST_VERSION constant exists and is an exact vX.Y.Z.
VERSION_LINE="$(grep -E '^\s+ENVTEST_VERSION: v[0-9]+\.[0-9]+\.[0-9]+$' "$WORKFLOW" || true)"
if [ -n "$VERSION_LINE" ]; then
  pass "ENVTEST_VERSION is declared at an exact vX.Y.Z"
else
  fail "ENVTEST_VERSION is declared at an exact vX.Y.Z" \
    "expected an 'ENVTEST_VERSION: vX.Y.Z' env entry in integration-test.yml, found none"
fi

# 2. The install line interpolates the constant, never @latest.
INSTALL_LINE="$(grep -E 'go install sigs\.k8s\.io/controller-runtime/tools/setup-envtest@\$\{ENVTEST_VERSION\}' "$WORKFLOW" || true)"
if [ -n "$INSTALL_LINE" ]; then
  pass "setup-envtest install interpolates ENVTEST_VERSION"
else
  fail "setup-envtest install interpolates ENVTEST_VERSION" \
    "expected 'go install .../setup-envtest@\${ENVTEST_VERSION}' in integration-test.yml"
fi

# 3. No floating-tag tool fetch remains in any workflow.
FLOATING="$(grep -rnE 'go install [^@[:space:]]+@latest' "${SCRIPT_DIR}/../.github/workflows/" || true)"
if [ -n "$FLOATING" ]; then
  fail "no go install @latest remains in .github/workflows/" \
    "found: ${FLOATING}"
else
  pass "no go install @latest remains in .github/workflows/"
fi

echo
echo "envtest-pin: ${TESTS_PASSED}/${TESTS_RUN} passed, ${TESTS_FAILED} failed"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
exit 0
