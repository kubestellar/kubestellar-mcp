#!/bin/bash
# scripts/refresh-roadmap-cadence-row.sh
#
# Refresh ROADMAP.md's "Release cadence" row from the repository's own
# stable git tags (issue #1902, the automation half of the
# roadmap-cadence-drift gate's lifecycle).
#
# The gate (scripts/__tests__/roadmap-cadence-drift.test.sh, #1815)
# holds the row's parenthetical to the three most recent stable tags,
# but nothing refreshed the row at release time, so every Sunday the
# 06:04 build-test scheduled run reddened on unchanged main until a
# hand refresh landed (the proven 2026-12-27 loop: 05:09 tag, 06:04
# red run, auto-issue, agent dispatch, hand PR, 09:56 green - ~3.5
# hours of red on a fully successful release, every week).
#
# This script performs the refresh the gate demands, mechanically:
#   1. derive the three most recent stable tags (vX.Y.Z, no -nightly.
#      suffix) from `git for-each-ref refs/tags` - the same derivation
#      the gate's checker performs;
#   2. read each tag's creator date (the release bot's push date, the
#      annotated tag object's date), month/day only - the same date
#      convention the row carries today;
#   3. rewrite the row's parenthetical in place, preserving the row's
#      ✅ tick, the "Weekly stable" lead, the "plus nightlies" tail and
#      every other column of the table cell.
#
# Idempotent: a row already matching the derivation writes nothing and
# exits 0. `--check` exits 1 (printing the would-be row) when a refresh
# is pending, 0 when clean - the same contract
# fold-unreleased-changelog.sh carries for its own window.
#
# Wiring: release.yml invokes this script after the tag push (the
# "Refresh roadmap cadence row" step, stable releases only), so the
# tag and the row land in the same event and the 06:04 Sunday run
# finds the row current. The push goes through a dated branch + PR
# (the changelog fold's publishing path, kubestellar/console#25882:
# main requires build-gate on every direct push).
#
# Pinned by scripts/__tests__/refresh-roadmap-cadence-row.test.sh
# against a synthetic repository (the same shape the drift suite
# uses): red-first on a stale row, green on the refreshed one,
# idempotence, --check polarity, and the row-shape preservation.
#
# Usage:
#   bash scripts/refresh-roadmap-cadence-row.sh [--check] [--dry-run]
#
# Requirements: bash 4+, git. No network.

set -euo pipefail

CHECK=false
DRY_RUN=false
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=true ;;
    --dry-run) DRY_RUN=true ;;
    *)
      echo "refresh-roadmap-cadence-row.sh: unknown argument: $arg" >&2
      echo "usage: bash scripts/refresh-roadmap-cadence-row.sh [--check] [--dry-run]" >&2
      exit 2
      ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROADMAP="$ROOT/ROADMAP.md"

if [ ! -f "$ROADMAP" ]; then
  echo "refresh-roadmap-cadence-row.sh: ROADMAP.md not found at $ROADMAP" >&2
  exit 2
fi

ROW_PREFIX="| Release cadence |"

# The three most recent stable tags and their creator dates. The row's
# date convention: the tagger (release-push) date, "Mon D" with the
# day unpadded ("Dec 6", never "Dec 06") - the shape the drift gate's
# checker parses.
mapfile -t STABLES < <(
  git -C "$ROOT" for-each-ref refs/tags \
    --format='%(refname:short)' \
    --sort=version:refname \
    | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
    | tail -3
)
if [ "${#STABLES[@]}" -ne 3 ]; then
  echo "refresh-roadmap-cadence-row.sh: expected at least 3 stable tags, found ${#STABLES[@]}: cannot derive the cadence tail" >&2
  exit 2
fi

TAIL_PARTS=()
for tag in "${STABLES[@]}"; do
  dm="$(git -C "$ROOT" for-each-ref "refs/tags/$tag" --format='%(creatordate:format:%b %e)')"
  # %(creatordate:format:%b %e) renders the day space-padded ("Dec  6");
  # the row's convention is unpadded, so squeeze and trim.
  dm="$(printf '%s' "$dm" | tr -s ' ' ' ')"
  if [ -z "$dm" ]; then
    echo "refresh-roadmap-cadence-row.sh: could not read creator date of $tag" >&2
    exit 2
  fi
  TAIL_PARTS+=("$tag $dm")
done
NEW_TAIL="$(printf '%s, ' "${TAIL_PARTS[@]}")"
NEW_TAIL="${NEW_TAIL%, }"

# The row rewrite: locate the row by its table-cell prefix (the same
# anchor the drift gate's checker uses), replace only the three
# "vX.Y.Z Mon D" pairs inside its parenthetical, and leave the tick,
# the lead and the tail clause untouched.
ROW_REWRITTEN=false
NEW_ROADMAP="$(mktemp /tmp/roadmap-cadence-refresh.XXXXXX)"
trap 'rm -f "$NEW_ROADMAP"' EXIT
while IFS= read -r line || [ -n "$line" ]; do
  if [ "${line#"$ROW_PREFIX"}" != "$line" ]; then
    # Extract the current parenthetical's tail and replace it.
    OLD_TAIL="$(printf '%s' "$line" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+ [A-Z][a-z]{2} [0-9]{1,2}(, v[0-9]+\.[0-9]+\.[0-9]+ [A-Z][a-z]{2} [0-9]{1,2})*' || true)"
    if [ -z "$OLD_TAIL" ]; then
      echo "refresh-roadmap-cadence-row.sh: the Release cadence row carries no parseable stable tail: $line" >&2
      exit 2
    fi
    if [ "$OLD_TAIL" = "$NEW_TAIL" ]; then
      echo "roadmap-cadence-refresh: the Release cadence row already matches the three most recent stable tags ($NEW_TAIL)"
      if [ "$CHECK" = "true" ]; then
        exit 0
      fi
      exit 0
    fi
    NEW_LINE="${line/"$OLD_TAIL"/"$NEW_TAIL"}"
    printf '%s\n' "$NEW_LINE" >> "$NEW_ROADMAP"
    ROW_REWRITTEN=true
    continue
  fi
  printf '%s\n' "$line" >> "$NEW_ROADMAP"
done < "$ROADMAP"

if [ "$ROW_REWRITTEN" != "true" ]; then
  echo "refresh-roadmap-cadence-row.sh: the Release cadence row is gone from ROADMAP.md" >&2
  exit 2
fi

if [ "$CHECK" = "true" ]; then
  echo "roadmap-cadence-refresh: a refresh is pending (the row cites the tail the tags replaced)"
  echo "  would-be row tail: $NEW_TAIL"
  exit 1
fi

if [ "$DRY_RUN" = "true" ]; then
  echo "roadmap-cadence-refresh (dry run): would rewrite the row's tail to: $NEW_TAIL"
  exit 0
fi

mv "$NEW_ROADMAP" "$ROADMAP"
trap - EXIT
echo "roadmap-cadence-refresh: rewrote the Release cadence row's tail to: $NEW_TAIL"
