#!/bin/bash
# scripts/__tests__/startup-failure-patrol.canary.test.sh
#
# The canary-summary sections (57-66, 62e-62h): the alert canary own outcome record over every detector leg.
# Part of the startup-failure-patrol suite, split by mode family
# in issue #1796 (the patrol split). The shared harness (counters,
# asserts, repo paths, gh stub factories) lives in
# startup-failure-patrol-helpers.sh; this part carries only its
# own family's sections. Sourced verbatim from the pre-split
# single-file suite - no test was added, dropped or reworded.
# shellcheck disable=SC2154  # work_dir (and other scaffold vars) are assigned by the sourced helpers module


set -uo pipefail

# shellcheck source=scripts/__tests__/startup-failure-patrol-helpers.sh
. "$(cd "$(dirname "$0")" && pwd)/startup-failure-patrol-helpers.sh"

# --- 67. canary-summary: an all-clean measured window emits the record ---
# (#1572, the tap #978 / kb #4183 class, this repository's instance.)
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success FOLD_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=0 EVENT_CALLER_ACTION=none \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary clean exit" 0 "$code"
assert_contains "canary-summary clean line" "$output" \
  'CANARY_SUMMARY: {"patrol_liveness":"success","audit_liveness":"success","label_liveness":"success","fold_liveness":"success","stuck_status":"clean","stuck_run_count":"0","notify_status":"pass","notify_run_count":"7","stuck_action":"none","unvalidated_action":"unknown","event_caller_status":"clean","event_caller_run_count":"0","event_caller_action":"none","fold_outcome_status":"unknown","fold_outcome_action":"unknown","action":"none"}'
line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$line_count" -eq 1 ]; then
  pass "canary-summary clean single line"
else
  fail "canary-summary clean single line" "expected exactly one stdout line, got $line_count: $output"
fi

# --- 58. unbound legs default to the literal unknown, never clean ---
# The absent-measurement polarity: a future workflow edit that drops
# an env binding must surface as unknown, not as an all-clear. The
# patrol-liveness binding is the exact precedent the tap's #978 filed
# (PATROL_LIVENESS was bound in that workflow while the mode ignored
# it - a dead hand-off indistinguishable in the record from a wired
# one); this assertion pins the reading side of the same hand-off.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary unbound exit" 0 "$code"
assert_contains "canary-summary unbound patrol leg" "$output" \
  '"patrol_liveness":"unknown"'
assert_contains "canary-summary unbound audit leg" "$output" \
  '"audit_liveness":"unknown"'
assert_contains "canary-summary unbound label leg" "$output" \
  '"label_liveness":"unknown"'
assert_contains "canary-summary unbound stuck leg" "$output" \
  '"stuck_status":"unknown"'
assert_contains "canary-summary unbound stuck count leg" "$output" \
  '"stuck_run_count":"unknown"'
assert_contains "canary-summary unbound notify leg" "$output" \
  '"notify_status":"unknown"'
assert_contains "canary-summary unbound notify count leg" "$output" \
  '"notify_run_count":"unknown"'
assert_contains "canary-summary unbound action leg" "$output" \
  '"action":"unknown"'
assert_contains "canary-summary unbound event-caller leg" "$output" \
  '"event_caller_status":"unknown"'
assert_contains "canary-summary unbound event-caller count leg" "$output" \
  '"event_caller_run_count":"unknown"'
assert_contains "canary-summary unbound event-caller action leg" "$output" \
  '"event_caller_action":"unknown"'
assert_not_contains "canary-summary unbound event-caller never reads clean" "$output" \
  '"event_caller_status":"clean"'
assert_not_contains "canary-summary unbound event-caller action never none" "$output" \
  '"event_caller_action":"none"'
assert_not_contains "canary-summary unbound never reads success" "$output" \
  '"patrol_liveness":"success"'
assert_not_contains "canary-summary unbound audit never reads success" "$output" \
  '"audit_liveness":"success"'
assert_not_contains "canary-summary unbound label never reads success" "$output" \
  '"label_liveness":"success"'
assert_not_contains "canary-summary unbound never reads clean" "$output" \
  '"stuck_status":"clean"'
assert_not_contains "canary-summary unbound never reads pass" "$output" \
  '"notify_status":"pass"'
