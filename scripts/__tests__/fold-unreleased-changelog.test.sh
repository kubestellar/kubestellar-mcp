#!/bin/bash
# scripts/__tests__/fold-unreleased-changelog.test.sh
#
# Behavior suite for scripts/fold-unreleased-changelog.sh, the tested
# half of the daily [Unreleased] fold (issue #1676, the standing
# mechanism for the re-arming treadmill #1632/#1647/#1665/#1675
# recorded: between a promotion and its tag, every merged PR with an
# operator-visible change re-arms the release pre-flight gate and the
# one-shot response was a re-promotion PR per arming - four in two
# days). The workflow half (the scheduled run that publishes the fold
# through a PR) is out of reach for the lane that landed this script;
# this suite pins the fold's own contract so the workflow half is a
# thin, mechanical wrapper when it lands.
#
# Guards (every case runs against a synthetic repository the suite
# builds in a sandbox - git init + commits + tags - never the outer
# tree; the fold's tag probe reads the local ref store, so a synthetic
# repo fully determines the staged-section resolution):
#   1. usage: an unknown flag exits 2 with the usage line.
#   2. a missing CHANGELOG.md exits 2.
#   3. a missing [Unreleased] heading exits 2, refusing to fold.
#   4. a bullet with no ### <Category> heading under [Unreleased]
#      exits 2, refusing to guess a destination.
#   5. an unparsable version heading exits 2.
#   6. the fold: three bullets under [Unreleased] (one Changed, one
#      Added, one Fixed) move into the staged section's MATCHING
#      category blocks, each appended after the block's last bullet;
#      [Unreleased] keeps its subheadings and loses its bullets; the
#      exit is 0 and the record reads folded with the counts.
#   7. the record: UNRELEASED_FOLD_SUMMARY is the LAST stdout line
#      (the #1618 lesson, applied to this mode: the workflow's caller
#      captures line-oriented records; the fold's classification
#      output must never follow the record) and carries the stable
#      key order (status, unreleased_bullets, staged_section,
#      folded_bullets).
#   8. a clean window (zero bullets, staged section present) exits 0,
#      writes NOTHING, and reads status "clean".
#   9. idempotence: folding a folded tree changes nothing and reads
#      "clean" (the re-run safety the console fold's assembler
#      carries).
#  10. a created category: a bullet whose category exists under
#      [Unreleased] but not in the staged section creates the block
#      after the section's last category, with the section's own
#      heading shape.
#  11. the no-staged-section no-op: when every version heading's tag
#      exists (the post-tag window), bullets STAY under [Unreleased]
#      (the next promotion creates the section; the fold never does),
#      exit 0, status "no_staged_section".
#  12. --dry-run prints the record and the would-be fold WITHOUT
#      writing the file.
#  13. --check exits 1 on a pending fold WITHOUT writing, and exits
#      0 on a clean window.
#  14. the gate agreement: after the fold,
#      scripts/check-release-changelog.sh exits 0 on the synthetic
#      tree (the fold's whole purpose - the re-arming state the gate
#      reds on is resolved by the fold; checked with the real
#      checker copied into the synthetic tree).
#  15. bullet multiset preservation: the fold moves bullets, it never
#      drops, duplicates, or rewrites one (sorted bullet multiset
#      identical before and after).
#  16. a staged section with no category blocks exits 2, refusing to
#      invent the section's structure.
#  17. the $GITHUB_STEP_SUMMARY table is appended when the variable
#      is set and not touched when it is unset (the same shape the
#      patrol-summary mode carries).
#  19. the created-category collision: a category the section lacks
#      resolves its insertion to the section's tail line, which is
#      also where the section's LAST category inserts after its last
#      bullet - the section-present category's folded bullets must
#      land under their own heading, with the created block emitted
#      after them (never first, which would strand the existing
#      category's bullets under the created heading: found in review,
#      multiset and gate checks both stay green on the misfiled
#      shape, so only placement assertions catch it).
#  20. a wrapped bullet (a continuation line under [Unreleased] that
#      is neither a heading nor a "- " line) refuses to fold, exit 2,
#      file untouched: both the collection and the emit walk's drop
#      arm match "- " lines only, so folding would move the bullet
#      and strand its continuation under [Unreleased] where the
#      pre-flight gate's class-1 check (it counts "- " lines) cannot
#      see it.
#
# Uses a synthetic repository (git init + tags) so no Go toolchain and
# no network are required, and the outer repository's own changelog
# state can never leak into a case.

