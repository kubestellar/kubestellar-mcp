#!/bin/bash
# scripts/__tests__/incident-label-liveness-wiring-doc-drift.test.sh
#
# Drift tests for the wiring state of the incident-label-ensure
# liveness leg (kubestellar-mcp#1624). The script half already
# exists and is already parameterized: LIVENESS_WORKFLOW on
# scripts/startup_failure_patrol.sh's patrol-liveness-count mode
# (#1575's script half, PR #1576) is the same override the
# dependency-audit leg binds, so the label-ensure watch needs no
# new mode - only a `Check incident-label-ensure ran in last 24h`
# step in alert-canary.yml binding
# `LIVENESS_WORKFLOW: incident-label-ensure.yml`. That step lives
# in .github/workflows/, so it needs a workflows-capable lane.
#
# The gap the issue filed: the eleventh-workflow paragraph in
# runbooks/mcp-server-operations/ci-incidents-and-escalation.md
# claimed "a run that *never starts* is covered by the
# stuck-queued detector in `alert-canary.yml` (safeguard 12)",
# which is the wrong detector for the never-runs class - the
# stuck-queued watch reads run records (a run `queued` older than
# the threshold with zero jobs), and a workflow that produces no
# run at all (GitHub's 60-day scheduled-workflow inactivity
# auto-disable, a dropped or renamed `schedule:` block, a manual
# disable in the Actions UI) produces no record to read. #1536
# established exactly this distinction for the patrol and landed a
# liveness leg; #1575 repeated it for the dependency-audit gate;
# the label-ensure workflow (landed 2026-12-12, #1593) carried the
# same hole with the stuck-queued claim standing in for coverage -
# and the scheduled-workflow drift suite's case 3 accepts
# "documented as not auto-alerted" as coverage for a no-notify
# workflow, so nothing failed.
#
# Neither state is wrong on its own (the leg is unwired until a
# workflows-capable lane lands it); what is wrong is the two halves
# disagreeing, in either direction:
#
#   - a canary carrying the step while the paragraph still says no
#     leg exists tells a responder to check by hand what the canary
#     already checks;
#   - a runbook that documents a liveness leg the canary does not
#     carry documents coverage that does not exist - the exact
#     false-coverage shape the stuck-queued claim itself was.
#
# The pins are source-driven in both directions, the same shape the
# dependency-audit-liveness-wiring-doc-drift suite (#1575) and the
# stuck-queued-wiring-doc-drift suite (#1567) use: the wired state
# is read from alert-canary.yml (does it invoke the mode with
# LIVENESS_WORKFLOW bound to incident-label-ensure.yml?), and the
# documented state from the runbook's eleventh-workflow paragraph
# (does it carry the unwired caveat, or the wired step name?). The
# step detection anchors on the env binding, not the step's
# `- name:` line: the name is presentation, the binding is the
# wiring.
#
# The runbook anchor is the paragraph's stable eleventh-workflow
# opening ("An eleventh, `incident-label-ensure.yml`"), sliced to
# the next sentence break ("For the seven auto-alerted
# workflows"), so a stale caveat elsewhere in the section cannot
# satisfy the pin (the #1546 lesson).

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"
CANARY="$ROOT/.github/workflows/alert-canary.yml"
# Since the #1796 patrol split the mode bodies and shared constants
# live in the family modules the entry sources. PATROL_SCRIPT stays
# the entry path (existence checks and suite-invocation reads keep
# their original shape); PATROL_TEXT is the concatenated source of
# the entry plus every module it sources, so the content pins below
# keep reading the same text the pre-split monolith held.
PATROL_SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
PATROL_TEXT="$(cat "$PATROL_SCRIPT" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/patrol-common.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/modes.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/burst.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/liveness.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/stuck.sh" \
  "$ROOT/scripts/lib/startup-failure-patrol-modes/dedup.sh" \
)"
LABEL_WF="$ROOT/.github/workflows/incident-label-ensure.yml"

if [ ! -f "$RUNBOOK" ]; then
  echo "incident-label-liveness-wiring-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "incident-label-liveness-wiring-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "incident-label-liveness-wiring-doc-drift (eleventh-workflow paragraph vs alert-canary.yml wiring)"
