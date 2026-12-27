#!/bin/bash
# scripts/__tests__/canary-summary-usage-comment-drift.test.sh
#
# Drift tests for the dispatcher's own usage header versus the
# canary-summary mode's emitted record (kubestellar-mcp#1835). The
# usage comment in scripts/startup_failure_patrol.sh is the first
# surface the script prints on a bad invocation and the one a
# responder reading the file top-down meets before the runbook, so
# it enumerates the CANARY_SUMMARY record's key set and the detector
# windows a canary run measures. Every record extension since #1572
# landed without touching that block - the audit/label/fold liveness
# legs (#1575, #1624, #1689), the stuck_action/unvalidated_action
# legs (#1595), the event_caller_* legs (#1712) and the
# fold_outcome_* legs (#1830, PR #1831) each grew the mode's
# emission while leaving the dispatcher's own usage text behind,
# and no suite pinned the comment, so the drift went unnoticed
# across five consecutive record extensions.
#
# The contract here is the same source-driven both-directions shape
# the wiring suite's case 5/5a holds for the runbook: the record's
# key set is DERIVED from the mode's own emission (the
# `CANARY_SUMMARY: {...}` printf in
# scripts/lib/startup-failure-patrol-modes/canary.sh), never a
# hand-copied list, and the usage comment's CANARY_SUMMARY
# enumeration must carry exactly that set:
#
#   - a key the mode emits that the comment does not enumerate is
#     the original #1835 shape (a responder reading the usage text
#     cannot name half the record they are told to grep for);
#   - a key the comment enumerates that the mode no longer emits is
#     the dead hand-off polarity (the tap #978 lesson: documented
#     shape the code no longer produces).
#
# The window-count sentence is pinned the same way: the comment says
# "One canary run measures N detector windows" and then names them;
# the count is derived from the liveness/status leg set the mode
# reads, so the next window landing costs one key in the printf, one
# leg in the env contract AND one window in this sentence, with a
# red test if any is missed.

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
CANARY_MODE="$ROOT/scripts/lib/startup-failure-patrol-modes/canary.sh"

if [ ! -f "$PATROL_SCRIPT" ]; then
  echo "canary-summary-usage-comment-drift.test.sh: dispatcher not found at $PATROL_SCRIPT" >&2
  exit 2
fi
if [ ! -f "$CANARY_MODE" ]; then
  echo "canary-summary-usage-comment-drift.test.sh: canary mode module not found at $CANARY_MODE" >&2
  exit 2
fi

echo ""
echo "canary-summary-usage-comment-drift (dispatcher usage comment vs canary.sh emission)"
echo ""

# The emitted key set, derived from the mode's own printf: the
# `CANARY_SUMMARY: {` format string carries one `"<key>":"%s"` pair
# per record key, so extracting every quoted key before a `:` gives
# the set in the emission's own (stable, grep-marker) order. The
# derivation reads the format string line, not the argument list,
# so a leg whose value expression is refactored (a variable renamed,
# a default moved) cannot break the walk.
EMIT_LINE="$(grep -F "printf 'CANARY_SUMMARY: {" "$CANARY_MODE" | head -1)"
if [ -z "$EMIT_LINE" ]; then
  echo "canary-summary-usage-comment-drift.test.sh: CANARY_SUMMARY printf not found in $CANARY_MODE" >&2
  exit 2
fi
EMITTED_KEYS="$(printf '%s' "$EMIT_LINE" | grep -oE '"[a-z_]+":"%s"' | tr -d '":%' | sed 's/s$//' | sort -u)"
EMITTED_COUNT="$(printf '%s\n' "$EMITTED_KEYS" | grep -c . || true)"
# Guard the derivation itself, the same minimum shape the wiring
# suite's case 5 carries: a regex change in the printf that reads
# fewer keys than the mode is known to carry is a broken walk, not
# a smaller record - fail rather than pinning a shrunken set.
if [ "$EMITTED_COUNT" -lt 16 ]; then
  fail "the emission-derived key set fell below the known minimum (${EMITTED_COUNT} < 16)" \
    "the derivation reads quoted keys from the CANARY_SUMMARY printf; if the emission's shape changed, update the derivation in the same PR, never the minimum"
else
  pass "the record's key set derived from the emission (${EMITTED_COUNT} keys)"
