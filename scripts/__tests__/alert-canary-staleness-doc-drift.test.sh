#!/bin/bash
# scripts/__tests__/alert-canary-staleness-doc-drift.test.sh
#
# Drift tests for the alert-canary.yml gaps documented in
# runbooks/mcp-server-operations/ci-incidents-and-escalation.md's "Detecting a Failed Scheduled
# Workflow" item 8 (kubestellar-mcp#1432). The canary as merged checks only
# the conclusion of the newest scheduled run's notify job, so two failure
# modes are invisible to it: a watched workflow that stops triggering
# entirely (staleness) and a run whose notify job is renamed or dropped
# (empty conclusion). The runbook documents both gaps plus the exact
# replacement text tracked in #1432; these tests fail if the repository and
# the runbook drift apart, mirroring pr-target-burst-doc-drift.test.sh's
# role for the startup_failure incident class. Specifically:
#
#   - the runbook's item 8 must keep describing both gaps (staleness and
#     the no-notify-job case) for exactly the seven workflows the canary
#     actually watches, so the manual backstop cannot silently shrink;
#   - the canary's watched list must keep matching the runbook's pinned
#     set, in both the `for WORKFLOW in` form (current) and the
#     `WATCHED="...:PERIOD"` form (#1432's replacement), so adding a
#     workflow to one without the other is caught;
#   - since #1432's replacement landed, the canary MUST contain the
#     staleness leg's markers (GRACE, createdAt fetch, overdue) and the
#     no-notify-job arm - the runbook's "as merged" wording now states the
#     leg is live. If the replacement is ever reverted, this test fails so
#     the runbook paragraph cannot silently claim coverage the canary lost;
#   - the runbook's fuzz-target prose must defer to the authoritative
#     matrix rather than pinning a stale list: every `target:` name in
#     .github/workflows/fuzz.yml must be named in the runbook's section
#     intro, and the runbook must point at
#     check-fuzz-matrix-completeness.sh as the sync mechanism.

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
FUZZ_WF="$ROOT/.github/workflows/fuzz.yml"

if [ ! -f "$RUNBOOK" ]; then
  echo "alert-canary-staleness-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "alert-canary-staleness-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi
if [ ! -f "$FUZZ_WF" ]; then
  echo "alert-canary-staleness-doc-drift.test.sh: fuzz workflow not found at $FUZZ_WF" >&2
  exit 2
fi

echo ""
echo "alert-canary-staleness-doc-drift (runbook vs canary vs fuzz matrix)"
echo ""

# The exact set of workflows the canary watches. Must stay in sync with the
# `for WORKFLOW in ...` line in alert-canary.yml and with the seven workflows
# the runbook's item 8 names.
PINNED_WATCHED=(build-test.yml release.yml fuzz.yml codeql.yml scorecard.yml stale.yml actionlint.yml)

# Case 1: the runbook's item 8 names every watched workflow, so the manual
# backstop it documents covers the whole watched set. The check is scoped to
# the item 8 block itself (the way case 6 scopes to the section): all seven
# workflow names also appear in the section intro and earlier safeguards, so
# grepping the whole runbook would stay green even if item 8's own
# enumeration were dropped. The heading anchor is the item-8 text, not a bare
# `^8\. `, because the Table of Contents above the section also starts a
# line with "8. ".
item8_start=$(grep -nF '8. **The `notify` jobs' "$RUNBOOK" | head -1 | cut -d: -f1)
if [ -z "$item8_start" ]; then
  fail "runbook's item 8 heading not found" \
    "the manual-safeguards list was renumbered or item 8's opening was rewritten; update this test's heading anchor together with the runbook edit"
else
  item8_end=$(awk -v s="$item8_start" 'NR > s && /^[0-9]+\. /{print NR; exit}' "$RUNBOOK")
  if [ -z "$item8_end" ]; then item8_end=$(wc -l < "$RUNBOOK"); fi
  item8_block="$(sed -n "${item8_start},${item8_end}p" "$RUNBOOK")"
  unnamed=""
  for w in "${PINNED_WATCHED[@]}"; do
    if ! grep -qF "$w" <<< "$item8_block"; then
      unnamed="$unnamed $w"
    fi
  done
  if [ -z "$unnamed" ]; then
    pass "runbook item 8 names every canary-watched workflow"
  else
    fail "runbook item 8 no longer names watched workflows:$unnamed" \
      "a workflow added to alert-canary.yml must also be added to the runbook's item 8 paragraph in the same PR"
  fi