assert_not_contains "canary-summary unbound count never a zero" "$output" \
  '"stuck_run_count":"0"'

# --- 59. a detected window is the canary detecting its class, exit 0 ---
# A failed patrol-liveness step, a failed audit-liveness step, a stuck
# run and a failing notify job each file their own tracker and exit 1
# in their own step; the record carries the detection and this mode
# exits 0 - the alarm belongs to the step that filed it, the same
# polarity patrol-summary's "burst" status carries.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=failure AUDIT_LIVENESS=failure \
  STUCK_STATUS=stuck STUCK_RUN_COUNT=2 \
  NOTIFY_STATUS=failed NOTIFY_RUN_COUNT=6 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary detected exit" 0 "$code"
assert_contains "canary-summary detected patrol leg" "$output" \
  '"patrol_liveness":"failure"'
assert_contains "canary-summary detected audit leg" "$output" \
  '"audit_liveness":"failure"'
assert_contains "canary-summary detected stuck leg" "$output" \
  '"stuck_status":"stuck","stuck_run_count":"2"'
assert_contains "canary-summary detected notify leg" "$output" \
  '"notify_status":"failed"'

# The audit-liveness leg's own detected reading (#1575's record half):
# a failed audit-liveness step (its zero-run alarm branch filed the
# dead-audit tracker and exited 1) still records as a detected window,
# exit 0, the same polarity the patrol's failure leg carries.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=failure \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary detected-audit exit" 0 "$code"
assert_contains "canary-summary detected-audit leg" "$output" \
  '"audit_liveness":"failure"'
assert_not_contains "canary-summary detected-audit patrol stays clean" "$output" \
  '"patrol_liveness":"failure"'

# The label-liveness leg's own detected reading (#1624's record half):
# a failed label-liveness step (its zero-run alarm branch filed the
# dead-label-ensure tracker and exited 1) still records as a detected
# window, exit 0, the same polarity the audit's failure leg carries.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=failure \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary detected-label exit" 0 "$code"
assert_contains "canary-summary detected-label leg" "$output" \
  '"label_liveness":"failure"'
assert_not_contains "canary-summary detected-label patrol stays clean" "$output" \
  '"patrol_liveness":"failure"'
assert_not_contains "canary-summary detected-label audit stays clean" "$output" \
  '"audit_liveness":"failure"'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=skipped \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 \
  NOTIFY_STATUS=stale NOTIFY_RUN_COUNT=6 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stale-notify exit" 0 "$code"
assert_contains "canary-summary stale-notify leg" "$output" \
  '"notify_status":"stale"'
assert_contains "canary-summary audit skipped passes through" "$output" \
  '"audit_liveness":"skipped"'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=cancelled AUDIT_LIVENESS=cancelled LABEL_LIVENESS=cancelled \
  STUCK_STATUS=unknown STUCK_RUN_COUNT=unknown \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary cancelled-outcome exit" 0 "$code"
assert_contains "canary-summary cancelled-outcome leg" "$output" \
  '"patrol_liveness":"cancelled"'
assert_contains "canary-summary cancelled-outcome audit leg" "$output" \
  '"audit_liveness":"cancelled"'
assert_contains "canary-summary cancelled-outcome label leg" "$output" \
  '"label_liveness":"cancelled"'

# --- 60. a dead query on any leg emits-then-exits-1 ---
# The summary step runs if: always() and is the step that can wash a
# red out, so a query_error leg must carry its own exit status.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=query_error \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary patrol query_error exit" 1 "$code"
assert_contains "canary-summary patrol query_error line" "$output" \
  '"patrol_liveness":"query_error"'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_STATUS=query_error STUCK_RUN_COUNT=unknown \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stuck query_error exit" 1 "$code"
assert_contains "canary-summary stuck query_error line" "$output" \
  '"stuck_status":"query_error","stuck_run_count":"unknown"'
assert_contains "canary-summary stuck query_error count never a zero" "$output" \
  '"stuck_run_count":"unknown"'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  NOTIFY_STATUS=query_error NOTIFY_RUN_COUNT=unknown \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary notify query_error exit" 1 "$code"
assert_contains "canary-summary notify query_error line" "$output" \
  '"notify_status":"query_error","notify_run_count":"unknown"'

