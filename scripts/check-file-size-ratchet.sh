#!/bin/bash
# scripts/check-file-size-ratchet.sh
#
# Per-file line-count ceiling for the repository's hot files: scripts,
# test suites and runbooks. Hot files accrete one mode/section per
# landing, become the hottest merge surface in the repo, get split by
# hand, and immediately start regrowing (the split-regrow-resplit loop
# the gate proposal on issue #1611's fold comment documented across 11
# instances in 5 repos; this repository's own
# runbooks/mcp-server-operations/ci-incidents-and-escalation.md
# regrew past its own split size within six days). This ratchet makes
# the 12th instance impossible to merge unnoticed: a PR that pushes a
# listed file past its recorded ceiling fails here, in the battery that
# already runs.
#
# Contract (the accepted ratchet shape, per the jscpd and
# coverage-ratchet rulings):
#   - ceilings may be LOWERED at any time (a split lowers its own
#     ceiling in the same PR);
#   - a ceiling may never be RAISED without shrinking the file first;
#   - raising a ceiling by deleting the manifest row instead is caught
#     by --strict mode: every file that already exceeds the
#     would-be-default ceiling (see DEFAULT_CEILING) must stay listed.
#
# Usage:
#   scripts/check-file-size-ratchet.sh <manifest> [repo-root] [--strict]
#
# Manifest format (one row per watched file):
#   <path-relative-to-repo-root> <max-lines>
# Lines beginning with # and blank lines are ignored.
#
# Exit codes: 0 pass, 1 any over-ceiling or manifest defect, 2 usage.

set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 3 ]; then
  echo "Usage: $0 <manifest> [repo-root] [--strict]" >&2
  exit 2
fi

# Argument parsing (#1808): the strict flag is accepted in ANY trailing
# position and the optional repo root is the first non-flag argument
# after the manifest, so the documented two-argument form
# `<manifest> --strict` behaves exactly like `<manifest> <root> --strict`.
# The original positional parser bound the root to $2 and the flag to
# $3, so `<manifest> --strict` set the repo root to the literal string
# `--strict` (every row then failed as "names a missing file", a red
# herring naming every watched file) while STRICT stayed false - the
# completeness arm that catches a hot file being un-watched by deleting
# its manifest row silently never ran in that form. Positionally
# independent parsing makes all documented shapes equivalent without
# changing the manifest format, the exit codes, or the default-root
# resolution (still the checker's own repo when no root is passed).
MANIFEST=""
EXPLICIT_ROOT=""
STRICT="false"
for arg in "$@"; do
  case "$arg" in
    --strict|strict)
      STRICT="true"
      ;;
    *)
      if [ -z "$MANIFEST" ]; then
        MANIFEST="$arg"
      elif [ -z "$EXPLICIT_ROOT" ]; then
        EXPLICIT_ROOT="$arg"
      else
        echo "Usage: $0 <manifest> [repo-root] [--strict]" >&2
        exit 2
      fi
      ;;
  esac
done
if [ -z "$MANIFEST" ]; then
  echo "Usage: $0 <manifest> [repo-root] [--strict]" >&2
  exit 2
fi
REPO_ROOT="${EXPLICIT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"

if [ ! -f "$MANIFEST" ]; then
  echo "file-size-ratchet: manifest not found: $MANIFEST" >&2
  exit 2
fi

# The seed ceiling for a file nobody listed yet. High enough that only
# genuinely hot files trip it (the battery's median suite is ~200
# lines; the largest non-hot script is 389), low enough that a new
# 1000-line landing cannot arrive unlisted in strict mode.
DEFAULT_CEILING=800

FAILURES=0
ROWS=0

is_number() {
  case "${1:-}" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

manifest_fail() {
  echo "file-size-ratchet: $1" >&2
  FAILURES=$((FAILURES + 1))
}

while IFS= read -r line || [ -n "$line" ]; do
  # Strip comments and blank lines.
  case "$line" in
    ''|'#'*) continue ;;
  esac
  path="$(echo "$line" | awk '{print $1}')"
  ceiling="$(echo "$line" | awk '{print $2}')"

  if [ -z "$path" ] || [ -z "$ceiling" ]; then
    manifest_fail "malformed row (need '<path> <max-lines>'): $line"
    continue
  fi
  if ! is_number "$ceiling"; then
    manifest_fail "ceiling is not a positive integer: $line"
    continue
  fi
  ROWS=$((ROWS + 1))

  target="$REPO_ROOT/$path"
  if [ ! -f "$target" ]; then
    manifest_fail "manifest row names a missing file (remove or repoint the row after a split): $path"
    continue
  fi

  actual=$(wc -l < "$target")
  if [ "$actual" -gt "$ceiling" ]; then
    echo "::error file=$path::file-size-ratchet: $path is $actual lines, over its $ceiling-line ceiling (split the file and lower the ceiling in the same PR, or move content out)"
    FAILURES=$((FAILURES + 1))
  fi
done < "$MANIFEST"

# Strict mode: every sizeable file in the watched classes must be
# listed, so deleting a manifest row cannot silently un-watch a hot
# file (the ratchet-only-tightens rule, the same completeness arm
# check-go-ratchet-completeness.sh enforces for coverage). The walk
# reaches scripts/lib at any depth (recursively): a split that moves
# a hot file's bulk into a sub-directory - the #1796 patrol split
# moved 2472 of the 2871-line entry into scripts/lib/ - must not
# leave the moved files un-watched, the directory-shaped equivalent
# of deleting the row.
if [ "$STRICT" = "true" ]; then
  LISTED_PATHS="$(awk '!/^($|#)/ {print $1}' "$MANIFEST")"
  while IFS= read -r hot; do
    [ -z "$hot" ] && continue
    if ! grep -qx "$hot" <<< "$LISTED_PATHS"; then
      echo "::error file=$hot::file-size-ratchet (strict): $hot exceeds the ${DEFAULT_CEILING}-line default ceiling but has no manifest row (a hot file cannot be un-watched by deleting its row)"
      FAILURES=$((FAILURES + 1))
    fi
  done < <({
    find "$REPO_ROOT/scripts" -maxdepth 1 -type f \( -name '*.sh' -o -name '*.py' -o -name '*.mjs' \) 2>/dev/null
    find "$REPO_ROOT/scripts/__tests__" -maxdepth 1 -type f 2>/dev/null
    find "$REPO_ROOT/scripts/lib" -type f \( -name '*.sh' -o -name '*.py' -o -name '*.mjs' \) 2>/dev/null
    find "$REPO_ROOT/runbooks" -type f -name '*.md' 2>/dev/null
  } | while IFS= read -r f; do
    lines=$(wc -l < "$f")
    [ "$lines" -gt "$DEFAULT_CEILING" ] && echo "${f#"$REPO_ROOT"/}"
  done)
fi

if [ "$FAILURES" -gt 0 ]; then
  echo "file-size-ratchet: $FAILURES failure(s) across $ROWS manifest row(s)" >&2
  exit 1
fi

echo "file-size-ratchet: OK ($ROWS row(s) checked, all within ceiling)"