set -uo pipefail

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
SCRIPT="$ROOT/scripts/fold-unreleased-changelog.sh"
CHECKER="$ROOT/scripts/check-release-changelog.sh"

if [ ! -x "$SCRIPT" ]; then
  echo "fold-unreleased-changelog.test.sh: script not found or not executable: $SCRIPT" >&2
  exit 2
fi
# Case 14 needs the pre-flight checker beside the fold script (the
# same tree every CI run and this repository's checkout carries). A
# checkout holding only the fold script still gets cases 1-13 and
# 15-17; case 14 reads the absence loudly, never as a pass.
CHECKER_PRESENT=1
if [ ! -x "$CHECKER" ]; then
  CHECKER_PRESENT=0
  echo "fold-unreleased-changelog.test.sh: check-release-changelog.sh not found at $CHECKER - case 14 (gate agreement) will be skipped loudly" >&2
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# make_repo <dir> <changelog-content> [tags...]
# Builds a synthetic repository: the script under test and the
# pre-flight checker are copied to the same relative paths (both
# resolve the repo root from their own BASH_SOURCE), the changelog is
# committed, and each tag argument is created (the staged-section
# resolution reads the local ref store).
make_repo() {
  local dir="$1" content="$2"; shift 2
  rm -rf "$dir"
  mkdir -p "$dir/scripts/__tests__"
  cp "$SCRIPT" "$dir/scripts/fold-unreleased-changelog.sh"
  chmod +x "$dir/scripts/fold-unreleased-changelog.sh"
  if [ "$CHECKER_PRESENT" -eq 1 ]; then
    cp "$CHECKER" "$dir/scripts/check-release-changelog.sh"
    chmod +x "$dir/scripts/check-release-changelog.sh"
  fi
  printf '%s\n' "$content" > "$dir/CHANGELOG.md"
  git -C "$dir" init -q
  git -C "$dir" config user.email suite@example.invalid
  git -C "$dir" config user.name suite
  git -C "$dir" add -A
  git -C "$dir" commit -qm init
  local t
  for t in "$@"; do
    git -C "$dir" tag "$t"
  done
}

# run_fold <dir> [args...] -> sets OUT and RC
run_fold() {
  local dir="$1"; shift
  OUT="$(cd "$dir" && bash "$dir/scripts/fold-unreleased-changelog.sh" "$@" 2>&1)"
  RC=$?
}

# --- case 1: usage error ------------------------------------------------------
OUT="$(bash "$SCRIPT" --bogus 2>&1)"
RC=$?
if [ "$RC" -eq 2 ] && grep -q '^Usage:' <<< "$OUT"; then
  pass "case 1: unknown flag exits 2 with the usage line"
else
  fail "case 1: unknown flag" "expected exit 2 + usage, got $RC: $OUT"
fi

# --- case 2: missing CHANGELOG.md --------------------------------------------
d="$work_dir/nochangelog"; rm -rf "$d"; mkdir -p "$d/scripts"
cp "$SCRIPT" "$d/scripts/fold-unreleased-changelog.sh"
OUT="$(cd "$d" && bash "$d/scripts/fold-unreleased-changelog.sh" 2>&1)"
RC=$?
if [ "$RC" -eq 2 ] && grep -q 'CHANGELOG.md not found' <<< "$OUT"; then
  pass "case 2: missing CHANGELOG.md exits 2"
else
  fail "case 2: missing changelog" "expected exit 2, got $RC: $OUT"
fi

