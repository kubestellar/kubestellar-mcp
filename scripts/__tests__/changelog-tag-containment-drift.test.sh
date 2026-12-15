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
# vacuous pass. A shallow PR run still gets the checker verified. The
# real tree is asserted in CI: build-test.yml's build job (the job
# whose `Run shell tests` step runs this suite, daily 06:00 UTC via the
# schedule) checks out with `fetch-depth: 0` (issue #1649), so the
# scheduled and PR runs carry tags and history and the real-tree check
# runs for real; a checkout that is shallow for some other reason still
# gets the loud skip below, never a vacuous pass.
#
# #1628 corrected two things this header and the skip line claimed:
#   - "the scheduled full-checkout run asserts the real tree" was
#     false: build-test.yml (the only workflow running the shell
#     tests, daily 06:00 UTC) checked out with the default shallow
#     fetch - its scheduled run 49224704512 printed the skip line
#     naming a run that does not exist. No CI run asserted the real
#     tree until the fetch-depth wiring landed (#1649 carried the
#     exact replacement onto the build job's checkout; until then the
#     closed #1629 had landed only the script half).
#   - The pre-flight release gate (#1613) requires the changelog
#     promotion BEFORE the tag is pushed, so a full checkout between
#     the promotion PR and the tag push holds a version section whose
#     tag does not exist yet. The checker now skips that section's
#     bullets (naming it in the exit-0 summary) instead of flagging
#     every promoted bullet as mislabeled; the moment the tag exists
#     the ordinary rule applies, and the keyword citation form
#     (`kubestellar-mcp#N`, the house style 11 of 12 current
#     [Unreleased] bullets carry) is now read too, not only the
#     trailing `(#N)` form.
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
#   5. Synthetic repository: a pre-tag staged promotion section (tag
#      not pushed yet) passes, named in the summary - the state the
#      Changelog pre-flight gate requires must not read as mislabeled
#      (#1628).
#   6. Synthetic repository: once the tag lands, a bullet added to the
#      section AFTER the tag is still caught - the staged-section
#      guard must not swallow the class this suite exists for.
#   7. Synthetic repository: a keyword-form citation
#      (`kubestellar-mcp#N`) on a mislabeled entry is seen and named -
#      the house citation form the original regex could not read.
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


def merges_matching_keyword(pr):
    """Merge commits whose subject cites the bare issue number #N.

    The keyword-citation form (#1628): this changelog's house style
    writes citations as `kubestellar-mcp#1599` mid-sentence, not as the
    trailing `(#1599)` the original regex matched - 11 of the 12 bullets
    under [Unreleased] at main d90da68 carried only the keyword form, so
    the checker was blind to them. This greps the same history for the
    bare `#N` with subject-side word boundaries (not a longer number,
    not part of `kubestellar-mcp#N` already counted, not a slash path
    like scanner/fix-1599) and is only consulted through find_citations.
    """
    r = subprocess.run(
        ["git", "-C", str(root), "log", "--format=%H %s", f"--grep=#{pr}",
         "--all"],
        capture_output=True,
        text=True,
    )
    shas = []
    for line in r.stdout.strip().split("\n"):
        if not line:
            continue
        sha, _, subject = line.partition(" ")
        if re.search(rf"(?<![\d/])#{pr}(?!\d)", subject):
            shas.append(sha)
    return shas


def find_citations(line):
    """Every issue number a changelog bullet cites, in either house form.

    The two forms this repository writes (#1628): the trailing merge
    citation `(#1612)` (the original #1457 regex, unchanged in behavior)
    and the mid-sentence keyword citation `kubestellar-mcp#1599` (also a
    bare `#1599` where the sentence names the issue without the repo
    prefix, e.g. "Landed the #1599 workflow half the script half left
    open"). Both resolve through merges_matching/merges_matching_keyword
    respectively; a number cited in both forms on one line is deduped.
    """
    refs = []
    for pr in re.findall(r"\(#(\d+)\)", line):
        if pr not in refs:
            refs.append(pr)
    for pr in re.findall(r"kubestellar-mcp#(\d+)", line):
        if pr not in refs:
            refs.append(pr)
    if not refs:
        for pr in re.findall(r"(?<![\w/-])#(\d+)(?!\d)", line):
            if pr not in refs:
                refs.append(pr)
    return refs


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