fi

# Case 2: the canary's watched list matches the pinned set exactly, in
# either the current `for WORKFLOW in a b c` form or #1432's
# `WATCHED="a:24 b:24 ..."` form. Extract every <name>.yml token from the
# WATCHED line itself (not the whole file: since #1536 the canary also
# references startup-failure-patrol.yml from its liveness step, which is
# deliberately NOT a watched-list entry - the patrol has no notify job, so
# the per-entry check cannot read it) and compare sets.
canary_tokens=$(grep -oE 'WATCHED="[a-z.-]+\.yml(:[0-9]+)?( [a-z.-]+\.yml(:[0-9]+)?)*"' "$CANARY" \
  | sed 's/^WATCHED="//; s/"$//' | tr ' ' '\n' | sed 's/:[0-9]*$//; /^$/d' | sort -u)
pinned_tokens=$(printf '%s\n' "${PINNED_WATCHED[@]}" | sort -u)
if [ "$canary_tokens" = "$pinned_tokens" ]; then
  pass "canary's referenced workflow set matches the pinned watched set"
else
  fail "canary workflow set and pinned set differ" \
    "canary WATCHED entries: $(echo "$canary_tokens" | tr '\n' ' '); update this test's PINNED_WATCHED and the runbook's item 8 together with the canary edit"
fi

# Case 3: the #1432 replacement landed, so the canary must now carry the
# staleness leg's markers (GRACE, the createdAt fetch, the overdue echo)
# and the no-notify-job arm. If any marker is missing, the runbook's
# "the canary compares each run's age" wording is claiming coverage the
# canary no longer has - the exact silent-drift case this test exists to
# catch, in the reverse direction from the pre-landing pin.
if grep -q 'GRACE=' "$CANARY" && grep -q 'createdAt' "$CANARY" && grep -q 'overdue' "$CANARY"; then
  pass "canary carries the staleness leg (GRACE, createdAt, overdue), as the runbook states"
else
  fail "canary lost the staleness leg" \
    "GRACE=, createdAt or overdue is missing from alert-canary.yml; either restore the #1432 replacement or update the runbook's item 8 gap paragraph and this test together"
fi
if grep -q 'no-notify-job' "$CANARY"; then
  pass "canary carries the no-notify-job arm"
else
  fail "canary lost the no-notify-job arm" \
    "the empty-conclusion failure arm of #1432's replacement is missing from alert-canary.yml; restore it or update the runbook's item 8 gap paragraph and this test together"
fi

# Case 4: the runbook documents both gaps by name: the staleness leg and
# the no-notify-job case. Either keyword disappearing means the manual
# backstop text was rewritten without the gap coverage.
if grep -q 'Staleness\.' "$RUNBOOK"; then
  pass "runbook item 8 documents the staleness gap"
else
  fail "runbook no longer documents the staleness gap" \
    "item 8's staleness bullet (kubestellar-mcp#1432) was removed; restore it or update this test together with the runbook edit"
fi
if grep -q 'no-notify-job' "$RUNBOOK"; then
  pass "runbook item 8 documents the no-notify-job gap"
else
  fail "runbook no longer documents the no-notify-job gap" \
    "item 8's no-notify-job bullet (kubestellar-mcp#1432) was removed; restore it or update this test together with the runbook edit"
fi

# Case 5: the runbook cites #1432 as the issue the replacement came from,
# so the gap paragraph cannot float free of its history.
if grep -q '#1432' "$RUNBOOK"; then
  pass "runbook cites the #1432 replacement-tracking issue"
else
  fail "runbook no longer cites #1432" \
    "the gap paragraph must keep pointing at the issue the replacement text came from, or name its successor if the issue is renumbered"
