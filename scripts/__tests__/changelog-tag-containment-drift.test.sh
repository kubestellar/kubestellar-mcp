#!/bin/bash
# scripts/__tests__/changelog-tag-containment-drift.test.sh
#
# Drift test pinning every released CHANGELOG.md section to its tag's
# actual contents (kubestellar-mcp#1457).
#
# Why: the changelog rollover is a manual step (the #1401 ruling; the
# release workflow never touches CHANGELOG.md), and the mechanism
# mislabeled an entry the first time it ran. PR #1447 (Community
# section) was authored against pre-roll main; it landed ten seconds
# after the v0.9.26 roll PR #1449 rebased the insertion point, so its
# Unreleased entry applied cleanly *under the just-released section* -
# an entry for a change the v0.9.26 tag does not contain (merge
# 9bd13c44 is not an ancestor of v0.9.26) sat inside ## [v0.9.26]'s
# ### Fixed, misfiled both by release and by category. The roll PR's
# own commit message predicted the collision ("Open PRs that add
# Unreleased entries need a one-line rebase after this lands") but
# nothing enforced it. With weekly stable releases and PRs carrying
# Unreleased entries merging continuously, the collision recurs on
# every roll. The scan also found one backfill-era mislabel: the
# `--metrics-addr` entry (#1026, in tag v0.9.17, not v0.9.16) sat one
# section early.
#
# Rule: for every released section ## [vX.Y.Z] whose tag exists, an
# entry bullet citing (#N) is mislabeled when BOTH of these fail:
#   1. no merge commit matching any (#N) in the bullet (git log
#      --grep, any position in the subject: hive squash-merges carry
#      inner and outer refs) is an ancestor of the tag, and
#   2. the bullet's exact line does not exist in CHANGELOG.md as of
#      the tag (git show <tag>:CHANGELOG.md) - the backfill carve-out:
#      sections v0.9.0 through v0.9.25 were written by the #1401
#      backfill long after their tags, so their lines exist nowhere at
#      tag time; their (#N) refs still resolve to in-tag merges, which
#      check 1 covers, and check 2 keeps a legitimately-moved line
#      from false-firing. Entries citing no (#N) at all (the
#      pre-convention v0.8.x sections) are skipped: with no reference
#      there is nothing to verify against. [Unreleased] is never
#      checked - it is where post-tag entries belong.
#
# Checkout-depth awareness (the first CI run's lesson): the check
# needs git history and tags, and a CI `actions/checkout` default is a
# shallow, tagless fetch in which nothing resolves - a vacuous green.
# So the suite (a) verifies the CHECKER LOGIC against a synthetic
# repository it builds in the sandbox (git init + commits + tags,
# independent of the outer checkout's depth) and (b) runs the real-tree
# check only when the outer repo actually carries tags and history,
# skipping with a loud SKIPPED notice otherwise instead of reporting a
# vacuous pass. A shallow PR run still gets the checker verified. To
# assert the real tree in CI too, a workflows-capable lane can give the
# Run shell tests step's checkout `fetch-depth: 0` (or `git fetch
# --tags --unshallow` before it); this lane's token cannot push
# workflow files, so the wiring is named here rather than shipped.
#
# These tests verify:
#   1. Synthetic repository: a released section carrying an entry
#      whose merge commit is not in the tag fails the check and names
#      the entry (the #1457 defect, replayed deterministically).
#   2. Synthetic repository: the same entry moved under a tag that
#      DOES contain its merge passes (the repair).
#   3. Synthetic repository: an in-tag entry citing an inner issue
#      whose number a LATER untagged merge also carries (the #1432
#      shape) passes via the at-tag line carve-out - no false positive.
#   4. Real tree: clean when the checkout carries tags and history
#      (both mislabels repaired); loud SKIPPED notice when it does not
#      (never a silent vacuous pass).
#
# Usage:
#   bash scripts/__tests__/changelog-tag-containment-drift.test.sh
#
# Requirements: bash 4+, git, python3. No network, no test framework -
# same minimal built-in harness as the neighboring *.test.sh suites.

set -uo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
FAILURES=""

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  FAILURES="${FAILURES}\n  ✗ $1: $2"
  echo "  ✗ $1"
  echo "    → $2"
}

skip() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
  echo "  ↷ SKIP: $1"
}

