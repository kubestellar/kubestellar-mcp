#!/bin/bash
# scripts/__tests__/check-file-size-ratchet.test.sh
#
# Behavior tests for scripts/check-file-size-ratchet.sh - the hot-file
# line-count ceiling gate (issue #1796, the size-ratchet half of the
# re-filed #1611/#1791 fold). The gate turns the split-regrow-resplit
# loop (11 instances across 5 repos, every split found by hand) into a
# named CI failure the moment a hot file passes its recorded ceiling.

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
SUT="${SCRIPT_DIR}/check-file-size-ratchet.sh"

if [ ! -f "$SUT" ]; then
  echo "check-file-size-ratchet.test.sh: SUT not found at $SUT" >&2
  exit 2
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# build_fixture lays out a miniature repo tree: one hot script past the
# 800-line default ceiling, one in-range suite, and a runbook.
build_fixture() {
  local d="$1"
  mkdir -p "$d/scripts/__tests__" "$d/runbooks/ops"
  seq 1 850 > "$d/scripts/hot_patrol.sh"
  seq 1 400 > "$d/scripts/__tests__/mild.test.sh"
  seq 1 300 > "$d/runbooks/ops/guide.md"
}

# run_sut runs the checker in fixture dir $1 with manifest $2 and
# strictness $3, capturing combined output and rc into OUT and RC.
run_sut() {
  local dir="$1" manifest="$2" strict="${3:-}"
  local args=("$manifest" "$dir")
  [ -n "$strict" ] && args+=("--strict")
  OUT="$(bash "$SUT" "${args[@]}" 2>&1)" && RC=0 || RC=$?
}

echo "== check-file-size-ratchet.sh behavior tests =="

# --- listed, within ceiling: passes ----------------------------------------
build_fixture "$WORK"
cat > "$WORK/manifest.txt" <<'M'
scripts/hot_patrol.sh 900
scripts/__tests__/mild.test.sh 500
M
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "OK (2 row"; then
  pass "listed files within ceiling pass"
else
  fail "listed files within ceiling pass" "rc=$RC out=$OUT"
fi

# --- over ceiling: fails naming the file and both numbers -------------------
build_fixture "$WORK"
cat > "$WORK/manifest.txt" <<'M'
scripts/hot_patrol.sh 849
M
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "hot_patrol.sh is 850 lines, over its 849-line ceiling"; then
  pass "over-ceiling file fails naming file, actual and ceiling"
else
  fail "over-ceiling file fails naming file, actual and ceiling" "rc=$RC out=$OUT"
fi

# --- exact ceiling boundary: passes (ceiling is inclusive) ------------------
build_fixture "$WORK"
printf 'scripts/hot_patrol.sh 850\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 0 ]; then
  pass "file at exactly its ceiling passes"
else
  fail "file at exactly its ceiling passes" "rc=$RC out=$OUT"
fi

# --- lowering the ceiling is allowed (ratchet tightens) ---------------------
build_fixture "$WORK"
printf 'scripts/hot_patrol.sh 100\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 1 ]; then
  pass "a lowered ceiling fails an unchanged file (ratchet tightens)"
else
  fail "a lowered ceiling fails an unchanged file (ratchet tightens)" "rc=$RC out=$OUT"
fi

# --- stale row (file gone after a split): fails -----------------------------
build_fixture "$WORK"
printf 'scripts/retired_by_split.sh 900\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "manifest row names a missing file"; then
  pass "row naming a missing file fails (repoint rows in the split PR)"
else
  fail "row naming a missing file fails (repoint rows in the split PR)" "rc=$RC out=$OUT"
fi

# --- malformed row: fails ----------------------------------------------------
build_fixture "$WORK"
printf 'scripts/hot_patrol.sh nine-hundred\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "ceiling is not a positive integer"; then
  pass "non-numeric ceiling fails"
else
  fail "non-numeric ceiling fails" "rc=$RC out=$OUT"
fi

# --- strict: unlisted file over the default ceiling fails ------------------
build_fixture "$WORK"
printf 'scripts/__tests__/mild.test.sh 500\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt" --strict
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "hot_patrol.sh exceeds the 800-line default ceiling but has no manifest row"; then
  pass "strict mode fails an unlisted file over the default ceiling"
else
  fail "strict mode fails an unlisted file over the default ceiling" "rc=$RC out=$OUT"
fi

# --- strict: unwatching by row deletion cannot pass -------------------------
build_fixture "$WORK"
printf 'scripts/__tests__/mild.test.sh 500\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt" --strict
if [ "$RC" -eq 1 ]; then
  pass "deleting a hot file's row cannot un-watch it (strict arm)"
else
  fail "deleting a hot file's row cannot un-watch it (strict arm)" "rc=$RC out=$OUT"
fi

# --- strict: fully-listed fixture passes ------------------------------------
build_fixture "$WORK"
cat > "$WORK/manifest.txt" <<'M'
scripts/hot_patrol.sh 900
scripts/__tests__/mild.test.sh 500
runbooks/ops/guide.md 400
M
run_sut "$WORK" "$WORK/manifest.txt" --strict
if [ "$RC" -eq 0 ]; then
  pass "strict mode passes when every hot file is listed"
else
  fail "strict mode passes when every hot file is listed" "rc=$RC out=$OUT"
fi

# --- usage errors: exit 2 ----------------------------------------------------
run_sut "$WORK" "$WORK/no-such-manifest.txt"
if [ "$RC" -eq 2 ]; then
  pass "missing manifest exits 2 (usage)"
else
  fail "missing manifest exits 2 (usage)" "rc=$RC out=$OUT"
fi

# --- red-first proof on the real tree: the gate catches today's hot trio -----
REAL_MANIFEST="${SCRIPT_DIR}/../.github/file-size-ratchet.txt"
REAL_ROOT="${SCRIPT_DIR}/.."
if [ -f "$REAL_MANIFEST" ]; then
  # The real manifest passes on the real tree.
  run_sut "$REAL_ROOT" "$REAL_MANIFEST" --strict
  if [ "$RC" -eq 0 ]; then
    pass "real manifest green on the real tree (strict)"
  else
    fail "real manifest green on the real tree (strict)" "rc=$RC out=$OUT"
  fi
  # And it is red the moment any watched file grows by one line past
  # its ceiling: verify against a copy of the manifest with one row
  # tightened by the file's current size delta (simulated growth).
  cp "$REAL_MANIFEST" "$WORK/tightened.txt"
  # scripts/__tests__/mild.test.sh row is not in the real manifest;
  # tighten the first real row by 1 below its current size.
  first_path="$(grep -vE '^($|#)' "$REAL_MANIFEST" | head -1 | awk '{print $1}')"
  first_size=$(wc -l < "$REAL_ROOT/$first_path")
  sed "s|^${first_path} [0-9]*$|${first_path} $((first_size - 1))|" "$WORK/tightened.txt" > "$WORK/tightened2.txt"
  run_sut "$REAL_ROOT" "$WORK/tightened2.txt"
  if [ "$RC" -eq 1 ]; then
    pass "tightened-by-one manifest fails the unchanged tree (growth trips the gate)"
  else
    fail "tightened-by-one manifest fails the unchanged tree (growth trips the gate)" "rc=$RC out=$OUT"
  fi
else
  fail "real manifest exists at .github/file-size-ratchet.txt" "not found"
fi

echo ""
echo "──────────────────────────────────────────"
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✅ ${TESTS_PASSED}/${TESTS_RUN} checks passed"
  exit 0
else
  echo "❌ ${TESTS_FAILED}/${TESTS_RUN} checks failed"
  exit 1
fi
