#!/bin/bash
# scripts/__tests__/startup-failure-patrol.ecaller.test.sh
#
# The event-caller-failure-count sections (56b-56m): the event-triggered reusable-caller observer.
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

# --- 56b-56m. event-caller-failure-count (#1712, widened to the
# seven-member class by #1715 and to eight by the tap-#1294-ported
# dispatch widening, the console-kb #4311 / console
# #26039 sibling class: the eight event-triggered
# reusable-caller workflows whose event runs no startup-failure
# detector can see; the #1715 widening added ai-fix and greetings,
# whose issues-event startup_failure runs the burst projection's
# server-side event filter drops, and the #1294-ported widening
# added copilot-automation, whose dispatched runs the same filter
# drops).
# The stub serves the --jq projection's output (the window_total and
# page_runs markers plus the page's watched-name count), so the
# query shape, the window boundary, the projection's membership
# set, the exit polarity and the page-cap refusal are all pinned. ---
# --- 56b. the query shape: repo-wide runs endpoint,
# status=startup_failure, server-side BOTH-ENDS-Bounded window,
# per_page=100, the name filter riding the --jq projection ---
stub_ec="$work_dir/stub_ec"
make_stub_gh "$stub_ec" "# window_total 5
# page_runs 5
2" 0
output=$(GH="$stub_ec/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller base exit" 0 "$code"
assert_contains "event-caller prints the run_count line" "$output" "run_count=2"
assert_contains "event-caller prints the detected status line" "$output" "status=detected"
ec_argv="$(cat "$stub_ec/gh.argv")"
assert_contains "event-caller argv targets the repository-wide runs endpoint" "$ec_argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs?status=startup_failure"
assert_contains "event-caller argv server-side window lower bound" "$ec_argv" "created="
assert_contains "event-caller argv window is closed at both ends (never ..*)" "$ec_argv" \
  "&per_page=100&page=1"
assert_not_contains "event-caller argv never the open-ended window" "$ec_argv" "..*&"
assert_contains "event-caller argv page size" "$ec_argv" "per_page=100"
assert_contains "event-caller argv name filter rides the projection" "$ec_argv" "--jq"
assert_contains "event-caller projection carries the watch names as a JSON array" "$ec_argv" \
  '["Add Help Wanted Label","AI Fix with Copilot","Assignment Helper","Copilot PR Automation","Copilot DCO","Feedback Wanted","Greetings","Label Helper"]'
assert_not_contains "event-caller argv no per-file workflow_id fan-out" "$ec_argv" "workflow_id"
ec_line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$ec_line_count" -eq 2 ]; then
  pass "event-caller two-line stdout contract"
else
  fail "event-caller two-line stdout contract" "expected exactly two output lines (run_count + status), got $ec_line_count:
--- output ---
$output
--------------"
fi

# --- 56c. a non-zero count is the DETECTED state, not a failure:
# exit 0 (the alarm branch belongs to the caller). Covered by the
# base case above; assert it explicitly. ---
assert_exit_code "event-caller non-zero count is not a failure" 0 "$code"

# --- 56d. a zero count is a clean window: exit 0, run_count=0,
# status=clean ---
stub_ec_clean="$work_dir/stub_ec_clean"
make_stub_gh "$stub_ec_clean" "# window_total 0
# page_runs 0
0" 0
output=$(GH="$stub_ec_clean/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller zero-count exit" 0 "$code"
assert_contains "event-caller zero-count line" "$output" "run_count=0"
assert_contains "event-caller zero-count status" "$output" "status=clean"

# --- 56e. a failed query is fatal, prints NO count line, and the
# diagnostic names the repo and the window ---
stub_ec_dead="$work_dir/stub_ec_dead"
make_stub_gh "$stub_ec_dead" "gh: authentication failed" 1
output=$(GH="$stub_ec_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller failed-query exit" 1 "$code"
assert_contains "event-caller failed-query diagnostic names the repo" "$output" \
  "repo=kubestellar/kubestellar-mcp"
assert_contains "event-caller failed-query diagnostic names the status filter" "$output" \
  "status=startup_failure"
assert_not_contains "event-caller failed-query prints no count line" "$output" "run_count="

# --- 56f. an unparsable page (no page_runs marker) must not
# silently truncate the window: fail loudly ---
stub_ec_badmarker="$work_dir/stub_ec_badmarker"
make_stub_gh "$stub_ec_badmarker" "garbage" 0
output=$(GH="$stub_ec_badmarker/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller unparsable-marker exit" 1 "$code"
assert_contains "event-caller unparsable-marker diagnostic" "$output" "unparsable page_runs marker"
assert_not_contains "event-caller unparsable-marker prints no count line" "$output" "run_count="

# --- 56g. a non-numeric window fails loudly (the LOOKBACK_HOURS
# refusal shape): a broken window computation must not read as a
# clean window ---
output=$(GH="$stub_ec/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_WINDOW_HOURS="six" "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller non-numeric-window exit" 1 "$code"
assert_contains "event-caller non-numeric-window message" "$output" \
  "EVENT_CALLER_WINDOW_HOURS must be a positive integer"
assert_not_contains "event-caller non-numeric-window prints no count line" "$output" "run_count="

# --- 56g2. a non-numeric page cap fails loudly the same way ---
output=$(GH="$stub_ec/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_MAX_PAGES="ten" "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller non-numeric-pages exit" 1 "$code"
assert_contains "event-caller non-numeric-pages message" "$output" \
  "EVENT_CALLER_MAX_PAGES must be a positive integer"

# --- 56h. missing REPOSITORY is the required-env-var refusal ---
output=$(GH="$stub_ec/gh" "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller missing-env exit" 1 "$code"
assert_contains "event-caller missing-env message" "$output" \
  "missing required env var REPOSITORY"

# --- 56i. the window override reaches the query (the default is
# 26h); a window of 48h must move the created= lower bound earlier ---
stub_ec_win="$work_dir/stub_ec_win"
make_stub_gh "$stub_ec_win" "# window_total 0
# page_runs 0
0" 0
output=$(GH="$stub_ec_win/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  EVENT_CALLER_WINDOW_HOURS=48 "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller window-override exit" 0 "$code"
assert_contains "event-caller window override reaches the query" \
  "$(cat "$stub_ec_win/gh.argv")" "created="
ec_win_default="$(cat "$stub_ec/gh.argv" | sed -n 's/.*created=\([^ ]*\)&.*/\1/p')"
ec_win_overridden="$(cat "$stub_ec_win/gh.argv" | sed -n 's/.*created=\([^ ]*\)&.*/\1/p')"
if [ -n "$ec_win_default" ] && [ -n "$ec_win_overridden" ] && [ "$ec_win_default" != "$ec_win_overridden" ]; then
  pass "event-caller window override changes the window"
else
  fail "event-caller window override changes the window" \
    "EVENT_CALLER_WINDOW_HOURS=48 must move the created= window (default 26h); read default=$ec_win_default overridden=$ec_win_overridden"
fi

# --- 56j. pagination: a full first page followed by a partial
# second page sums both pages' watched-name counts ---
stub_ec_pages="$work_dir/stub_ec_pages"
mkdir -p "$stub_ec_pages"
cat > "$stub_ec_pages/gh" <<STUB
#!/bin/bash
n="\$(ls "$stub_ec_pages" 2>/dev/null | grep -c '^gh\.argv\.' || true)"
n=\$((n + 1))
printf '%s\n' "\$*" > "$stub_ec_pages/gh.argv.\$n"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
if [ "\$n" -eq 1 ]; then
  printf '# window_total 105\n'
  printf '# page_runs 100\n'
  printf '3\n'
else
  printf '# window_total 105\n'
  printf '# page_runs 5\n'
  printf '2\n'
fi
exit 0
STUB
chmod +x "$stub_ec_pages/gh"
output=$(GH="$stub_ec_pages/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller pagination exit" 0 "$code"
assert_contains "event-caller pagination sums both pages" "$output" "run_count=5"
assert_contains "event-caller pagination detected" "$output" "status=detected"
assert_contains "event-caller pagination requests page 2" "$(cat "$stub_ec_pages/gh.argv.2")" "page=2"

# --- 56k. a window the page cap cannot cover (MAX pages full with
# total_count above the fetched total) is exit 1 with a diagnostic
# naming both numbers, never a truncated clean (#1515) ---
stub_ec_capped="$work_dir/stub_ec_capped"
mkdir -p "$stub_ec_capped"
cat > "$stub_ec_capped/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_ec_capped/gh.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '# window_total 1200\n'
printf '# page_runs 100\n'
printf '10\n'
exit 0
STUB
chmod +x "$stub_ec_capped/gh"
output=$(GH="$stub_ec_capped/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller capped-window exit" 1 "$code"
assert_contains "event-caller capped-window names the API total" "$output" "1200"
assert_contains "event-caller capped-window names the fetched total" "$output" "1000"
assert_not_contains "event-caller capped-window prints no count line" "$output" "run_count="

# --- 56l. a capped window with NO total_count in the response is
# exit 1 unverified, not assumed complete ---
stub_ec_unverified="$work_dir/stub_ec_unverified"
mkdir -p "$stub_ec_unverified"
cat > "$stub_ec_unverified/gh" <<STUB
#!/bin/bash
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '# page_runs 100\n'
printf '10\n'
exit 0
STUB
chmod +x "$stub_ec_unverified/gh"
output=$(GH="$stub_ec_unverified/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" event-caller-failure-count 2>&1)
code=$?
assert_exit_code "event-caller unverified-capped exit" 1 "$code"
assert_contains "event-caller unverified-capped diagnostic" "$output" "no total_count to verify"
assert_not_contains "event-caller unverified-capped prints no count line" "$output" "run_count="

# --- 56m. no other mode's stdout gains an event-caller count line
# (the workflow captures mode stdout in command substitutions; a
# stray line would corrupt the caller's numeric guard) ---
stub_ec_noleak="$work_dir/stub_ec_noleak"
make_stub_gh "$stub_ec_noleak" "2" 0
output=$(GH="$stub_ec_noleak/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" stuck-queued-count 2>&1)
code=$?
assert_exit_code "event-caller no-leak stuck-queued exit" 0 "$code"
assert_not_contains "event-caller no-leak stuck-queued" "$output" "status=detected"


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (ecaller part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (ecaller part)"
