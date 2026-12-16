#!/bin/bash
# scripts/fold-unreleased-changelog.sh
#
# Fold CHANGELOG.md's [Unreleased] entry bullets into the staged
# release section (issue #1676, the standing-mechanism half of the
# re-arming treadmill #1632/#1647/#1665/#1675 all recorded): this
# repository hand-writes its changelog bullets directly under
# [Unreleased] in each PR (no changelog.d/ fragments; see
# CONTRIBUTING.md, "Release notes and the changelog"), and between a
# promotion and its tag every merged PR with an operator-visible
# change re-arms the release pre-flight gate
# (scripts/check-release-changelog.sh, #1596/#1613) with nothing
# standing between armings to empty the block - four re-promotions in
# the two days before this script landed, each its own PR.
#
# The fold this script performs is the same act those one-shot
# re-promotion PRs performed (a6305ea is a working reference), reduced
# to its mechanical rule:
#
#   1. Resolve the STAGED section: the newest "## [vX.Y.Z]" heading
#      whose tag does not exist yet - the exact rule
#      changelog-tag-containment-drift.test.sh implements for its
#      pre-tag skip (#1628), the state the pre-flight gate REQUIRES
#      before the tag is pushed. The section creation itself (the
#      original promotion of a version heading into existence) stays a
#      deliberate pre-tag act this script never performs: the fold
#      only ever moves bullets into a section that already exists.
#      With no staged section (every version's tag exists - the
#      post-tag window), the fold is a NO-OP: there is nothing to fold
#      into, and the entries correctly stay under [Unreleased] for the
#      next promotion to create.
#   2. Move every entry bullet under [Unreleased] into the staged
#      section's MATCHING "### <Category>" block (the Keep a Changelog
#      set this file uses: Added / Changed / Fixed / Security), each
#      bullet appended after the block's last bullet. A category that
#      exists under [Unreleased] but not in the staged section is
#      created there after the section's last existing category, and a
#      created block always closes the section: when the section's
#      last existing category also receives bullets at that same tail
#      line, its bullets append to their own block first and the
#      created heading follows them (never the reverse - the created
#      heading would otherwise take the appended bullets with it).
#      Every entry bullet is single-line: a wrapped bullet (its
#      continuation lines are not "- " bullets) is refused, exit 2.
#   3. Leave [Unreleased] holding its subheadings but no bullets (the
#      shape every prior hand promotion left), so the pre-flight
#      gate's class-1 check (bullets under [Unreleased]) reads zero.
#   4. Idempotent: a re-run on a folded tree moves nothing (zero
#      bullets under [Unreleased]), exits 0, writes nothing.
#
# The script edits CHANGELOG.md IN PLACE by default and prints a
# one-line fold record on stdout. --dry-run prints the record and the
# would-be fold to stdout without writing. --check exits 1 when a fold
# is pending (bullets under [Unreleased] and a staged section exists)
# without writing, so CI or a by-hand caller can gate on the state.
#
# Exit codes: 0 folded, or nothing to fold (a clean window and a
# no-staged-section no-op alike - an empty window is the desired
# state, not an error), 1 a fold was pending under --check, 2 usage
# error or a malformed changelog shape the fold refuses to touch (a
# missing [Unreleased] heading, an unparsable version heading, a
# bullet with no category, a non-blank line under [Unreleased] that is
# neither a heading nor a "- " bullet - the wrapped-bullet shape whose
# continuation line would strand - a staged section with no category
# blocks).
# Malformed input must never fold silently.
#
# Usage:
#   scripts/fold-unreleased-changelog.sh [--dry-run|--check]
#
# Environment: none required. Offline and deterministic: no git
# network calls (tag existence is probed with the local ref store, the
# same source the containment suite reads), no Go toolchain.
#
# Requirements: bash 4+, grep, sed, awk. Paths resolve from the
# script's own location.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CHANGELOG="${REPO_ROOT}/CHANGELOG.md"

MODE="fold"
case "${1:-}" in
  '') ;;
  --dry-run) MODE="dry-run" ;;
  --check) MODE="check" ;;
  *)
    echo "Usage: $0 [--dry-run|--check]" >&2
    exit 2
    ;;
esac

if [ ! -f "$CHANGELOG" ]; then
  echo "fold-unreleased-changelog.sh: CHANGELOG.md not found at ${CHANGELOG}" >&2
  exit 2