# --- case 3: no [Unreleased] heading -----------------------------------------
make_repo "$work_dir/nounrel" '## [v0.9.28] - 2026-12-20

### Fixed
- Released bullet.'
run_fold "$work_dir/nounrel"
if [ "$RC" -eq 2 ] && grep -q "no '## \[Unreleased\]' heading" <<< "$OUT"; then
  pass "case 3: a missing [Unreleased] heading refuses to fold (exit 2)"
else
  fail "case 3: missing heading" "expected exit 2 + refusal, got $RC: $OUT"
fi

# --- case 4: uncategorized bullet --------------------------------------------
make_repo "$work_dir/naked" '## [Unreleased]

- A bullet with no category above it.

## [v0.9.28] - 2026-12-20

### Fixed
- Released bullet.'
run_fold "$work_dir/naked"
if [ "$RC" -eq 2 ] && grep -q 'no .### <Category>. heading' <<< "$OUT"; then
  pass "case 4: an uncategorized bullet refuses to fold (exit 2, no guessed destination)"
else
  fail "case 4: uncategorized bullet" "expected exit 2 + refusal naming the bullet, got $RC: $OUT"
fi

# --- case 5: unparsable version heading --------------------------------------
make_repo "$work_dir/badhead" '## [Unreleased]

### Fixed
- Foldable bullet.

## [vX.Y.Z] - 2026-12-20

### Fixed
- Released bullet.'
run_fold "$work_dir/badhead"
if [ "$RC" -eq 2 ] && grep -q 'unparsable version heading' <<< "$OUT"; then
  pass "case 5: an unparsable version heading refuses to fold (exit 2)"
else
  fail "case 5: unparsable heading" "expected exit 2 + refusal, got $RC: $OUT"
fi

# --- case 6+7+15: the fold, its record, and multiset preservation -------------
FOLD_INPUT='## [Unreleased]

### Changed
- Changed bullet one.

### Added
- Added bullet one.

### Fixed
- Fixed bullet one.

## [v0.9.28] - 2026-12-20

### Fixed
- Old fixed bullet one.

### Changed
- Old changed bullet one.

### Security
- Old security bullet one.

## [v0.9.27] - 2026-12-13

### Added
- Released entry.'
make_repo "$work_dir/fold" "$FOLD_INPUT" v0.9.27
BEFORE_MULTISTSET="$(grep '^- ' "$work_dir/fold/CHANGELOG.md" | sort)"
run_fold "$work_dir/fold"
if [ "$RC" -eq 0 ]; then
  pass "case 6: a three-bullet fold exits 0"
else
  fail "case 6: the fold" "expected exit 0, got $RC: $OUT"
fi

AFTER="$work_dir/fold/CHANGELOG.md"
# [Unreleased] keeps its subheadings, loses its bullets
if [ "$(awk '/^## \[Unreleased\]/{f=1;next} /^## \[/{f=0} f && /^- /' "$AFTER" | wc -l)" -eq 0 ] \
  && [ "$(awk '/^## \[Unreleased\]/{f=1;next} /^## \[/{f=0} f && /^### /' "$AFTER" | wc -l)" -eq 3 ]; then
  pass "case 6b: [Unreleased] keeps its subheadings and loses every bullet"
else
  fail "case 6b: [Unreleased] shape" "expected 0 bullets and 3 subheadings under [Unreleased]"
fi

# each bullet lands in the matching category, after the block's last bullet
CHANGED_BLOCK="$(awk '/^## \[v0.9.28\]/{f=1;next} /^## \[v0.9.27\]/{f=0} f' "$AFTER" | awk '/^### Changed/{f=1;next} /^### /{f=0} f')"
if grep -qF 'Old changed bullet one.' <<< "$CHANGED_BLOCK" \
  && grep -qF 'Changed bullet one.' <<< "$CHANGED_BLOCK" \
  && [ "$(grep -c '^- ' <<< "$CHANGED_BLOCK")" -eq 2 ]; then
  pass "case 6c: the Changed bullet joins the staged section's Changed block"
