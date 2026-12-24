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
# 800-line default ceiling, one in-range suite, a runbook, and one
# hot module under a scripts/lib sub-directory (the #1796 patrol
# split's shape: the mode families live in scripts/lib/).
build_fixture() {
  local d="$1"
  mkdir -p "$d/scripts/__tests__" "$d/scripts/lib/patrol-modes" "$d/runbooks/ops"
  seq 1 850 > "$d/scripts/hot_patrol.sh"
  seq 1 400 > "$d/scripts/__tests__/mild.test.sh"
  seq 1 300 > "$d/runbooks/ops/guide.md"
  seq 1 810 > "$d/scripts/lib/patrol-modes/hot_module.sh"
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
if [ "$RC" -eq 0 ] && grep -q "OK (2 row" <<< "$OUT"; then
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
if [ "$RC" -eq 1 ] && grep -q "hot_patrol.sh is 850 lines, over its 849-line ceiling" <<< "$OUT"; then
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
if [ "$RC" -eq 1 ] && grep -q "manifest row names a missing file" <<< "$OUT"; then
  pass "row naming a missing file fails (repoint rows in the split PR)"
else
  fail "row naming a missing file fails (repoint rows in the split PR)" "rc=$RC out=$OUT"
fi

# --- malformed row: fails ----------------------------------------------------
build_fixture "$WORK"
printf 'scripts/hot_patrol.sh nine-hundred\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt"
if [ "$RC" -eq 1 ] && grep -q "ceiling is not a positive integer" <<< "$OUT"; then
  pass "non-numeric ceiling fails"
else
  fail "non-numeric ceiling fails" "rc=$RC out=$OUT"
fi

# --- strict: unlisted file over the default ceiling fails ------------------
build_fixture "$WORK"
printf 'scripts/__tests__/mild.test.sh 500\n' > "$WORK/manifest.txt"
run_sut "$WORK" "$WORK/manifest.txt" --strict
if [ "$RC" -eq 1 ] && grep -q "hot_patrol.sh exceeds the 800-line default ceiling but has no manifest row" <<< "$OUT"; then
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
scripts/lib/patrol-modes/hot_module.sh 850
runbooks/ops/guide.md 400
M
run_sut "$WORK" "$WORK/manifest.txt" --strict
if [ "$RC" -eq 0 ]; then
  pass "strict mode passes when every hot file is listed"
else
  fail "strict mode passes when every hot file is listed" "rc=$RC out=$OUT"
fi

# --- strict: a hot file under scripts/lib cannot hide from the walk ----------
# The #1796 patrol split's shape: a monolith's bulk moved into
# scripts/lib/<family>/ modules. Before the lib arm, a 900-line file
# planted there passed strict green with every top-level row listed -
# the directory-shaped equivalent of deleting a manifest row. The walk
# must reach it at any depth under scripts/lib.
build_fixture "$WORK"
cat > "$WORK/manifest.txt" <<'M'
scripts/hot_patrol.sh 900
scripts/__tests__/mild.test.sh 500
runbooks/ops/guide.md 400
M
run_sut "$WORK" "$WORK/manifest.txt" --strict
if [ "$RC" -eq 1 ] && grep -q "scripts/lib/patrol-modes/hot_module.sh exceeds the 800-line default ceiling but has no manifest row" <<< "$OUT"; then
  pass "strict mode fails an unlisted hot module under scripts/lib (split-bulk cannot hide)"
else
  fail "strict mode fails an unlisted hot module under scripts/lib (split-bulk cannot hide)" "rc=$RC out=$OUT"
fi


# --- documented form <manifest> --strict, no explicit root (issue #1808) ----
# The usage line documents `check-file-size-ratchet.sh <manifest>
# [repo-root] [--strict]`, so the flag with the optional root omitted
# must behave exactly like the three-argument form. The original
# positional parser bound REPO_ROOT to the literal `--strict` in that
# form (every row failed as a missing file) and left STRICT false (the
# un-watch-by-row-deletion arm silently skipped) - both pinned here,
# red-first: on the pre-#1808 parser the clean-fixture case below
# fails all three rows and the evasion case exits 0.
#
# With no explicit root the checker resolves its own repo (the
# script's dirname/..), so each case copies the SUT into the fixture
# tree (fixture scripts/check-file-size-ratchet.sh) and invokes it
# from the fixture root with a bare relative manifest - the exact
# shape the usage line documents, with the fixture standing in for
# the repository the checker ships in.
build_fixture "$WORK"
mkdir -p "$WORK/scripts"
cp "$SUT" "$WORK/scripts/check-file-size-ratchet.sh"
cat > "$WORK/manifest.txt" <<'M'
scripts/hot_patrol.sh 900
scripts/__tests__/mild.test.sh 500
scripts/lib/patrol-modes/hot_module.sh 850
runbooks/ops/guide.md 400
M
OUT="$(cd "$WORK" && bash scripts/check-file-size-ratchet.sh manifest.txt --strict 2>&1)" && RC=0 || RC=$?
if [ "$RC" -eq 0 ] && ! grep -q "missing file" <<< "$OUT"; then
  pass "documented form (manifest --strict, no root) resolves the root and stays green on a clean fixture"
else
  fail "documented form (manifest --strict, no root) resolves the root and stays green on a clean fixture" "rc=$RC out=$OUT"
fi

# The strict arm must actually RUN in that form: a hot file with its
# row deleted (the un-watch evasion the strict mode exists to catch)
# fails even without an explicit root. The fixture's manifest omits
# hot_patrol.sh on purpose here.
build_fixture "$WORK"
mkdir -p "$WORK/scripts"
cp "$SUT" "$WORK/scripts/check-file-size-ratchet.sh"
printf 'scripts/__tests__/mild.test.sh 500\n' > "$WORK/manifest.txt"
OUT="$(cd "$WORK" && bash scripts/check-file-size-ratchet.sh manifest.txt --strict 2>&1)" && RC=0 || RC=$?
if [ "$RC" -eq 1 ] && grep -q "hot_patrol.sh exceeds the 800-line default ceiling but has no manifest row" <<< "$OUT"; then
  pass "documented form (manifest --strict, no root) still runs the strict un-watch arm"
else
  fail "documented form (manifest --strict, no root) still runs the strict un-watch arm" "rc=$RC out=$OUT"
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
