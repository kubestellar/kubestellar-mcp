#!/bin/bash
# scripts/check-release-changelog.sh
#
# Release-time pre-flight for the changelog discipline (kubestellar-mcp#1596,
# the port of console#25389's gate to this repository's no-fragment flow):
# fails when a stable release is about to be cut from a state where the
# curated changelog does not reflect the code being tagged.
#
# The failure modes this guards (the first observed at v0.9.27, recorded in
# #1596):
#
#   1. UNPROMOTED [Unreleased] ENTRIES - CHANGELOG.md's [Unreleased]
#      section still holds entry bullets at tag time. This repository
#      hand-writes bullets directly under [Unreleased] in each PR (no
#      changelog.d/; see CONTRIBUTING.md, "Release notes and the
#      changelog"), and the promotion to the release heading is a manual
#      pre-tag act. A tag cut with bullets still under [Unreleased]
#      releases work the changelog does not record under the version
#      heading consumers read.
#   2. MISSING VERSION SECTION - CHANGELOG.md has no "## [vX.Y.Z]"
#      heading for the tag being cut. The [Unreleased] promotion was not
#      performed, so the release ships with GoReleaser's auto-generated
#      commit-subject notes instead of the curated record - the exact
#      gap that produced v0.9.27's release notes (a commit list, while
#      the curated 59-bullet record sat under [Unreleased], invisible).
#   3. MALFORMED VERSION HEADING - the "## [vX.Y.Z]" heading line for
#      the tag being cut does not read "## [vX.Y.Z] - YYYY-MM-DD" with
#      exactly one date. Observed on main before v0.9.28's tag: commit
#      f869365 (PR #1674) rewrote the heading to "## [v0.9.28] -
#      2026-12-20 - 2026-12-20" while appending its [Unreleased] bullet,
#      and neither class could see it - class 2 greps the bracketed
#      version as a substring (a match inside a doubled heading passes)
#      and class 1 counts bullets, not heading shape - so the malformed
#      heading would have shipped silently into the version line
#      consumers read. Historical sections are out of scope, the same
#      scoping class 2 uses: this gate protects the release about to be
#      cut, not the archive.
#
# Usage (the release workflow runs this between the version calculation
# and the tag push; see the "Changelog pre-flight" step in
# .github/workflows/release.yml):
#
#   TAG=v0.9.28 bash scripts/check-release-changelog.sh
#
# Exit codes: 0 release-ready, 1 changelog drift of any class,
# 2 usage error (TAG missing or malformed).
#
# Requirements: bash 4+, grep, awk. Offline and deterministic: no git
# network calls, no Go toolchain. Paths resolve from the script's own
# location.

set -uo pipefail

# ============================================================================
# Locate the repo root and the artifact under check
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CHANGELOG="${REPO_ROOT}/CHANGELOG.md"

# ============================================================================
# Arguments
# ============================================================================

TAG="${TAG:-${1:-}}"

if [ -z "$TAG" ]; then
  echo "check-release-changelog: TAG is required (env or \$1), e.g. TAG=v0.9.28 bash scripts/check-release-changelog.sh" >&2
  exit 2
fi

# A stable tag looks like vX.Y.Z. Nightly tags (vX.Y.Z-nightly.YYYYMMDD)
# are channel artifacts: the changelog covers stable releases only
# (CONTRIBUTING.md, "Nightly prereleases are never listed individually"),
# so they are out of scope by design and the check exits 0 for them
# rather than failing a nightly on a discipline that does not apply.
if grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+-[A-Za-z0-9.]+$' <<<"$TAG"; then
  echo "check-release-changelog: TAG '${TAG}' carries a channel suffix - the curated changelog covers stable releases only, skipping" >&2
  exit 0
fi

if ! grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' <<<"$TAG"; then
  echo "check-release-changelog: TAG '${TAG}' does not look like a stable version tag (expected vX.Y.Z)" >&2
  exit 2
fi

if [ ! -f "$CHANGELOG" ]; then
  echo "check-release-changelog: CHANGELOG.md not found at ${CHANGELOG}" >&2
  exit 2
fi

# ============================================================================
# Class 2: the tag's section exists in CHANGELOG.md
# ============================================================================

SECTION="## [${TAG}]"
if grep -Fq "$SECTION" "$CHANGELOG"; then
  SECTION_PRESENT=1
else
  SECTION_PRESENT=0
fi