else
  fail "case 6c: Changed placement" "block content: $CHANGED_BLOCK"
fi
FIXED_BLOCK="$(awk '/^## \[v0.9.28\]/{f=1;next} /^## \[v0.9.27\]/{f=0} f' "$AFTER" | awk '/^### Fixed/{f=1;next} /^### /{f=0} f')"
if grep -qF 'Old fixed bullet one.' <<< "$FIXED_BLOCK" \
  && grep -qF 'Fixed bullet one.' <<< "$FIXED_BLOCK"; then
  pass "case 6d: the Fixed bullet joins the staged section's Fixed block"
else
  fail "case 6d: Fixed placement" "block content: $FIXED_BLOCK"
fi
ADDED_BLOCK="$(awk '/^## \[v0.9.28\]/{f=1;next} /^## \[v0.9.27\]/{f=0} f' "$AFTER" | awk '/^### Added/{f=1;next} /^### /{f=0} f')"
if grep -qF 'Added bullet one.' <<< "$ADDED_BLOCK" && [ "$(grep -c '^- ' <<< "$ADDED_BLOCK")" -eq 1 ]; then
  pass "case 6e: the Added bullet joins the staged section's Added block"
else
  fail "case 6e: Added placement" "block content: $ADDED_BLOCK"
fi

# the record: last stdout line, stable key order
LAST_LINE="$(tail -n 1 <<< "$OUT")"
if grep -q '^UNRELEASED_FOLD_SUMMARY: {"status":"folded","unreleased_bullets":3,"staged_section":"v0.9.28","folded_bullets":3}$' <<< "$LAST_LINE"; then
  pass "case 7: the fold record is the last stdout line with the stable key order"
else
  fail "case 7: the record" "last line: $LAST_LINE"
fi

# multiset preservation
if [ "$BEFORE_MULTISTSET" = "$(grep '^- ' "$AFTER" | sort)" ]; then
  pass "case 15: the bullet multiset is preserved (nothing dropped, duplicated, or rewritten)"
else
  fail "case 15: multiset drift" "sorted bullets differ before vs after"
fi

# --- case 8: clean window ------------------------------------------------------
make_repo "$work_dir/clean" '## [Unreleased]

### Fixed

## [v0.9.28] - 2026-12-20

### Fixed
- Released bullet.'
run_fold "$work_dir/clean"
if [ "$RC" -eq 0 ] && grep -q '"status":"clean"' <<< "$OUT" && git -C "$work_dir/clean" diff --quiet; then
  pass "case 8: a clean window exits 0, writes nothing, reads clean"
else
  fail "case 8: clean window" "exit $RC, output: $OUT, dirty: $(git -C "$work_dir/clean" status --short)"
fi

# --- case 9: idempotence ------------------------------------------------------
# The second run must leave the file byte-identical (a content hash,
# not git diff: the first fold's write is the uncommitted state the
# second run starts from, and the comparison is the file against
# itself, before vs after).
FOLD_HASH_BEFORE="$(md5sum "$work_dir/fold/CHANGELOG.md" | cut -d' ' -f1)"
run_fold "$work_dir/fold"
FOLD_HASH_AFTER="$(md5sum "$work_dir/fold/CHANGELOG.md" | cut -d' ' -f1)"
if [ "$RC" -eq 0 ] && grep -q '"status":"clean"' <<< "$OUT" && [ "$FOLD_HASH_BEFORE" = "$FOLD_HASH_AFTER" ]; then
  pass "case 9: a re-run on a folded tree reads clean and leaves the file byte-identical (idempotent)"
else
  fail "case 9: idempotence" "exit $RC, hash $FOLD_HASH_BEFORE -> $FOLD_HASH_AFTER, output: $OUT"
fi

# --- case 10: created category ------------------------------------------------
make_repo "$work_dir/created" '## [Unreleased]

### Security
- New security bullet.

## [v0.9.28] - 2026-12-20

### Fixed
- Old fixed bullet one.

## [v0.9.27] - 2026-12-13

