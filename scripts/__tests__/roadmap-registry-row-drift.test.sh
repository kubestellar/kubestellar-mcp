#!/bin/bash
# scripts/__tests__/roadmap-registry-row-drift.test.sh
#
# Drift test pinning ROADMAP.md's MCP Registry row's two tag-derivable
# claims to the repository's stable git tags (kubestellar-mcp#1889, the
# fourth instance of the #1801 class: #1497's miscount, #1555's
# re-correction, #1801's two-rows-behind refresh, then the 2026-12-30
# one-stable-behind row this suite lands against).
#
# The class: the Registry row carries a Status stamp
# ("**Status (2026-12-23): the entry is current**") and two
# version-bearing claims ("stables listed through `0.9.28`" and "the
# eleven stables v0.9.17-v0.9.28") that are refreshed by hand after
# each report and then drift one stable behind every Sunday the
# cadence keeps working. roadmap-cadence-drift.test.sh (#1815) pins
# the Release cadence row only, and its header deliberately declines
# to pin this row's stable COUNT ("a live-service fact ... `git tag`
# cannot prove v0.9.20 never shipped" - the #1331 never-shipped tag
# would false-fire a tag-count pin), so the whole row was left
# unguarded and drifted again within one release cycle.
#
# What IS derivable, and what this suite pins:
#   1. "stables listed through `<V>`" - the release-time "Verify
#      registry received the published version" step (#1513, in
#      publish-mcp-registry.yml) reddens the release when a published
#      version is not listed, so the newest stable TAG is the newest
#      stable LISTED unless a release run is red. The cited `<V>`
#      (v-prefix-insensitive: the row writes `0.9.29`, the tag reads
#      `v0.9.29`) must equal the newest stable tag.
#   2. the Status stamp "(YYYY-MM-DD)" - a status stamped before the
#      newest stable tag's creator date cannot be a current
#      description of a row whose claim set includes that stable.
#      The stamp must not predate that tag's date.
#
# What stays UNpinned, for the reason the cadence suite's header
# already documents: the stable COUNT ("the twelve stables
# v0.9.17-v0.9.29" - v0.9.20 never shipped, so a tag-count pin
# false-fires on exactly that history) and the "newest listed
# version" nightly parenthetical (a live-service fact no repository
# object carries). A partial refresh that moves only one of the two
# pinned claims still fails here.
#
# Checkout-depth awareness (the #1628 lesson this suite inherits from
# roadmap-cadence-drift.test.sh): the real-tree check needs tags, and
# a CI actions/checkout default is a shallow, tagless fetch in which
# nothing resolves - a vacuous green. So this suite (a) verifies the
# CHECKER LOGIC against a synthetic repository it builds in the
# sandbox (git init + commits + annotated tags, independent of the
# outer checkout's depth), red-first, and (b) runs the real-tree
# check only when the outer repo actually carries tags, skipping with
# a loud SKIPPED notice otherwise. build-test.yml's build job (the
# job whose "Run shell tests" step runs this suite, daily 06:00 UTC
# via the schedule) checks out with fetch-depth: 0 (issue #1649), so
# the scheduled and PR runs carry tags and the real-tree check runs
# for real.
#
# These tests verify (synthetic repository unless noted):
#   1. a row whose "stables listed through" is one stable behind the
#      newest tag fails, the missing tag named (the #1889 defect,
#      replayed deterministically);
#   2. the same row refreshed to the newest stable tag passes;
#   3. a Status stamp predating the newest stable tag fails, the
#      tag's actual date named;
#   4. a row whose "stables listed through" phrase is gone fails
#      (the row was rewritten; this checker must be re-pinned in the
#      same PR);
#   5. a Status stamp exactly ON the newest stable tag's date passes
#      (the stamp is a check date, and a same-day check is current);
#   6. a row citing a version that is not a tag at all fails on
#      existence;
#   7. real tree: clean when the checkout carries tags; loud SKIPPED
#      notice when it does not (never a silent vacuous pass).
#
# Usage:
#   bash scripts/__tests__/roadmap-registry-row-drift.test.sh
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
CHECKER="$(mktemp /tmp/roadmap-registry-row-check.XXXXXX.py)"
SANDBOX="$(mktemp -d /tmp/roadmap-registry-row-sandbox.XXXXXX)"
trap 'rm -f "$CHECKER"; rm -rf "$SANDBOX"' EXIT

if [ ! -f "$ROADMAP" ]; then
  echo "roadmap-registry-row-drift.test.sh: ROADMAP.md not found at $ROADMAP" >&2
  exit 2
fi