fi

# The usage comment's CANARY_SUMMARY enumeration, sliced to the
# dispatcher's own comment block: the enumeration runs from the
# `CANARY_SUMMARY:` marker to the closing backtick that ends the
# record literal. Joining the slice on spaces first lets a key whose
# `"<key>":"` fragment wraps mid-line (the comment column-wraps the
# JSON) still match, the same wrapped-sentence shape the sibling
# drift suites handle by joining before matching.
COMMENT_START="$(grep -nF '`CANARY_SUMMARY:' "$PATROL_SCRIPT" | head -1 | cut -d: -f1)"
if [ -z "$COMMENT_START" ]; then
  COMMENT_BLOCK=""
else
  # The enumeration ends at the first line after the marker that
  # closes the record literal (the key list's closing backtick).
  # grep -nF with a fixed-string match, not an awk regex: the closing
  # marker contains a backtick, and awk escape handling of a backtick
  # inside a /.../ regex is implementation-dependent (a runner whose
  # awk treats the escape differently finds no end line, falls through
  # to the wc -l fallback, and reads the whole env contract as the
  # enumeration - the phantom-key failure the first CI run of this
  # suite showed). The awk here only filters grep line numbers, so it
  # carries no regex at all.
  COMMENT_END="$(grep -nF '}`' "$PATROL_SCRIPT" | awk -F: -v s="$COMMENT_START" '$1 >= s {print $1; exit}')"
  if [ -z "$COMMENT_END" ]; then
    COMMENT_END="$(wc -l < "$PATROL_SCRIPT")"
  fi
  COMMENT_BLOCK="$(sed -n "${COMMENT_START},${COMMENT_END}p" "$PATROL_SCRIPT")"
fi
# Strip each line's leading `#` comment marker before joining so a
# key list wrapped across comment lines reads as one list (a token
# like `#     label_liveness` is not a bare key).
COMMENT_JOINED="$(printf '%s' "$COMMENT_BLOCK" | sed 's/^[[:space:]]*#//' | tr '\n' ' ' | tr -s ' ')"

# The comment's enumerated key set: every bare snake_case token in
# the joined block (the enumeration is a comma-separated key list;
# parenthetical asides and prose words contain spaces or parens and
# are excluded by the bare-token shape).
# The first comma part still carries the record-name prefix (the
# list opens mid-part after `{`) and the last carries the closing
# `}`, so each part is trimmed to its leading/trailing bare token
# before the bare-key shape test.
COMMENT_KEYS="$(printf '%s' "$COMMENT_JOINED" | tr ',' '\n' | sed 's/^[^{]*{//;s/}.*$//;s/^[[:space:]]*//;s/[[:space:]]*$//' | grep -xE '[a-z_]+' | sort -u)"

# Case 1: every key the mode emits is enumerated in the usage
# comment. A missing key is the #1835 shape the issue filed (the
# comment predating five record extensions).
for key in $EMITTED_KEYS; do
  if grep -qx "$key" <<< "$COMMENT_KEYS"; then
    pass "the usage comment enumerates the $key key"
  else
    fail "the usage comment's CANARY_SUMMARY enumeration lost the $key key" \
      "the mode emits this key (derived from the CANARY_SUMMARY printf in canary.sh); copy it into the dispatcher's usage enumeration in the same PR that adds it, in the emission's own order"
  fi
done

# Case 2 (inverse): every key the usage comment enumerates is one
# the mode still emits. A key in the comment the emission no longer
# carries is the dead hand-off shape (documented shape the code no
# longer produces) - the tap #978 polarity.
for key in $COMMENT_KEYS; do
  if grep -qx "$key" <<< "$EMITTED_KEYS"; then
    pass "the usage comment's $key enumeration matches a live emission key"
  else
    fail "the usage comment enumerates $key but the mode emits no such key" \
      "the emission-derived key set no longer carries this key; drop it from the dispatcher's usage enumeration in the same PR that removes it, or restore the emission - a documented key the record never carries reads as a shape the responder cannot grep for (the tap #978 dead hand-off)"
  fi
done