### Added
- Released entry.'
run_fold "$work_dir/created"
SECTION="$(awk '/^## \[v0.9.28\]/{f=1;next} /^## \[v0.9.27\]/{f=0} f' "$work_dir/created/CHANGELOG.md")"
if [ "$RC" -eq 0 ] && grep -qF '### Security' <<< "$SECTION" && grep -qF 'New security bullet.' <<< "$SECTION" \
  && [ "$(grep -c '^### ' <<< "$SECTION")" -eq 2 ]; then
  pass "case 10: a category absent from the staged section is created there with its bullets"
else
  fail "case 10: created category" "exit $RC, section: $SECTION"
fi

# --- case 11: no staged section ------------------------------------------------
make_repo "$work_dir/posttag" '## [Unreleased]

### Fixed
- Post-tag bullet.

## [v0.9.28] - 2026-12-20

### Fixed
- Released bullet.' v0.9.28
run_fold "$work_dir/posttag"
if [ "$RC" -eq 0 ] && grep -q '"status":"no_staged_section"' <<< "$OUT" \
  && grep -qF 'Post-tag bullet.' "$work_dir/posttag/CHANGELOG.md" \
  && git -C "$work_dir/posttag" diff --quiet; then
  pass "case 11: with every tag present the bullets stay under [Unreleased] (the fold never creates a section)"
else
  fail "case 11: no staged section" "exit $RC, output: $OUT, dirty: $(git -C "$work_dir/posttag" status --short)"
fi

# --- case 12: dry run ----------------------------------------------------------
make_repo "$work_dir/dryrun" "$FOLD_INPUT" v0.9.27
run_fold "$work_dir/dryrun" --dry-run
if [ "$RC" -eq 0 ] && grep -q '"status":"folded_dry_run"' <<< "$OUT" \
  && grep -qF 'Changed bullet one.' <<< "$OUT" \
  && git -C "$work_dir/dryrun" diff --quiet; then
  pass "case 12: --dry-run prints the record and the would-be fold without writing"
else
  fail "case 12: dry run" "exit $RC, dirty: $(git -C "$work_dir/dryrun" status --short)"
fi

# --- case 13: check mode -------------------------------------------------------
make_repo "$work_dir/check" "$FOLD_INPUT" v0.9.27
run_fold "$work_dir/check" --check
if [ "$RC" -eq 1 ] && grep -q '"status":"pending"' <<< "$OUT" && git -C "$work_dir/check" diff --quiet; then
  pass "case 13: --check exits 1 on a pending fold without writing"
else
  fail "case 13: check pending" "exit $RC, dirty: $(git -C "$work_dir/check" status --short)"
fi
run_fold "$work_dir/fold" --check
if [ "$RC" -eq 0 ] && grep -q '"status":"clean"' <<< "$OUT"; then
  pass "case 13b: --check exits 0 on a clean window"
else
  fail "case 13b: check clean" "exit $RC, output: $OUT"
fi

# --- case 14: gate agreement ----------------------------------------------------
if [ "$CHECKER_PRESENT" -eq 1 ]; then
  make_repo "$work_dir/gate" "$FOLD_INPUT" v0.9.27
  GATE_BEFORE="$(cd "$work_dir/gate" && TAG=v0.9.28 bash "$work_dir/gate/scripts/check-release-changelog.sh" 2>&1; echo "rc=$?")"
  run_fold "$work_dir/gate"
  GATE_AFTER="$(cd "$work_dir/gate" && TAG=v0.9.28 bash "$work_dir/gate/scripts/check-release-changelog.sh" 2>&1; echo "rc=$?")"
  if grep -q 'rc=1' <<< "$GATE_BEFORE" && grep -q 'rc=0' <<< "$GATE_AFTER"; then
    pass "case 14: the pre-flight gate reds before the fold and greens after it (the fold's purpose)"
  else
    fail "case 14: gate agreement" "before: $GATE_BEFORE / after: $GATE_AFTER"
  fi
