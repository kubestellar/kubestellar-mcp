#!/bin/bash
# scripts/__tests__/startup-failure-patrol.test.sh
#
# Regression tests for scripts/startup_failure_patrol.sh, the tested
# half of the scheduled Actions-API patrol for the correlated
# `pull_request_target` `startup_failure` burst class the runbook's
# incident-class section documents. The runbook proves a
# workflow_run-triggered arm can never observe this class, so the
# scheduled Actions-API patrol is the only viable detector; a silent
# regression in its query, window filter, pagination or body rendering
# would file a wrong or empty burst report with nothing else to catch
# it.
#
# Guards:
#   list-runs:
#     1. calls `gh api repos/<REPOSITORY>/actions/runs` with the
#        status=startup_failure filter, the event=pull_request_target
#        filter, the server-side created=<since>..* window, per_page
#        and page numbering - dropping any of them would widen or
#        narrow the burst class, or silently cap the window at one
#        page (the homebrew-tap lesson: the 2026-12-04/05 bursts
#        exceed a single 100-run page);
#     2. paginates: a full page followed by a partial page yields all
#        runs from both pages, and a page=2 request is actually made;
#     2b. a window the page cap cannot cover (MAX_PAGES full pages
#         with total_count above the fetched total) is exit 1 with a
#         diagnostic naming both numbers, never a truncated report
#         (#1515, the homebrew-tap#905 contract ported);
#     2c. a capped window exactly covered by the fetched pages stays
#         exit 0 (the boundary case: the cap check must not
#         false-alarm);
#     2d. a capped window whose response carries no total_count is
#         exit 1 unverified, not assumed complete;
#     2e. a non-numeric window_total marker reads as absent, so a
#         corrupt response fails into the unverified branch instead
#         of a bash arithmetic error;
#     3. a partial first page stops pagination (no second request);
#     4. the client-side lookback filter drops old runs, keeps fresh
#        ones, and skips malformed created_at lines rather than dying;
#     5. an empty window prints nothing and exits 0 (clean window);
#     6. a failed gh query exits 1 with a diagnostic naming the repo,
#        so a dead patrol fails the job instead of a false all-clear;
#     7. missing REPOSITORY exits 1 with the required-env-var message.
#   patrol-body:
#     8. renders the detail table, one row per TSV line with a run
#        link, the run/branch counts, and the runbook incident-class
#        link;
#     9. empty input renders zero counts, not a broken table;
#    10. workflow-name and branch cells are markdown-escaped: hostile
#        values (backtick, pipe, brackets, &, angle brackets) cannot
#        break out of the inline-code span, split the table row, or
#        plant live link syntax; benign values render unchanged;
#    11. missing REPOSITORY exits 1 with the required-env-var message.
#   clean-window-body:
#    13. renders the resolution body: the clean-window heading, the
#        zero-run lookback line, the detail table (repository, clean
#        window reported, patrol run link when set), the close-condition
#        sentence naming the runbook's collateral-close section, and
#        the human-closes-the-issue sentence - the burst-tracking
#        issue's all-clear, which had no detector while every patrol
#        step was skipped on a clean window;
#    14. omits the patrol-run row when PATROL_RUN_URL is unset;
#    15. missing REPOSITORY exits 1 with the required-env-var message.
#   patrol-summary:
#    16. pass/burst emit the single PATROL_SUMMARY line with the
#        stable key order (status, run_count, lookback_hours, action)
#        and exit 0;
#    17. query_error emits run_count as the literal "unknown" (never a
#        readable zero), emits the record, then exits 1 so a dead query
#        can never read as a clean window;
#    18. an unexpected status value also emits-then-exits-1;
#    19. the $GITHUB_STEP_SUMMARY table is appended when the variable
#        is set and not touched when it is unset;
#    20. missing PATROL_STATUS or RUN_COUNT exits 1 with the
#        required-env-var message.
#   audit-tracker-closes (#1502's reopen ask, the console-kb spec 9
#   port):
#    21. a closed tracker with no clean-window all-clear on its
#        timeline is reported as a VIOLATION (the collateral-close
#        shape - keyword, sweep, or silent) and still exits 0
#        (recorded fact, not a gate regression);
#    22. the listing query carries state=closed, per_page and page,
#        with the server-side projection; the comments query is keyed
#        on the tracker number the listing returned;
#    23. a closed tracker whose timeline carries the all-clear heading
#        the clean-window-body mode renders is OK;
#    24. prose describing the close condition does not count as the
#        all-clear - only the heading does;
#    25. an all-clear heading after leading whitespace still counts;
#    26. issues closed under other titles are skipped entirely;
#    27. a failed listing query exits 1 so a dead query can never read
#        as a clean audit;
#    28. a partial listing page ends the walk;
#    29. the step-summary table appends when GITHUB_STEP_SUMMARY is
#        set;
#    30. missing REPOSITORY exits 1 with the required-env-var message;
#    31. the audit's classification key is the SAME heading constant
#        the clean-window-body mode renders (cross-mode pin).
#   error contract:
#    12. unknown or missing mode exits 1 with the expected message
#        (the message names all four modes).

