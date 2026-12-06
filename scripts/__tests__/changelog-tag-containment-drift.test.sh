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
#      check 1 covers, and check 2 keeps a legitimately-rolled-forward
#      line (moved by a later reorganization) from false-firing.
# Entries citing no (#N) at all (the pre-convention v0.8.x sections)
# are skipped: with no reference there is nothing to verify against,
# and flagging them would demand re-researching the backfill.
# [Unreleased] is never checked - it is where post-tag entries belong.
#
# These tests verify:
#   1. The real tree passes after the two entry repairs this PR makes.
#   2. RED FIRST (the #1457 mutation, replayed): moving the Community
#      entry back into v0.9.26 fails the check and names the entry.
#   3. RED FIRST (the backfill-era mutation): moving the
#      `--metrics-addr` entry back into v0.9.16 fails the check.
#   4. An entry citing an unresolvable number under a released section
#      whose line is not at the tag is skipped when at least one ref
#      resolves in-tag (the #1432 case: entries cite the inner issue,
#      the in-tag merge's subject carries a different outer ref, and
#      the line WAS at the tag).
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

summary() {
  echo ""
  echo "──────────────────────────────────────────"
  echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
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

# The containment check as a standalone python3 script so each test case
# can point it at a sandbox CHANGELOG.md copy. Prints one line per
# mislabeled entry ("<tag>: <bullet-head>") and exits 1 if any, 0 if none.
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
        mislabeled.append(f"{section}: {head}")

if mislabeled:
    print("\n".join(mislabeled))
    sys.exit(1)
print("changelog-tag-containment: every released section matches its tag")
PY

check() {
  python3 "$CHECKER" "$1" "$ROOT"
}

# ─── Test 1: the real tree passes ────────────────────────────────────────────

echo "── the real CHANGELOG.md passes the containment check"
if out="$(check "$ROOT/CHANGELOG.md")"; then
  pass "real tree is clean (both mislabels repaired)"
else
  fail "real tree is clean (both mislabels repaired)" "$out"
fi

# ─── Test 2: the #1457 mutation fails ────────────────────────────────────────

echo "── RED FIRST: the #1457 mislabel (Community entry inside v0.9.26) fails"

cp "$ROOT/CHANGELOG.md" "$SANDBOX/CHANGELOG.md"

python3 - "$SANDBOX/CHANGELOG.md" << 'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
lines = p.read_text().split("\n")
entry = next(l for l in lines if l.startswith("- Added a Community section to `README.md`"))
lines.remove(entry)
out, section, inserted = [], None, False
for line in lines:
    if line.startswith("## ["):
        section = line
    if not inserted and section == "## [v0.9.26] - 2026-12-06" and line.startswith("### Fixed"):
        out.append(line)
        out.append(entry)
        inserted = True
        continue
    out.append(line)
p.write_text("\n".join(out))
PY

if out="$(check "$SANDBOX/CHANGELOG.md")"; then
  fail "the #1457 mislabel is caught" "check passed on the mutated file"
else
  if echo "$out" | grep -q "v0.9.26: .*Added a Community section"; then
    pass "the #1457 mislabel is caught, entry named"
  else
    fail "the #1457 mislabel is caught, entry named" "wrong output: $out"
  fi
fi

# ─── Test 3: the backfill-era mutation fails ─────────────────────────────────

echo "── RED FIRST: the --metrics-addr entry moved back into v0.9.16 fails"

cp "$ROOT/CHANGELOG.md" "$SANDBOX/CHANGELOG.md"

python3 - "$SANDBOX/CHANGELOG.md" << 'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
lines = p.read_text().split("\n")
entry = next(l for l in lines if l.startswith("- Added `--metrics-addr` and a `/metrics` endpoint"))
lines.remove(entry)
out, section, inserted = [], None, False
for line in lines:
    if line.startswith("## ["):
        section = line
    if not inserted and section == "## [v0.9.16] - 2026-09-26" and line.startswith("### Added"):
        out.append(line)
        out.append(entry)
        inserted = True
        continue
    out.append(line)
p.write_text("\n".join(out))
PY

if out="$(check "$SANDBOX/CHANGELOG.md")"; then
  fail "the backfill-era mislabel is caught" "check passed on the mutated file"
else
  if echo "$out" | grep -q "v0.9.16: .*metrics-addr"; then
    pass "the backfill-era mislabel is caught, entry named"
  else
    fail "the backfill-era mislabel is caught, entry named" "wrong output: $out"
  fi
fi

# ─── Test 4: the #1432 shape is not a false positive ─────────────────────────

echo "── an in-tag entry citing an inner issue number (the #1432 shape) passes"

cp "$ROOT/CHANGELOG.md" "$SANDBOX/CHANGELOG.md"

# No mutation needed: the real tree already carries the #1432-citing
# entries in v0.9.26 whose only matching merge (c5cdca98) is post-tag;
# the check must pass them via the at-tag line carve-out. Run the check
# and additionally assert those entries were not flagged.
if out="$(check "$SANDBOX/CHANGELOG.md")"; then
  if echo "$out" | grep -q "#1432"; then
    fail "the #1432 shape is not flagged" "flagged: $out"
  else
    pass "the #1432 shape is not flagged"
  fi
else
  fail "the #1432 shape is not flagged" "$out"
fi

rm -rf "$SANDBOX"
summary