# --- 61. an out-of-vocabulary bound value fails BEFORE any emission ---
# A partial record is worse than none - it reads as a run that
# happened. Each leg's vocabulary is its step's own outcome set plus
# the unknown default.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=bogus \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad patrol vocab exit" 1 "$code"
assert_contains "canary-summary bad patrol vocab message" "$output" \
  "PATROL_LIVENESS must be one of unknown|success|failure|cancelled|skipped|query_error"
assert_not_contains "canary-summary bad patrol vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_STATUS=fresh \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad stuck vocab exit" 1 "$code"
assert_contains "canary-summary bad stuck vocab message" "$output" \
  "STUCK_STATUS must be one of unknown|clean|stuck|query_error"
assert_not_contains "canary-summary bad stuck vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

# The audit leg's vocabulary is the step-outcome set without
# query_error (the audit-liveness step writes no status output to
# derive it from - #1575's wiring binds the outcome verbatim), so a
# derived-style binding must be rejected rather than silently read.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  AUDIT_LIVENESS=query_error \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad audit vocab exit" 1 "$code"
assert_contains "canary-summary bad audit vocab message" "$output" \
  "AUDIT_LIVENESS must be one of unknown|success|failure|cancelled|skipped"
assert_not_contains "canary-summary bad audit vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

# The label leg's vocabulary is the step-outcome set without
# query_error (the same shape as the audit leg - the label-liveness
# step writes no status output to derive it from, #1624's wiring
# binds the outcome verbatim), so a derived-style binding must be
# rejected rather than silently read.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  LABEL_LIVENESS=query_error \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad label vocab exit" 1 "$code"
assert_contains "canary-summary bad label vocab message" "$output" \
  "LABEL_LIVENESS must be one of unknown|success|failure|cancelled|skipped"
assert_not_contains "canary-summary bad label vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  NOTIFY_STATUS=green \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad notify vocab exit" 1 "$code"
assert_contains "canary-summary bad notify vocab message" "$output" \
  "NOTIFY_STATUS must be one of unknown|pass|failed|stale|query_error"
assert_not_contains "canary-summary bad notify vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

# --- 62. the status/count cross-checks reject broken pairs ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_STATUS=clean STUCK_RUN_COUNT=3 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary clean-needs-zero exit" 1 "$code"
assert_contains "canary-summary clean-needs-zero message" "$output" \
  "a clean STUCK_STATUS requires STUCK_RUN_COUNT 0"
assert_not_contains "canary-summary clean-needs-zero emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_STATUS=stuck STUCK_RUN_COUNT=0 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stuck-needs-positive exit" 1 "$code"
assert_contains "canary-summary stuck-needs-positive message" "$output" \
  "a stuck STUCK_STATUS requires a positive-integer STUCK_RUN_COUNT"
assert_not_contains "canary-summary stuck-needs-positive emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_STATUS=stuck STUCK_RUN_COUNT=two \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stuck-needs-numeric exit" 1 "$code"
assert_not_contains "canary-summary stuck-needs-numeric emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_STATUS=query_error STUCK_RUN_COUNT=0 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stuck-queryerror-unknown exit" 1 "$code"
assert_contains "canary-summary stuck-queryerror-unknown message" "$output" \
  "a query_error STUCK_STATUS requires the STUCK_RUN_COUNT literal unknown"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=seven \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary pass-needs-integer exit" 1 "$code"
assert_contains "canary-summary pass-needs-integer message" "$output" \
  "a pass NOTIFY_STATUS requires an integer NOTIFY_RUN_COUNT"
assert_not_contains "canary-summary pass-needs-integer emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  NOTIFY_STATUS=query_error NOTIFY_RUN_COUNT=0 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary notify-queryerror-unknown exit" 1 "$code"
assert_contains "canary-summary notify-queryerror-unknown message" "$output" \
  "a query_error NOTIFY_STATUS requires the NOTIFY_RUN_COUNT literal unknown"

# --- 62b. the stuck arm's action leg carries what the arm did ---
# (mcp #1583, the console #25766 / docs #7932 sibling class, this
# repository's instance): the record must name what each alarm arm
# DID, not only what it measured - a run whose stuck step commented
# on a tracker records issue/comment, a self-healed sweep records
# cancel_clean, and an unbound leg records unknown, never none. The
# emission is additive (new fields after notify_run_count, before
# the run-wide action), so an existing grep over the earlier keys
# cannot break.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success \
  STUCK_STATUS=stuck STUCK_RUN_COUNT=1 \
  STUCK_ACTION=comment UNVALIDATED_ACTION=none \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stuck-action comment exit" 0 "$code"
