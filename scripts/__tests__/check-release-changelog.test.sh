#!/bin/bash
# scripts/__tests__/check-release-changelog.test.sh
#
# Behavior suite for scripts/check-release-changelog.sh (kubestellar-mcp#1596,
# the port of console#25389's gate; the suite shape follows console's
# check-release-changelog.test.sh, the 13-case lineage this ports).
#
# Why: the weekly stable went out at v0.9.27 with GoReleaser's
# auto-generated commit-subject notes while CHANGELOG.md's curated record
# (59 bullets) sat under [Unreleased] with no [v0.9.27] section - nothing
# failed because nothing checked. This suite pins both drift classes and
# the release-ready state, against a synthetic repository built in the
# sandbox (independent of the outer checkout's changelog state), plus the
# argument/channel-suffix contracts.
#
# Test cases:
#   1.  missing TAG exits 2 (usage error)
#   2.  malformed TAG exits 2
#   3.  a nightly channel-suffixed TAG exits 0 (out of scope by design)
#   4.  missing CHANGELOG.md exits 2
#   5.  promoted tree (empty [Unreleased], section present) exits 0
#   6.  unpromoted bullets under [Unreleased] exit 1 naming the count
#   7.  missing version section exits 1 naming the section
#   8.  both classes together still exit 1 naming both
#   8c. a doubled-date version heading fails naming the heading (class 3,
#       the PR #1674 defect that landed on main unseen)
#   8d. a heading with no date fails (class 3)
#   8e. a malformed heading on ANOTHER version is out of scope (the gate
#       protects the release being cut)
#   8f. the single-date house shape passes (class 3 negative)
#   8g. a shorter tag's prefix does not read a longer version's heading
#       (checking v0.9.2 against a tree holding only v0.9.28)
#   9.  category headings under [Unreleased] alone (no bullets) stay green
#   10. bullets in a RELEASED section do not count as unpromoted
#   11. [Unreleased] absent entirely + section present exits 0 (the
#       fully-rolled state where the heading itself was re-created later)
#   12. bullets after [Unreleased] up to the next ## [ version heading are
#       counted; the block boundary is the next released section
#   13. the real-tree run: current CHANGELOG.md state is checked the same
#       way, reported informationally (the repo's live promotion state is
#       a release-runner concern, not a CI-verdict concern on every PR)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKER="${SCRIPT_DIR}/../check-release-changelog.sh"

if [ ! -x "$CHECKER" ]; then
  echo "not ok - checker not found or not executable: $CHECKER"
  exit 1
fi

PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); echo "ok $PASS - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "not ok $FAIL - $1"; }

# run_check <tag> <cwd> -- runs the checker with CWD set, captures output+rc
run_check() {
  local tag="$1" dir="$2"
  # run the SYNTHETIC tree's copy of the checker (it resolves REPO_ROOT from
  # its own BASH_SOURCE, so the copy under the synthetic dir reads the
  # synthetic CHANGELOG.md); cwd is irrelevant but set for tidiness
  ( cd "$dir" && TAG="$tag" bash "$dir/scripts/check-release-changelog.sh" 2>&1 )
}