# ============================================================================
# Class 3: the tag's section heading, when present, carries exactly one
# date in the house shape "## [vX.Y.Z] - YYYY-MM-DD"
# ============================================================================
# Every version heading in this file's history carries exactly one date
# suffix; the doubled-date variant ("## [v0.9.28] - 2026-12-20 -
# 2026-12-20", introduced by PR #1674's heading rewrite and caught only by
# hand) is a malformed version line that classes 1 and 2 cannot see (see
# the header). The check matches the heading's FULL line against the
# expected shape - a heading present but malformed fails here, while
# class 2 separately reports the absent case. A heading for a different
# version with a malformed date is out of scope: this gate protects the
# release being cut, and the containment suite owns historical sections.

SECTION_LINE_OK=1
SECTION_LINE_ACTUAL=""
while IFS= read -r line; do
  case "$line" in
    "${SECTION}"*)
      # the tag's own heading in ANY shape (dated, doubled, bare, or
      # carrying trailing junk) - record it and stop reading; the regex
      # below decides whether the shape is the house form. The prefix
      # glob anchors at the line's first character, so a bullet that
      # merely mentions the heading mid-sentence never matches, and the
      # closing bracket in the pattern keeps a longer version from
      # matching a shorter tag's prefix ("## [v0.9.2]" does not match
      # "## [v0.9.28] - ..."). The scan covers the whole file: the
      # changelog is newest-first, so a section for an older tag being
      # re-checked sits below every newer version heading.
      SECTION_LINE_ACTUAL="$line"
      break
      ;;
  esac
done < "$CHANGELOG"

if [ -n "$SECTION_LINE_ACTUAL" ]; then
  # The expected shape, as an ERE: the version's dots and brackets are
  # escaped (an unescaped "## [v0.9.28]" reads as a bracket expression
  # matching one char from v/0/9/./2/8, which never matches the literal
  # heading), then exactly one " - YYYY-MM-DD" suffix and end of line -
  # a doubled or absent date fails, a trailing character of any kind
  # fails.
  SECTION_ESCAPED="## \\[${TAG//./\\.}\\]"
  if ! grep -Eq "^${SECTION_ESCAPED} - [0-9]{4}-[0-9]{2}-[0-9]{2}$" <<<"$SECTION_LINE_ACTUAL"; then
    SECTION_LINE_OK=0
  fi
fi

# ============================================================================
# Class 1: [Unreleased] carries no entry bullets
# ============================================================================
# The [Unreleased] block spans from its heading to the next "## [" level-2
# heading (the next released section) or end of file. An entry bullet is a
# line starting with "- " (the house style: one bullet per user-visible
# change, Keep a Changelog categories are level-3 headings and are not
# bullets). Subsection headings alone are fine - a fully promoted tree can
# keep empty category headings under [Unreleased].

UNRELEASED_BULLETS=0
IN_UNRELEASED=0
while IFS= read -r line; do
  case "$line" in
    '## [Unreleased]')
      IN_UNRELEASED=1
      ;;
    '## ['*']'*)
      # any other level-2 version heading ends the block (the heading
      # carries the version's date suffix: "## [vX.Y.Z] - YYYY-MM-DD")
      if [ "$IN_UNRELEASED" -eq 1 ]; then
        break
      fi
      ;;
    '- '*)
      if [ "$IN_UNRELEASED" -eq 1 ]; then
        UNRELEASED_BULLETS=$((UNRELEASED_BULLETS + 1))
      fi
      ;;
  esac
done < "$CHANGELOG"

# ============================================================================
# Verdict
# ============================================================================

ERRORS=0

if [ "$UNRELEASED_BULLETS" -gt 0 ]; then
  echo "check-release-changelog: ${UNRELEASED_BULLETS} entry bullet(s) still under [Unreleased] - promote them under '${SECTION}' before tagging ${TAG} (see CONTRIBUTING.md, 'Release notes and the changelog')" >&2
  ERRORS=$((ERRORS + 1))
fi

if [ "$SECTION_PRESENT" -eq 0 ]; then
  echo "check-release-changelog: CHANGELOG.md has no '${SECTION}' section - perform the [Unreleased] promotion before tagging ${TAG} (see CONTRIBUTING.md, 'Release notes and the changelog')" >&2
  ERRORS=$((ERRORS + 1))
fi

if [ "$SECTION_LINE_OK" -eq 0 ]; then
  echo "check-release-changelog: the '${SECTION}' heading is malformed - expected '${SECTION} - YYYY-MM-DD' with exactly one date, found: ${SECTION_LINE_ACTUAL}" >&2
  ERRORS=$((ERRORS + 1))
fi

if [ "$ERRORS" -gt 0 ]; then
  echo "check-release-changelog: ${TAG} is not release-ready (${ERRORS} drift class(es))" >&2
  exit 1
fi

echo "check-release-changelog: OK - ${TAG} is release-ready: empty [Unreleased] and a matching CHANGELOG.md section"
exit 0