# Case 3: the detector-window count sentence matches the window set
# the mode reads. The comment's `One canary run measures N detector
# windows` sentence is the count a responder quotes when they need
# to know how many windows a canary run covers; the derived truth is
# the set of status legs the mode reads (each liveness/status leg is
# one window; count/action legs belong to their window). The
# derivation reads the mode's env reads: every distinct
# <NAME>_LIVENESS leg plus the stuck, event-caller, fold-outcome and
# notify status legs.
WINDOW_LEGS="$(printf '%s' "$EMITTED_KEYS" | grep -E '_liveness$|_status$' | sort -u)"
WINDOW_COUNT="$(printf '%s\n' "$WINDOW_LEGS" | grep -c . || true)"
COMMENT_COUNT_SENTENCE="$(grep -oE 'One canary run measures [a-z]+ detector windows' "$PATROL_SCRIPT" | head -1)"
COUNT_WORD="$(printf '%s' "$COMMENT_COUNT_SENTENCE" | sed -n 's/One canary run measures \([a-z]*\) detector windows/\1/p')"
case "$COUNT_WORD" in
  one) COMMENT_COUNT_N=1 ;;
  two) COMMENT_COUNT_N=2 ;;
  three) COMMENT_COUNT_N=3 ;;
  four) COMMENT_COUNT_N=4 ;;
  five) COMMENT_COUNT_N=5 ;;
  six) COMMENT_COUNT_N=6 ;;
  seven) COMMENT_COUNT_N=7 ;;
  eight) COMMENT_COUNT_N=8 ;;
  nine) COMMENT_COUNT_N=9 ;;
  ten) COMMENT_COUNT_N=10 ;;
  *) COMMENT_COUNT_N=0 ;;
esac
if [ -z "$COMMENT_COUNT_SENTENCE" ]; then
  fail "the usage comment lost the detector-window count sentence" \
    "the canary-summary usage block must keep stating how many detector windows one canary run measures; restore the sentence in the same PR as this expectation"
elif [ "$COMMENT_COUNT_N" -eq "$WINDOW_COUNT" ]; then
  pass "the detector-window count sentence matches the mode's window set (${WINDOW_COUNT})"
else
  fail "the usage comment says ${COUNT_WORD} detector windows but the mode measures ${WINDOW_COUNT}" \
    "the mode's status-leg set (derived from the emission) counts one window per liveness/status leg; update the count sentence (and the window list it names) in the same PR that adds or removes a window"
fi

# Case 4: the count sentence's window list names every window leg.
# The sentence parenthetically names each detector step; the pin
# holds that the marker word of every derived window leg appears in
# the sentence's parenthetical (patrol, audit, label, fold, stuck,
# event-caller, fold-outcome, notify), so a window landing without
# its step being named in the usage text reddens here too.
WINDOW_LIST_START="$(grep -nF 'One canary run measures' "$PATROL_SCRIPT" | head -1 | cut -d: -f1)"
if [ -n "$WINDOW_LIST_START" ]; then
  # The parenthetical runs to the closing paren on a later line.
  WINDOW_LIST_END="$(awk -v s="$WINDOW_LIST_START" 'NR >= s && /\)/{print NR; exit}' "$PATROL_SCRIPT")"
  if [ -n "$WINDOW_LIST_END" ]; then
    # Strip each line's leading `#` comment marker before joining so
    # a step name wrapped mid-phrase (the notify-job / health-step
    # wrap) reads as the phrase, not as two fragments around a `#`.
    WINDOW_LIST="$(sed -n "${WINDOW_LIST_START},${WINDOW_LIST_END}p" "$PATROL_SCRIPT" | sed 's/^[[:space:]]*#//' | tr '\n' ' ' | tr -s ' ')"
  else
    WINDOW_LIST=""
  fi
else
  WINDOW_LIST=""
fi
# Map each window leg to the step-name marker its parenthetical uses.
for leg in $WINDOW_LEGS; do
  case "$leg" in
    patrol_liveness) marker="patrol-liveness step" ;;
    audit_liveness) marker="audit-liveness step" ;;
    label_liveness) marker="label-liveness step" ;;
    fold_liveness) marker="fold-liveness step" ;;
    stuck_status) marker="stuck-queued step" ;;
    event_caller_status) marker="event-caller step" ;;
    fold_outcome_status) marker="fold-outcome step" ;;
    notify_status) marker="notify-job health step" ;;
    *) marker="" ;;
  esac
  if [ -z "$marker" ]; then
    pass "the $leg window leg needs no step-name pin (unmapped leg: extend the marker map in the same PR that adds the leg)"
  elif grep -qF "$marker" <<< "$WINDOW_LIST"; then
    pass "the window list names the $leg window's step ($marker)"
  else
    fail "the window list does not name the $leg window's step" \
      "the count sentence's parenthetical must keep naming every detector window's step ($marker); add it in the same PR that adds the leg"
  fi