echo ""

# The wired state: a canary step binding the label-ensure workflow's
# file into the mode. The anchor is the binding itself; a comment
# naming the mode without the binding is not wiring (the same rule
# the stuck-queued suite's invocation anchor carries). The anchor is
# the workflow's env-map form ONLY, the full-line
# `LIVENESS_WORKFLOW: incident-label-ensure.yml` under the step's
# `env:` map - NOT the by-hand inline form
# `LIVENESS_WORKFLOW=incident-label-ensure.yml`, which this canary
# legitimately carries inside the alarm BODY string (the by-hand
# backstop command the step prints when the window is detected). The
# sibling audit suite's identical `[=:]` anchor is sound only
# because its step's BODY carries no inline form; this step's BODY
# does, so a whole-file `[=:]` grep here is self-satisfied by the
# BODY text it ships: deleting or retargeting the actual env
# binding (the step then counting the patrol's own
# startup-failure-patrol.yml, a daily-run workflow, so COUNT>0 and
# everything reads green) left the suite green at the wiring PR's
# head - the exact false-all-clear drift this suite exists to
# prevent. The full-line shape (leading whitespace, colon, the
# file, end of line) cannot appear inside the BODY string: the
# backstop text sits mid-sentence on the BODY line, preceded by
# "backstop: " and followed by " REPOSITORY=...", so the
# line-anchored pattern excludes it. A reformat that moves the env
# binding off its own line (a folded `>`/`|` block scalar, or
# `LIVENESS_WORKFLOW:` inlined into the step's other YAML) still
# reads as unwired - a conservative miss the alarm branch's
# whole-step greps in the other suites catch, and a reformat that
# drastic fails actionlint or the workflow never runs at all.
CANARY_WIRED="$(grep -cE '^[[:space:]]+LIVENESS_WORKFLOW: incident-label-ensure\.yml[[:space:]]*$' "$CANARY" || true)"

# The runbook's eleventh-workflow paragraph, sliced from the stable
# eleventh-workflow opening to the seven-workflows sentence break,
# then newline-joined and squeezed the way the sibling wiring
# suites join their paragraphs (a wrapped fragment split across
# lines must still match). The opening anchor is wrap-tolerant: on
# the current tree "An" and "eleventh," sit on separate lines (the
# sibling audit suite's "A tenth," anchor landed on one line by
# luck), so the paragraph start is found by joining the whole
# runbook first and locating the sentence in the joined text, then
# mapping back to the line that carries the opening word. A
# line-local grep would silently miss the paragraph whenever a
# rewrap moves the line break, which reads as "paragraph not found"
# (exit 2) rather than as a drift verdict.
RUNBOOK_JOINED="$(printf '%s' "$(cat "$RUNBOOK")" | tr '\n' ' ' | tr -s ' ')"
if ! grep -qF 'An eleventh, `incident-label-ensure.yml`' <<< "$RUNBOOK_JOINED"; then
  echo "incident-label-liveness-wiring-doc-drift.test.sh: the eleventh-workflow paragraph not found in $RUNBOOK" >&2
  exit 2
fi
# Map the joined-text sentence back to a line number: the slice
# needs a line range, so start at the line that carries the
# backticked workflow name in the opening-sentence shape (the
# "eleventh, `incident-label-ensure.yml`" fragment). The line
# BEFORE it (the "An" the sentence opens with, on this tree) is
# part of the same paragraph, so the slice starts one line earlier
# when that preceding line is not already the paragraph's blank
# separator - a slice that began mid-sentence would still join
# correctly, but starting at the sentence's own first line keeps
# the slice identical to the paragraph the audit suite's shape
# slices, and the joined text is what every case below greps.
ELEVENTH_START="$(grep -nF 'eleventh, `incident-label-ensure.yml`' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$ELEVENTH_START" ]; then
  echo "incident-label-liveness-wiring-doc-drift.test.sh: the eleventh-workflow paragraph not found in $RUNBOOK" >&2
  exit 2
fi
if [ "$ELEVENTH_START" -gt 1 ] && [ -n "$(sed -n "$((ELEVENTH_START - 1))p" "$RUNBOOK")" ]; then
  ELEVENTH_START=$((ELEVENTH_START - 1))
