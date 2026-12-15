#!/bin/bash
# scripts/check-go-coverage-ratchet.sh
#
# Enforces total and optional per-package Go coverage ratchets against a
# generated coverprofile. Coverage may rise above the stored floors, but it
# must never drop below them.
#
# It also detects stale floors (the ceiling half of the ratchet): a floor
# whose measured coverage exceeds it by more than STALE_FLOOR_TOLERANCE
# points names the exact lock-in to make, so the silent-tolerance window a
# stale floor opens (a regression can fall all the way back to the old
# floor before this gate catches it) cannot grow unbounded. Enforcement of
# the ceiling is warning-only until a maintainer flips ENFORCE_STALE_FLOORS
# below, per the accepted ruling on console-kb#4123 ("approve as a ratchet:
# record the baseline now, fail only on increases, warning-only for one
# release then enforce").
#
# Usage:
#   ./scripts/check-go-coverage-ratchet.sh <coverprofile> <total-threshold-file> [package-threshold-file] [report-file]

set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 4 ]; then
  echo "Usage: $0 <coverprofile> <total-threshold-file> [package-threshold-file] [report-file]" >&2
  exit 1
fi

COVERPROFILE="$1"
TOTAL_THRESHOLD_FILE="$2"
PACKAGE_THRESHOLD_FILE="${3:-}"
REPORT_FILE="${4:-}"
MODULE_PREFIX="github.com/kubestellar/kubestellar-mcp/"
FAILURES=0
REPORT_ROWS=""
STALE_FLOORS=""

# Ceiling half of the ratchet (the kb#4123 ruling ported to this repo).
# Go's coverprofile arithmetic reports one decimal, so the tolerance is one
# decimal-friendly 0.5: a floor within half a point of the measured value is
# normal ratchet slack, not staleness.
STALE_FLOOR_TOLERANCE="0.5"

# While false (the ruling's warning-only window), a stale floor list is
# reported (::notice::, report rows, STALE_FLOORS summary section) but
# cannot fail the run; when a maintainer flips this to true, the same list
# exits 1. Mirrors ENFORCE_STALE_THRESHOLDS in console-kb's
# scripts/lib/ci-test-summary.mjs (PR #4133 there).
ENFORCE_STALE_FLOORS="false"