done

# Case 5: the env contract documents every record leg the mode
# reads. The dispatcher's `Required env vars` / optional sections
# are the by-hand contract; the mode's env reads are derived from
# the canary-summary arm (every `${<NAME>:-unknown}` line in the
# patrol_run_canary_summary function), the same derivation the
# wiring suite's case 5 uses for item 13. A leg read by the mode
# with no env entry in the dispatcher means a by-hand runner cannot
# bind it (the tap #978 dead hand-off, dispatcher side).
CANARY_ARM_START="$(grep -n '^patrol_run_canary_summary() {' "$CANARY_MODE" | cut -d: -f1 || true)"
if [ -z "$CANARY_ARM_START" ]; then
  CANARY_ARM_START=0
  CANARY_ARM_END=0
else
  CANARY_ARM_END="$(awk -v s="$CANARY_ARM_START" 'NR > s && /^}/{print NR; exit}' "$CANARY_MODE")"
fi
if [ -z "$CANARY_ARM_END" ]; then CANARY_ARM_END="$(printf '%s\n' "$CANARY_MODE" | wc -l)"; fi
CANARY_ARM=""
if [ "$CANARY_ARM_START" -gt 0 ] && [ "$CANARY_ARM_END" -ge "$CANARY_ARM_START" ]; then
  CANARY_ARM="$(sed -n "${CANARY_ARM_START},${CANARY_ARM_END}p" "$CANARY_MODE")"
fi
MODE_LEGS="$(printf '%s' "$CANARY_ARM" | sed -n 's/.*\${\([A-Z_]*\):-unknown}.*/\1/p' | sort -u)"
MODE_LEG_COUNT="$(printf '%s' "$MODE_LEGS" | grep -c . || true)"
if [ "$MODE_LEG_COUNT" -lt 16 ]; then
  fail "the canary-summary arm's env reads fell below the known minimum (${MODE_LEG_COUNT} < 16)" \
    "the leg derivation reads \${NAME:-unknown} lines inside patrol_run_canary_summary; if the mode's read shape changed, update the derivation in the same PR, never the minimum"
else
  pass "the mode's env-read set derived (${MODE_LEG_COUNT} legs)"
fi
# The env contract region: from the `# Required env vars:` marker to
# the `# list-runs exit status:` marker (the whole contract block).
ENV_CONTRACT_START="$(grep -nF '# Required env vars:' "$PATROL_SCRIPT" | head -1 | cut -d: -f1)"
ENV_CONTRACT_END="$(grep -nF '# list-runs exit status:' "$PATROL_SCRIPT" | head -1 | cut -d: -f1)"
ENV_CONTRACT=""
if [ -n "$ENV_CONTRACT_START" ] && [ -n "$ENV_CONTRACT_END" ] && [ "$ENV_CONTRACT_END" -gt "$ENV_CONTRACT_START" ]; then
  ENV_CONTRACT="$(sed -n "${ENV_CONTRACT_START},${ENV_CONTRACT_END}p" "$PATROL_SCRIPT")"
fi
for leg in $MODE_LEGS; do
  # CANARY_ACTION is the run-wide action env; the contract documents
  # it as CANARY_ACTION. Every other leg is its own env name.
  if [ "$leg" = "CANARY_ACTION" ]; then
    entry="CANARY_ACTION"
  else
    entry="$leg"
  fi
  if grep -qE "^#   ${entry} " <<< "$ENV_CONTRACT" || grep -qF "$entry" <<< "$ENV_CONTRACT"; then
    pass "the env contract documents the $leg leg"
  else
    fail "the env contract lost the $leg leg" \
      "the mode reads and validates this leg; the dispatcher's env-contract section must keep documenting it so a by-hand run can bind it, in the same PR that adds the read"
  fi
done

