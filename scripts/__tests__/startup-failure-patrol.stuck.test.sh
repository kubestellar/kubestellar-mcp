#!/bin/bash
# scripts/__tests__/startup-failure-patrol.stuck.test.sh
#
# The stuck family sections (47-56, 57-66): stuck-queued-count, stuck-queued-cancel and stuck-queued-residue-count.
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

# --- 47-56. stuck-queued-count (#1551: the run-that-never-starts
# class). The stub serves the raw total_count the --jq projection
# extracts; the count is the API's server-computed total, so a queue
# holding more stuck runs than any client page (per_page=1) still
# counts exactly. ---
# --- 47. the query shape: repo-wide runs endpoint, status=queued,
# server-side closed window, per_page=1 ---
stub_stuck="$work_dir/stub_stuck"
make_stub_gh "$stub_stuck" "1" 0
output=$(GH="$stub_stuck/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued base exit" 0 "$code"
assert_contains "stuck-queued prints the run_count line" "$output" "run_count=1"
argv="$(cat "$stub_stuck/gh.argv")"
assert_contains "stuck-queued argv targets the repository-wide runs endpoint" "$argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs?"
assert_contains "stuck-queued argv filters on queued status" "$argv" "status=queued"
assert_contains "stuck-queued argv server-side closed window" "$argv" "created=*.."
assert_contains "stuck-queued argv page size" "$argv" "per_page=1"
stuck_line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$stuck_line_count" -eq 1 ]; then
  pass "stuck-queued single-line contract"
else
  fail "stuck-queued single-line contract" "expected exactly one output line, got $stuck_line_count:
--- output ---
$output
--------------"
fi

# --- 48-49. a non-zero count (the live instance's shape) is the
# detected state, not a failure: exit 0 (the alarm branch belongs to
# the caller). Covered by the base case above; assert it explicitly. ---
assert_exit_code "stuck-queued non-zero count is not a failure" 0 "$code"

# --- 50. a zero count is a clean queue: exit 0, run_count=0 ---
stub_stuck_clean="$work_dir/stub_stuck_clean"
make_stub_gh "$stub_stuck_clean" "0" 0
output=$(GH="$stub_stuck_clean/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued zero-count exit" 0 "$code"
assert_contains "stuck-queued zero-count line" "$output" "run_count=0"

# --- 51. a failed query is fatal, prints NO count line, and the
# diagnostic names the repo and the window ---
stub_stuck_dead="$work_dir/stub_stuck_dead"
make_stub_gh "$stub_stuck_dead" "gh: authentication failed" 1
output=$(GH="$stub_stuck_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued failed-query exit" 1 "$code"
assert_contains "stuck-queued failed-query diagnostic names the repo" "$output" \
  "repo=kubestellar/kubestellar-mcp"
assert_contains "stuck-queued failed-query diagnostic names the status filter" "$output" \
  "status=queued"
assert_not_contains "stuck-queued failed-query prints no count line" "$output" "run_count="

# --- 52. an unparsable total_count must not print as a count ---
stub_stuck_badjson="$work_dir/stub_stuck_badjson"
make_stub_gh "$stub_stuck_badjson" "null" 0
output=$(GH="$stub_stuck_badjson/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued unparsable-total exit" 1 "$code"
assert_contains "stuck-queued unparsable-total diagnostic" "$output" "unparsable total_count"
assert_not_contains "stuck-queued unparsable-total prints no count line" "$output" "run_count="

# --- 53. a non-numeric threshold fails loudly (the LOOKBACK_HOURS
# refusal shape): a broken window computation must not read as a
# clean queue ---
output=$(GH="$stub_stuck/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_THRESHOLD_HOURS="six" "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued non-numeric-threshold exit" 1 "$code"
assert_contains "stuck-queued non-numeric-threshold message" "$output" \
  "STUCK_THRESHOLD_HOURS must be a positive integer"
assert_not_contains "stuck-queued non-numeric-threshold prints no count line" "$output" "run_count="

# --- 54. missing REPOSITORY is the required-env-var refusal ---
output=$(GH="$stub_stuck/gh" "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued missing-env exit" 1 "$code"
assert_contains "stuck-queued missing-env message" "$output" \
  "missing required env var REPOSITORY"

# --- 55. the threshold override reaches the query (the default is
# 6h); a threshold of 48h must move the created= window earlier ---
stub_stuck_win="$work_dir/stub_stuck_win"
make_stub_gh "$stub_stuck_win" "0" 0
output=$(GH="$stub_stuck_win/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_THRESHOLD_HOURS=48 "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued threshold-override exit" 0 "$code"
assert_contains "stuck-queued threshold override reaches the query" \
  "$(cat "$stub_stuck_win/gh.argv")" "created=*.."
win_default="$(cat "$stub_stuck/gh.argv" | sed -n 's/.*created=\*\.\.\([^ ]*\).*/\1/p')"
win_overridden="$(cat "$stub_stuck_win/gh.argv" | sed -n 's/.*created=\*\.\.\([^ ]*\).*/\1/p')"
if [ -n "$win_default" ] && [ -n "$win_overridden" ] && [ "$win_default" != "$win_overridden" ]; then
  pass "stuck-queued threshold override changes the window"
else
  fail "stuck-queued threshold override changes the window" \
    "STUCK_THRESHOLD_HOURS=48 must move the created=*.. window (default 6h); read default=$win_default overridden=$win_overridden"
fi

# --- 56. a gh that succeeds while warning on stderr keeps the
# single-line stdout contract (the #1538 review shape): the count line
# stays exactly one line on stdout and the warning passes through to
# stderr, so a capture that merged the streams cannot read the
# multi-line value as an unparsable total and red a healthy queue. ---
stub_stuck_warn="$work_dir/stub_stuck_warn"
mkdir -p "$stub_stuck_warn"
cat > "$stub_stuck_warn/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_stuck_warn/gh.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
echo "gh: warning: rate limit approaching" >&2
printf '%s' "2"
exit 0
STUB
chmod +x "$stub_stuck_warn/gh"
output=$(GH="$stub_stuck_warn/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "stuck-queued warn-on-stderr exit" 0 "$code"
assert_contains "stuck-queued warn-on-stderr count line" "$output" "run_count=2"
assert_contains "stuck-queued warn-on-stderr warning passes through" "$output" \
  "gh: warning: rate limit approaching"
assert_not_contains "stuck-queued warn-on-stderr no unparsable diagnostic" "$output" \
  "unparsable total_count"
stdout_only=$(GH="$stub_stuck_warn/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>/dev/null)
code=$?
assert_exit_code "stuck-queued warn-on-stderr stdout-only exit" 0 "$code"
if [ "$stdout_only" = "run_count=2" ]; then
  pass "stuck-queued warn-on-stderr stdout is exactly the count line"
else
  fail "stuck-queued warn-on-stderr stdout is exactly the count line" \
    "expected 'run_count=2' on stdout alone, got '$stdout_only'"
fi

# --- 57-66. stuck-queued-cancel (#1578, the owner-approved self-heal
# half of the run-that-never-starts class). The stub serves the run-id
# list the --jq projection extracts for the LIST call and records each
# cancel POST's argv, so the sweep's query shape, its cancel shape and
# its exit polarity are all pinned. ---
# --- 57. the base sweep: list shape, cancel shape, per-run lines ---
# The jobs pre-check stub (#1598) answers total_count=0 for both run
# ids (the zero-jobs zombie the class signature defines), so both
# runs pass the guard and receive their cancel POST.
stub_cancel="$work_dir/stub_cancel"
mkdir -p "$stub_cancel"
cat > "$stub_cancel/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$stub_cancel/gh.allargv"
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "\$*" > "$stub_cancel/gh.argv"
      printf '%s\n' "47900771092"
      printf '%s\n' "47900771093"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771093/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  printf '%s\n' "\$*" >> "$stub_cancel/cancel.argv"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel/gh"
output=$(GH="$stub_cancel/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel base exit" 0 "$code"
assert_contains "stuck-queued-cancel prints the first per-run line" "$output" "cancelled=47900771092"
assert_contains "stuck-queued-cancel prints the second per-run line" "$output" "cancelled=47900771093"
assert_contains "stuck-queued-cancel prints the summary count line" "$output" "cancelled_count=2"
list_argv="$(cat "$stub_cancel/gh.argv" 2>/dev/null || true)"
assert_contains "stuck-queued-cancel list argv targets the repo-wide runs endpoint" "$list_argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs?"
assert_contains "stuck-queued-cancel list argv filters on queued status" "$list_argv" "status=queued"
assert_contains "stuck-queued-cancel list argv server-side closed window" "$list_argv" "created=*.."
assert_contains "stuck-queued-cancel list argv page size" "$list_argv" "per_page=100"
cancel_argv="$(cat "$stub_cancel/cancel.argv" 2>/dev/null || true)"
assert_contains "stuck-queued-cancel posts the cancel endpoint for the first run" "$cancel_argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/cancel"
assert_contains "stuck-queued-cancel posts the cancel endpoint for the second run" "$cancel_argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs/47900771093/cancel"

# --- 58. an empty window cancels nothing and exits 0 (the clean
# queue: the sweep is a no-op, never a failure) ---
stub_cancel_clean="$work_dir/stub_cancel_clean"
mkdir -p "$stub_cancel_clean"
cat > "$stub_cancel_clean/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_cancel_clean/gh.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
case "\$2" in
  repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*) exit 0 ;;
esac
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_clean/gh"
output=$(GH="$stub_cancel_clean/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel clean-window exit" 0 "$code"
assert_contains "stuck-queued-cancel clean-window count line" "$output" "cancelled_count=0"
assert_not_contains "stuck-queued-cancel clean-window posts no cancel" "$output" "cancelled=1"

# --- 59. a failed LIST query is fatal before any cancel attempt ---
stub_cancel_dead="$work_dir/stub_cancel_dead"
make_stub_gh "$stub_cancel_dead" "gh: authentication failed" 1
output=$(GH="$stub_cancel_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel failed-list exit" 1 "$code"
assert_contains "stuck-queued-cancel failed-list diagnostic names the mode" "$output" \
  "stuck-queued-cancel: gh api failed"
assert_not_contains "stuck-queued-cancel failed-list prints no count line" "$output" "cancelled_count="

# --- 60. a cancel that answers 409 Conflict is a refusal counted on
# its own leg, never as cancelled (#1599, the console #25804 sibling:
# the 2026-12-13 first record-bearing sweep answered 409 on its one
# zombie nobody else could have cancelled, and it stayed queued) ---
stub_cancel_409="$work_dir/stub_cancel_409"
mkdir -p "$stub_cancel_409"
cat > "$stub_cancel_409/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  echo "gh: Conflict (HTTP 409)" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_409/gh"
output=$(GH="$stub_cancel_409/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel 409-refused exit" 0 "$code"
assert_contains "stuck-queued-cancel 409 never counts as cancelled" "$output" "cancelled_count=0"
assert_contains "stuck-queued-cancel 409 prints its own refusal leg" "$output" "refused_count=1"
assert_contains "stuck-queued-cancel 409 prints the refused run line" "$output" "refused=47900771092"
assert_contains "stuck-queued-cancel 409 names the refusal on stderr" "$output" "cancel refused (409)"
assert_not_contains "stuck-queued-cancel 409 no already-cancelled wording" "$output" "already cancelled"

# --- 61. a cancel that answers 404 Not Found counts as done (the
# run vanished between list and cancel; the sweep converges) ---
stub_cancel_404="$work_dir/stub_cancel_404"
mkdir -p "$stub_cancel_404"
cat > "$stub_cancel_404/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_404/gh"
output=$(GH="$stub_cancel_404/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel 404-gone exit" 0 "$code"
assert_contains "stuck-queued-cancel 404 counts as cancelled" "$output" "cancelled_count=1"
assert_contains "stuck-queued-cancel 404 notes gone on stderr" "$output" "gone (404)"

# --- 62. a cancel that fails outright reds the sweep AFTER it ran
# (the remaining zombies still got their cancel attempt) ---
stub_cancel_fail="$work_dir/stub_cancel_fail"
mkdir -p "$stub_cancel_fail"
cat > "$stub_cancel_fail/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      printf '%s\n' "47900771093"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771093/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  echo "gh: Forbidden (HTTP 403)" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_fail/gh"
output=$(GH="$stub_cancel_fail/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel failed-cancel exit" 1 "$code"
assert_contains "stuck-queued-cancel failed-cancel diagnostic names the run" "$output" \
  "cancel failed for run 47900771092"
assert_contains "stuck-queued-cancel failed-cancel diagnostic names the run count" "$output" \
  "2 cancel(s) failed"

# --- 63. a non-numeric STUCK_THRESHOLD_HOURS fails loudly (the
# count mode's refusal shape, applied to the sweep) ---
output=$(GH="$stub_cancel/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_THRESHOLD_HOURS="six" "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel non-numeric-threshold exit" 1 "$code"
assert_contains "stuck-queued-cancel non-numeric-threshold message" "$output" \
  "STUCK_THRESHOLD_HOURS must be a positive integer"
assert_not_contains "stuck-queued-cancel non-numeric-threshold prints no count line" "$output" "cancelled_count="

# --- 64. a non-numeric STUCK_CANCEL_MAX_PAGES fails loudly ---
output=$(GH="$stub_cancel/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_CANCEL_MAX_PAGES="ten" "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel non-numeric-max-pages exit" 1 "$code"
assert_contains "stuck-queued-cancel non-numeric-max-pages message" "$output" \
  "STUCK_CANCEL_MAX_PAGES must be a positive integer"

# --- 65. missing REPOSITORY is the required-env-var refusal ---
output=$(GH="$stub_cancel/gh" "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel missing-env exit" 1 "$code"
assert_contains "stuck-queued-cancel missing-env message" "$output" \
  "missing required env var REPOSITORY"

# --- 66. the threshold override reaches the sweep's list query ---
stub_cancel_win="$work_dir/stub_cancel_win"
make_stub_gh "$stub_cancel_win" "" 0
output=$(GH="$stub_cancel_win/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_THRESHOLD_HOURS=48 "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel threshold-override exit" 0 "$code"
assert_contains "stuck-queued-cancel threshold override reaches the query" \
  "$(cat "$stub_cancel_win/gh.argv")" "created=*.."

# --- 66a. the zero-jobs guard: a run with jobs is skipped, never
# cancelled (#1598, the console #25788/#25790 port). The stub serves
# two queued runs past the window; the first answers jobs
# total_count=1 (a legitimate run waiting on capacity - the exact
# false-positive the guard exists to prevent), the second answers
# total_count=0 (the zombie). The sweep must print a skipped= line
# naming the first run and its job count, cancel ONLY the second,
# and exit 0 (a skip is not a failure). ---
stub_cancel_guard="$work_dir/stub_cancel_guard"
mkdir -p "$stub_cancel_guard"
cat > "$stub_cancel_guard/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      printf '%s\n' "47900771093"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "1"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771093/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  printf '%s\n' "\$*" >> "$stub_cancel_guard/cancel.argv"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_guard/gh"
output=$(GH="$stub_cancel_guard/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel zero-jobs-guard exit" 0 "$code"
assert_contains "stuck-queued-cancel guard prints the skipped line with its job count" \
  "$output" "skipped=47900771092 jobs=1"
assert_contains "stuck-queued-cancel guard still cancels the zero-jobs zombie" \
  "$output" "cancelled=47900771093"
assert_contains "stuck-queued-cancel guard counts only the cancelled run" \
  "$output" "cancelled_count=1"
guard_cancel_argv="$(cat "$stub_cancel_guard/cancel.argv" 2>/dev/null || true)"
assert_contains "stuck-queued-cancel guard never posts the run-with-jobs cancel" \
  "$guard_cancel_argv" "actions/runs/47900771093/cancel"
assert_not_contains "stuck-queued-cancel guard posts no cancel for the skipped run" \
  "$guard_cancel_argv" "actions/runs/47900771092/cancel"
assert_not_contains "stuck-queued-cancel guard never counts the skipped run as cancelled" \
  "$output" "cancelled=47900771092"

# --- 66b. the guard's jobs pre-check query shape: per_page=1 and the
# --jq .total_count projection (one query per candidate run id, the
# console #25790 shape) ---
stub_cancel_shape="$work_dir/stub_cancel_shape"
mkdir -p "$stub_cancel_shape"
cat > "$stub_cancel_shape/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$stub_cancel_shape/gh.allargv"
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_shape/gh"
output=$(GH="$stub_cancel_shape/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel shape-stub exit" 0 "$code"
shape_allargv="$(cat "$stub_cancel_shape/gh.allargv")"
assert_contains "stuck-queued-cancel guard jobs query targets the run's jobs endpoint" \
  "$shape_allargv" "repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1"
assert_contains "stuck-queued-cancel guard jobs query projects total_count" \
  "$shape_allargv" "--jq .total_count"

# --- 66c. a dead jobs pre-check is a failure, never a skip (a dead
# measurement must not read as a measured-clean window): the stub
# answers the list but fails the jobs query, the run is NOT
# cancelled, and the sweep reds after emitting its count line ---
stub_cancel_deadjobs="$work_dir/stub_cancel_deadjobs"
mkdir -p "$stub_cancel_deadjobs"
cat > "$stub_cancel_deadjobs/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      echo "gh: authentication failed" >&2
      exit 1
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  printf '%s\n' "\$*" >> "$stub_cancel_deadjobs/cancel.argv"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_deadjobs/gh"
output=$(GH="$stub_cancel_deadjobs/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel dead-jobs-query exit" 1 "$code"
assert_contains "stuck-queued-cancel dead-jobs-query diagnostic names the run" "$output" \
  "jobs query failed for run 47900771092"
assert_contains "stuck-queued-cancel dead-jobs-query still prints the count line" "$output" \
  "cancelled_count=0"
deadjobs_cancel_argv="$(cat "$stub_cancel_deadjobs/cancel.argv" 2>/dev/null || true)"
assert_not_contains "stuck-queued-cancel dead-jobs-query never cancels on a dead measurement" \
  "$deadjobs_cancel_argv" "cancel"

# --- 66d. an unparsable jobs answer (non-numeric total_count) is the
# same failure shape: no cancel, sweep reds ---
stub_cancel_badjobs="$work_dir/stub_cancel_badjobs"
mkdir -p "$stub_cancel_badjobs"
cat > "$stub_cancel_badjobs/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "not-a-count"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  printf '%s\n' "\$*" >> "$stub_cancel_badjobs/cancel.argv"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_badjobs/gh"
output=$(GH="$stub_cancel_badjobs/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel unparsable-jobs exit" 1 "$code"
assert_contains "stuck-queued-cancel unparsable-jobs diagnostic names the bad value" "$output" \
  "unparsable job count for run 47900771092"
badjobs_cancel_argv="$(cat "$stub_cancel_badjobs/cancel.argv" 2>/dev/null || true)"
assert_not_contains "stuck-queued-cancel unparsable-jobs never cancels" \
  "$badjobs_cancel_argv" "cancel"

# --- 66e. the anchored rails (the console #25788 optional step 4,
# the docs #7947 port): a 500 whose text mentions "Conflict" is a
# failed cancel, never a refusal - the unanchored /409|Conflict|
# already/ shape silently dropped a failed cancel from the sweep's
# failure count ---
stub_cancel_500="$work_dir/stub_cancel_500"
mkdir -p "$stub_cancel_500"
cat > "$stub_cancel_500/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  echo "gh: Server Error (HTTP 500) while resolving a Conflict in the queue" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_cancel_500/gh"
output=$(GH="$stub_cancel_500/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-cancel 2>&1)
code=$?
assert_exit_code "stuck-queued-cancel 500-with-Conflict-word exit" 1 "$code"
assert_not_contains "stuck-queued-cancel 500-with-Conflict-word never reads as a refusal" \
  "$output" "refused="
assert_contains "stuck-queued-cancel 500-with-Conflict-word names the failed cancel" \
  "$output" "cancel failed for run 47900771092"

# --- 66f-66m. stuck-queued-residue-count (issue #1599, the console
# #25807 and docs #7947 sibling port: the re-measure defect canary
# run 49085096806 exposed - the sweep's cancel is asynchronous, and
# this repository's zombie answered 409 on every sweep yet still read
# status=queued, so a re-measure that trusts the list endpoint's
# status field re-reads the pre-transition state by construction and
# filed a self-contradictory tracker body daily). The stub answers
# the three call shapes the mode makes: the id list (status=queued
# window), the per-run jobs total_count, and the per-run cancel POST
# probe. ---

# --- 66f. 409/404-answered zero-jobs runs are resolved residue, not
# remaining (the live defect this mode exists for: the zombie answered
# 409 on every sweep yet still read status=queued, so the count-mode
# re-measure filed "cancelled 1 of them and 1 remain queued" daily
# with no end state) ---
stub_residue_409="$work_dir/stub_residue_409"
mkdir -p "$stub_residue_409"
cat > "$stub_residue_409/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      printf '%s\n' "47900771093"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771093/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  case "\$4" in
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/cancel)
      echo "gh: Conflict (HTTP 409)" >&2
      exit 1
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771093/cancel)
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
      ;;
  esac
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_409/gh"
output=$(GH="$stub_residue_409/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count 409-resolved exit" 0 "$code"
assert_contains "stuck-queued-residue-count names the 409 run resolved already_refused" "$output" \
  "resolved=47900771092 already_refused"
assert_contains "stuck-queued-residue-count names the 404 run resolved gone" "$output" \
  "resolved=47900771093 gone"
assert_contains "stuck-queued-residue-count resolved residue reads zero remaining" "$output" \
  "run_count=0"

# --- 66g. a run with jobs counts as remaining (the runner-capacity
# wait, #1598: the tracker's manual fallback still fires for it) ---
stub_residue_jobs="$work_dir/stub_residue_jobs"
mkdir -p "$stub_residue_jobs"
cat > "$stub_residue_jobs/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "3"
      exit 0
      ;;
  esac
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_jobs/gh"
output=$(GH="$stub_residue_jobs/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count jobs-remaining exit" 0 "$code"
assert_contains "stuck-queued-residue-count prints the jobs_waiting line" "$output" \
  "jobs_waiting=47900771092 jobs=3"
assert_contains "stuck-queued-residue-count jobs-remaining count" "$output" \
  "run_count=1"

# --- 66h. a live cancel path counts as remaining (the alarm
# contract is unchanged for anything the sweep could not clear) ---
stub_residue_live="$work_dir/stub_residue_live"
mkdir -p "$stub_residue_live"
cat > "$stub_residue_live/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  echo "gh: Forbidden (HTTP 403)" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_live/gh"
output=$(GH="$stub_residue_live/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count live-cancel exit" 0 "$code"
assert_contains "stuck-queued-residue-count live-cancel still counts the run" "$output" \
  "run_count=1"
assert_contains "stuck-queued-residue-count live-cancel names the run still actionable" "$output" \
  "run 47900771092 still actionable"

# --- 66i. a fresh cancel landing (a 2xx probe) counts as resolved ---
stub_residue_ok="$work_dir/stub_residue_ok"
mkdir -p "$stub_residue_ok"
cat > "$stub_residue_ok/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_ok/gh"
output=$(GH="$stub_residue_ok/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count fresh-cancel exit" 0 "$code"
assert_contains "stuck-queued-residue-count fresh-cancel names the run resolved" "$output" \
  "resolved=47900771092 cancel_accepted"
assert_contains "stuck-queued-residue-count fresh-cancel reads zero remaining" "$output" \
  "run_count=0"

# --- 66j. a failed LIST query exits 1 before any classification (a
# dead re-measure can never read as a resolved window) ---
stub_residue_dead="$work_dir/stub_residue_dead"
make_stub_gh "$stub_residue_dead" "gh: authentication failed" 1
output=$(GH="$stub_residue_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count dead-list exit" 1 "$code"
assert_contains "stuck-queued-residue-count dead-list diagnostic names the mode" "$output" \
  "stuck-queued-residue-count: gh api failed"
assert_not_contains "stuck-queued-residue-count dead-list prints no count line" "$output" "run_count="

# --- 66k. a dead or unparsable jobs query counts the run as
# remaining, never resolved (the same polarity the cancel mode's jobs
# pre-check carries: a dead measurement is never a skip) ---
stub_residue_jjobs="$work_dir/stub_residue_jjobs"
mkdir -p "$stub_residue_jjobs"
cat > "$stub_residue_jjobs/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "NaN"
      exit 0
      ;;
  esac
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_jjobs/gh"
output=$(GH="$stub_residue_jjobs/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count unparsable-jobs exit" 0 "$code"
assert_contains "stuck-queued-residue-count unparsable-jobs counts the run as remaining" "$output" \
  "run_count=1"
assert_contains "stuck-queued-residue-count unparsable-jobs names the run" "$output" \
  "unparsable job count for run 47900771092"

# --- 66l. an empty window reads zero remaining without any probe
# (the resolved state the canary's re-measure exists to reach) ---
stub_residue_clean="$work_dir/stub_residue_clean"
mkdir -p "$stub_residue_clean"
cat > "$stub_residue_clean/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      exit 0
      ;;
  esac
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_clean/gh"
output=$(GH="$stub_residue_clean/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count clean-window exit" 0 "$code"
assert_contains "stuck-queued-residue-count clean-window count line" "$output" \
  "run_count=0"
assert_not_contains "stuck-queued-residue-count clean-window no probe lines" "$output" "resolved="

# --- 66m. the residue mode's cancel probe uses the SAME anchored
# classification the sweep uses: a 500 whose text mentions "Conflict"
# counts the run as remaining (still actionable), never reads as a
# refusal-resolved run ---
stub_residue_500="$work_dir/stub_residue_500"
mkdir -p "$stub_residue_500"
cat > "$stub_residue_500/gh" <<STUB
#!/bin/bash
if [ "\$1" = "api" ] && [ "\$3" = "--jq" ]; then
  case "\$2" in
    repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*)
      printf '%s\n' "47900771092"
      exit 0
      ;;
    repos/kubestellar/kubestellar-mcp/actions/runs/47900771092/jobs?per_page=1)
      printf '%s\n' "0"
      exit 0
      ;;
  esac
fi
if [ "\$1" = "api" ] && [ "\$2" = "-X" ] && [ "\$3" = "POST" ]; then
  echo "gh: Server Error (HTTP 500) while resolving a Conflict in the queue" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_500/gh"
output=$(GH="$stub_residue_500/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count 500-with-Conflict-word exit" 0 "$code"
assert_contains "stuck-queued-residue-count 500-with-Conflict-word still counts the run" "$output" \
  "run_count=1"
assert_not_contains "stuck-queued-residue-count 500-with-Conflict-word never reads as resolved" \
  "$output" "already_refused"

# --- 66m-bis. the residue mode's stdout stays capturable by the
# canary's anchored line read (issue #1618, the live wiring defect
# of the #1614 switch): the mode prints one classification line per
# run (resolved=/jobs_waiting=) BEFORE the final run_count line, so
# the workflow-side capture `sed -n 's/^run_count=//p'` must always
# find exactly one integer. This pins the script half of that
# contract on the 409/404 window the live defect fired on: the
# run_count line exists, is the LAST stdout line, and the anchored
# line read over the mode's real multi-line stdout yields the
# integer the canary's [ -eq 0 ] test needs (with the pre-#1618
# whole-stdout prefix strip, COUNT_AFTER held
# `resolved=47900771092 already_refused\nrun_count=0` and the test
# died with `integer expected`, redding the canary on exactly the
# refused cohort the residue mode exists to stop redding on -
# canary run 49240910463). ---
output=$(GH="$stub_residue_409/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>/dev/null)
code=$?
assert_exit_code "stuck-queued-residue-count capturable-stdout exit" 0 "$code"
residue_captured="$(printf '%s\n' "$output" | sed -n 's/^run_count=//p')"
if [ "$residue_captured" = "0" ]; then
  pass "stuck-queued-residue-count anchored line read yields the integer over multi-line stdout"
else
  fail "stuck-queued-residue-count anchored line read yields the integer over multi-line stdout" \
    "the canary's sed line read over the mode's stdout must yield exactly 0 on an all-resolved window, got: '$residue_captured' (stdout: $output) (issue #1618)"
fi
residue_last_line="$(printf '%s\n' "$output" | grep . | tail -1)"
if [ "$residue_last_line" = "run_count=0" ]; then
  pass "stuck-queued-residue-count run_count line stays the last stdout line"
else
  fail "stuck-queued-residue-count run_count line stays the last stdout line" \
    "the run_count line must remain the final stdout line so line-oriented captures keep working; got last line: '$residue_last_line' (issue #1618)"
fi

# --- 66n. missing REPOSITORY and malformed env bounds refuse
# before any query (the count mode's refusal shapes) ---
output=$(GH="$stub_residue_409/gh" "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count missing-env exit" 1 "$code"
assert_contains "stuck-queued-residue-count missing-env message" "$output" \
  "missing required env var REPOSITORY"
output=$(GH="$stub_residue_409/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_THRESHOLD_HOURS="six" "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count non-numeric-threshold exit" 1 "$code"
assert_contains "stuck-queued-residue-count non-numeric-threshold message" "$output" \
  "STUCK_THRESHOLD_HOURS must be a positive integer"
output=$(GH="$stub_residue_409/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_CANCEL_MAX_PAGES="ten" "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count non-numeric-max-pages exit" 1 "$code"
assert_contains "stuck-queued-residue-count non-numeric-max-pages message" "$output" \
  "STUCK_CANCEL_MAX_PAGES must be a positive integer"

# --- 66o. the residue mode reads the SAME window and page bound the
# cancel mode reads (the list query shape: the detector, the remedy
# and the re-measure must not disagree about which runs are in the
# window) ---
stub_residue_shape="$work_dir/stub_residue_shape"
mkdir -p "$stub_residue_shape"
cat > "$stub_residue_shape/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_residue_shape/gh.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
case "\$2" in
  repos/kubestellar/kubestellar-mcp/actions/runs?status=queued*) exit 0 ;;
esac
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_residue_shape/gh"
output=$(GH="$stub_residue_shape/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-residue-count 2>&1)
code=$?
assert_exit_code "stuck-queued-residue-count shape-stub exit" 0 "$code"
residue_shape_argv="$(cat "$stub_residue_shape/gh.argv")"
assert_contains "stuck-queued-residue-count list argv targets the repo-wide runs endpoint" \
  "$residue_shape_argv" "repos/kubestellar/kubestellar-mcp/actions/runs?"
assert_contains "stuck-queued-residue-count list argv filters on queued status" \
  "$residue_shape_argv" "status=queued"
assert_contains "stuck-queued-residue-count list argv server-side closed window" \
  "$residue_shape_argv" "created=*.."
assert_contains "stuck-queued-residue-count list argv page size" \
  "$residue_shape_argv" "per_page=100"


# --- 67-67i. stuck-inprogress-count (issue #1853: the
# finished-jobs residue class, the sibling of the stuck-queued
# detector one status value over). The mode counts runs STILL
# `status=in_progress` older than STUCK_INPROGRESS_THRESHOLD_HOURS
# (default 6) via the API's server-computed total_count, so a
# residue set larger than any client page still counts exactly, and
# prints run_count plus a status=clean|detected line - the two-line
# stdout contract the #1618 lesson pins up front in the mode (any
# caller must read run_count through the anchored line read). ---
# --- 67. the query shape: repo-wide runs endpoint,
# status=in_progress, server-side closed window, per_page=1 ---
stub_inprog="$work_dir/stub_inprog"
make_stub_gh "$stub_inprog" "1" 0
output=$(GH="$stub_inprog/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress base exit" 0 "$code"
assert_contains "stuck-inprogress prints the run_count line" "$output" "run_count=1"
assert_contains "stuck-inprogress prints the detected status line" "$output" "status=detected"
argv="$(cat "$stub_inprog/gh.argv")"
assert_contains "stuck-inprogress argv targets the repository-wide runs endpoint" "$argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs?"
assert_contains "stuck-inprogress argv filters on in_progress status" "$argv" "status=in_progress"
assert_contains "stuck-inprogress argv server-side closed window" "$argv" "created=*.."
assert_contains "stuck-inprogress argv page size" "$argv" "per_page=1"

# --- 67a. a non-zero count (the console zombie 30165202220's
# shape: in_progress since 2026-07-25 while its one job completed
# success seven seconds in) is the DETECTED state, not a failure:
# exit 0, the alarm branch belongs to the caller ---
assert_exit_code "stuck-inprogress non-zero count is not a failure" 0 "$code"

# --- 67b. a zero count is a clean window: exit 0,
# run_count=0, status=clean ---
stub_inprog_clean="$work_dir/stub_inprog_clean"
make_stub_gh "$stub_inprog_clean" "0" 0
output=$(GH="$stub_inprog_clean/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress zero-count exit" 0 "$code"
assert_contains "stuck-inprogress zero-count run_count" "$output" "run_count=0"
assert_contains "stuck-inprogress zero-count status line" "$output" "status=clean"

# --- 67c. the two-line stdout contract: run_count and status ride
# together, nothing else on stdout (a multi-line or bare-number
# stdout is the #1618 capture-defect class the mode's own comment
# pins against) ---
inprog_line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$inprog_line_count" -eq 2 ]; then
  pass "stuck-inprogress two-line stdout contract"
else
  fail "stuck-inprogress two-line stdout contract" "expected exactly two output lines, got $inprog_line_count:
--- output ---
$output
--------------"
fi

# --- 67d. a dead query is fatal: a failed gh api call must never
# read as a clean window ---
stub_inprog_dead="$work_dir/stub_inprog_dead"
make_stub_gh "$stub_inprog_dead" "" 1
output=$(GH="$stub_inprog_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress dead-query exit" 1 "$code"
assert_contains "stuck-inprogress dead-query names the mode" "$output" "stuck-inprogress-count: gh api failed"
assert_contains "stuck-inprogress dead-query names the status filter" "$output" "status=in_progress"

# --- 67e. an unparsable total_count (non-numeric) fails loudly,
# never prints as a count ---
stub_inprog_bad="$work_dir/stub_inprog_bad"
make_stub_gh "$stub_inprog_bad" "not-a-number" 0
output=$(GH="$stub_inprog_bad/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress unparsable exit" 1 "$code"
assert_contains "stuck-inprogress unparsable diagnostic" "$output" "unparsable total_count"
assert_not_contains "stuck-inprogress unparsable prints no count" "$output" "run_count="

# --- 67f. a non-numeric STUCK_INPROGRESS_THRESHOLD_HOURS is the
# required-env refusal, never a silent empty window ---
output=$(GH=true REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_INPROGRESS_THRESHOLD_HOURS="six" \
  "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress malformed threshold exit" 1 "$code"
assert_contains "stuck-inprogress malformed threshold diagnostic" "$output" \
  "STUCK_INPROGRESS_THRESHOLD_HOURS must be a positive integer"

# --- 67g. missing REPOSITORY is the required-env-var refusal ---
output=$(GH=true "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress missing-REPOSITORY exit" 1 "$code"
assert_contains "stuck-inprogress missing-REPOSITORY diagnostic" "$output" "REPOSITORY"

# --- 67h. the threshold override reaches the query's server-side
# window (the single-source-of-truth shape: the exclusion is the
# API's, not a client-side filter's) ---
stub_inprog_window="$work_dir/stub_inprog_window"
make_stub_gh "$stub_inprog_window" "0" 0
output=$(GH="$stub_inprog_window/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  STUCK_INPROGRESS_THRESHOLD_HOURS="48" \
  "$SCRIPT" stuck-inprogress-count 2>&1)
code=$?
assert_exit_code "stuck-inprogress threshold-override exit" 0 "$code"
argv="$(cat "$stub_inprog_window/gh.argv")"
window_before="$(printf '%s' "$argv" | sed -n 's/.*created=\*\.\.//p' | sed 's/&.*//')"
if [ -n "$window_before" ]; then
  window_epoch="$(date -u -d "$window_before" '+%s' 2>/dev/null || echo 0)"
  expected_epoch="$(date -u -d '48 hours ago' '+%s')"
  delta=$(( window_epoch - expected_epoch ))
  if [ "$delta" -lt -60 ] || [ "$delta" -gt 60 ]; then
    fail "stuck-inprogress threshold override reaches the window" \
      "expected the window bound within a minute of 48 hours ago (${window_before} is ${delta}s off)"
  else
    pass "stuck-inprogress threshold override reaches the window"
  fi
else
  fail "stuck-inprogress threshold override reaches the window" \
    "no created=*.. window bound found in argv: $argv"
fi

# --- 67i. the mode never queries the runs endpoint unfiltered: the
# console #26612 regression class. Console's hourly stuck-detection
# patrol queried the runs endpoint WITHOUT the status filter and so
# only ever inspected the newest 30 runs - a run that stops
# producing newer entries sinks below the default page within
# hours, and the patrol printed "No stuck workflow runs found" for
# five months over a live zombie. The status filter is the mode's
# structural defense: pinned here so a refactor cannot drop it and
# leave the mode reading the newest page instead of the class
# window. ---
if printf '%s' "$argv" | grep -q 'status=in_progress'; then
  pass "stuck-inprogress argv keeps the server-side status filter (the console #26612 class)"
else
  fail "stuck-inprogress argv keeps the server-side status filter (the console #26612 class)" \
    "the mode must query ?status=in_progress server-side; an unfiltered query reads the newest page only and is blind to the class (console #26612)"
fi

# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (stuck part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (stuck part)"
