#!/bin/bash
# scripts/__tests__/startup-failure-patrol-mode-registry-drift.test.sh
#
# Mode-registry derivation gate for startup_failure_patrol.sh
# (kubestellar-mcp#1691, the accepted cross-repo ruling on
# kubestellar/console-marketplace#1379; sibling ports already landed as
# console-marketplace #1383, console-kb #4260, homebrew-tap #1044 and
# docs #8026).
#
# The dispatch's mode registry carries lockstep sites per landing: the
# `case "<mode>"` arm, the unknown-mode error string that names every
# mode, and the suite's per-mode sections. The patrol suite pins the
# error string with a hand-copied 12-name literal
# (startup-failure-patrol.test.sh's "unknown mode names all modes"
# assertion), so a 13th case arm that forgets to add itself to the
# error string is dispatchable and passes every existing test - the
# exact hole the ruling's Option A names, in this repository's own
# dispatch.
#
# This suite derives the arm set from the script's own `case "$mode"`
# block (never from a hand-maintained list) and compares it to the
# unknown-mode error string in both directions:
#
#   1. a mode arm missing from the error string fails (dispatchable
#      with a misleading usage message);
#   2. a stale name in the error string after an arm's removal fails
#      (the usage message advertises a mode that cannot run);
#   3. the suite corpus still invokes every arm (the homebrew-tap
#      #1068 third pin, verified intact at filing: a mode that lands
#      with its error-string name but no suite invocation is
#      dispatchable and untested);
#   4. the hand-copied literal in the patrol suite's unknown-mode
#      assertion agrees with the derived set, so the two pins cannot
#      silently diverge from each other either.
#
# The arm walk is nested-case-aware (the script holds 30-plus nested
# `case` statements): an arm opens at a two-space-indented `name)` line
# inside the TOP-LEVEL `case "$mode"` and closes at the first `;;` that
# closes no nested case. `*)` is the error arm, not a mode.
#
# Stdout-only verdict lines; exit 1 on any drift, exit 2 on a broken
# extraction (a dead read can never pass, the polarity every ratchet
# in this repository carries).

set -euo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  echo "  ✗ $1"
  echo "    → $2"
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
# Since the #1796 patrol split the suite is nine family parts
# (startup-failure-patrol.<part>.test.sh) plus the shared
# startup-failure-patrol-helpers.sh scaffold; the corpus walk and the
# literal pin read the concatenation of all parts, which is the same
# corpus the pre-split single file held.
SUITE="$(cat "$ROOT"/scripts/__tests__/startup-failure-patrol.*.test.sh)"

for f in "$SCRIPT"; do
  if [ ! -f "$f" ]; then
    echo "startup-failure-patrol-mode-registry-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done
if [ -z "$SUITE" ]; then
  echo "startup-failure-patrol-mode-registry-drift.test.sh: no startup-failure-patrol.*.test.sh parts found under scripts/__tests__/" >&2
  exit 2
fi

echo ""
echo "startup-failure-patrol-mode-registry-drift (dispatch arms vs error string vs suite corpus)"
echo ""

# Derive the top-level mode arms: walk from the `case "$mode" in` line,
# tracking nested case depth so arms of inner cases (different
# indentation or different variables) are not misread as mode arms.
# A mode arm is exactly: two-space indent, lowercase name, `)` at end
# of line. The walk stops at the matching `esac` of the top-level case.
derived_arms="$(awk '
  /^case "\$mode" in$/ { in_top = 1; depth = 0; next }
  in_top != 1 { next }
  # Track nested case/esac so arms of inner cases are skipped.
  /^[[:space:]]+case\b/ && depth >= 0 { depth++ }
  /^[[:space:]]+esac\b/ {
    if (depth == 0) { exit }
    depth--
    next
  }
  depth > 0 { next }
  /^  [a-z][a-z0-9-]*\)$/ {
    arm = $0
    sub(/^  /, "", arm); sub(/\)$/, "", arm)
    print arm
  }
' "$SCRIPT")"

if [ -z "$derived_arms" ]; then
  echo "startup-failure-patrol-mode-registry-drift.test.sh: no mode arms derived from the top-level case block - the extraction is broken or the dispatch was reshaped" >&2
  exit 2
fi

arm_count="$(printf '%s\n' "$derived_arms" | wc -l | tr -d ' ')"
if [ "$arm_count" -lt 3 ]; then
  echo "startup-failure-patrol-mode-registry-drift.test.sh: implausibly few mode arms ($arm_count) - the extraction is likely broken" >&2
  exit 2
fi