else
  echo "  - case 14: SKIPPED loudly - no check-release-changelog.sh beside the fold script in this checkout" >&2
fi

# --- case 16: staged section with no categories ---------------------------------
make_repo "$work_dir/nokey" '## [Unreleased]

### Fixed
- Foldable bullet.

## [v0.9.29] - 2026-12-27

## [v0.9.27] - 2026-12-13

### Fixed
- Released bullet.'
run_fold "$work_dir/nokey"
if [ "$RC" -eq 2 ] && grep -q "carries no '### <Category>' block" <<< "$OUT"; then
  pass "case 16: a staged section with no category blocks refuses to fold (exit 2)"
else
  fail "case 16: no categories" "expected exit 2 + refusal, got $RC: $OUT"
fi

# --- case 18: a repeated category heading under [Unreleased] -------------------
# The script's own first live run exposed this: [Unreleased] carried
# two "### Added" headings, and a collector that records the category
# twice emits its bullets at two insertion points - the fold
# duplicating content. Two identical headings are one logical section
# (markdown's own reading); the bullets accumulate into one bucket and
# emit once.
make_repo "$work_dir/duphead" '## [Unreleased]

### Added
- First added bullet.

### Fixed
- A fixed bullet.

### Added
- Second added bullet.

## [v0.9.28] - 2026-12-20

### Added
- Old added bullet.

## [v0.9.27] - 2026-12-13

### Fixed
- Released bullet.'
run_fold "$work_dir/duphead"
ADDED_BLOCK="$(awk '/^## \[v0.9.28\]/{f=1;next} /^## \[v0.9.27\]/{f=0} f' "$work_dir/duphead/CHANGELOG.md" | awk '/^### Added/{f=1;next} /^### /{f=0} f')"
DUP_COUNT="$(grep -c '^- ' <<< "$ADDED_BLOCK")"
UNIQ_COUNT="$(grep '^- ' <<< "$ADDED_BLOCK" | sort -u | wc -l)"
if [ "$RC" -eq 0 ] && [ "$DUP_COUNT" -eq 3 ] && [ "$UNIQ_COUNT" -eq 3 ] \
  && grep -qF 'First added bullet.' <<< "$ADDED_BLOCK" \
  && grep -qF 'Second added bullet.' <<< "$ADDED_BLOCK"; then
  pass "case 18: a repeated category heading under [Unreleased] accumulates into one bucket (no duplicated bullets)"
else
  fail "case 18: repeated heading" "exit $RC, block ($DUP_COUNT lines, $UNIQ_COUNT unique): $ADDED_BLOCK"
fi

# --- case 17: GITHUB_STEP_SUMMARY -----------------------------------------------
make_repo "$work_dir/stepsum" "$FOLD_INPUT" v0.9.27
SUMMARY_FILE="$work_dir/stepsum/summary.md"
OUT="$(cd "$work_dir/stepsum" && GITHUB_STEP_SUMMARY="$SUMMARY_FILE" bash "$work_dir/stepsum/scripts/fold-unreleased-changelog.sh" 2>&1)"
RC=$?
if [ "$RC" -eq 0 ] && grep -q '^### Unreleased fold$' "$SUMMARY_FILE" \
  && grep -q '^| folded | 3 | v0.9.28 | 3 |$' "$SUMMARY_FILE"; then
  pass "case 17: the GITHUB_STEP_SUMMARY table is appended when the variable is set"
else
  fail "case 17: step summary" "exit $RC, summary: $(cat "$SUMMARY_FILE" 2>/dev/null)"
fi
make_repo "$work_dir/stepsum2" "$FOLD_INPUT" v0.9.27
SUMMARY_FILE2="$work_dir/stepsum2/summary.md"
OUT="$(cd "$work_dir/stepsum2" && bash "$work_dir/stepsum2/scripts/fold-unreleased-changelog.sh" 2>&1)"
if [ ! -e "$SUMMARY_FILE2" ]; then
  pass "case 17b: no GITHUB_STEP_SUMMARY file is touched when the variable is unset"