assert_contains "canary-summary stuck-action comment line" "$output" \
  'CANARY_SUMMARY: {"patrol_liveness":"success","audit_liveness":"success","label_liveness":"success","fold_liveness":"unknown","stuck_status":"stuck","stuck_run_count":"1","notify_status":"pass","notify_run_count":"7","stuck_action":"comment","unvalidated_action":"none","event_caller_status":"unknown","event_caller_run_count":"unknown","event_caller_action":"unknown","fold_outcome_status":"unknown","fold_outcome_action":"unknown","action":"issue"}'

# The self-heal sweep's cleared exit (the #1578 arm once it lands):
# detected, swept, re-measured zero, exited green - a MEASURED
# action, so cancel_clean, not none. This is the reading the
# reviewer's info-level note on PR #1591 asked the record to carry:
# a green run that resolved a stuck window must not read as a run
# that did nothing.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success \
  STUCK_STATUS=stuck STUCK_RUN_COUNT=1 \
  STUCK_ACTION=cancel_clean \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary cancel_clean exit" 0 "$code"
assert_contains "canary-summary cancel_clean carried" "$output" \
  '"stuck_action":"cancel_clean"'

# The unbound polarity, both new legs: a dropped binding surfaces as
# the literal unknown, never as none (a measured clean window) - the
# same rule every leg's absent-measurement default carries.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary unbound action legs exit" 0 "$code"
assert_contains "canary-summary unbound stuck action" "$output" \
  '"stuck_action":"unknown"'
assert_contains "canary-summary unbound unvalidated action" "$output" \
  '"unvalidated_action":"unknown"'
assert_not_contains "canary-summary unbound stuck action never none" "$output" \
  '"stuck_action":"none"'
assert_not_contains "canary-summary unbound unvalidated action never none" "$output" \
  '"unvalidated_action":"none"'

# --- 62c. the action legs' vocabularies are closed sets ---
# The same fail-fast contract the status legs carry: an
# out-of-vocabulary binding exits 1 BEFORE any emission, because a
# partial record is worse than none. cancel_clean is stuck-only (the
# unvalidated class has no sweep), and both messages name the shared
# vocabulary constant.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_ACTION=bogus \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad stuck-action vocab exit" 1 "$code"
assert_contains "canary-summary bad stuck-action vocab message" "$output" \
  "STUCK_ACTION must be one of none|issue|comment|cancel_clean|unknown"
assert_not_contains "canary-summary bad stuck-action vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  UNVALIDATED_ACTION=cancel_clean \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary cancel_clean is stuck-only exit" 1 "$code"
assert_contains "canary-summary cancel_clean is stuck-only message" "$output" \
  "UNVALIDATED_ACTION must be one of none|issue|comment|unknown"
assert_not_contains "canary-summary cancel_clean is stuck-only emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  UNVALIDATED_ACTION=bogus \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad unvalidated-action vocab exit" 1 "$code"
assert_contains "canary-summary bad unvalidated-action vocab message" "$output" \
  "UNVALIDATED_ACTION must be one of none|issue|comment|unknown"
assert_not_contains "canary-summary bad unvalidated-action vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

# --- 62d. the status/action pair coherence (the #1595 half's own
# broken-hand-off guard, the same class the status/count
# cross-checks reject): a measured stuck_status pins what its arm's
# action leg may say, because the workflow writes stuck_action on
# the exit path its measurement selected. A clean window only
# reaches the arm that filed nothing (none) or the sweep that
# cleared it (cancel_clean); a stuck window always reaches a filing
# or sweeping arm (never none - a stuck window with no action is
# the invisible-action shape the record exists to prevent); a
# dead query cannot have filed anything (unknown). An unknown
# status keeps any action, the same one-sided rule the count
# checks carry for counts.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=comment \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary clean-with-comment action exit" 1 "$code"
assert_contains "canary-summary clean-with-comment action message" "$output" \
  "a clean STUCK_STATUS requires STUCK_ACTION none or cancel_clean (got 'comment')"
