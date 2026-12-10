#!/bin/bash
# scripts/__tests__/makefile-jscpd-pin.test.sh
#
# Behavior tests for the Makefile duplication-check target's jscpd pin
# (kubestellar/console#25319 ruling, the kubestellar-mcp instance).
# The target is invoked by .github/workflows/build-test.yml's
# duplication-check job; before the pin it fetched jscpd with a bare
# `npx --yes jscpd`, which resolves whatever the npm registry serves as
# latest at run time. This repository has no package.json or lockfile, so
# nothing else constrained the version: the gate both executed unreviewed
# registry code and produced a clone verdict that could drift against the
# committed .jscpd.json threshold with no diff.
#
# These tests hold the pinned form: a JSCPD_VERSION named constant at an
# exact x.y.z, and a duplication-check recipe that interpolates
# jscpd@$(JSCPD_VERSION) rather than the bare package name. The same pin
# already landed on the siblings (console #25375, console-marketplace
# #1085, homebrew-tap).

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
MAKEFILE="${SCRIPT_DIR}/../Makefile"

if [ ! -f "$MAKEFILE" ]; then
  echo "makefile-jscpd-pin.test.sh: Makefile not found at ${MAKEFILE}" >&2
  exit 2
fi

# 1. The JSCPD_VERSION constant exists and is an exact x.y.z.
VERSION_LINE="$(grep -E '^JSCPD_VERSION := [0-9]+\.[0-9]+\.[0-9]+$' "$MAKEFILE" || true)"
if [ -n "$VERSION_LINE" ]; then
  pass "JSCPD_VERSION is declared at an exact x.y.z"
else
  fail "JSCPD_VERSION is declared at an exact x.y.z" \
    "expected a line 'JSCPD_VERSION := x.y.z' in Makefile, found none"
fi

# 2. The duplication-check recipe pins the version, never the bare name.
RECIPE_LINE="$(grep -E '^	npx --yes jscpd@\$\(JSCPD_VERSION\) --config \.jscpd\.json$' "$MAKEFILE" || true)"
if [ -n "$RECIPE_LINE" ]; then
  pass "duplication-check fetches jscpd@\$(JSCPD_VERSION)"
else
  fail "duplication-check fetches jscpd@\$(JSCPD_VERSION)" \
    "expected the recipe line 'npx --yes jscpd@\$(JSCPD_VERSION) --config .jscpd.json' in Makefile"
fi

# 3. No bare-name jscpd fetch remains anywhere the target could regress to.
if grep -Eq '^	npx --yes jscpd([^@]|$)' "$MAKEFILE"; then
  fail "no bare npx --yes jscpd fetch remains in Makefile" \
    "found a tab-indented 'npx --yes jscpd' without a version suffix"
else
  pass "no bare npx --yes jscpd fetch remains in Makefile"
fi

echo
echo "makefile-jscpd-pin: ${TESTS_PASSED}/${TESTS_RUN} passed, ${TESTS_FAILED} failed"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
exit 0
