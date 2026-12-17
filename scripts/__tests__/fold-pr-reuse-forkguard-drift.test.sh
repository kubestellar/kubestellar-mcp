#!/bin/bash
# scripts/__tests__/fold-pr-reuse-forkguard-drift.test.sh
#
# Drift tests for the PR-reuse probe's fork guard in
# .github/workflows/changelog-unreleased-fold.yml (kubestellar-mcp#1699,
# the security fix landed from the sec-check finding).
#
# The fold workflow reuses its own still-open fold PR by listing every
# open PR in the repository and selecting the lowest-numbered one whose
# head ref name starts with "changelog/fold-", then force-pushing onto
# that branch name in THIS repository with the workflow's
# contents:write credential. `gh pr list` in a repository returns fork
# PRs too, and a fork PR's head ref name is entirely attacker-chosen:
# without a filter, anyone can fork, open a PR from a branch named
# "changelog/fold-<anything>", and steer the next daily run's
# force-push onto their spoofed branch name here (the pwn-request
# shape in miniature - an unauthenticated third party's PR metadata
# steers a privileged scheduled workflow's write target).
#
# The guard: the probe's jq program must project isCrossRepository
# and select only same-repository PRs
# (`select(.isCrossRepository == false)`) before matching the head
# ref prefix. These tests fail if the guard drifts out or is weakened
# to a form that no longer excludes fork PRs:
#
#   1. the probe line exists (exactly one EXISTING= assignment in the
#      workflow), so a rename of the variable cannot silently strand
#      these pins;
#   2. the probe's gh pr list projects isCrossRepository;
#   3. the probe's jq selects on isCrossRepository == false;
#   4. the probe still matches the fold branch prefix (the guard must
#      not narrow the reuse away entirely - the anti-"a pull request
#      for this branch already exists" purpose stands);
#   5. the force-push onto the selected branch is still present and
#      still guarded by the non-empty EXISTING test (the write the
#      guard exists to steer);
#   6. the sorted-lowest selection (sort_by(.number) | .[0]) stays,
#      so a future edit cannot switch to a form that prefers a newer
#      spoof while these pins read as covering it;
#   7. no OTHER workflow file in this repository carries the
#      unguarded probe shape (a `gh pr list` selecting by head-ref
#      prefix feeding a `git push --force` without an
#      isCrossRepository filter) - the paste class #1543's gate
#      watches for logic drift, this pin watches for the missing
#      guard on any new copy.
#
# Run by scripts/run_shell_tests.sh (auto-discovered, *.test.sh).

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
FOLD_WORKFLOW="$ROOT/.github/workflows/changelog-unreleased-fold.yml"
WORKFLOWS_DIR="$ROOT/.github/workflows"

if [ ! -f "$FOLD_WORKFLOW" ]; then
  echo "fold-pr-reuse-forkguard-drift.test.sh: workflow not found at $FOLD_WORKFLOW" >&2
  exit 2
fi

echo ""
echo "fold-pr-reuse-forkguard (workflow probe vs fork-spoof contract)"
echo ""

# Case 1: exactly one probe assignment exists.
probe_count="$(grep -c 'EXISTING=$(gh pr list' "$FOLD_WORKFLOW" || true)"
if [ "$probe_count" -eq 1 ]; then
  pass "the fold workflow carries exactly one PR-reuse probe assignment"
else
  fail "expected exactly one EXISTING= gh pr list probe, found $probe_count" \
    "the probe was split, duplicated or renamed; update this suite and the workflow together"
fi

# Extract the probe line once for the remaining pins.
probe="$(grep 'EXISTING=$(gh pr list' "$FOLD_WORKFLOW" | head -1)"

# Case 2: the projection names isCrossRepository.
if grep -q -- '--json number,headRefName,isCrossRepository' <<< "$probe"; then
  pass "the probe projects isCrossRepository in its gh pr list"
else
  fail "the probe no longer projects isCrossRepository" \
    "restore isCrossRepository in the --json projection; without it the jq filter below cannot exclude fork PRs (the #1699 fork-spoof window re-opens)"
fi

# Case 3: the jq program selects only same-repository PRs.
if grep -q 'select(.isCrossRepository == false)' <<< "$probe"; then
  pass "the probe filters fork PRs out before matching the branch prefix"
else
  fail "the probe lost its isCrossRepository == false select" \
    "an unfiltered probe lets a fork PR with an attacker-chosen head ref name steer the workflow's force-push (kubestellar-mcp#1699)"
fi

# Case 4: the prefix match stands (the reuse purpose itself).
if grep -q 'startswith("changelog/fold-")' <<< "$probe"; then
  pass "the probe still matches the fold branch prefix"
else
  fail "the probe no longer matches the changelog/fold- prefix" \
    "the reuse exists to stop 'a pull request for this branch already exists' failures; a prefix change must update the runbook record and these pins together"
fi

# Case 5: the force-push onto the selected branch remains guarded.
if grep -qF 'git push origin "HEAD:${EXISTING}" --force' "$FOLD_WORKFLOW" \
  && grep -qF 'if [ -n "${EXISTING}" ]; then' "$FOLD_WORKFLOW"; then
  pass "the force-push onto the selected branch stays behind the non-empty probe test"
else
  fail "the guarded force-push shape changed" \
    "the write the fork guard steers must stay gated on a non-empty EXISTING; update this suite in the same PR as the workflow"
fi

# Case 6: the sorted-lowest selection stands.
if grep -q 'sort_by(.number) | .\[0\]' <<< "$probe"; then
  pass "the probe still selects the lowest-numbered matching PR"
else
  fail "the sorted-lowest selection drifted" \
    "the selection order is part of the spoof-resistance contract (a spoof PR must never outrank a genuine fold PR); flip this pin with the workflow edit in the same PR"
fi

# Case 7: no other workflow carries the unguarded probe shape. The
# shape: a gh pr list whose jq selects on headRefName startswith(...)
# and feeds a force-push, WITHOUT an isCrossRepository filter. Walk
# every workflow file with both a pr-list prefix match and a
# HEAD:<var> force-push, and require the filter on each.
unguarded=""
for f in "$WORKFLOWS_DIR"/*.yml; do
  # Skip compiled gh-aw artifacts (same exemption the inline-drift
  # gate carries): a lock is regenerated, never hand-fixed.
  case "$(basename "$f")" in
    *.lock.yml) continue ;;
  esac
  if grep -q 'gh pr list' "$f" 2>/dev/null \
    && grep -q 'headRefName | startswith' "$f" 2>/dev/null \
    && grep -q -- '--force' "$f" 2>/dev/null \
    && ! grep -q 'isCrossRepository' "$f" 2>/dev/null; then
    unguarded="$unguarded $(basename "$f")"
  fi
done
if [ -z "$unguarded" ]; then
  pass "no other workflow carries the unguarded prefix+force-push probe shape"
else
  fail "unguarded PR-reuse probe shape found in:$unguarded" \
    "each copy must filter fork PRs (project isCrossRepository and select it false) before matching the head-ref prefix; see kubestellar-mcp#1699"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