assert_not_contains "canary-summary clean-with-comment action emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success \
  STUCK_STATUS=stuck STUCK_RUN_COUNT=1 STUCK_ACTION=none \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary stuck-with-none action exit" 1 "$code"
assert_contains "canary-summary stuck-with-none action message" "$output" \
  "a stuck STUCK_STATUS requires a filing or sweeping STUCK_ACTION, not none (got 'none')"
assert_not_contains "canary-summary stuck-with-none action emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success \
  STUCK_STATUS=query_error STUCK_RUN_COUNT=unknown STUCK_ACTION=comment \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary query-error-with-comment action exit" 1 "$code"
assert_contains "canary-summary query-error-with-comment action message" "$output" \
  "a query_error STUCK_STATUS requires the STUCK_ACTION literal unknown (got 'comment')"

# The coherent pairs stay green: the clean/none, clean/cancel_clean,
# stuck/comment and stuck/issue shapes the workflow's exit paths
# produce, and the unknown-status keeps any action (the unbound
# measurement - the `|| 'unknown'` fallback arms deliver it).
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=cancel_clean \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary clean-with-cancel_clean exit" 0 "$code"
assert_contains "canary-summary clean-with-cancel_clean carried" "$output" \
  '"stuck_action":"cancel_clean"'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success \
  STUCK_STATUS=unknown STUCK_RUN_COUNT=unknown STUCK_ACTION=comment \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary unknown-status-keeps-action exit" 0 "$code"
assert_contains "canary-summary unknown-status-keeps-action carried" "$output" \
  '"stuck_action":"comment"'

# --- 62e. the event-caller window's legs (#1712, the kb #4311
# port, the #1595 shape one window over): a measured detected pair
# with its filing action rides the record at info level and the
# mode exits 0 (the alarm belongs to the step that filed it). ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
  EVENT_CALLER_STATUS=detected EVENT_CALLER_RUN_COUNT=2 EVENT_CALLER_ACTION=issue \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller detected exit" 0 "$code"
assert_contains "canary-summary event-caller detected legs" "$output" \
  '"event_caller_status":"detected","event_caller_run_count":"2","event_caller_action":"issue"'

# A measured clean pair with its none action rides at info level
# too (covered by the all-clean case's byte-exact line above; the
# unbound polarity is pinned in the unbound-legs case).

# --- 62f. a dead event-caller query emits-then-exits-1: the
# if: always() summary step must not wash the event-caller step's
# own red out (the same rule the stuck and notify query_error legs
# carry). ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=query_error EVENT_CALLER_RUN_COUNT=unknown EVENT_CALLER_ACTION=unknown \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller query_error exit" 1 "$code"
assert_contains "canary-summary event-caller query_error line" "$output" \
  '"event_caller_status":"query_error"'
assert_contains "canary-summary event-caller query_error count never a zero" "$output" \
  '"event_caller_run_count":"unknown"'

# --- 62g. an out-of-vocabulary event-caller status or action
# exits 1 BEFORE any emission (a partial record is worse than
# none). ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=fresh \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad event-caller vocab exit" 1 "$code"
assert_contains "canary-summary bad event-caller vocab message" "$output" \
  "EVENT_CALLER_STATUS must be one of unknown|clean|detected|query_error"
assert_not_contains "canary-summary bad event-caller vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_ACTION=bogus \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad event-caller-action vocab exit" 1 "$code"
assert_contains "canary-summary bad event-caller-action vocab message" "$output" \
  "EVENT_CALLER_ACTION must be one of none|issue|comment|cancel_clean|unknown"
assert_not_contains "canary-summary bad event-caller-action vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

# --- 62h. the event-caller status/count and status/action
# cross-checks reject broken pairs before emission (the same
# broken-hand-off class the stuck cross-checks reject). ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=2 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller clean-needs-zero exit" 1 "$code"
assert_contains "canary-summary event-caller clean-needs-zero message" "$output" \
  "a clean EVENT_CALLER_STATUS requires EVENT_CALLER_RUN_COUNT 0"