def tag_exists(tag):
    """True when the section's tag exists in this repository.

    The pre-tag staged-promotion state (#1628): the Changelog pre-flight
    gate (kubestellar-mcp#1613) requires the promotion to land BEFORE
    the tag is pushed - [Unreleased] empty, the bullets under the new
    version heading - so a full checkout between the promotion PR and
    the tag push holds a released-looking section whose tag does not
    exist yet. Every containment question about such a section is
    unanswerable by construction (the ancestor probe and both at-tag
    carve-outs all fail on a missing ref), so before this guard the
    gate-required state read as a whole-section mislabel. The section's
    bullets are skipped until the tag exists; the moment it does, the
    ordinary rule applies unchanged, so a post-tag bullet landing in the
    section is still caught (the case-6 regression below).
    """
    r = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--verify", "--quiet",
         f"refs/tags/{tag}"],
        capture_output=True,
    )
    return r.returncode == 0


mislabeled = []
staged_sections = []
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
    # The pre-tag staged promotion (#1628): a section whose tag does not
    # exist yet is the state the Changelog pre-flight gate requires
    # before the tag is pushed, not a mislabel. Its bullets are skipped
    # here and the section is named in the exit-0 summary line so the
    # skip is visible, never silent. The moment the tag exists, the
    # ordinary rule applies to the section.
    if not tag_exists(section):
        if section not in staged_sections:
            staged_sections.append(section)
        continue
    refs = find_citations(line)
    if not refs:
        continue
    resolved_any = False
    contained = False
    for pr in refs:
        shas = merges_matching(pr) + merges_matching_keyword(pr)
        for sha in shas:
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
staged_note = ""
if staged_sections:
    staged_note = (
        " (pre-tag staged sections, tag not pushed yet - bullets skipped"
        f" until the tag exists, #1628: {', '.join(sorted(staged_sections))})"
    )
print(
    "changelog-tag-containment: every released section matches its tag"
    + staged_note
)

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

# ─── Test 5: the pre-tag staged promotion passes, named ─────────────────────

echo "── synthetic: a staged promotion section (tag not pushed yet) passes, named"

