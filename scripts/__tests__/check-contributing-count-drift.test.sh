#!/bin/bash
# scripts/__tests__/check-contributing-count-drift.test.sh
#
# Behavior suite for scripts/check_contributing_count_drift.py
# (kubestellar-mcp#1754, the count-drift class accepted as
# kubestellar/console#25685 option A; this suite ports the tap's
# test_check_contributing_count_drift.py shape into this repository's
# shell-test convention, the same way check-docs-tool-coverage.test.sh
# drives its Python SUT).
#
# The class: CONTRIBUTING.md's "Shell tests" bullet states the suite
# size by hand - "(N files)" - and every hand correction re-arms the
# drift one lands-a-suite-without-touching-the-doc PR away. The live
# instance at filing: the doc said 41 while the tree held 42 and CI's
# own Build and Test log printed "42 / 42 files passed" (run 50560684826,
# 2026-12-20). The founding timeline: the sentence landed in c2fb69e
# (2026-12-18) while the tree held 40; PR #1746 made it 41-correct for
# hours; PR #1751's suite (186de09, 2026-12-19) took the tree to 42
# with no doc touch.
#
# The gate recomputes the count the way scripts/run_shell_tests.sh
# derives it (maxdepth-1 *.test.sh under scripts/__tests__, the same
# total its "N / M files passed" summary carries) and compares it to
# the doc's integer. This suite pins that contract on synthetic
# fixtures plus the real repo, red-first:
#
#   1. green when doc and tree agree (a fixture with the matching
#      count);
#   2. exit 1, both numbers named, when the doc overstates (a suite
#      lands without the doc - the founding direction);
#   3. exit 1, both numbers named, when the doc understates (a hand
#      correction ahead of the suite - the mirror direction the
#      ruling's "both directions fail" clause requires);
#   4. exit 2 when the claim line is gone (a doc rewrite must update
#      the gate's anchor in the same PR, never silently pass);
#   5. exit 2 when CONTRIBUTING.md or scripts/__tests__/ is missing;
#   6. the discovery derivation ignores non-.test.sh files (a README
#      and a bare .sh in the directory count for nothing, the same
#      filter the runner carries) - a doc that counts them reads as
#      overstated, not green;
#   7. the real-repo run passes (which requires the doc fix in the
#      same PR - red-first on the pre-fix tree, named as such).
#
# Run by scripts/run_shell_tests.sh (auto-discovered, *.test.sh), so
# build-test.yml runs it on every PR and the daily 06:00 UTC schedule
# with no workflow edit (the same no-wiring shape the
# metrics-inventory and scrape-down suites used).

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
SUT="${SCRIPT_DIR}/check_contributing_count_drift.py"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ ! -f "$SUT" ]; then
  echo "check-contributing-count-drift.test.sh: SUT not found at $SUT" >&2
  exit 2
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo ""
echo "check-contributing-count-drift (CONTRIBUTING.md suite count vs the suite)"
echo ""

