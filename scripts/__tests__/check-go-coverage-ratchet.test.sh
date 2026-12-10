#!/bin/bash
# scripts/__tests__/check-go-coverage-ratchet.test.sh
#
# Behavior tests for scripts/check-go-coverage-ratchet.sh — the total-and-
# per-package coverage gate wired into build-test.yml. See #802 for background:
# the total-only 95% floor previously masked pkg/deploy/mcp at 94%, so this
# script now has to fail loudly on either the total OR any listed package
# regressing. That contract had no companion test file until now.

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
SUT="${SCRIPT_DIR}/check-go-coverage-ratchet.sh"
# Reuse the sibling script's fixture — pkg/example is 3/3 = 100% and
# pkg/example/sub is 2/4 = 50%, so total coverage is 5/7 = 71.4%.
FIXTURE="${SCRIPT_DIR}/testdata/check-go-package-coverage/sample.coverprofile.txt"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo ""
echo "check-go-coverage-ratchet.sh"
echo ""

# Case 1: total meets floor, no per-package file -> exit 0 with the report.
echo "70" > "$WORK/total.txt"
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && grep -q "Total Go coverage: 71.4%" <<< "$OUT" \
   && grep -q "Go coverage ratchet floor: 70%" <<< "$OUT"; then
  pass "passes when total meets the floor and no per-package file is passed"
else
  fail "baseline pass (total-only)" "exit=$EXIT output=$OUT"
fi

# Case 2: total below floor -> exit 1 with a ::error:: annotation.
echo "90" > "$WORK/high.txt"
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/high.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
   && grep -q "::error::Go coverage 71.4% is below ratchet floor 90%" <<< "$OUT"; then
  pass "fails with ::error:: when total coverage is below the floor"
else
  fail "total below floor" "exit=$EXIT output=$OUT"
fi

# Case 3: total above floor -> ::notice:: ratchet-up hint.
echo "50" > "$WORK/low.txt"
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/low.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && grep -q "::notice::Total Go coverage improved above the stored floor" <<< "$OUT"; then
  pass "emits ::notice:: when total coverage exceeds the floor"
else
  fail "total improvement notice" "exit=$EXIT output=$OUT"
fi

# Case 4: per-package file — every package meets its floor -> exit 0.
echo "70" > "$WORK/total-ok.txt"
cat > "$WORK/pkg-ok.txt" <<EOF
# comments and blank lines are ignored

pkg/example 100.0
pkg/example/sub 50.0
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-ok.txt" "$WORK/pkg-ok.report.md" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && grep -q "| pkg/example | 100.0% | 100.0% | :white_check_mark: |" "$WORK/pkg-ok.report.md" \
   && grep -q "| pkg/example/sub | 50.0% | 50.0% | :white_check_mark: |" "$WORK/pkg-ok.report.md"; then
  pass "per-package: passes when every listed package meets its floor"
else
  fail "per-package baseline" "exit=$EXIT output=$OUT report=$(cat "$WORK/pkg-ok.report.md" 2>&1)"
fi

# Case 5: per-package regression -> exit 1 with ::error::.
cat > "$WORK/pkg-regress.txt" <<EOF
pkg/example 100.0
pkg/example/sub 90.0
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-regress.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
   && grep -q "::error::Go coverage for pkg/example/sub is 50.0% which is below ratchet floor 90.0%" <<< "$OUT"; then
  pass "per-package: fails with ::error:: when a listed package regresses"
else
  fail "per-package regression" "exit=$EXIT output=$OUT"
fi

# Case 6: per-package listed but not in coverprofile -> exit 1 with ::error::.
cat > "$WORK/pkg-missing.txt" <<EOF
pkg/example 100.0
pkg/does/not/exist 80.0
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-missing.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
   && grep -q "::error::Package pkg/does/not/exist was not found" <<< "$OUT"; then
  pass "per-package: fails when a listed package is absent from the coverprofile"
else
  fail "per-package missing" "exit=$EXIT output=$OUT"
fi

# Case 7: per-package improvement -> ::notice:: ratchet-up hint.
cat > "$WORK/pkg-improve.txt" <<EOF
pkg/example 90.0
pkg/example/sub 50.0
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-improve.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && grep -q "::notice::Go coverage for pkg/example improved above the stored floor" <<< "$OUT"; then
  pass "per-package: emits ::notice:: when a package exceeds its floor"
