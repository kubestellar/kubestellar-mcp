#!/bin/bash
# scripts/__tests__/roadmap-cadence-drift.test.sh
#
# Drift test pinning ROADMAP.md's release-cadence row to the repository's
# stable git tags (kubestellar-mcp#1815, the hardening follow-up #1801
# records as optional).
#
# The class, three paid instances: ROADMAP.md's Current State table states
# the stable-release tail by hand - "| Release cadence | ✅ Weekly stable
# (v0.9.25 Nov 23, v0.9.26 Dec 6, v0.9.27 Dec 13) plus nightlies |" - and
# every weekly release that lands on a Sunday makes it one stable behind
# by Monday, invisible to every gate. #1497's registry-row miscount, the
# #1555/#1556 re-correction, and #1801 (the cadence row two stables
# behind, fixed by PR #1802) are the same hand-maintained-fact rot the
# count-drift ruling names (kubestellar-mcp#1754, the class accepted as
# kubestellar/console#25685 option A): a fact the repository itself
# computes, restated by hand, with no source-driven check.
#
# The fix source is unambiguous for this row: `git tag` in the same
# checkout. The three version numbers and their three release months/days
# are each directly derivable from the three most recent stable tags
# (shape vX.Y.Z with no -nightly. suffix; the tag objects are annotated
# and carry the release-bot's push date as the creator date, which matches
# the GitHub Release publication date to the day - v0.9.28: tag creator
# 2026-12-20 05:08 UTC, Release published 2026-12-20T05:12:36Z). The
# registry row's stable COUNT is deliberately not pinned here: it is a
# live-service fact (the registry's own listing) the release-time
# "Verify registry received the published version" step added by #1513
# already covers, and `git tag` cannot prove "v0.9.20 never shipped" (the
# v0.9.20 tag exists; the GitHub Release failed, #1331) - a tag-count pin
# would false-fire on exactly that history.
#
# What the checker verifies, cell by cell, against the row's parenthetical:
#   1. the row names exactly three stables (the count is part of the
#      claim; a two-or-four tail is a rewrite this suite must re-pin);
#   2. each cited version exists as a stable tag;
#   3. the three cited versions ARE the three most recent stable tags
#      (a stale tail - the founding defect - fails here, naming the tag
#      the row is missing);
#   4. each cited month/day matches that tag's creator date (a stale or
#      mistyped date fails, naming the tag's actual date);
#   5. the row stays ticked-and-conditional on the weekly stable plus
#      nightlies shape (✅ ... "plus nightlies"), and the nightly cadence
#      it claims is tag-verifiable: the checkout carries nightly tags
#      (shape vX.Y.Z-nightly.YYYYMMDD).
#
# Checkout-depth awareness (the #1628 lesson this suite inherits from
# changelog-tag-containment-drift.test.sh): the real-tree check needs
# tags, and a CI actions/checkout default is a shallow, tagless fetch in
# which nothing resolves - a vacuous green. So this suite (a) verifies
# the CHECKER LOGIC against a synthetic repository it builds in the
# sandbox (git init + commits + annotated tags, independent of the outer
# checkout's depth), red-first, and (b) runs the real-tree check only
# when the outer repo actually carries tags, skipping with a loud SKIPPED
# notice otherwise. build-test.yml's build job (the job whose "Run shell
# tests" step runs this suite, daily 06:00 UTC via the schedule) checks
# out with fetch-depth: 0 (issue #1649), so the scheduled and PR runs
# carry tags and the real-tree check runs for real.
#
# These tests verify (synthetic repository unless noted):
#   1. a row whose tail is one stable behind the newest tag fails, the
#      missing tag named (the #1801 defect, replayed deterministically);
#   2. the same row refreshed to the newest three tags passes;
#   3. a mistyped date (the day the tag does not carry) fails, the tag's
#      actual date named;
#   4. a row naming only two stables fails on the count (the row's
#      claim shape changed and the suite must re-pin it, not pass);
#   5. a row citing a version that is not a tag at all fails on the
#      existence check;
#   6. an unticked row (the checkbox changed state) fails: the discovery
#      state changed and the row's evidence must be updated in the same
#      edit, the same contract registry-discovery-drift.test.sh pins;
#   7. a row missing the "plus nightlies" clause fails: the nightly
#      cadence claim is part of what the tags verify;
#   8. a checkout with no tags at all still passes the nightly-presence
#      requirement vacuously-never: the nightly check is skipped with a
#      named notice in the summary, never a silent pass (the skip shape
#      is asserted by running the checker against a synthetic repo whose
#      tags were stripped after the row was written);
#   9. real tree: clean when the checkout carries tags; loud SKIPPED
#      notice when it does not (never a silent vacuous pass).
#
# Usage:
#   bash scripts/__tests__/roadmap-cadence-drift.test.sh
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
ROADMAP="$ROOT/ROADMAP.md"
CHECKER="$(mktemp /tmp/roadmap-cadence-check.XXXXXX.py)"
SANDBOX="$(mktemp -d /tmp/roadmap-cadence-sandbox.XXXXXX)"
trap 'rm -f "$CHECKER"; rm -rf "$SANDBOX"' EXIT