# The #1628 shape: the Changelog pre-flight gate (#1613) requires the
# promotion to land BEFORE the tag is pushed, so between the promotion
# PR and the tag push the changelog holds a v1.1.0 section with no
# v1.1.0 tag. The pre-guard checker flagged every promoted bullet as a
# mislabel on a full checkout (the ancestor probe and both carve-outs
# fail on a missing ref), reddening the exact PR that makes the release
# green. The section's bullets are skipped, and the exit-0 summary line
# names the staged section so the skip is visible, never silent.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.1.0] - 2026-06-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Staged the promotion the pre-flight gate requires (kubestellar-mcp#1628).

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Documented the runbook gaps tracked by the inner issue (#200).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "docs: stage the v1.1.0 promotion before the tag (kubestellar-mcp#1628)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  if grep -qF "pre-tag staged sections" <<< "$out" && grep -qF "v1.1.0" <<< "$out"; then
    pass "a staged promotion section passes, named in the summary"
  else
    fail "a staged promotion section passes, named in the summary" "passed but the staged section is not named in the summary: $out"
  fi
else
  fail "a staged promotion section passes, named in the summary" "$out"
fi

# ─── Test 6: once the tag lands, a post-tag bullet is still caught ──────────

echo "── synthetic: after the tag lands, a post-tag bullet in the section is caught"

# The guard must not swallow the class this suite exists for: the moment
# the v1.1.0 tag exists, the ordinary rule applies to the section, and a
# bullet whose merge is NOT an ancestor of the tag (landed after the
# promotion, before or after the tag) is a genuine mislabel again.
cat > "$SYNREPO/entry.txt" << 'X'
the in-tag promotion commit is non-empty
X
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "chore: the commit the v1.1.0 tag points at (kubestellar-mcp#1628)"
git -C "$SYNREPO" tag v1.1.0
# A post-tag bullet: committed AFTER the tag, so its merge is not an
# ancestor of v1.1.0 (the fixture order matters - the tag must land on
# the promotion state before the mislabel commit exists).
# The post-tag bullet: its merge is committed AFTER the tag and cites a
# number no earlier synthetic merge used (#103), so neither the ancestor
# probe nor the at-tag carve-outs can rescue it.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.1.0] - 2026-06-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Staged the promotion the pre-flight gate requires (kubestellar-mcp#1628).
- Added a Community section to the README after the tag (#103).

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Documented the runbook gaps tracked by the inner issue (#200).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "docs: post-tag entry in the released section (#103)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  fail "after the tag lands, a post-tag bullet in the section is caught" "check passed on the post-tag bullet under the now-existing tag"
else
  if grep -q "v1.1.0: .*Community section" <<< "$out"; then
    pass "after the tag lands, a post-tag bullet in the section is caught, entry named"
  else
    fail "after the tag lands, a post-tag bullet in the section is caught, entry named" "wrong output: $out"
  fi
fi

# ─── Test 7: keyword-form citations are read ────────────────────────────────

echo "── synthetic: a keyword-form citation (kubestellar-mcp#N) on a mislabeled entry is named"

# The #1628 visibility finding: the house citation form is
# `kubestellar-mcp#N` mid-sentence - 11 of the 12 bullets under
# [Unreleased] at main d90da68 carried only that form, so the original
# `(#N)` regex was blind to them. A mislabeled entry citing the keyword
# form must fail and be named, or the widened coverage is not real.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Documented the runbook gaps the keyword citation names (kubestellar-mcp#201).

MD
# The post-tag keyword-cited merge: not an ancestor of v1.0.0.
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "fix: the follow-up the keyword citation points at (kubestellar-mcp#201)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  fail "a keyword-form citation on a mislabeled entry is named" "check passed on the keyword-cited mislabel"
else
  if grep -q "v1.0.0: .*keyword citation" <<< "$out"; then
    pass "a keyword-form citation on a mislabeled entry is named"
  else
    fail "a keyword-form citation on a mislabeled entry is named" "wrong output: $out"
  fi
fi

# ─── Test 7b: the multi-citation form is read ───────────────────────────────

echo "── synthetic: a multi-citation '(#N, ...)' on a mislabeled entry is named"

# The second visibility half of #1628: the form "(#1560, the console
# #25678 twin)" - a paren citation followed by a comma and more refs,
# 37 bullets across the real changelog carry it - matched neither the
# original trailing-paren regex (which requires the close paren right
# after the digits) nor any keyword arm. The real v0.9.26 x/net
# mislabel hid behind exactly this shape. The bare-#N arm must read
# the numbers inside it.
cat > "$SYNREPO/CHANGELOG.md" << 'MD'
# Changelog

## [Unreleased]

## [v1.0.0] - 2026-01-01

### Fixed
- Fixed the real thing that shipped in v1.0.0 (#100).
- Bumped the dependency and the twin (#104, the console sibling).

MD
git -C "$SYNREPO" add -A
git -C "$SYNREPO" commit --quiet -m "fix: the multi-cited follow-up (#104)"

if out="$(check "$SYNREPO/CHANGELOG.md" "$SYNREPO")"; then
  fail "a multi-citation form on a mislabeled entry is named" "check passed on the multi-cited mislabel"
else
  if grep -q "v1.0.0: .*Bumped the dependency" <<< "$out"; then
    pass "a multi-citation form on a mislabeled entry is named"
  else
    fail "a multi-citation form on a mislabeled entry is named" "wrong output: $out"
  fi
fi

# ─── Test 7c: the skip line carries no falsified full-checkout claim ────────

echo "── the skip lines name the honest condition, not a nonexistent scheduled run"

# #1628's falsified-claim finding: both skip messages asserted "the
# scheduled full-checkout run asserts the real tree" while no CI run
# did (build-test.yml checked out shallow; scheduled run 49224704512
# printed the claim from inside the very run it named). A skip line is
# the only signal a shallow CI run gets, so it must state where the
# real assertion actually happens. #1649 landed the wiring half #1629
# left unlanded: build-test.yml's build job now checks out with
# `fetch-depth: 0`, so the daily scheduled run (and every PR run of
# the job) asserts the real tree for real, and the skip line must not
# claim otherwise. Pinned in both directions: the falsified sentence
# stays out, and the now-stale unwired-condition sentence (true until
# #1649, false after) stays out of the skip lines too. The remaining
# honest pointer names the CI wiring that exists. The skip lines are
# read with the same two-line extraction the falsified-claim arm uses
# (the sentence lives inside a skip message, not a comment).
SKIP_LINES="$(grep -A1 '^  skip "real-tree containment' "$0" | head -4)"
if grep -qF "the scheduled full-checkout run asserts the real tree" <<< "$SKIP_LINES"; then
  fail "the skip lines carry no falsified scheduled-run claim" "a skip message still asserts a scheduled full-checkout run exists"
else
  if grep -qF "No CI run asserts the real tree" <<< "$SKIP_LINES"; then
    fail "the skip lines carry no falsified scheduled-run claim, honest condition pinned" "a skip message still says no CI run asserts the real tree, but build-test.yml's build job checks out with fetch-depth: 0 (issue #1649) and its scheduled run does assert it"
  else
    if grep -qF "build-test.yml's build job" <<< "$SKIP_LINES" && grep -qF "fetch-depth: 0" <<< "$SKIP_LINES"; then
      pass "the skip lines carry no falsified scheduled-run claim, honest condition pinned"
    else
      fail "the skip lines carry no falsified scheduled-run claim, honest condition pinned" "the skip messages lost the honest condition (the fetch-depth pointer)"
    fi
  fi
fi

# ─── Test 4: the real tree, when the checkout can verify it ─────────────────

echo "── the real CHANGELOG.md (full-checkout assertion, loud skip when shallow)"

# The real-tree check needs tags and merge history. A CI default
# actions/checkout is a shallow, tagless fetch in which nothing
# resolves - running the assertion there would report a vacuous green
# (every entry skipped). Detect that condition and skip loudly rather
# than lie. #1628's finding: NO CI run asserted the real tree - the
# scheduled build-test run checked out shallow too (its checkout had
# no fetch-depth), so the old skip message ("the scheduled
# full-checkout run asserts the real tree") named a run that did not
# exist. #1649 landed the wiring: build-test.yml's build job (the job
# running this suite) checks out with fetch-depth: 0, so CI asserts
# the real tree on every run of that job and a developer clone does on
# its own. The skip below still fires on any checkout that is shallow
# for some other reason (a manual shallow clone, a cache-restored
# partial fetch) - it names where the assertion actually happens and
# must not claim CI never runs it.
if ! git -C "$ROOT" rev-parse --verify --quiet 'refs/tags/v0.9.26' >/dev/null 2>&1; then
  skip "real-tree containment: no tags in this checkout (shallow fetch); the checker itself was verified on the synthetic repo above. CI asserts the real tree: build-test.yml's build job checks out with fetch-depth: 0 (issue #1649), so this checkout is shallow for a reason other than the CI default - check how this checkout was made"
elif [ "$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)" -lt 5 ]; then
  skip "real-tree containment: shallow history in this checkout; the checker itself was verified on the synthetic repo above. CI asserts the real tree: build-test.yml's build job checks out with fetch-depth: 0 (issue #1649), so this checkout is shallow for a reason other than the CI default - check how this checkout was made"
elif out="$(check "$ROOT/CHANGELOG.md" "$ROOT")"; then
  if grep -qF "pre-tag staged sections" <<< "$out"; then
    pass "real tree is clean (both mislabels repaired); staged pre-tag section skipped by name in the summary"
  else
    pass "real tree is clean (both mislabels repaired)"
  fi
else
  fail "real tree is clean (both mislabels repaired)" "$out"
fi

rm -rf "$SANDBOX"
summary