# Parse the unknown-mode error string: the `expected name|name|...`
# list inside the `*)` arm of the top-level case. Since the #1796
# patrol split the list renders from the single-source mode registry
# (scripts/lib/startup-failure-patrol-modes/modes.sh's PATROL_MODES
# via patrol_modes_list), so the read accepts BOTH shapes: the
# pre-split inline pipe-list and the registry render call, both
# resolved to the same name-per-line set before the comparisons.
error_names="$(grep -o 'unknown mode .\$mode. (expected [a-z0-9|-]*)' "$SCRIPT" | sed 's/.*expected //; s/)"$//; s/)$//' | tr '|' '\n' || true)"
if [ -z "$error_names" ]; then
  if grep -q "unknown mode .\$mode. (expected \$(patrol_modes_list))" "$SCRIPT"; then
    error_names="$(printf '%s\n' "$("$ROOT/scripts/startup_failure_patrol.sh" __registry-list 2>/dev/null || true)")"
  fi
fi

if [ -z "$error_names" ]; then
  echo "startup-failure-patrol-mode-registry-drift.test.sh: unknown-mode error string not found - the usage message every caller reads was moved or reshaped" >&2
  exit 2
fi

# Case 1 and 2: the arm set and the error string agree, both directions.
missing_in_string=""
while IFS= read -r arm; do
  if ! grep -qx "$arm" <<< "$error_names"; then
    missing_in_string="$missing_in_string $arm"
  fi
done <<< "$derived_arms"
if [ -z "$missing_in_string" ]; then
  pass "every one of the $arm_count dispatch arms is named in the unknown-mode error string"
else
  fail "arm(s) missing from the unknown-mode error string:$missing_in_string" \
    "a mode that is dispatchable but unnamed in the usage message passes every other test (the #1379 class); add the arm name to the error string in the same PR"
fi

stale_in_string=""
while IFS= read -r name; do
  if ! grep -qx "$name" <<< "$derived_arms"; then
    stale_in_string="$stale_in_string $name"
  fi
done <<< "$error_names"
if [ -z "$stale_in_string" ]; then
  pass "every name in the unknown-mode error string is a live dispatch arm"
else
  fail "the error string names arm(s) the dispatch no longer carries:$stale_in_string" \
    "the usage message advertises a mode that cannot run; remove the stale name in the same PR"
fi

# Case 3: every arm is invoked by the patrol suite (the third lockstep
# site, homebrew-tap #1068's pin). The invocation shape the suite uses
# is "$SCRIPT" <mode> followed by a non-name character or end of line.
uninvoked=""
while IFS= read -r arm; do
  if ! grep -qE "\"\\\$SCRIPT\" $arm([^a-z0-9-]|$)" <<< "$SUITE"; then
    uninvoked="$uninvoked $arm"
  fi
done <<< "$derived_arms"
if [ -z "$uninvoked" ]; then
  pass "every dispatch arm is invoked by the patrol suite at least once"
else
  fail "arm(s) no suite invocation covers:$uninvoked" \
    "a mode that lands with its error-string name but no suite invocation is dispatchable and untested; add the per-mode section in the same PR"
fi

# Case 4: the suite's hand-copied unknown-mode literal agrees with the
# derived set (the two pins must not diverge from each other). The
# suite carries the expected list as a single 'expected a|b|...'
# literal right after its unknown-mode assertions.
# The suite's unknown-mode assertion carries the expected list as a
# single quoted literal on the assertion line naming all modes; anchor
# to that line so an unrelated "expected" word cannot match first.
# The expected list sits on the assertion's continuation line (the
# assert_contains call spans two lines), so read the assertion line and
# its successor, then extract the pipe-list from whichever holds it.
# The trailing quote of the suite's shell-quoted literal is stripped so
# the comparison sees the bare pipe-list.
suite_literal="$(grep -A1 'unknown mode names all modes' <<< "$SUITE" | grep -o 'expected [a-z0-9|-]*' | head -n1 | sed 's/^expected //; s/x27$//')"
suite_literal="${suite_literal%\'}"
if [ -z "$suite_literal" ]; then
  echo "startup-failure-patrol-mode-registry-drift.test.sh: the patrol suite's hand-copied expected-list literal was not found - the unknown-mode assertion was moved or reshaped" >&2
  exit 2
fi
derived_pipe="$(printf '%s\n' "$derived_arms" | paste -sd'|' -)"
if [ "$suite_literal" = "$derived_pipe" ]; then
  pass "the suite's hand-copied unknown-mode literal matches the derived arm set"
else
  fail "the suite's hand-copied literal ($suite_literal) differs from the derived arm set ($derived_pipe)" \
    "the two pins have diverged; update the suite's expected list in the same PR that changes the dispatch"
fi

echo ""
echo "──────────────────────────────────────────"
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✓ $TESTS_PASSED mode-registry drift checks passed"
  exit 0
else
  echo "✗ $TESTS_FAILED of $TESTS_RUN mode-registry drift checks failed"
  exit 1
fi