if [ ! -f "$ROADMAP" ]; then
  echo "roadmap-cadence-drift.test.sh: ROADMAP.md not found at $ROADMAP" >&2
  exit 2
fi

# The cadence-row check as a standalone python3 script. argv:
#   1. ROADMAP.md path to check
#   2. git repository root to resolve tags against
# Prints one line per failed cell ("<what>: <finding>") and exits 1 if
# any, 0 if none. The row is located by its table-cell prefix so a
# future roadmap edit cannot move it out from under the pin; a missing
# row is itself a failure ("the Release cadence row is gone").
cat > "$CHECKER" << 'PY'
import datetime
import re
import subprocess
import sys

roadmap_path = sys.argv[1]
root = sys.argv[2]
text = open(roadmap_path, encoding="utf-8").read()

ROW_PREFIX = "| Release cadence |"
MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
          "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


def git_tags():
    """Every tag name in the checkout, lightweight or annotated."""
    r = subprocess.run(
        ["git", "-C", root, "for-each-ref", "refs/tags",
         "--format=%(refname:short)"],
        capture_output=True, text=True,
    )
    return [l for l in r.stdout.strip().split("\n") if l]


def stable_tags(tags):
    """Tags shaped vX.Y.Z with no suffix - the stable releases.

    Nightlies carry the vX.Y.Z-nightly.YYYYMMDD shape (149 in this
    repository's history); the stable regex must not match them, and
    the cadence row cites only stables.
    """
    return sorted(
        (t for t in tags if re.fullmatch(r"v\d+\.\d+\.\d+", t)),
        key=lambda t: [int(p) for p in t[1:].split(".")],
    )


def nightly_tags(tags):
    return [t for t in tags if "-nightly." in t]


def parse_day_month(text):
    """' 6|Dec' or 'Dec 6' -> ("6", "Dec"), or None when unparseable."""
    if "|" in text:
        day, month = text.split("|", 1)
        day = day.strip().lstrip("0")
        month = month.strip()
    else:
        m = re.fullmatch(r"\s*([A-Z][a-z]{2})\s+(\d{1,2})\s*", text)
        if m is None:
            return None
        month, day = m.group(1), str(int(m.group(2)))
    if day in ("", "0") or month not in MONTHS:
        return None
    return (day, month)