# Case 6: the mode module's own header comment carries the same
# derived window count. The mode's internal prose (the
# `patrol_run_canary_summary` opening comment in canary.sh) opens
# with `the canary measures N detector windows a run` and names
# each window's step - the same sentence shape the dispatcher's
# usage block carries, one file over. It was the review follow-up
# on PR #1838: the dispatcher's block was synced while the mode's
# own comment still said five, the same drift class the issue
# filed, so this pin holds the mode's prose to the derived window
# set exactly as case 3/4 hold the dispatcher's. The mode's prose
# column-wraps mid-sentence (the count word sits on the line after
# `the canary measures`), so the sentence is matched on the
# comment-joined text, the same wrap-proof join case 4 uses.
MODE_PROSE_JOINED="$(sed -n "${CANARY_ARM_START:-1},${CANARY_ARM_END:-120}p" "$CANARY_MODE" | sed 's/^[[:space:]]*#//' | tr '\n' ' ' | tr -s ' ')"
MODE_COUNT_SENTENCE="$(grep -oE 'the canary measures [a-z]+ detector windows a run' <<< "$MODE_PROSE_JOINED" | head -1)"
MODE_COUNT_WORD="$(printf '%s' "$MODE_COUNT_SENTENCE" | sed -n 's/the canary measures \([a-z]*\) detector windows a run/\1/p')"
case "$MODE_COUNT_WORD" in
  one) MODE_COUNT_N=1 ;;
  two) MODE_COUNT_N=2 ;;
  three) MODE_COUNT_N=3 ;;
  four) MODE_COUNT_N=4 ;;
  five) MODE_COUNT_N=5 ;;
  six) MODE_COUNT_N=6 ;;
  seven) MODE_COUNT_N=7 ;;
  eight) MODE_COUNT_N=8 ;;
  nine) MODE_COUNT_N=9 ;;
  ten) MODE_COUNT_N=10 ;;
  *) MODE_COUNT_N=0 ;;
esac
if [ -z "$MODE_COUNT_SENTENCE" ]; then
  fail "the mode module's comment lost the detector-window count sentence" \
    "the mode's opening prose must keep stating how many detector windows one canary run measures; restore the sentence in the same PR as this expectation"
elif [ "$MODE_COUNT_N" -eq "$WINDOW_COUNT" ]; then
  pass "the mode module's window count sentence matches the mode's window set (${WINDOW_COUNT})"
else
  fail "the mode module's comment says ${MODE_COUNT_WORD} detector windows but the mode measures ${WINDOW_COUNT}" \
    "the mode's own prose is the drift surface one file over from the dispatcher's usage block (PR #1838's review follow-up); update the count sentence (and the window list it names) in the same PR that adds or removes a window"
fi

# Case 6b: the mode's count sentence names every window leg's step.
# The mode's prose parenthetically names each detector window (the
# `<name> window (its `...` step, #N wiring)` shape, wrapped across
# comment lines); the marker word of every derived window leg must
# appear in the joined prose (the same step-name pin case 4 holds
# for the dispatcher's sentence, over the wrap-proof join above).
MODE_WINDOW_LIST="$MODE_PROSE_JOINED"
for leg in $WINDOW_LEGS; do
  case "$leg" in
    patrol_liveness) mode_marker="patrol-liveness window" ;;
    audit_liveness) mode_marker="audit-liveness window" ;;
    label_liveness) mode_marker="label-liveness window" ;;
    fold_liveness) mode_marker="fold-liveness window" ;;
    stuck_status) mode_marker="stuck-queued window" ;;
    event_caller_status) mode_marker="event-caller window" ;;
    fold_outcome_status) mode_marker="fold-outcome window" ;;
    notify_status) mode_marker="notify-job window" ;;
    *) mode_marker="" ;;
  esac
  if [ -z "$mode_marker" ]; then
    pass "the $leg window leg needs no mode-prose pin (unmapped leg: extend the mode marker map in the same PR that adds the leg)"
  elif grep -qF "$mode_marker" <<< "$MODE_WINDOW_LIST"; then
    pass "the mode module's prose names the $leg window ($mode_marker)"
  else
    fail "the mode module's prose does not name the $leg window" \
      "the mode's count sentence must keep naming every detector window ($mode_marker); add it in the same PR that adds the leg"
  fi
done

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