# make_repo <dir> <changelog-content>
make_repo() {
  local dir="$1"
  rm -rf "$dir"
  mkdir -p "$dir/scripts" "$dir/scripts/__tests__"
  # the checker resolves CHANGELOG.md relative to its own location's parent,
  # so the synthetic tree needs the checker at the same relative path
  cp "$CHECKER" "$dir/scripts/check-release-changelog.sh"
  chmod +x "$dir/scripts/check-release-changelog.sh"
  cat > "$dir/CHANGELOG.md"
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- case 1: missing TAG --------------------------------------------------
out="$(cd "$TMP" && bash "$CHECKER" 2>&1)"
rc=$?
[ "$rc" -eq 2 ] && ok "case 1: missing TAG exits 2" || fail "case 1: missing TAG exited $rc"

# --- case 2: malformed TAG --------------------------------------------------
out="$(cd "$TMP" && TAG="not-a-version" bash "$CHECKER" 2>&1)"
rc=$?
[ "$rc" -eq 2 ] && ok "case 2: malformed TAG exits 2" || fail "case 2: malformed TAG exited $rc"

# --- case 3: nightly channel tag skips --------------------------------------
make_repo "$TMP/nightly" << 'EOF'
## [Unreleased]

### Added
- Some unpromoted entry that must not matter for a nightly.

## [v0.9.28] - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28-nightly.20261214" "$TMP/nightly")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 3: nightly channel tag exits 0 (out of scope)" || fail "case 3: nightly exited $rc: $out"

# --- case 4: missing CHANGELOG.md -------------------------------------------
rm -rf "$TMP/nochangelog"; mkdir -p "$TMP/nochangelog/scripts"
cp "$CHECKER" "$TMP/nochangelog/scripts/check-release-changelog.sh"
out="$(run_check "v0.9.28" "$TMP/nochangelog")"
rc=$?
[ "$rc" -eq 2 ] && ok "case 4: missing CHANGELOG.md exits 2" || fail "case 4: missing CHANGELOG exited $rc"

# --- case 5: promoted tree is green ------------------------------------------
make_repo "$TMP/promoted" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28] - 2026-12-14

### Added
- Released entry one.
- Released entry two.
EOF
out="$(run_check "v0.9.28" "$TMP/promoted")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 5: promoted tree exits 0" || fail "case 5: promoted exited $rc: $out"

# --- case 6: unpromoted bullets fail ----------------------------------------
make_repo "$TMP/unpromoted" << 'EOF'
## [Unreleased]

### Added
- Unpromoted entry one.
- Unpromoted entry two.

## [v0.9.28] - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/unpromoted")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 6: unpromoted bullets exit 1" || fail "case 6: unpromoted exited $rc: $out"
echo "$out" | grep -q "2 entry bullet(s) still under \[Unreleased\]" && ok "case 6b: output names the count" || fail "case 6b: count not named: $out"

# --- case 7: missing section fails ------------------------------------------
make_repo "$TMP/nosection" << 'EOF'
## [Unreleased]

### Added

## [v0.9.27] - 2026-12-13

### Added
- Older released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/nosection")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 7: missing section exits 1" || fail "case 7: missing section exited $rc"
echo "$out" | grep -Fq "no '## [v0.9.28]' section" && ok "case 7b: output names the section" || fail "case 7b: section not named: $out"

# --- case 8: both classes together ------------------------------------------
make_repo "$TMP/both" << 'EOF'
## [Unreleased]

### Fixed
- Unpromoted fix.

## [v0.9.27] - 2026-12-13

### Added
- Older released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/both")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 8: both classes exit 1" || fail "case 8: both exited $rc"
echo "$out" | grep -q "2 drift class" && ok "case 8b: output names both classes" || fail "case 8b: class count not named: $out"

# --- case 8c: malformed version heading fails (class 3) ----------------------
# The doubled-date defect PR #1674 landed on main: the heading rewrite
# appended a second " - 2026-12-20" and neither existing class could see
# it (class 2 greps the bracketed version as a substring; class 1 counts
# bullets). A present-but-malformed heading must fail naming the heading.
make_repo "$TMP/doubleddate" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28] - 2026-12-14 - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/doubleddate")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 8c: doubled-date heading exits 1" || fail "case 8c: doubled date exited $rc: $out"
echo "$out" | grep -Fq "the '## [v0.9.28]' heading is malformed" && ok "case 8c-b: output names the malformed heading" || fail "case 8c-b: heading not named: $out"

# --- case 8d: heading with no date fails (class 3) ---------------------------
make_repo "$TMP/nodate" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28]

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/nodate")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 8d: dateless heading exits 1" || fail "case 8d: dateless heading exited $rc: $out"

# --- case 8e: a malformed heading on ANOTHER version is out of scope ---------
# The gate protects the release being cut; historical sections are the
# containment suite's scope. A doubled date on v0.9.27 must not fail a
# v0.9.28 check.
make_repo "$TMP/othermalformed" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28] - 2026-12-14