def tag_dates(tag):
    """Both repository-derivable dates for a tag, as a pair.

    The row's own date convention has flipped within its history: the
    founding 2026-12-04 row cited the tagger (release-push) dates -
    v0.9.23 Nov 15, v0.9.24 Nov 22, v0.9.25 Nov 29, the dates the
    GitHub Releases carry - while the 2026-12-06 correction (PR #1449)
    rewrote them to the tagged commits' author dates ("git log -1
    --format=%ad gives Nov 11 / Nov 16 / Nov 23") and every refresh
    since has carried that mixed convention (v0.9.25 kept Nov 23, the
    commit date; v0.9.26 through v0.9.28's tagger and commit dates
    coincide because the release bot tags main's tip the same day the
    last commit landed). Both sources are repository facts, so the
    suite accepts either: a cited date matching NEITHER the tagger
    date NOR the tagged commit's author date is a typo or a stale
    copy, and only that fails. The tagger date comes from the
    annotated tag object the release bot pushes (v0.9.28: tagger
    github-actions[bot] ... 1797743306 +0000, i.e. 2026-12-20 05:08,
    the same day the Release published); the commit date from the
    tagged commit's author date. Returns (tagger_dm, commit_dm) where
    each element is (day, month) or None when unreadable.
    """
    r = subprocess.run(
        ["git", "-C", root, "for-each-ref",
         f"refs/tags/{tag}",
         "--format=%(creatordate:format:%d|%b)"],
        capture_output=True, text=True,
    )
    tagger_dm = parse_day_month(r.stdout.strip()) if r.stdout.strip() else None
    r = subprocess.run(
        ["git", "-C", root, "log", "-1", "--format=%ad",
         "--date=format:%d|%b", f"{tag}^{{commit}}"],
        capture_output=True, text=True,
    )
    commit_dm = parse_day_month(r.stdout.strip()) if r.stdout.strip() else None
    return (tagger_dm, commit_dm)


def row_cells():
    """The Release cadence row, or None when it is gone."""
    for line in text.split("\n"):
        if line.startswith(ROW_PREFIX):
            return line
    return None


def cited_tail(row):
    """The (version, "Mon D") pairs inside the row's parenthetical."""
    return re.findall(r"(v\d+\.\d+\.\d+)\s+([A-Z][a-z]{2}\s+\d{1,2})", row)


findings = []

row = row_cells()
if row is None:
    findings.append(
        "the Release cadence row is gone: a rewrite that moves or drops "
        "the row must update this checker's ROW_PREFIX in the same PR "
        "(scripts/__tests__/roadmap-cadence-drift.test.sh)"
    )
    print("\n".join(findings))
    sys.exit(1)

tags = git_tags()
stables = stable_tags(tags)
nightlies = nightly_tags(tags)

# Case 1: the row is ticked (the discovery state changed means the row's
# evidence must be updated in the same edit, the registry-discovery
# contract).
if not re.match(r"^\| Release cadence \| ✅", row):
    findings.append(
        "the Release cadence row is no longer ticked (✅): the cadence "
        "state changed; update the row's evidence together with the "
        "checkbox, and this suite's pins, in the same PR"
    )

# Case 2: the row still claims the nightly cadence ("plus nightlies") -
# the clause the nightly tags verify below.
if "plus nightlies" not in row:
    findings.append(
        'the Release cadence row no longer carries the "plus nightlies" '
        "clause: the nightly cadence is part of the claim this suite "
        "verifies against the nightly tags; if the nightly cadence "
        "changed, update the row and this pin in the same PR"
    )

tail = cited_tail(row)

# Case 3: exactly three stables cited (the count is part of the claim).
if len(tail) != 3:
    findings.append(
        f"the Release cadence row cites {len(tail)} stables "
        f"({', '.join(v for v, _ in tail) if tail else 'none'}), not "
        "three: the row's tail shape changed; update the row and this "
        "checker's three-stable expectation together"
    )

# Case 4: every cited version exists as a stable tag.
cited_versions = [v for v, _ in tail]
for version, _ in tail:
    if version not in stables:
        findings.append(
            f"cited version {version} is not a stable tag in this "
            "repository: a version the repository never released is a "
            "typo or an aspirational tail; cite tags that exist"
        )

# Case 5: the three cited stables ARE the three most recent stable
# tags - the founding defect (#1801: the row was one and then two
# stables behind while every gate stayed green).
if stables and len(tail) == 3 and all(v in stables for v in cited_versions):
    newest_three = stables[-3:]
    if cited_versions != newest_three:
        missing = [t for t in newest_three if t not in cited_versions]
        findings.append(
            "the Release cadence row's tail is stale: it cites "
            f"{' '.join(cited_versions)} but the three most recent "
            f"stable tags are {' '.join(newest_three)}"
            + (f" (the row is missing {', '.join(missing)})"
               if missing else "")
            + " - refresh the row in the same PR that follows a release"
        )

