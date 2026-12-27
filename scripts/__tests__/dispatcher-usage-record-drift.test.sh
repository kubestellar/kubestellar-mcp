#!/bin/bash
# scripts/__tests__/dispatcher-usage-record-drift.test.sh
#
# Drift test pinning the dispatcher's usage comment for the
# `canary-summary` mode (the `#   startup_failure_patrol.sh
# canary-summary` block in scripts/startup_failure_patrol.sh) to the
# record the mode actually emits (kubestellar-mcp#1835).
#
# The defect this suite closes: every record extension since #1572
# landed without touching the dispatcher's own usage text - the
# audit/label/fold liveness legs (#1575, #1624, and the fold leg),
# the stuck_action/unvalidated_action legs (#1595's shape) and the
# event_caller_* legs (#1712) each grew the mode's printf and the
# runbook while the usage comment still enumerated the original
# six-key, three-window shape. The comment is the first surface the
# script prints on a bad invocation and the one a responder reading
# the file top-down meets before the runbook, so a stale enumeration
# there contradicts the record every other surface pins. The
# reviewer's Dec-26 pass on PR #1831 flagged it after noticing no
# suite reads the block at all.
#
# The contract is source-driven in both directions, the same shape
# canary-summary-wiring-doc-drift.test.sh uses for the runbook
# surface:
#
#   - every key the mode's CANARY_SUMMARY printf emits must appear
#     in the usage comment's enumeration (a landed leg that never
#     updated the comment - the exact staleness this suite retires);
#   - every record key the usage comment enumerates must be one the
#     mode still emits (a comment naming a key the mode dropped is
#     the dead hand-off shape - it teaches a responder to expect a
#     leg no record carries).
#
# The anchor on the mode side is the CANARY_SUMMARY printf's format
# string in scripts/lib/startup-failure-patrol-modes/canary.sh (the
# single source of the record's key set and order, already pinned
# there by the canary suite); on the comment side it is the
# `CANARY_SUMMARY:` line plus the quoted JSON that follows it inside
# the usage block, with comment prefixes and line wrapping removed,
# so the pin reads the same text a responder sees without depending
# on where the block wraps.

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
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
MODE="$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh"

if [ ! -f "$PATROL_SCRIPT" ]; then
  echo "dispatcher-usage-record-drift.test.sh: patrol script not found at $PATROL_SCRIPT" >&2
  exit 2
fi
if [ ! -f "$MODE" ]; then
  echo "dispatcher-usage-record-drift.test.sh: canary mode not found at $MODE" >&2
  exit 2
fi

echo ""
echo "dispatcher-usage-record-drift (usage comment record enumeration vs the mode's printf)"
echo ""

# The mode's emitted key set: the CANARY_SUMMARY printf's format
# string, one line, its keys extracted as the quoted names before
# each ':' %s placeholder. Derived, never hand-copied, so a mode
# edit that grows or drops a leg changes this set in the same PR.
MODE_PRINTF="$(grep -m1 "CANARY_SUMMARY: {" "$MODE")"
if [ -z "$MODE_PRINTF" ]; then
  echo "dispatcher-usage-record-drift.test.sh: no CANARY_SUMMARY printf found in $MODE" >&2
  exit 2
fi
MODE_KEYS="$(printf '%s' "$MODE_PRINTF" | grep -oE '"[a-z_]+":' | tr -d '":' | sort -u)"
MODE_KEY_COUNT="$(printf '%s\n' "$MODE_KEYS" | grep -c .)"

if [ "$MODE_KEY_COUNT" -lt 6 ]; then
  echo "dispatcher-usage-record-drift.test.sh: derived only $MODE_KEY_COUNT keys from the printf - the extraction is broken or the emission was reshaped" >&2
  exit 2
fi

pass "the mode's record key set derived ($MODE_KEY_COUNT keys)"

# The usage comment's enumerated key set: the comment block under the
# `canary-summary` arm heading, joined with its wrapping and comment
# prefixes removed, its quoted keys extracted the same way. The
# slice runs from the arm heading to the next sibling arm heading
# (`audit-tracker-closes`), so a reworded block stays inside the pin
# while a moved enumeration escapes it.
USAGE_BLOCK="$(awk '
  /^#   startup_failure_patrol.sh canary-summary$/ { found = 1 }
  found && /^#   startup_failure_patrol.sh / && !/canary-summary/ { exit }
  found { print }
' "$PATROL_SCRIPT")"
if [ -z "$USAGE_BLOCK" ]; then
  echo "dispatcher-usage-record-drift.test.sh: no canary-summary usage block found in $PATROL_SCRIPT" >&2
  exit 2
fi
USAGE_JOINED="$(printf '%s' "$USAGE_BLOCK" | sed 's/^# *//' | tr -d '\n')"
USAGE_KEYS="$(printf '%s' "$USAGE_JOINED" | grep -oE '"[a-z_]+":' | tr -d '":' | sort -u)"

if [ -z "$USAGE_KEYS" ]; then
  fail "the usage comment enumerates no record keys" \
    "the canary-summary usage block lost its CANARY_SUMMARY enumeration; restore the quoted key list from the mode's printf in the same PR"
else
  USAGE_KEY_COUNT="$(printf '%s\n' "$USAGE_KEYS" | grep -c .)"
  pass "the usage comment enumerates a record key set ($USAGE_KEY_COUNT keys)"
fi

# Case 1: every key the mode emits appears in the usage comment's
# enumeration. A landed record leg that never updated the comment is
# the staleness this suite exists to catch.
MISSING_IN_COMMENT=""
for key in $MODE_KEYS; do
  if ! printf '%s\n' "$USAGE_KEYS" | grep -qxF "$key"; then
    MISSING_IN_COMMENT="$MISSING_IN_COMMENT $key"
  fi
done
if [ -z "$MISSING_IN_COMMENT" ]; then
  pass "every emitted key appears in the usage comment's enumeration"
else
  fail "the usage comment is missing emitted key(s):$MISSING_IN_COMMENT" \
    "carry the key(s) into the canary-summary usage block's CANARY_SUMMARY enumeration in the same PR that lands the leg (the block sits in scripts/startup_failure_patrol.sh beside the mode arm it documents)"
fi

# Case 2 (inverse): every key the usage comment enumerates is one the
# mode still emits. A comment naming a dropped key teaches a
# responder to expect a leg no record carries - the dead hand-off
# shape the wiring suite's case 5a guards on the runbook surface.
STALE_IN_COMMENT=""
for key in $USAGE_KEYS; do
  if ! printf '%s\n' "$MODE_KEYS" | grep -qxF "$key"; then
    STALE_IN_COMMENT="$STALE_IN_COMMENT $key"
  fi
done
if [ -z "$STALE_IN_COMMENT" ]; then
  pass "every enumerated key is one the mode still emits"
else
  fail "the usage comment enumerates key(s) the mode no longer emits:$STALE_IN_COMMENT" \
    "drop the key(s) from the canary-summary usage block's enumeration in the same PR that removes the leg, so the comment stops teaching a leg no record carries"
fi

# Case 3: the usage comment names the drift suite that pins it (the
# same self-referential citation rule the wiring suite's runbook
# anchors use), so a reader who finds a stale enumeration also finds
# the gate that should have caught it.
if printf '%s' "$USAGE_JOINED" | grep -q 'dispatcher-usage-record-drift'; then
  pass "the usage comment names this suite as its pin"
else
  fail "the usage comment does not name the dispatcher-usage-record-drift suite" \
    "the enumeration block must cite the suite that pins it, so a stale enumeration points at the gate that failed to catch it; restore the citation in the same PR as this expectation"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