fi
# The seven-workflows sentence break is the same anchor the audit
# suite uses; on this tree the phrase wraps ("For" ends one line,
# "the seven auto-alerted workflows," starts the next), so the
# anchor greps the WRAPPED first word within the slice's range and
# takes the line that carries it. A line-local grep for the whole
# phrase would miss the break and slice to the file's end, which
# would let a stale caveat anywhere below satisfy the pins (the
# #1546 lesson this slice exists to apply).
ELEVENTH_END="$(awk -v s="$ELEVENTH_START" 'NR >= s && /For$/{print NR; exit}' "$RUNBOOK")"
if [ -z "$ELEVENTH_END" ] || [ "$ELEVENTH_END" -le "$ELEVENTH_START" ]; then ELEVENTH_END="$(wc -l < "$RUNBOOK")"; fi
ELEVENTH="$(sed -n "${ELEVENTH_START},${ELEVENTH_END}p" "$RUNBOOK")"
ELEVENTH_JOINED="$(printf '%s' "$ELEVENTH" | tr '\n' ' ' | tr -s ' ')"

ELEVENTH_UNWIRED_CAVEAT="$(printf '%s' "$ELEVENTH_JOINED" | grep -cF 'no `Check incident-label-ensure ran in last 24h` step yet' || true)"
ELEVENTH_WIRED_CAVEAT="$(printf '%s' "$ELEVENTH_JOINED" | grep -cF 'Check incident-label-ensure ran in last 24h` step' || true)"

# Case 1: the two states agree (the cross product is four states
# and two of them are drift). While the leg is unwired, the
# paragraph must carry the caveat naming the missing watch and the
# live tracker.
if [ "$CANARY_WIRED" -gt 0 ] && [ "$ELEVENTH_WIRED_CAVEAT" -gt 0 ] && [ "$ELEVENTH_UNWIRED_CAVEAT" -eq 0 ]; then
  pass "canary carries the incident-label-ensure liveness step and the runbook names it (states agree: wired)"
elif [ "$CANARY_WIRED" -eq 0 ] && [ "$ELEVENTH_UNWIRED_CAVEAT" -gt 0 ]; then
  pass "canary carries no incident-label-ensure liveness step and the runbook carries the unwired caveat (states agree: unwired, #1624's workflow half)"
elif [ "$CANARY_WIRED" -eq 0 ] && [ "$ELEVENTH_WIRED_CAVEAT" -gt 0 ] && [ "$ELEVENTH_UNWIRED_CAVEAT" -eq 0 ]; then
  fail "the runbook names an incident-label-ensure liveness step the canary does not carry" \
    "the runbook documents coverage that does not exist; either land the Check incident-label-ensure ran in last 24h step (#1624's recommendation carries the exact spec) or restore the unwired caveat, in the same PR as this test's expectations"
elif [ "$CANARY_WIRED" -gt 0 ] && [ "$ELEVENTH_UNWIRED_CAVEAT" -gt 0 ]; then
  fail "the canary carries the incident-label-ensure liveness step but the runbook still says there is none" \
    "flip the eleventh-workflow paragraph's caveat to name the Check incident-label-ensure ran in last 24h step in the same PR that lands the step"
else
  fail "the eleventh-workflow paragraph carries neither the unwired caveat nor the wired step name" \
    "the paragraph no longer records the wiring state at all; restore one of the two caveat forms (#1624 records both) in the same PR as this test's expectations"
fi

# Case 2: the script half the caveat names exists. LIVENESS_WORKFLOW
# is the mechanism the workflow half will bind; if it vanished from
# the mode (a rename, a revert), the caveat's by-hand backstop command
# and the wired step both break at once. The anchor is the env read
# itself (`${LIVENESS_WORKFLOW:-...}`), which no comment-only mention
# satisfies.
if grep -qF '${LIVENESS_WORKFLOW:-' <<< "$PATROL_TEXT"; then
  pass "the patrol-liveness-count mode reads LIVENESS_WORKFLOW, as the unwired caveat's backstop names"