assert_not_contains "canary-summary event-caller clean-needs-zero emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=detected EVENT_CALLER_RUN_COUNT=0 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller detected-needs-positive exit" 1 "$code"
assert_contains "canary-summary event-caller detected-needs-positive message" "$output" \
  "a detected EVENT_CALLER_STATUS requires a positive-integer EVENT_CALLER_RUN_COUNT"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=detected EVENT_CALLER_RUN_COUNT=1 EVENT_CALLER_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller detected-with-none exit" 1 "$code"
assert_contains "canary-summary event-caller detected-with-none message" "$output" \
  "a detected EVENT_CALLER_STATUS requires a filing EVENT_CALLER_ACTION, not none"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=0 EVENT_CALLER_ACTION=comment \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller clean-with-comment exit" 1 "$code"
assert_contains "canary-summary event-caller clean-with-comment message" "$output" \
  "a clean EVENT_CALLER_STATUS requires EVENT_CALLER_ACTION none (got 'comment')"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=query_error EVENT_CALLER_RUN_COUNT=unknown EVENT_CALLER_ACTION=comment \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller query-error-with-comment exit" 1 "$code"
assert_contains "canary-summary event-caller query-error-with-comment message" "$output" \
  "a query_error EVENT_CALLER_STATUS requires the EVENT_CALLER_ACTION literal unknown (got 'comment')"

# An unknown status riding a numeric count is a broken binding too
# (only the fallback pair unknown/unknown reads as the absent
# measurement - a successful query prints clean|detected).
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=unknown EVENT_CALLER_RUN_COUNT=5 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller unknown-with-count exit" 1 "$code"
assert_contains "canary-summary event-caller unknown-with-count message" "$output" \
  "an unknown EVENT_CALLER_STATUS requires the EVENT_CALLER_RUN_COUNT literal unknown (got '5')"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_STATUS=query_error EVENT_CALLER_RUN_COUNT=0 \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary event-caller queryerror-unknown exit" 1 "$code"
assert_contains "canary-summary event-caller queryerror-unknown message" "$output" \
  "a query_error EVENT_CALLER_STATUS requires the EVENT_CALLER_RUN_COUNT literal unknown"

# --- 62i. the fold-outcome window's legs (kubestellar-mcp#1830,
# the #1712 shape one window over; the record half of the
# fold-outcome step PR #1822 landed without): a measured pending
# pair with its filing action rides the record at info level and
# the mode exits 0 (the alarm belongs to the step that filed it).
# This is the 2026-12-26 shape the workflow half's missing
# CANARY_ACTION term produced invisibly: run 51919155833's
# fold-outcome step filed #1826 while the run-wide action read
# none. ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success FOLD_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=0 EVENT_CALLER_ACTION=none \
  FOLD_OUTCOME_STATUS=pending FOLD_OUTCOME_ACTION=issue \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary fold-outcome pending exit" 0 "$code"
assert_contains "canary-summary fold-outcome pending legs" "$output" \
  '"event_caller_action":"none","fold_outcome_status":"pending","fold_outcome_action":"issue","action":"issue"'

# The unbound polarity, both new legs: a dropped or not-yet-landed
# binding surfaces as the literal unknown, never as clean or none
# (a measured window) - the same rule every leg's
# absent-measurement default carries. Until the workflow half
# lands its FOLD_OUTCOME_* bindings every real record reads this
# pair, which is the correct interim state, not an all-clear.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary unbound fold-outcome exit" 0 "$code"
assert_contains "canary-summary unbound fold-outcome status" "$output" \
  '"fold_outcome_status":"unknown"'
assert_contains "canary-summary unbound fold-outcome action" "$output" \
  '"fold_outcome_action":"unknown"'
assert_not_contains "canary-summary unbound fold-outcome status never clean" "$output" \
  '"fold_outcome_status":"clean"'
assert_not_contains "canary-summary unbound fold-outcome action never none" "$output" \
  '"fold_outcome_action":"none"'

# --- 62j. an out-of-vocabulary fold-outcome status or action
# exits 1 BEFORE any emission (a partial record is worse than
# none). The status vocabulary is the fold script's own
# UNRELEASED_FOLD_SUMMARY status set (clean|pending), not a
# step-outcome set: the fold-outcome step has no query path (the
# fold script's --check is offline and deterministic), so no
# query_error member exists and a derived-style binding must be
# rejected rather than silently read. ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_STATUS=fresh \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad fold-outcome vocab exit" 1 "$code"
assert_contains "canary-summary bad fold-outcome vocab message" "$output" \
  "FOLD_OUTCOME_STATUS must be one of unknown|clean|pending"