else
  fail "per-package improvement notice" "exit=$EXIT output=$OUT"
fi

# Case 8: sub-package statements are not folded into the parent's scope.
# pkg/example alone is 3/3 = 100%. If sub had been folded in, coverage would
# be 5/7 = 71.4% and the strict 100.0 floor would fail.
cat > "$WORK/pkg-scope.txt" <<EOF
pkg/example 100.0
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-scope.txt" "$WORK/scope.report.md" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && grep -q "| pkg/example | 100.0% | 100.0% | :white_check_mark: |" "$WORK/scope.report.md"; then
  pass "per-package: sub-package statements are not folded into the parent scope"
else
  fail "per-package scope isolation" "exit=$EXIT output=$OUT report=$(cat "$WORK/scope.report.md" 2>&1)"
fi

# Case 9: non-numeric total threshold -> exit 1 with an error.
echo "not-a-number" > "$WORK/badtotal.txt"
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/badtotal.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Coverage threshold must be numeric" <<< "$OUT"; then
  pass "rejects non-numeric total threshold"
else
  fail "bad total threshold" "exit=$EXIT output=$OUT"
fi

# Case 10: non-numeric per-package threshold -> exit 1 with an error.
cat > "$WORK/pkg-badnum.txt" <<EOF
pkg/example not-a-number
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-badnum.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Invalid package threshold line" <<< "$OUT"; then
  pass "rejects non-numeric per-package threshold"
else
  fail "bad per-package threshold" "exit=$EXIT output=$OUT"
fi