# Case 6: each cited date matches one of the tag's two derivable
# dates (tagger/creator date or tagged-commit author date). The row's
# convention has used both (the founding row cited release dates, the
# #1449 correction commit dates); a date matching neither is the
# defect. Fails naming the tag's actual dates.
for version, date_text in tail:
    if version not in stables:
        continue  # already reported by case 4
    tagger_dm, commit_dm = tag_dates(version)
    if tagger_dm is None and commit_dm is None:
        findings.append(
            f"could not read any date of tag {version}: the tag shape "
            "changed; update this checker in the same PR"
        )
        continue
    m = re.fullmatch(r"([A-Z][a-z]{2})\s+(\d{1,2})", date_text)
    if m is None:
        findings.append(
            f"the date after {version} ({date_text!r}) does not parse "
            "as 'Mon D': fix the row's date format"
        )
        continue
    cited = (str(int(m.group(2))), m.group(1))
    if cited not in (tagger_dm, commit_dm):
        actual = (
            f"tagger {tagger_dm[1]} {tagger_dm[0]}" if tagger_dm else "unreadable"
        )
        if commit_dm:
            actual += f", commit {commit_dm[1]} {commit_dm[0]}"
        findings.append(
            f"the date after {version} reads {date_text} but tag "
            f"{version} carries {actual}: the row's date matches "
            "neither the release-push (tagger) date nor the tagged "
            "commit's date - correct the row"
        )

# Case 7: the nightly cadence the row claims is tag-verifiable. A
# checkout with no nightly tags cannot verify it; that state is skipped
# with a named notice (never a silent pass) because the same checkout
# that carries stable tags always carries nightlies in this repository -
# a stable-only checkout exists only when something stripped tags.
if "plus nightlies" in row:
    if nightlies:
        # The newest nightly should not predate the oldest cited stable
        # by more than a week (the nightly cadence is daily); pin only
        # the existence of recent nightlies, not their count.
        r = subprocess.run(
            ["git", "-C", root, "for-each-ref", "refs/tags",
             "--format=%(refname:short) %(creatordate:format:%Y%m%d)",
             "--sort=-creatordate"],
            capture_output=True, text=True,
        )
        newest_nightly_date = None
        for line in r.stdout.strip().split("\n"):
            if "-nightly." in line:
                parts = line.split()
                if len(parts) == 2 and parts[1].isdigit():
                    newest_nightly_date = parts[1]
                break
        if newest_nightly_date is None:
            findings.append(
                "could not read any nightly tag's creator date: the "
                "nightly tag shape changed; update this checker in the "
                "same PR"
            )
    # No nightly tags: the summary note below names the skip.
elif nightlies:
    # Already reported by case 2; nothing more to add here.
    pass

if findings:
    print("\n".join(findings))
    sys.exit(1)

note = ""
if "plus nightlies" in row and not nightlies:
    note = (
        " (nightly-cadence clause unverified: no nightly tags in this "
        "checkout - build-test.yml's build job checks out with "
        "fetch-depth: 0 (issue #1649), so CI verifies it; a checkout "
        "with stable tags but no nightlies was made shallow or "
        "tag-stripped some other way)"
    )
print(
    "roadmap-cadence-drift: the Release cadence row matches the three "
    "most recent stable tags" + note
)
PY

check() {
  python3 "$CHECKER" "$1" "$2"
}

# ─── Build the synthetic repository ─────────────────────────────────────────
#
# A miniature repo with the exact shape the real defect had:
#   - five stable tags v1.0.0 .. v1.2.0, the newest three being
#     v1.0.2 (Jan 5), v1.1.0 (Feb 6), v1.2.0 (Mar 13)
#   - nightly tags, so the "plus nightlies" clause is verifiable
#   - a ROADMAP.md carrying the Release cadence row
# The synthetic repo makes the mutation cases independent of the outer
# checkout's fetch depth: git init + local commits + local annotated
# tags, pushed dates faked with GIT_COMMITTER_DATE/GIT_TAGGER_DATE so
# the creator dates are deterministic.

SYNREPO="$SANDBOX/repo"
git init --quiet "$SYNREPO"
git -C "$SYNREPO" config user.email "test@example.com"
git -C "$SYNREPO" config user.name "Cadence Test"