# The registry-row check as a standalone python3 script. argv:
#   1. ROADMAP.md path to check
#   2. git repository root to resolve tags against
# Prints one line per failed claim ("<what>: <finding>") and exits 1
# if any, 0 if none. The row is located by the "stables listed
# through" phrase (unique to the Registry row in this file), so a
# future roadmap edit cannot move it out from under the pin; a
# missing phrase is itself a failure ("the Registry row's 'stables
# listed through' claim is gone").
cat > "$CHECKER" << 'PY'
import re
import subprocess
import sys

roadmap_path = sys.argv[1]
root = sys.argv[2]
text = open(roadmap_path, encoding="utf-8").read()

CLAIM_PHRASE = "stables listed through"
STATUS_RE = re.compile(r"Status \((\d{4})-(\d{2})-(\d{2})\)")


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

    Nightlies carry the vX.Y.Z-nightly.YYYYMMDD shape; the stable
    regex must not match them, and the Registry row's claims cite
    only stables.
    """
    return sorted(
        (t for t in tags if re.fullmatch(r"v\d+\.\d+\.\d+", t)),
        key=lambda t: [int(p) for p in t[1:].split(".")],
    )


def tag_date(tag):
    """The tag's creator (tagger/release-push) date as YYYY-MM-DD,
    or None when unreadable."""
    r = subprocess.run(
        ["git", "-C", root, "for-each-ref",
         f"refs/tags/{tag}",
         "--format=%(creatordate:format:%Y-%m-%d)"],
        capture_output=True, text=True,
    )
    out = r.stdout.strip()
    return out if re.fullmatch(r"\d{4}-\d{2}-\d{2}", out) else None


findings = []

# Locate the row by its claim phrase (the phrase is unique to the
# Registry row; the cadence row and the server.json suites read other
# surfaces). A missing phrase means the row was rewritten and this
# checker must be re-pinned in the same PR - a failure, never a skip.
row = None
for line in text.split("\n"):
    if CLAIM_PHRASE in line:
        row = line
        break
if row is None:
    findings.append(
        "the Registry row's 'stables listed through' claim is gone: a "
        "rewrite that drops or rewords the claim must update this "
        "checker in the same PR "
        "(scripts/__tests__/roadmap-registry-row-drift.test.sh)"
    )
    print("\n".join(findings))
    sys.exit(1)

tags = git_tags()
stables = stable_tags(tags)

if not stables:
    print(
        "roadmap-registry-row-drift: no stable tags in this checkout - "
        "the check is skipped here and asserted by CI (build-test.yml's "
        "build job checks out with fetch-depth: 0, issue #1649)"
    )
    sys.exit(0)

newest_tag = stables[-1]
newest_version = newest_tag[1:]  # strip the v

# Claim 1: "stables listed through `<V>`" - the cited version must
# equal the newest stable tag (v-prefix-insensitive). The #1513
# verify step proves listing at publish time, so a tag that exists
# and whose release went green is listed; a row naming an older
# stable is the one-stale-behind defect.
m = re.search(
    re.escape(CLAIM_PHRASE) + r"\s*`?v?(\d+\.\d+\.\d+)`?", row)
if m is None:
    findings.append(
        "the Registry row's 'stables listed through' claim does not "
        "carry a vX.Y.Z version: the claim was reworded; update the "
        "row and this checker's claim regex in the same PR"
    )
else:
    cited = m.group(1)
    if cited not in [t[1:] for t in stables]:
        findings.append(
            f"the Registry row says 'stables listed through {cited}' "
            f"but {cited} is not a stable tag in this repository: a "
            "version the repository never released is a typo or an "
            "aspirational claim; cite tags that exist"
        )
    elif cited != newest_version:
        findings.append(
            "the Registry row's 'stables listed through' claim is "
            f"stale: it names {cited} but the newest stable tag is "
            f"{newest_tag} - refresh the row in the same PR that "
            "follows a release (the #1513 verify step proves the "
            "newest stable is listed once its release went green)"
        )

# Claim 2: the Status stamp must not predate the newest stable tag's
# creator date. A stamp from before the newest stable shipped cannot
# be a current description of a row whose claim set includes it (the
# #1889 defect: stamp 2026-12-23 while v0.9.29 shipped Dec 27).
sm = STATUS_RE.search(row)
if sm is None:
    findings.append(
        "the Registry row carries no 'Status (YYYY-MM-DD)' stamp: the "
        "stamp is the claim this checker dates against the newest "
        "stable tag; restore it or update this checker in the same PR"
    )
else:
    stamp = sm.group(0)[len("Status ("):-1]
    tag_d = tag_date(newest_tag)
    if tag_d is None:
        findings.append(
            f"could not read tag {newest_tag}'s creator date: the tag "
            "shape changed; update this checker in the same PR"
        )
    elif stamp < tag_d:
        findings.append(
            f"the Registry row's Status stamp ({stamp}) predates the "
            f"newest stable tag {newest_tag} (created {tag_d}): a "
            "status stamped before that stable shipped cannot be a "
            "current description of the row - refresh the stamp with "
            "the row"
        )

if findings:
    print("\n".join(findings))
    sys.exit(1)

print(
    "roadmap-registry-row-drift: the Registry row's tag-derivable "
    f"claims match the newest stable tag {newest_tag}"
)
PY

check() {
  python3 "$CHECKER" "$1" "$2"
}

# ─── Build the synthetic repository ─────────────────────────────────────────
#
# A miniature repo with the exact shape the real defect had:
#   - four stable tags v1.0.0 .. v1.2.1, the newest (v1.2.1) created
#     2026-03-16, the one before (v1.2.0) 2026-03-15
#   - a ROADMAP.md carrying the Registry row's claim phrases
# The synthetic repo makes the mutation cases independent of the outer
# checkout's fetch depth: git init + local commits + local annotated
# tags, dates faked with GIT_COMMITTER_DATE/GIT_TAGGER_DATE so the
# creator dates are deterministic.

SYNREPO="$SANDBOX/repo"
git init --quiet "$SYNREPO"
git -C "$SYNREPO" config user.email "test@example.com"
git -C "$SYNREPO" config user.name "Registry Row Test"

syn_commit() {
  local when="$1" what="$2"
  echo "$what" > "$SYNREPO/f.txt"
  git -C "$SYNREPO" add -A
  GIT_COMMITTER_DATE="${when}T09:00:00 +0000" \
    GIT_AUTHOR_DATE="${when}T09:00:00 +0000" \
    git -C "$SYNREPO" commit --quiet -m "chore: $what"
}

syn_tag() {
  local tag="$1" when="$2"
  GIT_COMMITTER_DATE="${when}T05:00:00 +0000" \
    GIT_TAGGER_DATE="${when}T05:00:00 +0000" \
    git -C "$SYNREPO" tag -a "$tag" -m "release $tag"
}

syn_commit 2026-01-04 "c1"
syn_tag v1.0.0 2026-01-04
syn_commit 2026-02-08 "c2"
syn_tag v1.1.0 2026-02-08
syn_commit 2026-03-15 "c3"
syn_tag v1.2.0 2026-03-15
syn_commit 2026-03-16 "c4"
syn_tag v1.2.1 2026-03-16

# The Registry row for this repo. $1 = the "stables listed through"
# version, $2 = the Status stamp date, $3 = optional phrase override
# (empty string drops the claim phrase entirely).
write_syn_row() {
  local listed="${1:-1.2.1}"
  local stamped="${2:-2026-03-16}"
  # ${3+set} expansion: an explicitly-passed EMPTY third argument must
  # stay empty (the phrase-dropped case), so the :- default - which
  # fires on empty too - cannot be used here.
  local phrase="stables listed through"
  if [ "$#" -ge 3 ]; then
    phrase="$3"
  fi
  local claim=""
  if [ -n "$phrase" ]; then
    claim="; ${phrase} \`${listed}\`"
  fi
  cat > "$SYNREPO/ROADMAP.md" << MD
# Roadmap

## Near-term

- [x] Publish to the Registry — active since 2026-09-25. **Status (${stamped}): the entry is current** (newest listed version \`1.2.1-nightly.20260316\`${claim}). The registry receives every release.

## Current State
MD
}

echo ""
echo "roadmap-registry-row-drift (ROADMAP Registry row vs stable git tags)"
echo ""

# ─── Test 1: the one-stable-behind claim fails, the missing tag named ──────

echo "── synthetic: a row one stable behind the newest tag fails, missing tag named"

# The #1889 defect replayed: the row still says 1.2.0 while v1.2.1
# has shipped (stamped the day before, the exact real shape).
write_syn_row "1.2.0" "2026-03-15"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a one-stable-behind 'stables listed through' fails" "check passed on the stale claim"
else
  if grep -qF "v1.2.1" <<< "$out" && grep -qF "stale" <<< "$out"; then
    pass "a one-stable-behind 'stables listed through' fails, missing tag named"
  else
    fail "a one-stable-behind 'stables listed through' fails, missing tag named" "wrong output: $out"
  fi
fi

# ─── Test 2: the refreshed row passes ───────────────────────────────────────

echo "── synthetic: the row refreshed to the newest stable passes"

write_syn_row

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  if grep -qF "match the newest stable tag v1.2.1" <<< "$out"; then
    pass "the refreshed row passes, clean summary naming the tag"
  else
    fail "the refreshed row passes, clean summary naming the tag" "passed but wrong summary: $out"
  fi
else
  fail "the refreshed row passes, clean summary naming the tag" "$out"
fi

# ─── Test 3: a Status stamp predating the newest stable fails ──────────────

echo "── synthetic: a Status stamp predating the newest stable tag fails"

# The row's claim is current (1.2.1) but the stamp is four days old -
# the exact #1889 shape (stamp Dec 23, tag Dec 27).
write_syn_row "1.2.1" "2026-03-12"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a stamp predating the newest stable fails" "check passed on the predating stamp"
else
  if grep -qF "2026-03-16" <<< "$out" && grep -qF "predates" <<< "$out"; then
    pass "a stamp predating the newest stable fails, the tag's date named"
  else
    fail "a stamp predating the newest stable fails, the tag's date named" "wrong output: $out"
  fi
fi

# ─── Test 4: the claim phrase gone fails ────────────────────────────────────

echo "── synthetic: a row without the 'stables listed through' phrase fails"

write_syn_row "1.2.1" "2026-03-16" ""

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a row without the claim phrase fails" "check passed without the claim phrase"
else
  if grep -qF "stables listed through" <<< "$out" && grep -qF "gone" <<< "$out"; then
    pass "a row without the claim phrase fails, the phrase named"
  else
    fail "a row without the claim phrase fails, the phrase named" "wrong output: $out"
  fi
fi

# ─── Test 5: a stamp exactly on the tag's date passes ───────────────────────

echo "── synthetic: a Status stamp on the newest stable's own date passes"

# The stamp is a check date, and a same-day check is current.
write_syn_row "1.2.1" "2026-03-16"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  pass "a same-day Status stamp passes (the stamp is a check date)"
else
  fail "a same-day Status stamp passes (the stamp is a check date)" "$out"
fi

# ─── Test 6: a cited version that is not a tag fails on existence ──────────

echo "── synthetic: a cited version that is not a tag fails on existence"

write_syn_row "1.3.0" "2026-03-16"

if out="$(check "$SYNREPO/ROADMAP.md" "$SYNREPO")"; then
  fail "a phantom cited version fails" "check passed on the phantom version"
else
  if grep -qF "1.3.0" <<< "$out" && grep -qF "not a stable tag" <<< "$out"; then
    pass "a phantom cited version fails, the version named"
  else
    fail "a phantom cited version fails, the version named" "wrong output: $out"
  fi
fi

# ─── Test 7: a tagless checkout skips loudly, never a silent pass ───────────

echo "── synthetic: a tag-stripped checkout skips with a named notice"

NOTAGS="$SANDBOX/notags"
git clone --quiet --no-hardlinks "$SYNREPO" "$NOTAGS"
# The clone's working tree does not carry ROADMAP.md (the row writes
# above are uncommitted, the same shape the cadence suite's clone
# handles by copying the file across): write the current clean row
# into the clone so the only unverified claim is the tag-derived set
# (the state under test).
write_syn_row "1.2.1" "2026-03-16"
cp "$SYNREPO/ROADMAP.md" "$NOTAGS/ROADMAP.md"
if [ ! -f "$NOTAGS/ROADMAP.md" ]; then
  fail "a tag-stripped checkout skips with the notice named" "the clone lost ROADMAP.md: fixture setup broke"
else
  for t in $(git -C "$NOTAGS" tag -l); do
    git -C "$NOTAGS" tag -d "$t" >/dev/null
  done
  if out="$(check "$NOTAGS/ROADMAP.md" "$NOTAGS")"; then
    if grep -qF "no stable tags in this checkout" <<< "$out"; then
      pass "a tag-stripped checkout passes with the skip named in the summary"
    else
      fail "a tag-stripped checkout passes with the skip named in the summary" "passed but the skip is not named: $out"
    fi
  else
    fail "a tag-stripped checkout passes with the skip named in the summary" "$out"
  fi
fi

# ─── Test 8: the real tree, when the checkout can verify it ─────────────────

echo "── the real ROADMAP.md (full-checkout assertion, loud skip when shallow)"

if [ -z "$(git -C "$ROOT" tag -l 2>/dev/null)" ]; then
  skip "real-tree registry row: no tags in this checkout (shallow fetch); the checker itself was verified on the synthetic repo above. CI asserts the real tree: build-test.yml's build job checks out with fetch-depth: 0 (issue #1649), so this checkout is shallow for a reason other than the CI default - check how this checkout was made"
elif out="$(check "$ROADMAP" "$ROOT")"; then
  if grep -qF "match the newest stable tag" <<< "$out"; then
    pass "real tree is clean: the Registry row's claims match the newest stable tag"
  else
    pass "real tree is clean"
  fi
else
  fail "real tree is clean" "$out"
fi

rm -rf "$SANDBOX"
summary