fi

# Case 6: the runbook's fuzz-target prose stays in sync with the
# authoritative matrix. Every target: name in fuzz.yml must appear in the
# runbook's "Detecting a Failed Scheduled Workflow" section, and the
# runbook must name the script that enforces matrix/source sync.
section_start=$(grep -n '^## Detecting a Failed Scheduled Workflow' "$RUNBOOK" | head -1 | cut -d: -f1)
section_end=$(awk -v s="$section_start" 'NR > s && /^## /{print NR; exit}' "$RUNBOOK")
if [ -z "$section_end" ]; then section_end=$(wc -l < "$RUNBOOK"); fi
# Capture the section once and grep the herestring, per the SC2337/SIGPIPE
# convention from 0988e4b and #1431: piping sed into grep -q races grep's
# early exit against sed's write under set -o pipefail and can fail the
# check on an unmodified runbook.
section_block="$(sed -n "${section_start},${section_end}p" "$RUNBOOK")"
missing_targets=""
while read -r target; do
  [ -z "$target" ] && continue
  if ! grep -qF "$target" <<< "$section_block"; then
    missing_targets="$missing_targets $target"
  fi
done < <(grep -oE '^\s+target: Fuzz[A-Za-z]+' "$FUZZ_WF" | awk '{print $2}' | sort -u)
if [ -z "$missing_targets" ]; then
  pass "runbook names every fuzz matrix target"
else
  fail "fuzz matrix targets missing from the runbook:$missing_targets" \
    "a target added to .github/workflows/fuzz.yml must also be added to the runbook's fuzz list (or the list reworded to defer to the matrix) in the same PR"
fi
if grep -q 'check-fuzz-matrix-completeness' "$RUNBOOK"; then
  pass "runbook points at the matrix/source sync mechanism"
else
  fail "runbook no longer names check-fuzz-matrix-completeness.sh" \
    "the fuzz list's authority pointer was dropped; restore it so readers know which artifact is authoritative"
fi

# Case 7: the runbook's no-notify-job bullet carries the mid-week-landing
# window triage (#1501): a notify job that lands between a workflow's cron
# slots reads as missing until the next slot fires, so a no-notify-job
# firing must be triaged against the workflow file on main before any
# workflow churn. The pins are the window's heading phrase, the live
# #1500 example, and the main-side verify command; dropping any of them
# leaves the next firing to be re-derived from scratch (the exact cost
# the 2026-12-08 firing paid).
if grep -qF 'Triage the mid-week-landing window before acting on a' <<< "$item8_block"; then
  pass "runbook item 8 triages the no-notify-job mid-week-landing window"
else
  fail "runbook item 8 lost the mid-week-landing window triage" \
    "the no-notify-job bullet no longer tells the triager to check whether the run predates the job's landing; restore the #1501 window-class wording together with this pin"
fi
if grep -q '#1500' <<< "$item8_block" && grep -q '#1501' <<< "$item8_block"; then
  pass "runbook item 8 cites the live #1500 firing and the #1501 fix tracker"
else
  fail "runbook item 8 dropped the #1500/#1501 citations" \
    "the window-class triage must keep naming the live firing it was derived from and the issue carrying the durable fix, or a reader cannot find the replacement text"
fi
if grep -qF "contents/.github/workflows/<wf>.yml?ref=main" <<< "$item8_block"; then
  pass "runbook item 8 gives the main-side verify command for the window"
else
  fail "runbook item 8 lost the main-side verify command" \
    "the triage steps must keep the gh api contents check that distinguishes a pre-landing run from a genuinely dropped job"
fi

# Case 8: #1501's workflow half landed, so the canary's no-notify-job arm
# must be gated on the workflow file on current main. When the gate is
# missing, the runbook's "landed with #1501's workflow half" wording claims
# discrimination the canary no longer performs, and the next mid-week
# notify-job landing reopens the six-day false-alarm window (#1500) this
# fix exists to close. The pins are the arm's main-side query, the
# informational-note echo, and the count test against the job definition.
if grep -q 'no-notify-job' "$CANARY" && \
   grep -q 'NOTIFY_ON_MAIN' "$CANARY" && \
   grep -q 'ref=main' "$CANARY" && \
   grep -qF "predates its notify job landing" "$CANARY"; then
  pass "canary gates the no-notify-job arm on main's workflow file (#1501)"