summary() {
  echo ""
  echo "──────────────────────────────────────────"
  echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed, ${TESTS_SKIPPED} skipped (${TESTS_RUN} total)"
  if [ "$TESTS_FAILED" -gt 0 ]; then
    echo ""
    echo "  Failed tests:"
    echo -e "$FAILURES"
  fi
  echo "──────────────────────────────────────────"
  [ "$TESTS_FAILED" -eq 0 ]
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$(mktemp /tmp/changelog-containment-check.XXXXXX.py)"
SANDBOX="$(mktemp -d /tmp/changelog-containment-sandbox.XXXXXX)"
trap 'rm -f "$CHECKER"; rm -rf "$SANDBOX"' EXIT

# The containment check as a standalone python3 script. argv:
#   1. CHANGELOG.md path to check
#   2. git repository root to resolve commits/tags against
# Prints one line per mislabeled entry ("<tag>: <bullet-head>") and
# exits 1 if any, 0 if none.
cat > "$CHECKER" << 'PY'
import pathlib
import re
import subprocess
import sys

changelog_path = pathlib.Path(sys.argv[1])
root = pathlib.Path(sys.argv[2])
text = changelog_path.read_text()


def merges_matching(pr):
    r = subprocess.run(
        ["git", "-C", str(root), "log", "--format=%H", f"--grep=(#{pr})", "--all"],
        capture_output=True,
        text=True,
    )
    return [l for l in r.stdout.strip().split("\n") if l]


def is_ancestor(sha, tag):
    r = subprocess.run(
        ["git", "-C", str(root), "merge-base", "--is-ancestor", sha, tag],
        capture_output=True,
    )
    return r.returncode == 0


def line_at_tag(line, tag):
    r = subprocess.run(
        ["git", "-C", str(root), "show", f"{tag}:CHANGELOG.md"],
        capture_output=True,
        text=True,
    )
    return r.returncode == 0 and line in r.stdout


def line_head_at_tag(line, tag):
    """True when an entry with the same bullet head existed at the tag.

    The post-tag-edit shape (#1486): a released section's entry was
    rewritten in place after the tag, so the exact line no longer matches
    the tag's CHANGELOG (the at-tag carve-out misses) but its head - the
    text before the citation/colon, what a reader files the entry under -
    did. Reported distinctly so the fix is obvious: restore the at-tag
    text and record the follow-up under Unreleased instead.
    """
    head = line.split("(")[0].rstrip()
    if not head:
        return False
    r = subprocess.run(
        ["git", "-C", str(root), "show", f"{tag}:CHANGELOG.md"],
        capture_output=True,
        text=True,
    )
    if r.returncode != 0:
        return False
    return any(
        at_tag_line.startswith(head)
        for at_tag_line in r.stdout.split("\n")
    )


mislabeled = []
section = None
for line in text.split("\n"):
    heading = re.match(r"^## \[(v[\d.]+)\]", line)
    if heading:
        section = heading.group(1)
        continue
    if section is None or section == "Unreleased":
        continue
    if not line.startswith("- "):
        continue
    refs = re.findall(r"\(#(\d+)\)", line)
    if not refs:
        continue
    resolved_any = False
    contained = False
    for pr in refs:
        for sha in merges_matching(pr):
            resolved_any = True
            if is_ancestor(sha, section):
                contained = True
                break
        if contained:
            break
    if resolved_any and not contained:
        if line_at_tag(line, section):
            continue
        head = line[:72].rstrip()
        if line_head_at_tag(line, section):
            mislabeled.append(
                f"{section}: {head} "
                "[post-tag edit of a released entry: restore the at-tag text "
                "verbatim and record the follow-up under Unreleased (#1486)]"
            )
        else:
            mislabeled.append(f"{section}: {head}")

if mislabeled:
    print("\n".join(mislabeled))
    sys.exit(1)
print("changelog-tag-containment: every released section matches its tag")
PY

check() {
  python3 "$CHECKER" "$1" "$2"
}

# ─── Build the synthetic repository ─────────────────────────────────────────
#
# A miniature repo with the exact shape the real defect had:
#   - a stable tag v1.0.0 whose CHANGELOG section is rolled
#   - an entry in v1.0.0 whose merge commit landed AFTER the tag
#     (the #1457 mislabel)
#   - an inner-issue citation whose number a later untagged merge also
#     carries (the #1432 shape, guarded by the at-tag carve-out)
# The synthetic repo makes the mutation cases independent of the outer
# checkout's fetch depth: git init + local commits + local tag.

SYNREPO="$SANDBOX/repo"
git init --quiet "$SYNREPO"
git -C "$SYNREPO" config user.email "test@example.com"
git -C "$SYNREPO" config user.name "Containment Test"

# Base CHANGELOG with an empty Unreleased block.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "chore: initial changelog"

# The in-tag work: a merge commit BEFORE the tag, cited by its entry.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "fix: the real thing (#100)"
git -C "$SYNREPO" tag v1.0.0

# ─── Test 1: the post-tag mislabel is caught ────────────────────────────────

echo "── synthetic: a post-tag entry inside the released section fails"

cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Added a Community section to the README (#101).

MD
# The post-tag merge: cited by the entry, committed after the tag.
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "docs: add a Community section to the README (#101)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  fail "a post-tag entry inside the released section is caught" "check passed on the mislabeled file"
else
  if grep -q "v1.0.0: .*Community section" <<< "$out"; then
    pass "a post-tag entry inside the released section is caught, entry named"
  else
    fail "a post-tag entry inside the released section is caught, entry named" "wrong output: $out"
  fi
fi

# ─── Test 2: the repaired placement passes ──────────────────────────────────

echo "── synthetic: the same entry under Unreleased passes"

cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

### Added
- Added a Community section to the README (#101).

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "docs: move the entry under Unreleased (the repair)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  pass "the repaired placement passes"
else
  fail "the repaired placement passes" "$out"
fi

# ─── Test 3: the inner-issue shape does not false-fire ──────────────────────

echo "── synthetic: an in-tag entry whose inner issue a later merge reuses passes"

# The #1432 shape: an entry sits in v1.0.0 citing (#200); the merge that
# delivered it carried a DIFFERENT outer ref in its subject, while a later
# untagged merge carries (#200). The at-tag carve-out must keep it green:
# the line existed in CHANGELOG.md at the v1.0.0 tag.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Documented the runbook gaps tracked by the inner issue (#200).

MD
# The historical commit: delivered the entry BEFORE the tag, but its
# subject cites the outer ref (#150), not the inner issue. Its tree
# carries the #200 entry, so the at-tag carve-out has the line to find.
cat > "$SYNREPO/entry.txt" << 'X'
placeholder so the commit is non-empty
X
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "docs: document the runbook gaps (#150)"
# Move the tag forward to this pre-tag entry state: v1.0.0 now contains
# the #150 merge, and its CHANGELOG.md carries the #200 line.
git -C "$SYNREPO" tag -d v1.0.0 >/dev/null
git -C "$SYNREPO" tag v1.0.0
# The later untagged merge that ALSO matches (#200) - the trap.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

### Fixed
- Folded telemetry finding follow-up (#200).

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Documented the runbook gaps tracked by the inner issue (#200).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "docs: follow-up fold (#200)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  pass "the inner-issue shape does not false-fire"
else
  fail "the inner-issue shape does not false-fire" "$out"
fi

# ─── Test 3b: a post-tag EDIT of a released entry gets the distinct message ─

echo "── synthetic: an in-place post-tag edit of a released entry is named as such"

# The #1486 shape: a released section's entry was rewritten in place after
# the tag (the follow-up landing rewrote "the half lives in #200" to "has
# since landed (#200)"). The exact line no longer matches the tag (the
# at-tag carve-out misses) but the bullet head did exist at the tag, so the
# checker must name the post-tag-edit class and its remedy, not the generic
# mislabel wording. The red-first run of this case against the pre-hardening
# checker showed the generic message; this test pins the distinct one.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Documented the runbook gaps tracked by the inner issue (#200): the tail now says the workflow half has since landed (#200).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "fix: land the workflow half (#200)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  fail "a post-tag edit of a released entry is named as such" "check passed on the edited released entry"
else
  if grep -qF "[post-tag edit of a released entry" <<< "$out" && grep -qF "Documented the runbook gaps" <<< "$out"; then
    pass "a post-tag edit of a released entry is named as such, remedy stated"
  else
    fail "a post-tag edit of a released entry is named as such, remedy stated" "wrong output: $out"
  fi
fi

# ─── Test 4: the real tree, when the checkout can verify it ─────────────────

echo "── the real CHANGELOG.md (full-checkout assertion, loud skip when shallow)"

# The real-tree check needs tags and merge history. A CI default
# actions/checkout is a shallow, tagless fetch in which nothing
# resolves - running the assertion there would report a vacuous green
# (every entry skipped). Detect that condition and skip loudly rather
# than lie: the scheduled daily run and full checkouts assert for real.
if ! git -C "$ROOT" rev-parse --verify --quiet 'refs/tags/v0.9.26' >/dev/null 2>&1; then
  skip "real-tree containment: no tags in this checkout (shallow fetch); the checker itself was verified on the synthetic repo above, and the scheduled full-checkout run asserts the real tree"
elif [ "$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)" -lt 5 ]; then
  skip "real-tree containment: shallow history in this checkout; the checker itself was verified on the synthetic repo above, and the scheduled full-checkout run asserts the real tree"
elif out="$(check "$ROOT/CHANGELOG.md" "$ROOT")"; then
  pass "real tree is clean (both mislabels repaired)"
else
  fail "real tree is clean (both mislabels repaired)" "$out"
fi

rm -rf "$SANDBOX"
summary