set -uo pipefail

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

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if grep -qF -- "$needle" <<< "$haystack"; then
    pass "$name"
  else
    fail "$name" "expected output to contain: $needle
--- output ---
$haystack
--------------"
  fi
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  if grep -qF -- "$needle" <<< "$haystack"; then
    fail "$name" "expected output to NOT contain: $needle
--- output ---
$haystack
--------------"
  else
    pass "$name"
  fi
}

assert_exit_code() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" -eq "$actual" ]; then
    pass "$name"
  else
    fail "$name" "expected exit $expected, got $actual"
  fi
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# make_stub_gh <dir> <tsv> <exit_code> [stub_name]
# Writes a fake gh that prints <tsv> and exits <exit_code>, recording
# argv to <dir>/<stub_name>.argv (default gh.argv).
make_stub_gh() {
  local dir="$1" tsv="$2" exit_code="$3" name="${4:-gh}"
  mkdir -p "$dir"
  cat > "$dir/$name" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$dir/$name.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '%s' "$tsv"
exit $exit_code
STUB
  chmod +x "$dir/$name"
}

# make_page_stub_gh <dir> <page1_file> <page2_file>
# Serves page1 for the first gh api call and page2 for the second,
# recording each argv as <dir>/gh.argv.<n>. A third call fails the
# stub so a runaway loop is caught.
make_page_stub_gh() {
  local dir="$1" page1="$2" page2="$3"
  mkdir -p "$dir"
  cat > "$dir/gh" <<STUB
#!/bin/bash
count="\$(ls "$dir" 2>/dev/null | grep -c '^gh\.argv\.' || true)"
n=\$((count + 1))
printf '%s\n' "\$*" > "$dir/gh.argv.\$n"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
if [ "\$n" -eq 1 ]; then
  cat "$page1"
  exit 0
elif [ "\$n" -eq 2 ]; then
  cat "$page2"
  exit 0
fi
echo "unexpected extra gh api call #\${n}: \$*" >&2
exit 99
STUB
  chmod +x "$dir/gh"
}

echo ""

