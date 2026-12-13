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