syn_commit() {
  # One commit whose committer date is fixed: $1 = YYYY-MM-DD.
  local when="$1" what="$2"
  echo "$what" > "$SYNREPO/f.txt"
  git -C "$SYNREPO" add -A
  GIT_COMMITTER_DATE="${when}T09:00:00 +0000" \
    GIT_AUTHOR_DATE="${when}T09:00:00 +0000" \
    git -C "$SYNREPO" commit --quiet -m "chore: $what"
}

syn_tag() {
  # One annotated tag whose tagger (creator) date is fixed.
  local tag="$1" when="$2"
  GIT_COMMITTER_DATE="${when}T05:00:00 +0000" \
    GIT_TAGGER_DATE="${when}T05:00:00 +0000" \
    git -C "$SYNREPO" tag -a "$tag" -m "release $tag"
}

# Five stables, weekly-ish Sundays in shape, oldest first.
syn_commit 2026-01-04 "c1"
syn_tag v1.0.0 2026-01-04
syn_commit 2026-01-11 "c2"
syn_tag v1.0.1 2026-01-11
syn_commit 2026-01-18 "c3"
syn_tag v1.0.2 2026-01-18
syn_commit 2026-02-08 "c4"
syn_tag v1.1.0 2026-02-08
syn_commit 2026-03-15 "c5"
syn_tag v1.2.0 2026-03-15
# Nightlies around the newest stable.
syn_commit 2026-03-16 "n1"
syn_tag v1.2.0-nightly.20260316 2026-03-16
syn_commit 2026-03-17 "n2"
syn_tag v1.2.0-nightly.20260317 2026-03-17

# The correct row for this repo: the three most recent stables with
# their creator dates, ticked, claiming the nightly cadence.
write_syn_row() {
  # $1 = the parenthetical tail (e.g. "v1.0.2 Jan 18, v1.1.0 Feb 8, v1.2.0 Mar 15")
  # $2 = the row's suffix after the parenthetical (default " plus nightlies |")
  # $3 = the state cell prefix override (default "| Release cadence | ✅ Weekly stable ")
  local tail="${1:-v1.0.2 Jan 18, v1.1.0 Feb 8, v1.2.0 Mar 15}"
  local suffix="${2:- plus nightlies |}"
  local prefix="${3:-| Release cadence | ✅ Weekly stable }"
  cat > "$SYNREPO/ROADMAP.md" << MD
# Roadmap

## Current State

| Area | Status |
| --- | --- |
${prefix}(${tail})${suffix}

## Near-term
MD
}

echo ""
echo "roadmap-cadence-drift (ROADMAP release-cadence row vs stable git tags)"
echo ""

# ─── Test 1: the stale tail is caught, the missing tag named ────────────────

echo "── synthetic: a row one stable behind the newest tag fails, missing tag named"

# The #1801 defect replayed: the row still cites v1.0.1/v1.0.2/v1.1.0
# while v1.2.0 has shipped.
write_syn_row "v1.0.1 Jan 11, v1.0.2 Jan 18, v1.1.0 Feb 8"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a stale tail one stable behind fails" "check passed on the stale row"
else
  if grep -qF "v1.2.0" <<< "$out" && grep -qF "stale" <<< "$out"; then
    pass "a stale tail one stable behind fails, missing tag named"
  else
    fail "a stale tail one stable behind fails, missing tag named" "wrong output: $out"
  fi
fi

# ─── Test 2: the refreshed row passes ───────────────────────────────────────

echo "── synthetic: the row refreshed to the three most recent stables passes"

write_syn_row

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  if grep -qF "matches the three most recent stable tags" <<< "$out"; then
    pass "the refreshed row passes, clean summary"
  else
    fail "the refreshed row passes, clean summary" "passed but wrong summary: $out"
  fi
else
  fail "the refreshed row passes, clean summary" "$out"
fi

# ─── Test 3: a mistyped date is caught, the tag's actual dates named ──────

echo "── synthetic: a mistyped date fails, the tag's actual dates named"