fi

mapfile -t lines < "$CHANGELOG"

# --- locate the [Unreleased] block -----------------------------------------
# The block spans from its heading to the next "## [" level-2 heading
# or end of file (the same boundary check-release-changelog.sh reads).
UNRELEASED_IDX=-1
for i in "${!lines[@]}"; do
  if [ "${lines[$i]}" = "## [Unreleased]" ]; then
    UNRELEASED_IDX=$i
    break
  fi
done
if [ "$UNRELEASED_IDX" -lt 0 ]; then
  echo "fold-unreleased-changelog.sh: no '## [Unreleased]' heading in ${CHANGELOG}; refusing to fold" >&2
  exit 2
fi
BLOCK_END="${#lines[@]}"
for ((i = UNRELEASED_IDX + 1; i < ${#lines[@]}; i++)); do
  case "${lines[$i]}" in
    '## ['*']'*) BLOCK_END=$i; break ;;
  esac
done

# --- collect the [Unreleased] bullets and their categories ------------------
# A bullet belongs to the nearest preceding "### " heading inside the
# block. A bullet with no category is refused: the fold must not guess
# a destination for it (the same never-fold-silently rule the usage
# errors carry). A non-blank line that is neither a "### " heading nor
# a "- " bullet is refused for the same reason: the concrete shape is
# a wrapped bullet's continuation line, and both the collection here
# and the emit walk's drop arm match "- " lines only, so folding would
# move the bullet and strand its continuation under [Unreleased],
# where the pre-flight gate's class-1 check (it counts "- " lines)
# cannot see it - the fold would report clean while release-note
# content stayed behind. Every bullet in this repository's changelog
# is single-line; a wrapped one is refused rather than guessed at.
declare -A BULLETS_BY_CATEGORY
declare -A CATEGORY_SEEN
CATEGORY_ORDER=()
current_category=""
for ((i = UNRELEASED_IDX + 1; i < BLOCK_END; i++)); do
  line="${lines[$i]}"
  case "$line" in
    '### '*)
      current_category="${line#\#\#\# }"
      # A repeated category heading accumulates into the SAME bucket
      # (markdown treats two identical headings as one logical
      # section): recording the category twice in CATEGORY_ORDER
      # would emit its bullets at two insertion points and duplicate
      # them - the exact defect the script's own first live run
      # exposed when [Unreleased] carried two "### Added" headings.
      if [ -z "${CATEGORY_SEEN[$current_category]:-}" ]; then
        CATEGORY_SEEN["$current_category"]=1
        CATEGORY_ORDER+=("$current_category")
      fi
      ;;
    '- '*)
      if [ -z "$current_category" ]; then
        echo "fold-unreleased-changelog.sh: a bullet with no '### <Category>' heading under [Unreleased] (line $((i + 1))): '${line:0:60}...'; refusing to guess a destination" >&2
        exit 2
      fi
      BULLETS_BY_CATEGORY["$current_category"]+="${line}"$'\n'
      ;;
    *)
      # Blank lines structure the block and stay; any other line is a
      # shape the fold's "- "-only model cannot move faithfully.
      if [ -n "$line" ]; then
        echo "fold-unreleased-changelog.sh: a line under [Unreleased] that is neither a '### <Category>' heading nor a '- ' bullet (line $((i + 1))): '${line:0:60}...'; a wrapped bullet would leave this line stranded under [Unreleased] where the pre-flight gate cannot see it; refusing to fold" >&2
        exit 2
      fi
      ;;
  esac
done

UNRELEASED_BULLET_COUNT=0
for c in "${CATEGORY_ORDER[@]:-}"; do
  [ -n "${c:-}" ] || continue
  [ -n "${BULLETS_BY_CATEGORY[$c]:-}" ] || continue
  n=$(printf '%s' "${BULLETS_BY_CATEGORY[$c]}" | grep -c '^' || true)
  UNRELEASED_BULLET_COUNT=$((UNRELEASED_BULLET_COUNT + n))
done