assert_not_contains "canary-summary bad fold-outcome vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_STATUS=query_error \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary fold-outcome has no query_error exit" 1 "$code"
assert_contains "canary-summary fold-outcome has no query_error message" "$output" \
  "FOLD_OUTCOME_STATUS must be one of unknown|clean|pending"
assert_not_contains "canary-summary fold-outcome has no query_error emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_ACTION=bogus \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary bad fold-outcome-action vocab exit" 1 "$code"
assert_contains "canary-summary bad fold-outcome-action vocab message" "$output" \
  "FOLD_OUTCOME_ACTION must be one of none|issue|comment|cancel_clean|unknown"
assert_not_contains "canary-summary bad fold-outcome-action vocab emits nothing" "$output" \
  "CANARY_SUMMARY:"

# --- 62j-2. a multi-line out-of-vocabulary value cannot forge
# extra log lines on the exit-1 path (PR #1831's review
# follow-up): the error arm echoes the flattened value, newline
# and carriage return read as a single space, so the refusal is
# exactly one line. ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_STATUS=$'forged\nsecond-line' \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary forged fold-outcome status exit" 1 "$code"
assert_contains "canary-summary forged fold-outcome status message" "$output" \
  "FOLD_OUTCOME_STATUS must be one of unknown|clean|pending (got 'forged second-line')"
assert_not_contains "canary-summary forged fold-outcome status emits nothing" "$output" \
  "CANARY_SUMMARY:"
line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$line_count" -eq 1 ]; then
  pass "canary-summary forged fold-outcome status single line"
else
  fail "canary-summary forged fold-outcome status single line" "expected exactly one stderr line, got $line_count: $output"
fi

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_ACTION=$'forged\rsecond-line' \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary forged fold-outcome action exit" 1 "$code"
assert_contains "canary-summary forged fold-outcome action message" "$output" \
  "FOLD_OUTCOME_ACTION must be one of none|issue|comment|cancel_clean|unknown (got 'forged second-line')"
assert_not_contains "canary-summary forged fold-outcome action emits nothing" "$output" \
  "CANARY_SUMMARY:"

# --- 62k. the fold-outcome status/action cross-checks reject
# broken pairs before emission (the same broken-hand-off class the
# stuck and event-caller cross-checks reject): a clean gate only
# reaches the arm that filed nothing, a pending gate always
# reaches a filing arm - the pending-with-none pair is the exact
# invisible-action shape the 2026-12-26 run's record took
# run-wide, the finding kubestellar-mcp#1830 records. ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_STATUS=pending FOLD_OUTCOME_ACTION=none \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary fold-outcome pending-with-none exit" 1 "$code"
assert_contains "canary-summary fold-outcome pending-with-none message" "$output" \
  "a pending FOLD_OUTCOME_STATUS requires a filing FOLD_OUTCOME_ACTION, not none"
assert_not_contains "canary-summary fold-outcome pending-with-none emits nothing" "$output" \
  "CANARY_SUMMARY:"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  FOLD_OUTCOME_STATUS=clean FOLD_OUTCOME_ACTION=comment \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary fold-outcome clean-with-comment exit" 1 "$code"
assert_contains "canary-summary fold-outcome clean-with-comment message" "$output" \
  "a clean FOLD_OUTCOME_STATUS requires FOLD_OUTCOME_ACTION none (got 'comment')"
assert_not_contains "canary-summary fold-outcome clean-with-comment emits nothing" "$output" \
  "CANARY_SUMMARY:"

# The coherent pairs stay green, and an unknown status keeps any
# action (the unbound measurement until the workflow half lands -
# the `|| 'unknown'` fallback shape the sibling legs deliver).
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success FOLD_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=0 EVENT_CALLER_ACTION=none \
  FOLD_OUTCOME_STATUS=unknown FOLD_OUTCOME_ACTION=comment \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=issue \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary fold-outcome unknown-keeps-action exit" 0 "$code"
assert_contains "canary-summary fold-outcome unknown-keeps-action carried" "$output" \
  '"fold_outcome_status":"unknown","fold_outcome_action":"comment"'