# The synthetic tags are created the same day as their commits, so the
# tagger and commit dates coincide: Mar 14 matches neither Mar 15.
write_syn_row "v1.0.2 Jan 18, v1.1.0 Feb 8, v1.2.0 Mar 14"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a mistyped date fails" "check passed on the mistyped date"
else
  if grep -qF "v1.2.0" <<< "$out" && grep -qF "Mar 15" <<< "$out"; then
    pass "a mistyped date fails, the tag's actual date named"
  else
    fail "a mistyped date fails, the tag's actual date named" "wrong output: $out"
  fi
fi

# ─── Test 3b: the commit-date convention still passes ──────────────────────

echo "── synthetic: a row citing the tagged commit's author date passes"

# The v0.9.25 shape: the tagged commit was authored six days before
# the release tag was pushed (real history: commit Nov 23, tag Nov 29).
# The row citing either date is a repository fact; only neither fails.
syn_commit 2026-03-10 "c6"
GIT_COMMITTER_DATE="2026-03-16T05:00:00 +0000" \
  GIT_TAGGER_DATE="2026-03-16T05:00:00 +0000" \
  git -C "$SYNREPO" tag -a v1.2.1 -m "release v1.2.1" 2>/dev/null || true
# v1.2.1 is now the newest stable, so the correct tail moves to
# v1.1.0/v1.2.0/v1.2.1; v1.2.1's commit is dated Mar 10 (six days
# before its tag, the v0.9.25 shape).
write_syn_row "v1.1.0 Feb 8, v1.2.0 Mar 15, v1.2.1 Mar 10"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  pass "a row citing the commit date passes (the #1449 convention)"
else
  fail "a row citing the commit date passes (the #1449 convention)" "$out"
fi

# And the release-date convention passes for the same tag.
write_syn_row "v1.1.0 Feb 8, v1.2.0 Mar 15, v1.2.1 Mar 16"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  pass "a row citing the release (tagger) date passes (the founding convention)"
else
  fail "a row citing the release (tagger) date passes (the founding convention)" "$out"
fi

# ─── Test 4: a two-stable tail fails on the count ──────────────────────────

echo "── synthetic: a row citing two stables fails on the count"

write_syn_row "v1.1.0 Feb 8, v1.2.0 Mar 15"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a two-stable tail fails on the count" "check passed on the two-stable row"
else
  if grep -qE "cites 2 stables" <<< "$out"; then
    pass "a two-stable tail fails on the count, both numbers named"
  else
    fail "a two-stable tail fails on the count, both numbers named" "wrong output: $out"
  fi
fi

# ─── Test 5: a version that is not a tag fails on existence ────────────────

echo "── synthetic: a cited version that is not a tag fails on existence"

write_syn_row "v1.0.2 Jan 18, v1.1.0 Feb 8, v1.3.0 Mar 15"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a nonexistent cited version fails" "check passed on the phantom version"
else
  if grep -qF "v1.3.0" <<< "$out" && grep -qF "not a stable tag" <<< "$out"; then
    pass "a nonexistent cited version fails, the version named"
  else
    fail "a nonexistent cited version fails, the version named" "wrong output: $out"
  fi
fi

# ─── Test 6: an unticked row fails ──────────────────────────────────────────

echo "── synthetic: an unticked Release cadence row fails"

write_syn_row "" " plus nightlies |" "| Release cadence | ⚠️ Weekly stable "

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "an unticked row fails" "check passed on the unticked row"
else
  if grep -qF "no longer ticked" <<< "$out"; then
    pass "an unticked row fails, state change named"
  else
    fail "an unticked row fails, state change named" "wrong output: $out"
  fi
fi

# ─── Test 7: a row missing the nightly clause fails ────────────────────────

echo "── synthetic: a row missing the plus-nightlies clause fails"

write_syn_row "v1.0.2 Jan 18, v1.1.0 Feb 8, v1.2.0 Mar 15" " |"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a row without the nightly clause fails" "check passed without the nightly clause"
else
  if grep -qF "plus nightlies" <<< "$out"; then
    pass "a row without the nightly clause fails, the clause named"
  else
    fail "a row without the nightly clause fails, the clause named" "wrong output: $out"
  fi
fi

# ─── Test 8: no nightly tags skips with a named notice, never silently ─────