else
  fail "case 17b: stray summary file" "a summary file appeared without the variable set"
fi

# --- case 19: the created-category tail collision --------------------------------
# [Unreleased] carries Added then Fixed (CATEGORY_ORDER order); the
# staged section carries only Fixed, whose last bullet sits on the
# section's tail line - the exact line the created Added block also
# inserts at. The pre-fix walk fired the created ### Added heading
# first (CATEGORY_ORDER order), and the Fixed bullet landed under it.
make_repo "$work_dir/collide" '## [Unreleased]

### Added
- Unreleased added bullet.

### Fixed
- Unreleased fixed bullet.

## [v0.9.28] - 2026-12-20

### Fixed
- Old fixed bullet.

## [v0.9.27] - 2026-12-13

### Added
- Released entry.'
run_fold "$work_dir/collide"
COLLIDE_SECTION="$(awk '/^## \[v0.9.28\]/{f=1;next} /^## \[v0.9.27\]/{f=0} f' "$work_dir/collide/CHANGELOG.md")"
COLLIDE_FIXED_BLOCK="$(awk '/^### Fixed/{f=1;next} /^### /{f=0} f' <<< "$COLLIDE_SECTION")"
COLLIDE_ADDED_BLOCK="$(awk '/^### Added/{f=1;next} /^### /{f=0} f' <<< "$COLLIDE_SECTION")"
# The existing category's bullets land under their own heading, and
# the created block follows them (never precedes).
if [ "$RC" -eq 0 ] \
  && grep -qF 'Old fixed bullet.' <<< "$COLLIDE_FIXED_BLOCK" \
  && grep -qF 'Unreleased fixed bullet.' <<< "$COLLIDE_FIXED_BLOCK" \
  && [ "$(grep -c '^- ' <<< "$COLLIDE_FIXED_BLOCK")" -eq 2 ] \
  && grep -qF 'Unreleased added bullet.' <<< "$COLLIDE_ADDED_BLOCK" \
  && [ "$(grep -c '^- ' <<< "$COLLIDE_ADDED_BLOCK")" -eq 1 ]; then
  pass "case 19: a created category emitted at the tail never takes the tail category's folded bullets with it"
else
  fail "case 19: created-category tail collision" "exit $RC, section: $COLLIDE_SECTION"
fi
# The created block closes the section (heading order: Fixed then Added).
if grep -q '^### Fixed$' <<< "$COLLIDE_SECTION" && grep -q '^### Added$' <<< "$COLLIDE_SECTION" \
  && [ "$(grep -n '^### ' <<< "$COLLIDE_SECTION" | head -1 | cut -d: -f1)" -lt "$(grep -n '^### Added$' <<< "$COLLIDE_SECTION" | cut -d: -f1)" ]; then
  pass "case 19b: the created block is emitted after the section's existing categories"
else
  fail "case 19b: created block placement" "section: $COLLIDE_SECTION"
fi

# --- case 20: a wrapped bullet refuses -------------------------------------------
# The continuation line is neither a "### " heading nor a "- " bullet;
# both the collection and the emit walk's drop arm match "- " lines
# only, so a fold would strand it under [Unreleased] where the
# pre-flight gate's class-1 check cannot see it. Refuse instead.
make_repo "$work_dir/wrapped" '## [Unreleased]

### Fixed
- A bullet whose text wraps
  onto a second line.

## [v0.9.28] - 2026-12-20

### Fixed
- Old fixed bullet.'
run_fold "$work_dir/wrapped"
if [ "$RC" -eq 2 ] && grep -q "neither a '### <Category>' heading nor a '- ' bullet" <<< "$OUT" \
  && git -C "$work_dir/wrapped" diff --quiet; then
  pass "case 20: a wrapped bullet under [Unreleased] refuses to fold (exit 2, nothing written)"
else
  fail "case 20: wrapped bullet" "exit $RC, output: $OUT, dirty: $(git -C "$work_dir/wrapped" status --short)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN fold checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN fold checks passed"
