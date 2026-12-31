#!/bin/bash
# scripts/__tests__/refresh-roadmap-cadence-row.test.sh
#
# Behavior suite for scripts/refresh-roadmap-cadence-row.sh (issue
# #1902): the refresh half of the roadmap-cadence-drift gate's
# lifecycle. The gate (roadmap-cadence-drift.test.sh, #1815) holds
# ROADMAP.md's Release cadence row to the three most recent stable
# tags, but nothing refreshed the row at release time, so every
# Sunday-release the 06:04 build-test run reddened unchanged main for
# ~3.5 hours until a hand refresh landed (the proven 2026-12-27 loop:
# tag 05:09, red run 06:04, auto-issue, agent dispatch, hand PR, green
# 09:56). release.yml now invokes the refresh script after the tag
# push; this suite pins the script's contract against a synthetic
# repository (the same sandbox shape the drift suite uses):
#
#   1. a stale row (one stable behind, the #1801 defect replayed) is
#      rewritten to the three most recent stable tags with each tag's
#      creator date, the row's tick/lead/tail clause and every other
#      table row preserved;
#   2. the rewrite is what the drift gate accepts: the gate's own
#      checker (the embedded python3 checker the drift suite runs)
#      passes on the rewritten ROADMAP (cross-suite agreement, the
#      fold-suite's gate-agreement arm shape);
#   3. idempotence: a clean window writes nothing and exits 0;
#   4. --check polarity: pending exits 1 naming the would-be tail,
#      clean exits 0;
#   5. --dry-run writes nothing while printing the would-be tail;
#   6. an unpadded single-digit day ("Jan 3", never "Jan 03") - the
#      row's date convention the gate's parser requires.
#
# Usage:
#   bash scripts/__tests__/refresh-roadmap-cadence-row.test.sh
#
# Requirements: bash 4+, git, python3. No network.

set -uo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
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