# Build a synthetic repository: a CONTRIBUTING.md carrying the claim
# sentence with count $1, and a scripts/__tests__/ dir holding $2
# *.test.sh files (plus, in case 6, decoy non-matching files).
build_fixture() {
  local d="$1" doc_count="$2" suite_count="$3"
  mkdir -p "$d/scripts/__tests__"
  cat > "$d/CONTRIBUTING.md" <<EOF
# Contributing

## Building and Testing

- **Shell tests:** \`./scripts/run_shell_tests.sh\` auto-discovers \`scripts/__tests__/*.test.sh\` (${doc_count} files) and runs each; they are the regression suites for the gates above. Run the one that matches your change, or all of them, locally: \`make test-shell\`.
EOF
  local i
  for ((i = 1; i <= suite_count; i++)); do
    printf '#!/bin/bash\nexit 0\n' > "$d/scripts/__tests__/suite${i}.test.sh"
  done
  printf '%s' "$d"
}

# Case 1: doc and tree agree - exit 0 with the OK summary.
D=$(build_fixture "$WORK/case1-agree" 3 3)
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] \
  && grep -q "shell-suite count matches the suite" <<< "$out"; then
  pass "Case 1: doc and tree agree - exit 0, OK summary"
else
  fail "Case 1: doc and tree agree - exit 0, OK summary" "exit=$rc out=$out"
fi

# Case 2: doc overstates (a suite landed without the doc) - exit 1
# naming both numbers. The founding direction: the tree gained
# alert-expr-runbook-coverage-drift.test.sh while the doc kept 41.
D=$(build_fixture "$WORK/case2-overstate" 5 4)
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 1 ] \
  && grep -q "CONTRIBUTING.md says 5 files, the suite holds 4" <<< "$out" \
  && grep -q "same PR that adds or removes a suite" <<< "$out"; then
  pass "Case 2: doc overstates - exit 1, both numbers named"
else
  fail "Case 2: doc overstates - exit 1, both numbers named" "exit=$rc out=$out"
fi

# Case 3: doc understates (a hand correction ahead of the suite) -
# exit 1 naming both numbers. The mirror direction the ruling's
# "both directions fail" clause requires.
D=$(build_fixture "$WORK/case3-understate" 2 4)
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 1 ] \
  && grep -q "CONTRIBUTING.md says 2 files, the suite holds 4" <<< "$out"; then
  pass "Case 3: doc understates - exit 1, both numbers named"
else
  fail "Case 3: doc understates - exit 1, both numbers named" "exit=$rc out=$out"
fi

# Case 4: the claim line is gone - exit 2, so a doc rewrite must
# update the gate's anchor in the same PR, never silently pass.
D=$(build_fixture "$WORK/case4-no-claim" 3 3)
sed -i 's/ *(3 files)//' "$D/CONTRIBUTING.md"
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 2 ] \
  && grep -q "no 'auto-discovers" <<< "$out" \
  && grep -q "update CLAIM_RE" <<< "$out"; then
  pass "Case 4: claim line missing - exit 2 pointing at CLAIM_RE"
else
  fail "Case 4: claim line missing - exit 2 pointing at CLAIM_RE" "exit=$rc out=$out"
fi

# Case 5: missing CONTRIBUTING.md - exit 2 (usage error, not a pass).
D="$WORK/case5-no-doc"
mkdir -p "$D/scripts/__tests__"
printf '#!/bin/bash\nexit 0\n' > "$D/scripts/__tests__/a.test.sh"
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 2 ] && grep -q "CONTRIBUTING.md not found" <<< "$out"; then
  pass "Case 5: missing CONTRIBUTING.md - exit 2"
else
  fail "Case 5: missing CONTRIBUTING.md - exit 2" "exit=$rc out=$out"
fi

# Case 5b: missing scripts/__tests__/ - exit 2. The fixture keeps the
# claim line (the CONTRIBUTING.md check passes first) so the missing
# directory is the error that fires.
D="$WORK/case5b-no-dir"
mkdir -p "$D"
cat > "$D/CONTRIBUTING.md" <<'EOF'
- **Shell tests:** `./scripts/run_shell_tests.sh` auto-discovers `scripts/__tests__/*.test.sh` (2 files) and runs each.
EOF
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 2 ] && grep -q "not found under" <<< "$out"; then
  pass "Case 5b: missing scripts/__tests__/ - exit 2"
else
  fail "Case 5b: missing scripts/__tests__/ - exit 2" "exit=$rc out=$out"
fi

# Case 6: the discovery derivation ignores non-.test.sh files. A
# README.md and a bare .sh in scripts/__tests__ count for nothing
# (the runner's find filter), so a doc that counts them reads as
# overstated, not green.
D=$(build_fixture "$WORK/case6-decoys" 3 2)
printf '# notes\n' > "$D/scripts/__tests__/README.md"
printf '#!/bin/bash\necho helper\n' > "$D/scripts/__tests__/helper.sh"
printf 'not a test\n' > "$D/scripts/__tests__/notes.test.py.txt"
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 1 ] \
  && grep -q "CONTRIBUTING.md says 3 files, the suite holds 2" <<< "$out"; then
  pass "Case 6: non-.test.sh decoys count for nothing"
else
  fail "Case 6: non-.test.sh decoys count for nothing" "exit=$rc out=$out"
fi

# Case 7: the real-repo run. Requires the doc fix in the same PR as
# this suite: on the pre-fix tree (doc 41, suite 42) the gate exits 1
# naming exactly that drift - the red-first evidence - and with the
# count corrected the gate is green. A failure here after adding or
# removing a suite is the gate doing its job: carry the doc edit.
out="$(python3 "$SUT" --root "$ROOT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  pass "Case 7: real-repo count matches (doc and suite agree at this HEAD)"
else
  fail "Case 7: real-repo count matches" \
    "the gate exited $rc on this checkout: $out - a suite was added or removed without the CONTRIBUTING.md count, or the claim was rewritten; carry the doc edit or update CLAIM_RE in the same PR"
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