else
  fail "LIVENESS_WORKFLOW vanished from scripts/startup_failure_patrol.sh" \
    "the #1575 script half is the mechanism the workflow half binds; restore the override or repoint the paragraph and this pin in the same PR"
fi

# Case 3: the workflow file the leg will watch exists and is
# scheduled. A liveness step for a workflow with no cron never fires,
# and the caveat's premise (a daily run at 03:23 UTC) would silently
# rot.
if [ -f "$LABEL_WF" ]; then
  pass "incident-label-ensure.yml exists, as the paragraph documents"
else
  fail "incident-label-ensure.yml not found" \
    "the eleventh-workflow paragraph documents a daily label-ensure run; if the workflow was renamed or removed, update the paragraph and this pin in the same PR"
fi
if grep -Eq '^  schedule:' "$LABEL_WF"; then
  pass "incident-label-ensure.yml still triggers on schedule"
else
  fail "incident-label-ensure.yml lost its schedule: trigger" \
    "a liveness watch on a workflow with no cron is a false all-clear; fix the workflow or flip this pin and the paragraph together"
fi

# Case 4: the label-ensure workflow has no notify job, the premise of
# the whole paragraph (and the reason the liveness leg is the right
# shape, not a WATCHED entry - the per-entry check reads a notify
# conclusion the workflow does not have, the same reason the patrol
# and the audit cannot join WATCHED).
if grep -qE '^  notify:' "$LABEL_WF"; then
  fail "incident-label-ensure.yml gained a notify job" \
    "the eleventh-workflow paragraph documents it as having none; either flip the paragraph (and consider a WATCHED entry, which then covers it) in the same PR, or revert the notify job"
else
  pass "incident-label-ensure.yml carries no notify job, as the paragraph documents"
fi

# Case 5: while the leg is UNWIRED, the caveat cites the live
# tracker for the workflow half, so the gap is actionable rather
# than merely described. The citation retires with the caveat when
# the step lands (the mirror of citing a closed tracker for an open
# gap).
if [ "$CANARY_WIRED" -eq 0 ]; then
  if grep -qF 'issues/1624' <<< "$ELEVENTH_JOINED"; then
    pass "the unwired caveat cites the live tracker #1624 for the workflow half"
  else
    fail "the unwired caveat no longer cites #1624 as the live tracker" \
      "the caveat sentence is where a reader lands when the watch is missing; repoint it at the live tracker (or flip it with the step) in the same PR"
  fi
else
  if grep -qF 'issues/1624' <<< "$ELEVENTH_JOINED"; then
    fail "a wired paragraph still cites #1624 as the live tracker" \
      "the step landed; the citation should retire with the caveat it rides on, or it points a responder at a closed gap"
  else
    pass "the wired paragraph retired the #1624 citation with its caveat"
  fi
fi

# Case 6: the false stuck-queued coverage claim stays out. The
# sentence the #1624 runbook half corrected read "a run that *never
# starts* is covered by the stuck-queued detector in
# `alert-canary.yml` (safeguard 12)" - a claim that the
# run-never-starts class (a queued run with zero jobs) is covered,
# which is true, phrased so it also reads as covering the
# never-runs class (no run at all), which the stuck-queued detector
# cannot see: it reads run records, and no run produces no record.
# The corrected paragraph keeps the narrowed form (`*enters the
# queue and never starts*`, naming the queued-run shape the
# detector actually reads), so the anchor greps the un-narrowed
# emphasis form `*never starts* is covered by` - the narrowed form
# keeps the same words inside its longer italic span and must not
# match. A re-introduction of the un-narrowed claim, while the leg
# is unwired, re-states coverage that does not exist for the class
# the paragraph's next sentence names - the exact false-coverage
# shape this suite exists to prevent.
if grep -qF '*never starts* is covered by' <<< "$ELEVENTH_JOINED"; then
  fail "the un-narrowed stuck-queued coverage claim is back in the eleventh-workflow paragraph" \
    "the stuck-queued detector covers a run that enters the queue and never starts, not a workflow that produces no run at all; keep the narrowed form (issue #1624) or land the liveness leg the claim would stand in for"
else
  pass "the stuck-queued coverage claim stays narrowed to the class the detector reads"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
