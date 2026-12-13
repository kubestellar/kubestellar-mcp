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
#
# Usage (the release workflow runs this between the version calculation
# and the tag push; see the "Changelog pre-flight" step in
# .github/workflows/release.yml):
#
#   TAG=v0.9.28 bash scripts/check-release-changelog.sh
#
# Exit codes: 0 release-ready, 1 changelog drift of either class,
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
if echo "$TAG" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+-[A-Za-z0-9.]+$'; then
  echo "check-release-changelog: TAG '${TAG}' carries a channel suffix - the curated changelog covers stable releases only, skipping" >&2
  exit 0
fi

if ! echo "$TAG" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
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

if [ "$ERRORS" -gt 0 ]; then
  echo "check-release-changelog: ${TAG} is not release-ready (${ERRORS} drift class(es))" >&2
  exit 1
fi

echo "check-release-changelog: OK - ${TAG} is release-ready: empty [Unreleased] and a matching CHANGELOG.md section"
exit 0