# --- 1. query shape ---
# The leading `# page_runs 3` line mirrors the first line the real
# --jq projection emits for a page (the page's in-class run count),
# and `# window_total 3` the total_count the API response carries;
# the stub's TSV is the page's run lines.
stub_query="$work_dir/stub_query"
make_stub_gh "$stub_query" "# window_total 3
# page_runs 3
111	PR Verifier	2026-12-05T02:01:12Z	branch-a
112	Greetings	2026-12-05T02:01:11Z	branch-a
113	AI Fix with Copilot	2026-10-01T00:00:00Z	branch-old
" 0
output=$(GH="$stub_query/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs base exit" 0 "$code"
assert_contains "list-runs fresh run kept" "$output" \
  $'111\tPR Verifier\t2026-12-05T02:01:12Z\tbranch-a'
assert_contains "list-runs second run kept" "$output" \
  $'112\tGreetings\t2026-12-05T02:01:11Z\tbranch-a'
argv="$(cat "$stub_query/gh.argv")"
assert_contains "list-runs argv api endpoint" "$argv" \
  "repos/kubestellar/kubestellar-mcp/actions/runs?status=startup_failure"
assert_contains "list-runs argv event filter server-side" "$argv" "event=pull_request_target"
assert_contains "list-runs argv created window filter" "$argv" "created="
assert_contains "list-runs argv created open-ended" "$argv" "..*"
assert_contains "list-runs argv page size" "$argv" "per_page=100"

# --- 2. pagination concatenates pages past the 100-run cap ---
# The fixtures carry the leading `# page_runs <n>` marker the real
# --jq projection emits before each page's run lines (and the
# `# window_total <n>` marker it emits when the API response carries
# total_count): the page's in-class run count is the stop condition,
# and the API's window total is what the cap check verifies against.
stub_pages="$work_dir/stub_pages"
mkdir -p "$stub_pages"
{
  printf '# window_total 107\n'
  printf '# page_runs 100\n'
  for i in $(seq 1 100); do
    printf '%s\tPR Verifier\t2026-12-05T02:00:00Z\tbranch-a\n' "$i"
  done
} > "$stub_pages/page1.tsv"
{
  printf '# window_total 107\n'
  printf '# page_runs 7\n'
  for i in $(seq 101 107); do
    printf '%s\tGreetings\t2026-12-04T13:00:00Z\tbranch-b\n' "$i"
  done
} > "$stub_pages/page2.tsv"
make_page_stub_gh "$stub_pages" "$stub_pages/page1.tsv" "$stub_pages/page2.tsv"
output=$(GH="$stub_pages/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs pagination exit" 0 "$code"
assert_contains "list-runs pagination keeps page-1 tail" "$output" \
  $'100\tPR Verifier\t2026-12-05T02:00:00Z\tbranch-a'
assert_contains "list-runs pagination keeps page-2 head" "$output" \
  $'101\tGreetings\t2026-12-04T13:00:00Z\tbranch-b'
assert_contains "list-runs pagination keeps page-2 tail" "$output" \
  $'107\tGreetings\t2026-12-04T13:00:00Z\tbranch-b'
run_total="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$run_total" -eq 107 ]; then
  pass "list-runs pagination total count (107 across both pages)"
else
  fail "list-runs pagination total count" "expected 107 runs across both pages, got $run_total (the patrol is capped at one page of 100)"
fi
assert_not_contains "list-runs pagination markers stripped" "$output" '# page_runs'
assert_not_contains "list-runs pagination window markers stripped" "$output" '# window_total'
second_argv="$(cat "$stub_pages/gh.argv.2")"
assert_contains "list-runs pagination requests page 2" "$second_argv" "page=2"

# --- 2b. a window the page cap cannot cover is exit 1, never a ---
# --- silent truncated report (#1515, the homebrew-tap#905 port) ---
# MAX_PAGES is 10 pages x 100 in-class runs; the 2026-12-04 burst put
# 82 in-window runs in this repository and the 2026-12-05 recurrence
# more than that org-wide, so a window of 1000+ runs is the "big day"
# case the cap exists for. Before this guard, such a window stopped at
# 10 full pages with exit 0 and no signal anywhere: the workflow's
# run_count, the burst body's counts and the PATROL_SUMMARY record all
# carried 1000 (a ceiling) as if it were the window, and the dropped
# runs were the oldest ones - the half that establishes burst
# duration. The stub serves 10 full pages (100 in-class runs each)
# with the API's own total_count for the window (1200) carried on
# every page as the `# window_total` marker: the mode must fail loudly
# with both numbers instead of reporting 1000 of 1200 runs.
make_capped_stub_gh() {
  # make_capped_stub_gh <dir> <window_total_or_empty>
  # Serves MAX_PAGES full pages of 100 in-class runs each, recording
  # each argv. When <window_total_or_empty> is non-empty, every page
  # also carries the `# window_total <n>` marker the real --jq
  # projection emits from the API response's total_count field; when
  # empty, the pages carry no total to verify against (the
  # unverified-capped case below).
  local dir="$1" window_total="$2"
  mkdir -p "$dir"
  {
    printf '#!/usr/bin/env bash\n'
    printf "dir='%s'\n" "$dir"
    printf "window_total='%s'\n" "$window_total"
    cat <<'STUB'
printf '%s\n' "$*" > "$dir/gh.argv.$(ls "$dir" | grep -c '^gh\.argv\.' | xargs -I{} expr {} + 1)"
if [ "$1" != "api" ]; then
  echo "unexpected gh invocation: $*" >&2
  exit 99
fi
calls=$(ls "$dir" | grep -c '^gh\.argv\.' || true)
if [ -n "$window_total" ]; then
  printf '# window_total %s\n' "$window_total"
fi
printf '# page_runs 100\n'
start=$(( (calls - 1) * 100 + 1 ))
end=$(( calls * 100 ))
for i in $(seq "$start" "$end"); do
  printf '%s\tPR Verifier\t2026-12-05T02:00:00Z\tbranch-cap\n' "$i"
done
STUB
  } > "$dir/gh"
  chmod +x "$dir/gh"
}

stub_capped="$work_dir/stub_capped"
make_capped_stub_gh "$stub_capped" "1200"
output=$(GH="$stub_capped/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs capped-window exit" 1 "$code"
assert_contains "list-runs capped-window diagnostic" "$output" \
  "page cap truncated the window"
assert_contains "list-runs capped-window names API total" "$output" \
  "the API reports 1200 startup_failure pull_request_target runs"
assert_contains "list-runs capped-window names fetched total" "$output" \
  "fetched only 1000"
assert_contains "list-runs capped-window names the remedy" "$output" \
  "raise MAX_PAGES"
assert_contains "list-runs capped-window cites the contract" "$output" \
  "#1515"
# The run lines themselves stay off stdout: the failure is the
# diagnostic on stderr, not a partial report an operator could mistake
# for the whole window (2>&1 in the test harness merges the streams,
# so assert no TSV row leaks past the failure).
if [ "$(printf '%s\n' "$output" | grep -c 'branch-cap')" -ne 0 ]; then
  fail "list-runs capped-window emits no partial report" \
    "the capped window must fail with the diagnostic alone, not emit the 1000 fetched runs as a report"
else
  pass "list-runs capped-window emits no partial report"
fi

# --- 2c. a capped window fully covered by the fetched pages stays ---
# --- exit 0 (the cap check must not false-alarm)                 ---
# total_count equal to the fetched total means the window held
# exactly the runs the walk collected: the report is complete and the
# mode must not fail. This is the boundary case between "capped and
# truncated" and "capped and complete"; a guard that only keyed on
# page-count would fail here and red a healthy patrol every day the
# window happens to land on exactly MAX_PAGES x PER_PAGE runs.
stub_exact="$work_dir/stub_exact"
make_capped_stub_gh "$stub_exact" "1000"
output=$(GH="$stub_exact/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs capped-exact exit" 0 "$code"
exact_total="$(printf '%s\n' "$output" | grep -c 'branch-cap' || true)"
if [ "$exact_total" -eq 1000 ]; then
  pass "list-runs capped-exact total count"
else
  fail "list-runs capped-exact total count" \
    "expected the complete 1000-run window on stdout, got $exact_total (a fully covered capped window must report in full, not fail or truncate)"
fi

# --- 2d. a capped window with no total_count to verify against ---
# --- is exit 1 (unverified, not assumed complete)             ---
# The total_count cross-check needs the API response to carry the
# field. A stub (or an API variant) that omits it cannot be verified
# either way; the walk must say so and fail rather than treat the
# silence as "the window was complete" - that assumption is exactly
# the silent truncation this guard exists to close.
stub_nototal="$work_dir/stub_nototal"
make_capped_stub_gh "$stub_nototal" ""
output=$(GH="$stub_nototal/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs capped-nototal exit" 1 "$code"
assert_contains "list-runs capped-nototal diagnostic" "$output" \
  "carried no total_count to verify the window against"

# --- 2e. a non-numeric window_total marker reads as absent ---
# A corrupt marker (`NaN`, empty digits) must not crash the -gt
# comparison mid-diagnostic: the guard treats it as absent and falls
# into the unverified-capped branch, so the failure mode stays the
# documented one instead of a bash arithmetic error with the exit
# status of the comparison (0) leaking a truncated window as success.
stub_badtotal="$work_dir/stub_badtotal"
make_capped_stub_gh "$stub_badtotal" "NaN"
output=$(GH="$stub_badtotal/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs capped-badtotal exit" 1 "$code"
assert_contains "list-runs capped-badtotal diagnostic" "$output" \
  "carried no total_count to verify the window against"

# --- 3. a partial first page stops pagination ---
stub_partial="$work_dir/stub_partial"
mkdir -p "$stub_partial"
printf '# page_runs 1\n111\tPR Verifier\t2026-12-05T02:01:12Z\tbranch-a\n' > "$stub_partial/page1.tsv"
: > "$stub_partial/page2.tsv"
make_page_stub_gh "$stub_partial" "$stub_partial/page1.tsv" "$stub_partial/page2.tsv"
output=$(GH="$stub_partial/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs partial-page exit" 0 "$code"
assert_contains "list-runs partial-page keeps run" "$output" \
  $'111\tPR Verifier\t2026-12-05T02:01:12Z\tbranch-a'
if [ -e "$stub_partial/gh.argv.2" ]; then
  fail "list-runs partial-page stops paginating" \
    "a page with fewer than per_page results is the last page; a second gh api call was made anyway"
else
  pass "list-runs partial-page stops paginating"
fi

# --- 4. lookback filter drops old runs; bad dates are skipped ---
output=$(GH="$stub_query/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=0 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs lookback-0 exit" 0 "$code"
assert_not_contains "list-runs lookback-0 drops old" "$output" "branch-old"

stub_bad_date="$work_dir/stub_bad_date"
make_stub_gh "$stub_bad_date" "# page_runs 2
111	PR Verifier	not-a-date	branch-a
222	Greetings	2026-12-05T02:01:11Z	branch-b
" 0
output=$(GH="$stub_bad_date/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs bad-date exit" 0 "$code"
assert_not_contains "list-runs bad-date skipped" "$output" "not-a-date"
assert_contains "list-runs bad-date keeps parseable" "$output" \
  $'222\tGreetings\t2026-12-05T02:01:11Z\tbranch-b'

# --- 5. clean window is exit 0 with empty stdout ---
stub_empty="$work_dir/stub_empty"
make_stub_gh "$stub_empty" "" 0
output=$(GH="$stub_empty/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs clean-window exit" 0 "$code"
assert_not_contains "list-runs clean-window empty stdout" "$output" $'\t'

# --- 6. failed query is exit 1, never a false all-clear ---
stub_fail="$work_dir/stub_fail"
make_stub_gh "$stub_fail" "" 1
output=$(GH="$stub_fail/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs failed-query exit" 1 "$code"
assert_contains "list-runs failed-query diagnostic" "$output" \
  "gh api failed for repo=kubestellar/kubestellar-mcp"

# --- 6b. malformed LOOKBACK_HOURS is exit 1, never a false all-clear ---
# Review finding on #1443: with LOOKBACK_HOURS=abc both `date -u -d` calls
# fail, the created= window comes out empty, and the Actions API answers
# it with total_count: 0, so the patrol printed nothing and exited 0 —
# a clean-window report for a window it never checked. The numeric guard
# makes list-runs fail loudly instead (a stub that would answer the query
# is used to prove the guard fires before any gh call).
stub_bad_lookback="$work_dir/stub_bad_lookback"
make_stub_gh "$stub_bad_lookback" "# page_runs 1
111	PR Verifier	2026-12-05T02:01:12Z	branch-a
" 0
output=$(GH="$stub_bad_lookback/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=abc "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs malformed-lookback exit" 1 "$code"
assert_contains "list-runs malformed-lookback diagnostic" "$output" \
  'LOOKBACK_HOURS must be a positive integer'
assert_not_contains "list-runs malformed-lookback no query" "$output" "111"

# --- 7. missing REPOSITORY ---
output=$("$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs missing env exit" 1 "$code"
assert_contains "list-runs missing env message" "$output" \
  'missing required env var REPOSITORY'

# --- 8. patrol-body base case ---
input=$'111\tPR Verifier\t2026-12-05T02:01:12Z\tbranch-a\n112\tGreetings\t2026-12-05T02:01:11Z\tbranch-a\n113\tAI Fix with Copilot\t2026-12-05T01:30:58Z\tbranch-b\n'
output=$(printf '%s\n' "$input" | NOW="2026-12-05 04:00 UTC" \
  LOOKBACK_HOURS=26 REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_RUN_URL="https://github.com/kubestellar/kubestellar-mcp/actions/runs/999" \
  "$SCRIPT" patrol-body 2>&1)
code=$?
assert_exit_code "patrol-body base exit" 0 "$code"
assert_contains "patrol-body heading" "$output" \
  '## pull_request_target startup_failure burst'
assert_contains "patrol-body lookback line" "$output" 'in the last 26 hours'
assert_contains "patrol-body repository row" "$output" \
  '| **Repository** | `kubestellar/kubestellar-mcp` |'
assert_contains "patrol-body detected row" "$output" '| **Detected** | 2026-12-05 04:00 UTC |'
assert_contains "patrol-body patrol-run row" "$output" \
  '| **Patrol run** | https://github.com/kubestellar/kubestellar-mcp/actions/runs/999 |'
assert_contains "patrol-body run link" "$output" \
  '[111](https://github.com/kubestellar/kubestellar-mcp/actions/runs/111)'
assert_contains "patrol-body run row branch" "$output" '`branch-a`'
assert_contains "patrol-body counts" "$output" '**3 run(s) across 2 branch(es).**'
assert_contains "patrol-body runbook link" "$output" \
  'runbooks/mcp-server-operations/ci-incidents-and-escalation.md#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows'
assert_contains "patrol-body footer" "$output" \
  'automatically created by the startup-failure patrol workflow'

# --- 9. patrol-body empty input ---
output=$(printf '' | NOW="2026-12-05 04:00 UTC" \
  REPOSITORY="kubestellar/kubestellar-mcp" "$SCRIPT" patrol-body 2>&1)
code=$?
assert_exit_code "patrol-body empty exit" 0 "$code"
assert_contains "patrol-body empty counts" "$output" '**0 run(s) across 0 branch(es).**'
assert_not_contains "patrol-body empty no table header" "$output" '| Run | Workflow |'

# --- 10. hostile branch/workflow fields are escaped ---
hostile_input=$'111\tPR Verifier\t2026-12-05T02:01:12Z\tev`il|[b](https://evil.example/x)&<i>\n112\tGr`eetings | [x](y)\t2026-12-05T02:01:11Z\tplain-branch\n'
output=$(printf '%s' "$hostile_input" | NOW="2026-12-05 04:00 UTC" \
  REPOSITORY="kubestellar/kubestellar-mcp" "$SCRIPT" patrol-body 2>&1)
code=$?
assert_exit_code "patrol-body hostile exit" 0 "$code"
assert_contains "patrol-body hostile branch escaped" "$output" \
  '`ev&#96;il\|&#91;b&#93;(https://evil.example/x)&amp;&lt;i&gt;`'
assert_contains "patrol-body hostile workflow escaped" "$output" \
  '| Gr&#96;eetings \| &#91;x&#93;(y) |'
assert_contains "patrol-body benign branch unchanged" "$output" \
  '`plain-branch`'
assert_not_contains "patrol-body hostile no live link" "$output" '[b](https://evil.example/x)'
assert_not_contains "patrol-body hostile no raw pipe in code span" "$output" '`ev`il'

# --- 11. patrol-body missing REPOSITORY ---
output=$(printf '' | "$SCRIPT" patrol-body 2>&1)
code=$?
assert_exit_code "patrol-body missing env exit" 1 "$code"
assert_contains "patrol-body missing env message" "$output" \
  'missing required env var REPOSITORY'

# --- 12. error contract ---
output=$("$SCRIPT" bogus-mode 2>&1)
code=$?
assert_exit_code "unknown mode exit" 1 "$code"
assert_contains "unknown mode message" "$output" "unknown mode 'bogus-mode'"
assert_contains "unknown mode names all five modes" "$output" \
  'expected list-runs|patrol-body|clean-window-body|patrol-summary|audit-tracker-closes'

output=$("$SCRIPT" 2>&1)
code=$?
assert_exit_code "no mode exit" 1 "$code"
assert_contains "no mode message" "$output" "unknown mode ''"

# --- 13. clean-window-body base case ---
output=$(NOW="2026-12-08 02:00 UTC" \
  LOOKBACK_HOURS=26 REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_RUN_URL="https://github.com/kubestellar/kubestellar-mcp/actions/runs/999" \
  "$SCRIPT" clean-window-body 2>&1)
code=$?
assert_exit_code "clean-window-body exit" 0 "$code"
assert_contains "clean-window-body heading" "$output" \
  '## Clean window: pull_request_target startup_failure burst'
assert_contains "clean-window-body zero-run line" "$output" \
  'found **zero** `pull_request_target` workflow runs that concluded `startup_failure` in the last 26 hours'
assert_contains "clean-window-body repository row" "$output" \
  '| **Repository** | `kubestellar/kubestellar-mcp` |'
assert_contains "clean-window-body reported row" "$output" \
  '| **Clean window reported** | 2026-12-08 02:00 UTC |'
assert_contains "clean-window-body patrol-run row" "$output" \
  '| **Patrol run** | https://github.com/kubestellar/kubestellar-mcp/actions/runs/999 |'
assert_contains "clean-window-body close-condition sentence" "$output" \
  'until the burst clears **and** a patrol window reports a clean pass'
assert_contains "clean-window-body both-halves sentence" "$output" \
  "this run's 26-hour lookback found no in-class run"
assert_contains "clean-window-body human-closes sentence" "$output" \
  'the patrol deliberately does not close it itself'
assert_contains "clean-window-body recurrence sentence" "$output" \
  'within its next 26-hour window'
assert_contains "clean-window-body footer" "$output" \
  'automatically created by the startup-failure patrol workflow'

# --- 14. clean-window-body omits the patrol-run row when unset ---
output=$(NOW="2026-12-08 02:00 UTC" \
  REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" clean-window-body 2>&1)
code=$?
assert_exit_code "clean-window-body no-url exit" 0 "$code"
assert_not_contains "clean-window-body no patrol-run row" "$output" \
  '| **Patrol run** |'

# --- 15. clean-window-body missing REPOSITORY ---
output=$("$SCRIPT" clean-window-body 2>&1)
code=$?
assert_exit_code "clean-window-body missing env exit" 1 "$code"
assert_contains "clean-window-body missing env message" "$output" \
  'missing required env var REPOSITORY'

# --- 16. patrol-summary pass/burst emit the record and exit 0 ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 LOOKBACK_HOURS=26 PATROL_ACTION=clean_window \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary pass exit" 0 "$code"
assert_contains "patrol-summary pass line" "$output" \
  'PATROL_SUMMARY: {"status":"pass","run_count":"0","lookback_hours":26,"action":"clean_window"}'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=comment \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary burst exit" 0 "$code"
assert_contains "patrol-summary burst line" "$output" \
  'PATROL_SUMMARY: {"status":"burst","run_count":"83","lookback_hours":26,"action":"comment"}'

# --- 17. patrol-summary query_error emits unknown then exits 1 ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=query_error RUN_COUNT=unknown LOOKBACK_HOURS=26 PATROL_ACTION=skipped \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary query_error exit" 1 "$code"
assert_contains "patrol-summary query_error line" "$output" \
  'PATROL_SUMMARY: {"status":"query_error","run_count":"unknown","lookback_hours":26,"action":"skipped"}'
assert_contains "patrol-summary query_error never a zero" "$output" \
  '"run_count":"unknown"'

# --- 18. patrol-summary unexpected status emits-then-exits-1 ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=bogus RUN_COUNT=5 \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary bogus-status exit" 1 "$code"
assert_contains "patrol-summary bogus-status still emits" "$output" \
  'PATROL_SUMMARY: {"status":"bogus"'

# --- 19. patrol-summary appends the GITHUB_STEP_SUMMARY table when set ---
summary_file="$(mktemp)"
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=comment \
  GITHUB_STEP_SUMMARY="$summary_file" \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary summary-file exit" 0 "$code"
assert_contains "patrol-summary stdout line" "$output" \
  'PATROL_SUMMARY: {"status":"burst","run_count":"83","lookback_hours":26,"action":"comment"}'
assert_contains "patrol-summary step-summary heading" "$(cat "$summary_file")" \
  '### Patrol summary'
assert_contains "patrol-summary step-summary table" "$(cat "$summary_file")" \
  '| burst | 83 | 26 | comment |'
assert_not_contains "patrol-summary step-summary not on stdout" "$output" \
  '### Patrol summary'
rm -f "$summary_file"

# --- 20. patrol-summary missing env vars ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" RUN_COUNT=0 \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary missing status exit" 1 "$code"
assert_contains "patrol-summary missing status message" "$output" \
  'missing required env var PATROL_STATUS'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" PATROL_STATUS=pass \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary missing count exit" 1 "$code"
assert_contains "patrol-summary missing count message" "$output" \
  'missing required env var RUN_COUNT'

output=$("$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary missing repository exit" 1 "$code"
assert_contains "patrol-summary missing repository message" "$output" \
  'missing required env var REPOSITORY'

# --- 21. audit-tracker-closes: the close-event observer ---
# make_stub_gh_audit <dir> <listing_json> <comments_json> [exit_code]
# Writes a fake gh that answers ONLY `gh api` invocations (argv recorded
# per call: the listing first, then one comments call per tracker), so
# the audit's two query shapes and their projections are pinnable. The
# listing fixture is the POST-projection page (the map({number, title,
# closed_at, state}) result gh applies itself); the comments fixture is
# the same for map({body, created_at}).
make_stub_gh_audit() {
  local dir="$1" listing="$2" comments="$3" exit_code="${4:-0}"
  mkdir -p "$dir"
  cat > "$dir/gh" <<STUB
#!/bin/bash
n="\$(cat "$dir/gh.calls" 2>/dev/null || echo 0)"
n=\$(( n + 1 ))
printf '%s\n' "\$n" > "$dir/gh.calls"
printf '%s\n' "\$*" > "$dir/gh.argv.\$n"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
# The URL is argv[2] of the gh api invocation (argv[3] holds --jq), so
# the path shape is matched against \$2, never \$3.
case "\$2" in
  *"state=closed"*)
    printf '%s' '$listing'
    ;;
  *"/comments"*)
    printf '%s' '$comments'
    ;;
  *)
    echo "unexpected api path: \$*" >&2
    exit 98
    ;;
esac
exit $exit_code
STUB
  chmod +x "$dir/gh"
}

# A closed tracker with no clean-window all-clear on its timeline is a
# VIOLATION: this is the collateral-close shape (keyword, sweep, or
# silent) the audit exists to observe. Reported, exit 0 (recorded fact,
# not a gate regression).
audit_dir="$work_dir/audit_violation"
make_stub_gh_audit "$audit_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-07T17:29:55Z"}]'
output=$(GH="$audit_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit violation exit" 0 "$code"
assert_contains "audit violation verdict" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T20:21:02Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit violation summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"violations":1}'

# The listing query shape: closed state, page size and page number.
audit_argv="$(cat "$audit_dir/gh.argv.1")"
assert_contains "audit listing argv" "$audit_argv" \
  'repos/kubestellar/kubestellar-mcp/issues?state=closed&per_page=100&page=1'
assert_contains "audit listing projection" "$audit_argv" \
  'map({number, title, closed_at, state})'

# The comments query shape, keyed on the tracker number from the listing.
audit_argv2="$(cat "$audit_dir/gh.argv.2")"
assert_contains "audit comments argv" "$audit_argv2" \
  'repos/kubestellar/kubestellar-mcp/issues/1472/comments?per_page=100'
assert_contains "audit comments projection" "$audit_argv2" \
  'map({body, created_at})'

# A closed tracker whose timeline carries the clean-window all-clear
# (the heading the clean-window-body mode renders) is OK. The body is a
# single-quoted string with literal backslash-n escapes, not embedded
# newlines: the fixtures below interpolate it inside a JSON string, and
# raw control characters make that JSON unparsable by jq.
audit_ok_dir="$work_dir/audit_ok"
ALL_CLEAR_BODY='## Clean window: pull_request_target startup_failure burst\n\nThe scheduled Actions-API patrol found **zero** `pull_request_target` workflow runs.'
make_stub_gh_audit "$audit_ok_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-06T09:00:00Z","state":"closed"}]' \
  "[{\"body\":\"$ALL_CLEAR_BODY\",\"created_at\":\"2026-12-06T08:00:00Z\"}]"
output=$(GH="$audit_ok_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit ok exit" 0 "$code"
assert_contains "audit ok verdict" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T09:00:00Z: OK - clean-window all-clear present on the timeline'
assert_contains "audit ok summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":1,"violations":0}'

# Prose describing the close condition does not count as the all-clear
# (every collateral close's reopen comment described it); only the
# heading the clean-window-body mode renders does.
audit_prose_dir="$work_dir/audit_prose"
make_stub_gh_audit "$audit_prose_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"The close condition: the burst clears AND a patrol window reports a clean pass. Both must hold before closing.","created_at":"2026-12-07T17:29:55Z"}]'
output=$(GH="$audit_prose_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit prose exit" 0 "$code"
assert_contains "audit prose is a violation" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T20:21:02Z: VIOLATION'

# An all-clear heading after leading whitespace still counts. The
# backslash-n before the two spaces survives double quoting as the
# two-character JSON escape, so the decoded body starts with a real
# newline plus indentation before the heading.
audit_ws_dir="$work_dir/audit_ws"
make_stub_gh_audit "$audit_ws_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-06T09:00:00Z","state":"closed"}]' \
  "[{\"body\":\"\n  $ALL_CLEAR_BODY\",\"created_at\":\"2026-12-06T08:00:00Z\"}]"
output=$(GH="$audit_ws_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit leading-ws exit" 0 "$code"
assert_contains "audit leading-ws all-clear counts" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T09:00:00Z: OK'

# Issues closed under other titles are not burst trackers and are
# skipped (no comments call is made for them).
audit_skip_dir="$work_dir/audit_skip"
make_stub_gh_audit "$audit_skip_dir" \
  '[{"number":1405,"title":"docs: some unrelated record","closed_at":"2026-12-05T12:00:00Z","state":"closed"}]' \
  '[]'
output=$(GH="$audit_skip_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit skip exit" 0 "$code"
assert_contains "audit no-trackers line" "$output" \
  'burst-tracker close audit: no closed Workflow failure: pull_request_target startup_failure burst issues found'
assert_contains "audit skip summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":0,"violations":0}'
assert_not_contains "audit skips other titles" "$output" '#1405'

# A failed listing query exits 1 so a dead query can never read as a
# clean audit.
audit_dead_dir="$work_dir/audit_dead"
make_stub_gh_audit "$audit_dead_dir" '[]' '[]' 1
output=$(GH="$audit_dead_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit dead-query exit" 1 "$code"
assert_contains "audit dead-query diagnostic" "$output" \
  'audit-tracker-closes: gh api failed for repo=kubestellar/kubestellar-mcp page=1'

# A comment page that comes back exactly full (100 items) is refused
# (#1520): the all-clear the classification keys on is the LAST
# comment on a correctly-closed tracker, the one most likely past
# page 1, so a possibly-truncated timeline is never judged (console-kb
# #4118's finding, landed there as #4119). Without the refusal this
# fixture would audit as a VIOLATION on a read that cannot see a
# page-2 all-clear. jq builds the 100-item fixture (the projection
# the stub serves is the POST-jq page).
audit_fullpage_dir="$work_dir/audit_fullpage"
audit_fullpage_comments="$(jq -cn '[range(0;100) | {body: ("patrol table row " + tostring), created_at: "2026-12-07T08:22:27Z"}]')"
make_stub_gh_audit "$audit_fullpage_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  "$audit_fullpage_comments"
output=$(GH="$audit_fullpage_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit full comment page refused" 1 "$code"
assert_contains "audit full-page diagnostic names the tracker" "$output" \
  'comment timeline for #1472 possibly truncated'
assert_contains "audit full-page diagnostic names the page size" "$output" \
  'the page returned exactly 100 comments'
assert_not_contains "audit full page not judged" "$output" \
  '#1472 closed 2026-12-07T20:21:02Z: VIOLATION'

# The boundary just below the page size (99 comments, the all-clear
# among them) audits normally: a short page is a complete read.
audit_99_dir="$work_dir/audit_99"
audit_99_comments="$(jq -cn --arg h "## Clean window: pull_request_target startup_failure burst" \
  '[range(0;98) | {body: ("patrol table row " + tostring), created_at: "2026-12-07T08:22:27Z"}] + [{body: $h, created_at: "2026-12-08T08:24:00Z"}]')"
make_stub_gh_audit "$audit_99_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-08T09:00:00Z","state":"closed"}]' \
  "$audit_99_comments"
output=$(GH="$audit_99_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit 99-comment boundary exit" 0 "$code"
assert_contains "audit 99-comment boundary audits" "$output" \
  '#1463 closed 2026-12-08T09:00:00Z: OK'

# A partial (short) listing page ends the walk after one page.
audit_partial_dir="$work_dir/audit_partial"
make_stub_gh_audit "$audit_partial_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[]'
output=$(GH="$audit_partial_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit partial-page exit" 0 "$code"
assert_contains "audit partial-page one verdict" "$output" '#1472 closed'

# The step-summary table appends when GITHUB_STEP_SUMMARY is set.
audit_summary_file="$(mktemp)"
output=$(GH="$audit_ok_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  GITHUB_STEP_SUMMARY="$audit_summary_file" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit step-summary exit" 0 "$code"
assert_contains "audit step-summary heading" "$(cat "$audit_summary_file")" \
  '### Burst tracker close audit'
assert_contains "audit step-summary table row" "$(cat "$audit_summary_file")" \
  '| pass | 1 | 0 |'
assert_not_contains "audit step-summary not on stdout" "$output" \
  '### Burst tracker close audit'
rm -f "$audit_summary_file"

# Missing REPOSITORY exits 1 with the required-env-var message.
output=$("$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit missing env exit" 1 "$code"
assert_contains "audit missing env message" "$output" \
  'missing required env var REPOSITORY'

# The audit's classification key is the SAME heading constant the
# clean-window-body mode renders (the console-kb spec 9 cross-mode
# pin): the two modes cannot drift apart silently.
script_text="$(cat "$SCRIPT")"
cw_heading_count="$(printf '%s' "$script_text" | grep -cF '## Clean window: pull_request_target startup_failure burst')"
if [ "$cw_heading_count" -ge 2 ]; then
  pass "audit shares the clean-window heading constant"
else
  fail "audit shares the clean-window heading constant" \
    "expected the heading to appear in both the renderer and the audit's classification constant; found $cw_heading_count occurrence(s)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed"