# --- resolve the staged section ----------------------------------------------
# The newest "## [vX.Y.Z]" heading whose tag does not exist yet (the
# #1628 pre-tag skip rule). The changelog is newest-first, so the
# FIRST version heading in file order is the newest; when its tag is
# absent the section is staged, and when its tag exists no section is
# staged (every later heading is older still). A missing tag is probed
# with the local ref store (git rev-parse on refs/tags/<v>), never a
# network call. An unparsable version heading is refused.
STAGED_TAG=""
STAGED_IDX=-1
for ((i = 0; i < ${#lines[@]}; i++)); do
  heading="${lines[$i]}"
  case "$heading" in
    '## ['v*']'*)
      tag="$(printf '%s\n' "$heading" | sed -n 's/^## \[\(v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)\].*/\1/p')"
      if [ -z "$tag" ]; then
        echo "fold-unreleased-changelog.sh: unparsable version heading at line $((i + 1)): '${heading}'; refusing to fold" >&2
        exit 2
      fi
      if ! git -C "$REPO_ROOT" rev-parse --verify --quiet "refs/tags/${tag}" >/dev/null 2>&1; then
        STAGED_TAG="$tag"
        STAGED_IDX=$i
      fi
      break
      ;;
  esac
done

fold_record() {
  # fold_record <status> <folded-count>
  printf 'UNRELEASED_FOLD_SUMMARY: {"status":"%s","unreleased_bullets":%d,"staged_section":"%s","folded_bullets":%d}\n' \
    "$1" "$UNRELEASED_BULLET_COUNT" "${STAGED_TAG:-none}" "$2"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '### Unreleased fold\n\n' >> "$GITHUB_STEP_SUMMARY"
    printf '| status | unreleased_bullets | staged_section | folded_bullets |\n' >> "$GITHUB_STEP_SUMMARY"
    printf '|--------|--------------------|----------------|----------------|\n' >> "$GITHUB_STEP_SUMMARY"
    printf '| %s | %s | %s | %s |\n' "$1" "$UNRELEASED_BULLET_COUNT" "${STAGED_TAG:-none}" "$2" >> "$GITHUB_STEP_SUMMARY"
  fi
}

# --- the no-op exits ---------------------------------------------------------
if [ "$STAGED_IDX" -lt 0 ]; then
  # Post-tag window (every version's tag exists): entries stay under
  # [Unreleased] for the next promotion to create. Never an error -
  # the same polarity a clean window carries.
  if [ "$UNRELEASED_BULLET_COUNT" -gt 0 ]; then
    fold_record "no_staged_section" 0
  else
    fold_record "clean" 0
  fi
  exit 0
fi

if [ "$UNRELEASED_BULLET_COUNT" -eq 0 ]; then
  fold_record "clean" 0
  exit 0
fi

if [ "$MODE" = "check" ]; then
  fold_record "pending" 0
  exit 1
fi

# --- perform the fold ---------------------------------------------------------
# The staged section's span: from its heading to the next "## "
# heading (or end of file).
STAGED_END="${#lines[@]}"
for ((i = STAGED_IDX + 1; i < ${#lines[@]}; i++)); do
  case "${lines[$i]}" in
    '## ['*']'*) STAGED_END=$i; break ;;
  esac
done

# Category blocks in the staged section: name -> heading line index.
# A section with no category block is refused: the fold would have to
# invent the section's structure.
declare -A SECTION_CATEGORY_IDX
SECTION_CATEGORY_ORDER=()
for ((i = STAGED_IDX + 1; i < STAGED_END; i++)); do
  case "${lines[$i]}" in
    '### '*)
      name="${lines[$i]#\#\#\# }"
      SECTION_CATEGORY_IDX["$name"]=$i
      SECTION_CATEGORY_ORDER+=("$name")
      ;;
  esac
done
if [ "${#SECTION_CATEGORY_ORDER[@]}" -eq 0 ]; then
  echo "fold-unreleased-changelog.sh: the staged section '## [${STAGED_TAG}]' carries no '### <Category>' block; refusing to fold" >&2
  exit 2
fi

# Per category, the insertion index inside the section: after the
# block's last bullet, or directly under its heading when the block is
# empty. Categories absent from the section append after the section's
# last category block's content, in [Unreleased]'s own category order.
declare -A INSERT_AT
declare -A INSERT_IS_HEADING_ADJACENT
for c in "${CATEGORY_ORDER[@]:-}"; do
  [ -n "${c:-}" ] || continue
  [ -n "${BULLETS_BY_CATEGORY[$c]:-}" ] || continue
  if [ -n "${SECTION_CATEGORY_IDX[$c]:-}" ]; then
    start="${SECTION_CATEGORY_IDX[$c]}"
    last="$start"
    for ((j = start + 1; j < STAGED_END; j++)); do
      case "${lines[$j]}" in
        '### '*|'## '*) break ;;
        '- '*) last=$j ;;
      esac
    done
    INSERT_AT["$c"]=$last
  else
    # A category the section lacks: create it after the section's last
    # content line (skipping back over trailing blank lines), emitting
    # a blank line, the new "### <Category>" heading, then the
    # bullets - the same shape an empty block carries under
    # [Unreleased].
    tail_idx="$((STAGED_END - 1))"
    while [ "$tail_idx" -gt "$STAGED_IDX" ] && [ -z "${lines[$tail_idx]}" ]; do
      tail_idx=$((tail_idx - 1))
    done
    INSERT_AT["$c"]="$tail_idx"
    INSERT_IS_HEADING_ADJACENT["$c"]=1
  fi
done

# The emit walk: one pass over the original lines, dropping the
# [Unreleased] bullets, and emitting each staged-section category's
# folded bullets at its insertion point. A created category emits a
# blank line and its heading before its bullets. Insertions at the
# same index are ordered existing-category first, created-category
# last: a created category resolves to the section's tail line (the
# last content line of the section's last category), which is exactly
# where a section-present category whose last bullet sits on that line
# also inserts - emitting the created heading first (CATEGORY_ORDER
# order, [Unreleased]'s own category sequence) would strand that
# category's folded bullets under the created heading. Existing blocks
# append in place first; a created block always closes the section.
NEW_CONTENT=""
emit() { NEW_CONTENT+="$1"$'\n'; }

# emit_insertions_at <line-index> <created-last:0|1>
# Emits every category's insertion anchored at the given line index.
# With created-last=0 only the categories the section already carries
# fire; with 1 only the created ones do.
emit_insertions_at() {
  local idx="$1" created_last="$2" c
  for c in "${CATEGORY_ORDER[@]:-}"; do
    [ -n "${c:-}" ] || continue
    [ -n "${BULLETS_BY_CATEGORY[$c]:-}" ] || continue
    [ "${INSERT_AT[$c]:-}" = "$idx" ] || continue
    if [ "$created_last" = 1 ]; then
      [ -n "${INSERT_IS_HEADING_ADJACENT[$c]:-}" ] || continue
    else
      [ -n "${INSERT_IS_HEADING_ADJACENT[$c]:-}" ] && continue
    fi
    if [ -n "${INSERT_IS_HEADING_ADJACENT[$c]:-}" ]; then
      emit ""
      emit "### ${c}"
    fi
    while IFS= read -r bullet; do
      [ -n "$bullet" ] && emit "$bullet"
    done <<< "${BULLETS_BY_CATEGORY[$c]}"
  done
}

for ((i = 0; i < ${#lines[@]}; i++)); do
  line="${lines[$i]}"

  # Drop the [Unreleased] block's bullets (they re-emit under the
  # staged section); keep the block's headings and blank lines.
  if [ "$i" -gt "$UNRELEASED_IDX" ] && [ "$i" -lt "$BLOCK_END" ]; then
    case "$line" in
      '- '*) continue ;;
    esac
  fi

  emit "$line"

  # After emitting the line a category's bullets insert at, emit the
  # category's bullets: the section's own categories first, then any
  # created category (a created block closes the section, so it can
  # never take another category's bullets with it).
  emit_insertions_at "$i" 0
  emit_insertions_at "$i" 1
done

FOLDED=0
for c in "${CATEGORY_ORDER[@]:-}"; do
  [ -n "${c:-}" ] || continue
  [ -n "${BULLETS_BY_CATEGORY[$c]:-}" ] || continue
  n=$(printf '%s' "${BULLETS_BY_CATEGORY[$c]}" | grep -c '^' || true)
  FOLDED=$((FOLDED + n))
done

if [ "$MODE" = "dry-run" ]; then
  fold_record "folded_dry_run" "$FOLDED"
  printf 'Dry run: the fold below was NOT written.\n'
  printf '%s' "$NEW_CONTENT"
  exit 0
fi

if ! printf '%s' "$NEW_CONTENT" > "$CHANGELOG"; then
  echo "fold-unreleased-changelog.sh: writing ${CHANGELOG} failed" >&2
  exit 2
fi
fold_record "folded" "$FOLDED"
exit 0