is_number() {
  [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

# True when measured coverage exceeds its floor by more than the staleness
# tolerance: the floor is stale and the ::notice:: lock-in has not landed.
is_stale_floor() {
  local measured="$1"
  local floor="$2"
  local slack
  slack=$(awk -v m="$measured" -v f="$floor" 'BEGIN { printf "%.1f", m - f }')
  is_greater_than "$slack" "$STALE_FLOOR_TOLERANCE"
}

is_less_than() {
  awk -v left="$1" -v right="$2" 'BEGIN { exit !(left + 0 < right + 0) }'
}

is_greater_than() {
  awk -v left="$1" -v right="$2" 'BEGIN { exit !(left + 0 > right + 0) }'
}

format_coverage_cell() {
  if is_number "$1"; then
    printf '%s%%' "$1"
    return
  fi

  printf '%s' "$1"
}

append_row() {
  local current_display
  local required_display

  current_display=$(format_coverage_cell "$2")
  required_display=$(format_coverage_cell "$3")
  REPORT_ROWS+="| $1 | ${current_display} | ${required_display} | $4 |"$'\n'
}

coverage_from_profile() {
  local package_path="${1:-}"

  awk -v module_prefix="$MODULE_PREFIX" -v target="$package_path" '
    BEGIN { FS = "[: ,]+" }
    NR == 1 { next }
    {
      file = $1
      sub("^" module_prefix, "", file)
      depth = split(file, parts, "/")
      package_dir = parts[1]
      for (segment_index = 2; segment_index < depth; segment_index++) {
        package_dir = package_dir "/" parts[segment_index]
      }
      if (target != "" && package_dir != target) {
        next
      }
      statements = $(NF - 1)
      executions = $NF
      total += statements
      if (executions > 0) {
        covered += statements
      }
    }
    END {
      if (total == 0) {
        exit 1
      }
      printf "%.1f", (covered / total) * 100
    }
  ' "$COVERPROFILE"
}

if [ ! -f "$COVERPROFILE" ]; then
  echo "Coverprofile not found: $COVERPROFILE" >&2
  exit 1
fi

if [ ! -f "$TOTAL_THRESHOLD_FILE" ]; then
  echo "Coverage threshold file not found: $TOTAL_THRESHOLD_FILE" >&2
  exit 1
fi

if [ -n "$PACKAGE_THRESHOLD_FILE" ] && [ ! -f "$PACKAGE_THRESHOLD_FILE" ]; then
  echo "Package coverage threshold file not found: $PACKAGE_THRESHOLD_FILE" >&2
  exit 1
fi

# A package listed twice keeps only the state a reader happens to see first:
# a stricter later floor is silently skipped and a later "-" sentinel silently
# deletes a real floor, while both the ratchet (two independent rows) and the
# completeness gate (sort -u) stay green. Fail before the per-package loop
# instead. See kubestellar-mcp#1531.
if [ -n "$PACKAGE_THRESHOLD_FILE" ]; then
  DUPLICATE_KEYS=$(awk '/^[[:space:]]*($|#)/ { next } { print $1 }' "$PACKAGE_THRESHOLD_FILE" | sort | uniq -d)
  if [ -n "$DUPLICATE_KEYS" ]; then
    for duplicate_key in $DUPLICATE_KEYS; do
      echo "::error::Duplicate package threshold entry for ${duplicate_key} in ${PACKAGE_THRESHOLD_FILE}: only the first entry is enforced. Keep exactly one line per package." >&2
    done
    exit 1
  fi
fi

TOTAL_COVERAGE=$(coverage_from_profile)
TOTAL_REQUIRED=$(tr -d '[:space:]' < "$TOTAL_THRESHOLD_FILE")

if [ -z "$TOTAL_COVERAGE" ]; then
  echo "Unable to read total coverage from $COVERPROFILE" >&2
  exit 1
fi

if ! is_number "$TOTAL_REQUIRED"; then
  echo "Coverage threshold must be numeric, got: $TOTAL_REQUIRED" >&2
  exit 1
fi

printf 'Total Go coverage: %s%%\n' "$TOTAL_COVERAGE"
printf 'Go coverage ratchet floor: %s%%\n' "$TOTAL_REQUIRED"

TOTAL_STATUS=':white_check_mark:'
if is_less_than "$TOTAL_COVERAGE" "$TOTAL_REQUIRED"; then
  TOTAL_STATUS=':x:'
  FAILURES=1
  echo "::error::Go coverage ${TOTAL_COVERAGE}% is below ratchet floor ${TOTAL_REQUIRED}%"
fi
append_row 'total' "$TOTAL_COVERAGE" "$TOTAL_REQUIRED" "$TOTAL_STATUS"

if is_greater_than "$TOTAL_COVERAGE" "$TOTAL_REQUIRED"; then
  echo "::notice::Total Go coverage improved above the stored floor. Update ${TOTAL_THRESHOLD_FILE} in a follow-up ratchet PR to lock in ${TOTAL_COVERAGE}%."
fi
if is_stale_floor "$TOTAL_COVERAGE" "$TOTAL_REQUIRED"; then
  STALE_FLOORS="${STALE_FLOORS}total ${TOTAL_COVERAGE} ${TOTAL_REQUIRED}
"
  echo "::notice::Total floor is stale: measured ${TOTAL_COVERAGE}% exceeds floor ${TOTAL_REQUIRED}% by more than ${STALE_FLOOR_TOLERANCE} points. Lock in ${TOTAL_COVERAGE}% or this will fail once the ceiling is enforced."
fi

if [ -n "$PACKAGE_THRESHOLD_FILE" ]; then
  while read -r package_path minimum_coverage _rest; do
    if [ -z "${package_path:-}" ] || [[ "$package_path" == \#* ]]; then
      continue
    fi

    # Sentinel "-" or "none" marks a package as intentionally excluded
    # (statement-less package, e.g. ldflag-target var block). Per-package
    # coverage cannot be measured because it never appears in the
    # coverprofile; skip enforcement here and let
    # check-go-ratchet-completeness.sh treat the same entry as "listed".
    # See kubestellar-mcp#872.
    if [ "${minimum_coverage:-}" = "-" ] || [ "${minimum_coverage:-}" = "none" ]; then
      append_row "$package_path" 'no statements' 'excluded' ':heavy_minus_sign:'
      continue
    fi

    if [ -z "${minimum_coverage:-}" ] || ! is_number "$minimum_coverage"; then
      echo "Invalid package threshold line in ${PACKAGE_THRESHOLD_FILE}: ${package_path} ${minimum_coverage:-}" >&2
      exit 1
    fi

    if ! current_coverage=$(coverage_from_profile "$package_path"); then
      echo "::error::Package ${package_path} was not found in ${COVERPROFILE}"
      FAILURES=1
      append_row "$package_path" 'missing' "$minimum_coverage" ':x:'
      continue
    fi

    PACKAGE_STATUS=':white_check_mark:'
    if is_less_than "$current_coverage" "$minimum_coverage"; then
      PACKAGE_STATUS=':x:'
      FAILURES=1
      echo "::error::Go coverage for ${package_path} is ${current_coverage}% which is below ratchet floor ${minimum_coverage}%"
    elif is_greater_than "$current_coverage" "$minimum_coverage"; then
      echo "::notice::Go coverage for ${package_path} improved above the stored floor. Update ${PACKAGE_THRESHOLD_FILE} in a follow-up ratchet PR to lock in ${current_coverage}%."
    fi
    if is_stale_floor "$current_coverage" "$minimum_coverage"; then
      STALE_FLOORS="${STALE_FLOORS}${package_path} ${current_coverage} ${minimum_coverage}
"
      echo "::notice::Floor for ${package_path} is stale: measured ${current_coverage}% exceeds floor ${minimum_coverage}% by more than ${STALE_FLOOR_TOLERANCE} points. Lock in ${current_coverage}% or this will fail once the ceiling is enforced."
    fi

    append_row "$package_path" "$current_coverage" "$minimum_coverage" "$PACKAGE_STATUS"
  done < "$PACKAGE_THRESHOLD_FILE"
fi

STALE_SECTION=""
if [ -n "$STALE_FLOORS" ]; then
  STALE_SECTION=$(cat <<EOF

## Stale floors (ceiling, warning-only)

Floors whose measured coverage exceeds them by more than ${STALE_FLOOR_TOLERANCE} points. Lock them in (a one-line bump each, values above) so the silent-tolerance window closes. Enforcement is off while the #4123 ruling's warning-only window runs; flip ENFORCE_STALE_FLOORS in scripts/check-go-coverage-ratchet.sh to enforce.

| Scope | Current | Floor |
|-------|---------|-------|
EOF
)
  STALE_SECTION="${STALE_SECTION}
"
  while read -r scope measured floor; do
    [ -z "${scope:-}" ] && continue
    STALE_SECTION="${STALE_SECTION}| ${scope} | ${measured}% | ${floor}% |
"
  done <<< "$STALE_FLOORS"
fi

REPORT_CONTENT=$(cat <<EOF
## Go coverage ratchet

- Total coverage: **${TOTAL_COVERAGE}%**
- Total floor: **${TOTAL_REQUIRED}%**
${PACKAGE_THRESHOLD_FILE:+- Package floors file: \
\`${PACKAGE_THRESHOLD_FILE}\`}
${STALE_SECTION}
| Scope | Current | Required | Status |
|-------|---------|----------|--------|
${REPORT_ROWS}
EOF
)

if [ -n "$REPORT_FILE" ]; then
  printf '%s\n' "$REPORT_CONTENT" > "$REPORT_FILE"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '%s\n' "$REPORT_CONTENT" >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$FAILURES" -ne 0 ]; then
  exit 1
fi

# The ruling's warning-only window: while ENFORCE_STALE_FLOORS is false the
# stale list above is advisory only. Once flipped to true the same list
# fails the run, so the ceiling cannot be re-armed without failing main
# first - exactly the ratchet the kb#4123 ruling specifies.
if [ "$ENFORCE_STALE_FLOORS" = "true" ] && [ -n "$STALE_FLOORS" ]; then
  STALE_LIST=$(printf '%s' "$STALE_FLOORS" | tr '\n' ';' | sed 's/;$//')
  echo "::error::Stale coverage floors exceed the ${STALE_FLOOR_TOLERANCE}-point ceiling tolerance: ${STALE_LIST}" >&2
  exit 1
fi