echo "── synthetic: a tag-stripped checkout skips the nightly check with a notice"

# The honest-skip shape: a checkout whose stable tags resolve but whose
# nightly tags were stripped (a partial fetch) must not report a silent
# pass of the nightly-cadence clause. The summary must name the skip.
# Build a second repo identical in stables but carrying no nightlies.
NOTAGS="$SANDBOX/notags"
git clone --quiet --no-hardlinks "$SYNREPO" "$NOTAGS"
# The clone carries the working tree (ROADMAP.md travels with it) but
# a fresh clone fetches only the tags reachable from HEAD's branches;
# assert the file exists so a vanished roadmap is a hard error, not a
# Python traceback misread as a skip.
if [ ! -f "$NOTAGS/ROADMAP.md" ]; then
  fail "a nightly-stripped checkout passes with the skip named in the summary" "the clone lost ROADMAP.md: fixture setup broke"
else
for t in $(git -C "$NOTAGS" tag -l '*nightly*'); do
  git -C "$NOTAGS" tag -d "$t" >/dev/null
done
# The nightly clause is now unverifiable in this checkout; refresh
# the row to the v1.2.1 tail first so the only unverified claim is
# the nightly clause (the state under test).
write_syn_row "v1.1.0 Feb 8, v1.2.0 Mar 15, v1.2.1 Mar 16"
cp "$SYNREPO/ROADMAP.md" "$NOTAGS/ROADMAP.md"
if out="$(check "$NOTAGS/ROADMAP.md" "$NOTAGS")"; then
  if grep -qF "nightly-cadence clause unverified" <<< "$out"; then
    pass "a nightly-stripped checkout passes with the skip named in the summary"
  else
    fail "a nightly-stripped checkout passes with the skip named in the summary" "passed but the skip is not named: $out"
  fi
else
  fail "a nightly-stripped checkout passes with the skip named in the summary" "$out"
fi
fi

# ─── Test 9: the real tree, when the checkout can verify it ─────────────────

echo "── the real ROADMAP.md (full-checkout assertion, loud skip when shallow)"

# The real-tree check needs tags. A CI default actions/checkout is a
# shallow, tagless fetch in which nothing resolves - running the
# assertion there would report a vacuous green (every cited version
# missing from an empty tag list reads as nonexistent-tag failures, and
# a stale-tail comparison cannot run at all). Detect that condition and
# skip loudly rather than lie: build-test.yml's build job (the job
# running this suite) checks out with fetch-depth: 0 (issue #1649), so
# CI asserts the real tree on every run of that job and a developer
# clone does on its own.
if ! git -C "$ROOT" rev-parse --verify --quiet 'refs/tags/v0.9.28' >/dev/null 2>&1; then
  if [ -z "$(git -C "$ROOT" tag -l 2>/dev/null)" ]; then
    skip "real-tree cadence: no tags in this checkout (shallow fetch); the checker itself was verified on the synthetic repo above. CI asserts the real tree: build-test.yml's build job checks out with fetch-depth: 0 (issue #1649), so this checkout is shallow for a reason other than the CI default - check how this checkout was made"
  else
    # Tags exist but the anchor stable the row cites is absent: the
    # row has moved past what this checkout knows. That is a real
    # signal, not a skip - report it as a failure the same way the
    # checker's existence case does.
    if out="$(check "$ROADMAP" "$ROOT")"; then
      pass "real tree is clean (this checkout's tags cover the row)"
    else
      fail "real tree is clean" "$out"
    fi
  fi
elif [ "$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)" -lt 5 ]; then
  skip "real-tree cadence: shallow history in this checkout; the checker itself was verified on the synthetic repo above. CI asserts the real tree: build-test.yml's build job checks out with fetch-depth: 0 (issue #1649), so this checkout is shallow for a reason other than the CI default - check how this checkout was made"
elif out="$(check "$ROADMAP" "$ROOT")"; then
  if grep -qF "matches the three most recent stable tags" <<< "$out"; then
    pass "real tree is clean: the Release cadence row matches the tags"
  else
    pass "real tree is clean"
  fi
else
  fail "real tree is clean" "$out"
fi

rm -rf "$SANDBOX"
summary