else
  fail "canary lost the no-notify-job main-side gate" \
    "NOTIFY_ON_MAIN, the ref=main contents query or the informational note is missing from alert-canary.yml; restore the #1501 gate or update the runbook's landed wording and this test together"
fi
if grep -qF "landed with #1501's workflow half" <<< "$item8_block"; then
  pass "runbook item 8 records the #1501 gate as landed"
else
  fail "runbook item 8 does not record the gate as landed" \
    "the durable-fix sentence still says the gate is only specced; update it together with the canary edit so the runbook cannot claim coverage the canary lost"
fi

# Case 9 (#1536, the patrol-liveness leg): the startup-failure patrol has
# no notify job, so it cannot join the WATCHED list - its liveness is a
# separate step in the canary. The pins hold both sides together:
#   9a. the canary invokes the tested patrol-liveness-count mode on a
#       non-comment line (the wiring-state detector: a comment-only
#       mention satisfies nothing), and the step's count comes from the
#       mode, not an inline gh query that would bypass the tested exit
#       contract;
#   9b. the canary's step keeps the fatal exit on zero runs (a dead
#       patrol must red the canary run, not just file an issue) and the
#       run_count= prefix strip the mode's single-line contract requires;
#   9c. the runbook's section intro keeps the never-runs caveat AND the
#       liveness-leg record: dropping the caveat re-claims self-signaling
#       coverage the patrol does not have (a patrol that never runs
#       produces zero signal), and dropping the leg record claims the
#       canary covers a step it lost. While the step is wired, both must
#       read; if the step is ever removed, the runbook must return to the
#       manual-detection caveat and this case flips with it (the same
#       pin-then-flip convention case 8 uses for #1501).
if grep -qE '^[^#]*scripts/startup_failure_patrol\.sh patrol-liveness-count' "$CANARY"; then
  pass "canary counts the patrol's runs through the tested patrol-liveness-count mode (#1536 wired)"
else
  fail "canary lost the patrol-liveness count step" \
    "alert-canary.yml must invoke scripts/startup_failure_patrol.sh patrol-liveness-count on an executed line (a comment-only mention counts for nothing); restore the step or flip this case and return the runbook's never-runs caveat to manual-detection wording in the same PR"
fi
if grep -qF 'COUNT=${COUNT#run_count=}' "$CANARY" && \
   grep -qE 'exit 1' "$CANARY" && \
   grep -qF 'Check startup-failure patrol ran in last 24h' "$CANARY"; then
  pass "canary's patrol-liveness step keeps the prefix strip, the fatal exit, and the spec's step name"
else
  fail "canary's patrol-liveness step lost its shape" \
    "the step must keep the run_count= prefix strip (the mode's single-line contract), an exit 1 on zero runs (a dead patrol reds the canary, not just an issue), and the 'Check startup-failure patrol ran in last 24h' step name the runbook records"
fi
if grep -qF 'never runs' "$RUNBOOK" && \
   grep -qF 'patrol-liveness-count' "$RUNBOOK" && \
   grep -qF 'Check startup-failure patrol ran in last' "$RUNBOOK"; then
  pass "runbook records the never-runs caveat and the wired liveness leg together"
else
  fail "runbook's patrol-liveness record is out of sync with the canary" \
    "while the canary carries the step, the section intro must keep both the never-runs caveat (what self-signaling does not cover) and the liveness-leg record naming patrol-liveness-count and the step; update the runbook and this test together with any canary edit"
fi

echo ""
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✅ alert-canary-staleness-doc-drift: ${TESTS_PASSED} / ${TESTS_RUN} checks passed"
else
  echo "❌ alert-canary-staleness-doc-drift: ${TESTS_FAILED} of ${TESTS_RUN} checks failed"
  exit 1
fi