# Case 11: missing coverprofile -> usage exit 1.
set +e
OUT=$(bash "$SUT" no-such-file.out "$WORK/total-ok.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Coverprofile not found" <<< "$OUT"; then
  pass "missing coverprofile exits with an error"
else
  fail "missing coverprofile" "exit=$EXIT output=$OUT"
fi

# Case 12: missing total-threshold file -> exit 1.
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/no-such-threshold.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Coverage threshold file not found" <<< "$OUT"; then
  pass "missing total-threshold file exits with an error"
else
  fail "missing total-threshold file" "exit=$EXIT output=$OUT"
fi

# Case 13: missing per-package threshold file (when passed) -> exit 1.
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/no-such-pkg.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Package coverage threshold file not found" <<< "$OUT"; then
  pass "missing per-package threshold file exits with an error"
else
  fail "missing per-package threshold file" "exit=$EXIT output=$OUT"
fi

# Case 14: too few args -> usage.
set +e
OUT=$(bash "$SUT" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Usage:" <<< "$OUT"; then
  pass "no args prints usage"
else
  fail "no args usage" "exit=$EXIT output=$OUT"
fi

# Case 15: too many args -> usage.
set +e
OUT=$(bash "$SUT" a b c d e 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Usage:" <<< "$OUT"; then
  pass "extra args print usage"
else
  fail "extra args usage" "exit=$EXIT output=$OUT"
fi

# Case 16: --report-file writes the markdown report to disk.
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-ok.txt" "$WORK/report.md" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] && [ -s "$WORK/report.md" ] \
   && grep -q "## Go coverage ratchet" "$WORK/report.md" \
   && grep -q "Total coverage: \*\*71.4%\*\*" "$WORK/report.md" \
   && grep -q "| pkg/example | 100.0% | 100.0% |" "$WORK/report.md"; then
  pass "writes a markdown report to the --report-file path"
else
  fail "report file" "exit=$EXIT output=$OUT report=$(cat "$WORK/report.md" 2>&1)"
fi

# Case 17: sentinel "-" marks a package as excluded (no coverable statements)
# -> exit 0 even though the package never appears in the coverprofile.
# See kubestellar-mcp#872: internal/version is an ldflag-target var block
# with `[no statements]`, so it cannot be enforced by a numeric floor.
cat > "$WORK/pkg-excl-dash.txt" <<EOF
pkg/example 100.0
pkg/example/sub 50.0
internal/version -
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-excl-dash.txt" "$WORK/pkg-excl.report.md" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && ! grep -q "::error::" <<< "$OUT" \
   && grep -q "| internal/version | no statements | excluded | :heavy_minus_sign: |" "$WORK/pkg-excl.report.md"; then
  pass "sentinel \"-\" excludes a statement-less package from enforcement"
else
  fail "excluded package (dash)" "exit=$EXIT output=$OUT report=$(cat "$WORK/pkg-excl.report.md" 2>&1)"
fi

# Case 18: sentinel "none" behaves identically to "-".
cat > "$WORK/pkg-excl-none.txt" <<EOF
pkg/example 100.0
internal/version none
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-excl-none.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] && ! grep -q "::error::" <<< "$OUT"; then
  pass "sentinel \"none\" is an accepted alias for \"-\""
else
  fail "excluded package (none)" "exit=$EXIT output=$OUT"
fi

# Case 19: invalid non-numeric non-sentinel threshold still fails loudly —
# the exclusion syntax must not swallow typos like "TODO" or "0.0a".
cat > "$WORK/pkg-bad.txt" <<EOF
pkg/example TODO
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-bad.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "Invalid package threshold line" <<< "$OUT"; then
  pass "rejects a non-numeric threshold that is not the excludes sentinel"
else
  fail "invalid threshold" "exit=$EXIT output=$OUT"
fi

# Case 20: GITHUB_STEP_SUMMARY, if set, is appended to (not overwritten).
: > "$WORK/summary.md"
echo "pre-existing line" > "$WORK/summary.md"
set +e
OUT=$(GITHUB_STEP_SUMMARY="$WORK/summary.md" bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
   && grep -q "pre-existing line" < <(head -1 "$WORK/summary.md") \
   && grep -q "## Go coverage ratchet" "$WORK/summary.md"; then
  pass "appends the report to GITHUB_STEP_SUMMARY without truncating existing content"
else
  fail "step-summary append" "exit=$EXIT summary=$(cat "$WORK/summary.md" 2>&1)"
fi

# Case 21: a package listed twice with different floors -> exit 1 naming the
# package. The live file carried this defect for two months
# (pkg/deploy/mcp/testsupport listed twice since 2026-10-10, #1531): both
# floors pass today (sub covers 50.0% against floors 40.0 and 45.0), so the
# pre-guard script stayed green and the report carried two contradictory rows
# for one package while the completeness gate's `sort -u` read the file as
# correct.
cat > "$WORK/pkg-dup-floor.txt" <<EOF
# comments and blank lines are ignored

pkg/example 100.0
pkg/example/sub 40.0
pkg/example/sub 45.0
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-dup-floor.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
   && grep -q "::error::Duplicate package threshold entry for pkg/example/sub in" <<< "$OUT" \
   && grep -q "only the first entry is enforced" <<< "$OUT" \
   && ! grep -q "| pkg/example/sub | 50.0% | 40.0% |" <<< "$OUT"; then
  pass "duplicate package entries with different floors fail loudly naming the package"
else
  fail "duplicate package (two floors)" "exit=$EXIT output=$OUT"
fi

# Case 22: a floor entry duplicated by a later "-" sentinel -> same error,
# never a green run. The sentinel would otherwise silently delete the real
# floor (the live defect: pkg/deploy/mcp/testsupport carried both a line-27
# entry and a line-72 "-", and the package flipped to excluded).
cat > "$WORK/pkg-dup-sentinel.txt" <<EOF
pkg/example 100.0
pkg/example/sub 50.0
pkg/example/sub -
EOF
set +e
OUT=$(bash "$SUT" "$FIXTURE" "$WORK/total-ok.txt" "$WORK/pkg-dup-sentinel.txt" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
   && grep -q "::error::Duplicate package threshold entry for pkg/example/sub in" <<< "$OUT" \
   && ! grep -q "| pkg/example/sub | no statements | excluded |" <<< "$OUT"; then
  pass "a floor entry duplicated by a later exclusion sentinel fails loudly, never a green run"
else
  fail "duplicate package (floor + sentinel)" "exit=$EXIT output=$OUT"
fi

echo ""
echo "──────────────────────────────────────────"
echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
echo "──────────────────────────────────────────"
[ "$TESTS_FAILED" -eq 0 ]
