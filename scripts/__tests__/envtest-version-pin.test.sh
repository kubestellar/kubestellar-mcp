#!/bin/bash
# scripts/__tests__/envtest-version-pin.test.sh
#
# Behavior tests for the setup-envtest version pin in
# .github/workflows/integration-test.yml (kubestellar/console#25319, the
# kubestellar-mcp workflow-site instance the ruling application named).
#
# The class: `go install .../setup-envtest@latest` resolves whatever the
# module proxy serves as newest at run time and executes it inside the
# integration-test job - the Go-ecosystem channel of the same floating-tag
# tool fetch the #25319 ruling pins out of CI (its npm instances are held
# by makefile-jscpd-pin.test.sh). The ruling application left this exact
# replacement text on #25319 for a workflows-capable lane to land; a
# workflows-capable lane landed it, and these tests hold the form:
#
#   1. the ENVTEST_VERSION constant exists and is an exact vMAJOR.MINOR.PATCH;
#   2. the install step fetches setup-envtest@${ENVTEST_VERSION}, never a
#      floating tag;
#   3. the pinned version matches the sigs.k8s.io/controller-runtime
#      version in go.mod, the pairing the workflow comment records;
#   4. no bare or @latest setup-envtest fetch remains in the workflow set;
#   5. the install step propagates a setup-envtest failure at its own step -
#      a standalone capture line plus an empty-check before the GITHUB_ENV
#      write, never the masked `echo "...$(...)"` + `set -e` form that
#      exported an empty KUBEBUILDER_ASSETS and reddened two minutes later
#      as an "etcd not found" failure at Run integration tests (run
#      52120501288, the Dec-27 upstream 503 instance).
#
# Bump discipline: change the pin together with go.mod's controller-runtime
# (and re-run the integration suite), never alone.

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
WORKFLOW="${ROOT}/.github/workflows/integration-test.yml"
GOMOD="${ROOT}/go.mod"

if [ ! -f "$WORKFLOW" ]; then
  echo "envtest-version-pin.test.sh: workflow not found at ${WORKFLOW}" >&2
  exit 2
fi
if [ ! -f "$GOMOD" ]; then
  echo "envtest-version-pin.test.sh: go.mod not found at ${GOMOD}" >&2
  exit 2
fi

echo ""
echo "envtest-version-pin (integration-test.yml setup-envtest fetch)"
echo ""

# 1. The ENVTEST_VERSION constant is declared at an exact vMAJOR.MINOR.PATCH.
if grep -qE 'ENVTEST_VERSION: v[0-9]+\.[0-9]+\.[0-9]+' "$WORKFLOW"; then
  pass "ENVTEST_VERSION is declared at an exact vMAJOR.MINOR.PATCH"
else
  fail "ENVTEST_VERSION is declared at an exact vMAJOR.MINOR.PATCH" \
    "expected a line 'ENVTEST_VERSION: vX.Y.Z' in the Install envtest assets step"
fi

# 2. The install step fetches the pinned version, never a floating tag.
# The expected text is stored in a variable so the double quotes inside it
# (actionlint's SC2086 requirement, the same shape dependency-audit.yml
# uses) do not need escaping that shellcheck would flag as SC1083.
EXPECTED_INSTALL='go install "sigs.k8s.io/controller-runtime/tools/setup-envtest@${ENVTEST_VERSION}"'
if grep -qF "$EXPECTED_INSTALL" "$WORKFLOW"; then
  pass "the install step fetches setup-envtest@\${ENVTEST_VERSION}"
else
  fail "the install step fetches setup-envtest@\${ENVTEST_VERSION}" \
    "expected '$EXPECTED_INSTALL' in the Install envtest assets step"
fi