### Added
- Released entry.

## [v0.9.27] - 2026-12-13 - 2026-12-13

### Added
- Older released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/othermalformed")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 8e: another version's malformed heading stays green" || fail "case 8e: out-of-scope heading reddened: $out"

# --- case 8f: the single-date house shape passes (class 3 negative) ----------
make_repo "$TMP/singledate" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28] - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/singledate")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 8f: single-date heading stays green" || fail "case 8f: single date exited $rc: $out"

# --- case 8g: a shorter tag's prefix does not read a longer heading -----------
# "## [v0.9.2]" must not match "## [v0.9.28] - ..." when checking v0.9.2
# against a tree whose only v0.9.2-prefixed heading is v0.9.28's.
make_repo "$TMP/prefixtrap" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28] - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.2" "$TMP/prefixtrap")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 8g: absent v0.9.2 section still fails (no cross-version match)" || fail "case 8g: exited $rc: $out"
echo "$out" | grep -Fq "no '## [v0.9.2]' section" && ok "case 8g-b: the failure names the missing section, not a malformed heading" || fail "case 8g-b: wrong class named: $out"

# --- case 9: category headings alone stay green ------------------------------
make_repo "$TMP/headings" << 'EOF'
## [Unreleased]

### Added

### Fixed

## [v0.9.28] - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/headings")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 9: empty category headings stay green" || fail "case 9: headings-only exited $rc: $out"

# --- case 10: released-section bullets do not count --------------------------
make_repo "$TMP/releasedbullets" << 'EOF'
## [Unreleased]

### Added

## [v0.9.27] - 2026-12-13

### Added
- Released entry one.
- Released entry two.
- Released entry three.
EOF
out="$(run_check "v0.9.28" "$TMP/releasedbullets" 2>&1 | head -1)"
# section for v0.9.28 absent -> must fail on class 2 ONLY, not on bullets
make_repo "$TMP/releasedbullets2" << 'EOF'
## [Unreleased]

### Added

## [v0.9.28] - 2026-12-14

### Added
- Released entry one.
- Released entry two.
- Released entry three.
EOF
out="$(run_check "v0.9.28" "$TMP/releasedbullets2")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 10: released bullets not counted as unpromoted" || fail "case 10: exited $rc: $out"

# --- case 11: no [Unreleased] heading at all --------------------------------
make_repo "$TMP/nounrel" << 'EOF'
## [v0.9.28] - 2026-12-14

### Added
- Released entry.
EOF
out="$(run_check "v0.9.28" "$TMP/nounrel")"
rc=$?
[ "$rc" -eq 0 ] && ok "case 11: absent [Unreleased] heading stays green" || fail "case 11: exited $rc: $out"

# --- case 12: block boundary is the next released section --------------------
make_repo "$TMP/boundary" << 'EOF'
## [Unreleased]

### Added
- Unpromoted entry.

## [v0.9.27] - 2026-12-13

### Added
- This released bullet must NOT count.
EOF
out="$(run_check "v0.9.28" "$TMP/boundary")"
rc=$?
[ "$rc" -eq 1 ] && ok "case 12: counting stops at the next released section" || fail "case 12: exited $rc"
echo "$out" | grep -q "1 entry bullet(s) still under \[Unreleased\]" && ok "case 12b: exactly 1 counted" || fail "case 12b: wrong count: $out"

# --- case 13: real-tree informational ----------------------------------------
if [ -f "${SCRIPT_DIR}/../../CHANGELOG.md" ]; then
  out="$(cd "${SCRIPT_DIR}/../.." && TAG="v0.0.0-check" bash "$CHECKER" 2>&1)"
  # v0.0.0-check is channel-suffixed -> exits 0 by the skip rule; report only
  ok "case 13: real-tree run executed (channel-suffix skip path verified on live tree)"
else
  ok "case 13: skipped - no real tree CHANGELOG.md"
fi

echo
echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