# --- 63. the GITHUB_STEP_SUMMARY table appends when set ---
summary_file="$(mktemp)"
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success FOLD_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=0 EVENT_CALLER_ACTION=none \
  FOLD_OUTCOME_STATUS=clean FOLD_OUTCOME_ACTION=none \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  GITHUB_STEP_SUMMARY="$summary_file" \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary summary-file exit" 0 "$code"
assert_contains "canary-summary step-summary heading" "$(cat "$summary_file")" \
  '### Canary summary'
assert_contains "canary-summary step-summary header row" "$(cat "$summary_file")" \
  '| patrol_liveness | audit_liveness | label_liveness | fold_liveness | stuck_status | stuck_run_count | notify_status | notify_run_count | stuck_action | unvalidated_action | event_caller_status | event_caller_run_count | event_caller_action | fold_outcome_status | fold_outcome_action | action |'
assert_contains "canary-summary step-summary value row" "$(cat "$summary_file")" \
  '| success | success | success | success | clean | 0 | pass | 7 | none | unknown | clean | 0 | none | clean | none | none |'
assert_not_contains "canary-summary step-summary not on stdout" "$output" \
  '### Canary summary'
# The delimiter row carries exactly as many cells as the header
# and value rows (PR #1831's review follow-up): the 16-column
# table's separator was short one cell, which GitHub's markdown
# renderer reads as a malformed table. Every row of the rendered
# table must count 17 pipes.
table_pipe_counts="$(awk -F'|' '/^\|/ {print NF-1}' "$summary_file" | sort -u)"
table_distinct_pipe_counts="$(printf '%s\n' "$table_pipe_counts" | grep -c . || true)"
if [ "$table_distinct_pipe_counts" -eq 1 ] && [ "$table_pipe_counts" -eq 17 ]; then
  pass "canary-summary step-summary delimiter row cell count"
else
  fail "canary-summary step-summary delimiter row cell count" "expected every table row to carry 17 pipes, saw: $table_pipe_counts
-------------- summary file --------------
$(cat "$summary_file")
-------------------------------------------"
fi
rm -f "$summary_file"

# An unset GITHUB_STEP_SUMMARY leaves no file behind and no table on
# stdout (the by-hand run's contract).
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary no-summary-file exit" 0 "$code"
assert_not_contains "canary-summary no-summary-file table on stdout" "$output" \
  '| patrol_liveness |'

# --- 64. missing REPOSITORY is the required-env-var refusal ---
output=$("$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary missing-env exit" 1 "$code"
assert_contains "canary-summary missing-env message" "$output" \
  'missing required env var REPOSITORY'
assert_not_contains "canary-summary missing-env emits nothing" "$output" \
  'CANARY_SUMMARY:'

# --- 65. no other mode's stdout gains a CANARY_SUMMARY line ---
# The workflow captures mode stdout in command substitutions (the
# liveness and stuck steps' COUNT captures); a stray summary line in
# any captured mode would corrupt the caller's numeric guard.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "no-leak patrol-summary exit" 0 "$code"
assert_not_contains "no-leak patrol-summary" "$output" "CANARY_SUMMARY"

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 \
  GITHUB_STEP_SUMMARY="/dev/null" \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "no-leak patrol-summary with summary-file exit" 0 "$code"
assert_not_contains "no-leak patrol-summary with summary-file" "$output" "CANARY_SUMMARY"

# --- 66. the unknown-mode error message lists canary-summary ---
output=$("$SCRIPT" not-a-real-mode 2>&1)
code=$?
assert_exit_code "unknown-mode canary-summary exit" 1 "$code"
assert_contains "unknown-mode message lists canary-summary" "$output" \
  'canary-summary'

# The tally once lived HERE (an early-exit block between family 66
# and the ensure-label/gap families below). That placement was a
# structural hole: every family added below it (67-72 ensure-label,
# 47+ the gap family, and the #1791 bound family) printed its
# failures but never gated the suite's exit code - a mutated
# expectation in any of them read as a passing suite (verified by
# mutation: a forced gap-family failure exits 0 on the pre-move
# tree). The tally now runs at the file's end, where it was always
# meant to be, so EVERY family gates the exit. The echo "" and the
# pass line moved with it.


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (canary part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (canary part)"