# 3. The pin matches go.mod's controller-runtime version (the pairing the
# step's comment records). Reads the require line, not a hardcoded value.
CR_VERSION="$(grep -E '^\s+sigs\.k8s\.io/controller-runtime v[0-9]+\.[0-9]+\.[0-9]+' "$GOMOD" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
PINNED_VERSION="$(grep -oE 'ENVTEST_VERSION: v[0-9]+\.[0-9]+\.[0-9]+' "$WORKFLOW" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
if [ -n "$CR_VERSION" ] && [ "$CR_VERSION" = "$PINNED_VERSION" ]; then
  pass "ENVTEST_VERSION matches go.mod's controller-runtime (${CR_VERSION})"
else
  fail "ENVTEST_VERSION matches go.mod's controller-runtime" \
    "workflow pins setup-envtest at ${PINNED_VERSION:-unset} while go.mod requires controller-runtime ${CR_VERSION:-unset}; bump them together"
fi

# 4. No @latest setup-envtest fetch remains anywhere in the workflow set.
# The pinned form interpolates the constant, so this arm greps only for the
# floating tag - an anchored match on the literal @latest suffix.
FLOATING="$(grep -rn 'setup-envtest@latest' "$ROOT/.github/workflows/" 2>/dev/null || true)"
if [ -z "$FLOATING" ]; then
  pass "no @latest setup-envtest fetch remains in the workflow set"
else
  fail "no @latest setup-envtest fetch remains in the workflow set" \
    "found: ${FLOATING}"
fi

# 5. The install step propagates a setup-envtest failure at its own step:
# a standalone capture line, then an empty-check, then the GITHUB_ENV write.
# The masked form (a non-comment line putting the command substitution
# straight inside the echoed argument) under `bash -e` keeps the step green,
# exports an empty KUBEBUILDER_ASSETS, and the job reds two minutes later
# with the misleading "etcd not found" signature (run 52120501288).
CAPTURE_ANCHOR='ASSETS="$(setup-envtest'
MASKED_FORM="$(grep -nE '^[^#]*echo "KUBEBUILDER_ASSETS=\$\(setup-envtest' "$WORKFLOW" 2>/dev/null || true)"
if echo "$MASKED_FORM" | grep -q .; then
  fail "the install step fails when setup-envtest fails" \
    "masked form still present at ${MASKED_FORM} - a failing or silent setup-envtest must red the Install envtest assets step itself, not export an empty KUBEBUILDER_ASSETS and surface as an 'etcd not found' failure at Run integration tests (run 52120501288)"
elif grep -qF "$CAPTURE_ANCHOR" "$WORKFLOW"; then
  ENV_WRITE_LINE="$(grep -nF 'KUBEBUILDER_ASSETS=' "$WORKFLOW" | grep -vF "$CAPTURE_ANCHOR" | grep -F 'GITHUB_ENV' || true)"
  CAPTURE_LINE="$(grep -nF "$CAPTURE_ANCHOR" "$WORKFLOW" | head -1 | cut -d: -f1 || true)"
  WRITE_LINE="$(echo "$ENV_WRITE_LINE" | head -1 | cut -d: -f1 || true)"
  EMPTY_GUARD="$(grep -nE '^[[:space:]]*if \[ -z "\$ASSETS" \]' "$WORKFLOW" 2>/dev/null || true)"
  if [ -n "$CAPTURE_LINE" ] && [ -n "$WRITE_LINE" ] && [ -n "$EMPTY_GUARD" ] \
     && [ "$CAPTURE_LINE" -lt "$WRITE_LINE" ]; then
    pass "the install step fails when setup-envtest fails (capture, empty-check, then write)"
  else
    fail "the install step fails when setup-envtest fails (capture, empty-check, then write)" \
      "found the capture line but not the ordered capture -> empty-check -> GITHUB_ENV write sequence"
  fi
else
  fail "the install step fails when setup-envtest fails" \
    "expected a standalone capture line (ASSETS capture of setup-envtest use) in the Install envtest assets step; the masked echo form must not return"
fi

echo ""
echo "envtest-version-pin: ${TESTS_PASSED}/${TESTS_RUN} passed, ${TESTS_FAILED} failed"
if [ "$TESTS_FAILED" -gt 0 ]; then
  exit 1
fi
exit 0