summary() {
  echo ""
  echo "──────────────────────────────────────────"
  echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
  if [ "$TESTS_FAILED" -gt 0 ]; then
    echo ""
    echo "  Failed tests:"
    echo -e "$FAILURES"
  fi
  echo "──────────────────────────────────────────"
  [ "$TESTS_FAILED" -eq 0 ]
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/refresh-roadmap-cadence-row.sh"
DRIFT_SUITE="$ROOT/scripts/__tests__/roadmap-cadence-drift.test.sh"

if [ ! -f "$SCRIPT" ]; then
  echo "refresh-roadmap-cadence-row.test.sh: script not found at $SCRIPT" >&2
  exit 2
fi
if [ ! -f "$DRIFT_SUITE" ]; then
  echo "refresh-roadmap-cadence-row.test.sh: drift suite not found at $DRIFT_SUITE" >&2
  exit 2
fi

# The drift gate's embedded checker, extracted to a file so test 2 can
# run it against the synthetic repository (the same checker the drift
# suite writes to its own mktemp file; extracting it here keeps this
# suite from re-implementing the gate).
CHECKER="$(mktemp /tmp/refresh-cadence-checker.XXXXXX.py)"
SANDBOX="$(mktemp -d /tmp/refresh-cadence-sandbox.XXXXXX)"
trap 'rm -f "$CHECKER"; rm -rf "$SANDBOX"' EXIT

sed -n '/^cat > "\$CHECKER" << .PY.$/,/^PY$/p' "$DRIFT_SUITE" | sed '1d;$d' > "$CHECKER"

# A synthetic repository with four stable tags: the row under test
# cites the oldest three (the stale state, one release behind).
git init -q "$SANDBOX/repo"
git -C "$SANDBOX/repo" config user.email test@example.com
git -C "$SANDBOX/repo" config user.name "Test"
(
  cd "$SANDBOX/repo" || exit 1
  git commit -q --allow-empty -m c1
  GIT_COMMITTER_DATE="2026-12-13T05:00:00" git tag -a v0.9.27 -m r1
  git commit -q --allow-empty -m c2
  GIT_COMMITTER_DATE="2026-12-20T05:00:00" git tag -a v0.9.28 -m r2
  git commit -q --allow-empty -m c3
  GIT_COMMITTER_DATE="2026-12-27T05:00:00" git tag -a v0.9.29 -m r3
  git commit -q --allow-empty -m c4
  GIT_COMMITTER_DATE="2027-01-03T05:00:00" git tag -a v0.9.30 -m r4
)
mkdir -p "$SANDBOX/repo/scripts"
cp "$SCRIPT" "$SANDBOX/repo/scripts/"
cat > "$SANDBOX/repo/ROADMAP.md" << 'MD'
# Roadmap

| Item | Status |
|---|---|
| Release cadence | ✅ Weekly stable (v0.9.27 Dec 13, v0.9.28 Dec 20, v0.9.29 Dec 27) plus nightlies |
| Other row | untouched by the rewrite |
MD

echo ""
echo "refresh-roadmap-cadence-row behavior suite (issue #1902)"
echo "────────────────────────────────────────────────────────────────────────────────"

# --- 1: --check reports the pending refresh ---
OUT="$(bash "$SANDBOX/repo/scripts/refresh-roadmap-cadence-row.sh" --check 2>&1)"
RC=$?
if [ "$RC" -eq 1 ] && grep -q "refresh is pending" <<< "$OUT"; then
  pass "--check exits 1 on a pending refresh, naming it"
else
  fail "--check polarity (pending)" "exit $RC, output: $OUT"
fi

# --- 2: --dry-run writes nothing ---
OUT="$(bash "$SANDBOX/repo/scripts/refresh-roadmap-cadence-row.sh" --dry-run 2>&1)"
RC=$?
ROW_BEFORE="$(grep 'Release cadence' "$SANDBOX/repo/ROADMAP.md")"
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "would rewrite" \
  && printf '%s' "$ROW_BEFORE" | grep -q "v0.9.27 Dec 13"; then
  pass "--dry-run prints the would-be tail and writes nothing"
else
  fail "--dry-run" "exit $RC, row now: $ROW_BEFORE, output: $OUT"
fi

# --- 3: the rewrite produces the gate-accepting row ---
OUT="$(bash "$SANDBOX/repo/scripts/refresh-roadmap-cadence-row.sh" 2>&1)"
RC=$?
ROW_AFTER="$(grep 'Release cadence' "$SANDBOX/repo/ROADMAP.md")"
if [ "$RC" -eq 0 ] \
  && printf '%s' "$ROW_AFTER" | grep -q 'v0.9.28 Dec 20, v0.9.29 Dec 27, v0.9.30 Jan 3' \
  && printf '%s' "$ROW_AFTER" | grep -q '✅ Weekly stable' \
  && printf '%s' "$ROW_AFTER" | grep -q 'plus nightlies' \
  && grep -q 'untouched by the rewrite' "$SANDBOX/repo/ROADMAP.md"; then
  pass "the stale row is rewritten to the three newest tags, shape preserved"
else
  fail "the rewrite" "exit $RC, row now: $ROW_AFTER"
fi

# --- 4: the unpadded single-digit day convention ---
if printf '%s' "$ROW_AFTER" | grep -q 'v0.9.30 Jan 3' \
  && ! printf '%s' "$ROW_AFTER" | grep -q 'Jan  3\|Jan 03'; then
  pass "the single-digit day is unpadded (Jan 3)"
else
  fail "day padding" "row: $ROW_AFTER"
fi

# --- 5: the drift gate's own checker accepts the rewritten row ---
OUT="$(python3 "$CHECKER" "$SANDBOX/repo/ROADMAP.md" "$SANDBOX/repo" 2>&1)"
RC=$?
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "matches the three most recent stable tags"; then
  pass "the drift gate's checker accepts the refresh script's output"
else
  fail "gate agreement" "checker exit $RC: $OUT"
fi

# --- 6: idempotence ---
OUT="$(bash "$SANDBOX/repo/scripts/refresh-roadmap-cadence-row.sh" 2>&1)"
RC=$?
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "already matches"; then
  pass "a clean window writes nothing and exits 0"
else
  fail "idempotence" "exit $RC, output: $OUT"
fi

# --- 7: --check exits 0 on the clean window ---
OUT="$(bash "$SANDBOX/repo/scripts/refresh-roadmap-cadence-row.sh" --check 2>&1)"
RC=$?
if [ "$RC" -eq 0 ]; then
  pass "--check exits 0 on a clean window"
else
  fail "--check polarity (clean)" "exit $RC, output: $OUT"
fi

summary
