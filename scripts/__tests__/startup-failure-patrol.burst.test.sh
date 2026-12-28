#!/bin/bash
# scripts/__tests__/startup-failure-patrol.burst.test.sh
#
# The burst family sections: list-runs (query shape, pagination, capped windows, lookback filter, burst cutoff), patrol-body, clean-window-body, patrol-summary and the shared error contract.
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs pagination exit" 0 "$code"
assert_contains "list-runs pagination keeps page-1 tail" "$output" \
  $'100\tPR Verifier\t2026-12-05T02:00:00Z\tbranch-a'
assert_contains "list-runs pagination keeps page-2 head" "$output" \
  $'101\tGreetings\t2026-12-04T13:00:00Z\tbranch-b'
assert_contains "list-runs pagination keeps page-2 tail" "$output" \
  $'107\tGreetings\t2026-12-04T13:00:00Z\tbranch-b'
# Count TSV run lines, not every output line: the loud
# policy-lookup fallback warning is part of the contract now (the
# policies endpoint answers the 403 shape live), and it must not
# read as an extra run.
run_total="$(printf '%s\n' "$output" | grep -c "$(printf '\t')" || true)"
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

stub_capped="$work_dir/stub_capped"
make_capped_stub_gh "$stub_capped" "1200"
output=$(GH="$stub_capped/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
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
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=1970-01-01T00:00:00Z \
    "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs bad-date exit" 0 "$code"
assert_not_contains "list-runs bad-date skipped" "$output" "not-a-date"
assert_contains "list-runs bad-date keeps parseable" "$output" \
  $'222\tGreetings\t2026-12-05T02:01:11Z\tbranch-b'

# --- 4b. the burst cutoff drops settled pre-policy history (the
# console #25668 canonical fix, ported): a run created before the
# repository Actions policy allowing pull_request_target existed
# cannot evidence a current failure.
# The scenario's stub policy instant is distinct from the recorded
# default and a run sits between the two, so the assertion
# discriminates a LIVE primary arm from a fallback that merely agrees
# with it (the console-marketplace #1285 review finding, named for
# this sibling: a dead policy arm passed every original assertion;
# the fix shape is console-marketplace PR #1289). ---

stub_cutoff="$work_dir/stub_cutoff"
# The stub's policy created_at (15:00:00Z) is deliberately DISTINCT
# from the recorded default fallback instant (2026-12-09T15:27:20Z),
# and run 112 (15:10Z) sits between the two: it survives only when
# the cutoff actually resolves from the policy API (the primary
# arm). When the primary arm is dead (a jq projection that does not
# compile, its error swallowed by 2>/dev/null || true in the
# script), the fallback instant drops run 112 too, so the keeps-112
# assertion fails red - the arm is discriminated, not just reached.
make_policy_stub_gh "$stub_cutoff" \
"# window_total 3
# page_runs 3
111	PR Verifier	2026-12-09T14:55:24Z	br-old
112	Greetings	2026-12-09T15:10:00Z	br-mid
222	Copilot PR Automation	2026-12-09T16:00:00Z	br-new
" "2026-12-09T15:00:00Z" "pull_request_target"
output=$(GH="$stub_cutoff/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs cutoff exit" 0 "$code"
assert_not_contains "list-runs cutoff drops pre-policy run" "$output" \
  $'111\tPR Verifier\t2026-12-09T14:55:24Z\tbr-old'
# The between-the-instants run is the primary-arm discriminator: the
# policy API's 15:00:00Z cutoff keeps it, the recorded-default
# fallback (15:27:20Z) drops it. A dead primary arm fails here.
assert_contains "list-runs cutoff keeps policy-instant run (primary arm)" "$output" \
  $'112\tGreetings\t2026-12-09T15:10:00Z\tbr-mid'
assert_not_contains "list-runs cutoff primary arm is silent (no fallback line)" "$output" \
  "no active policy allows pull_request_target"
assert_contains "list-runs cutoff keeps post-policy run" "$output" \
  $'222\tCopilot PR Automation\t2026-12-09T16:00:00Z\tbr-new'

# --- 4c. a window holding ONLY pre-policy runs reads as clean (the
# re-filing bug's exact live shape: the 2026-12-10 patrol re-filed
# five settled bursts whose 26-hour lookback still held 15:01-15:14Z
# Dec 9 runs against policies created 15:27Z). ---
stub_allpre="$work_dir/stub_allpre"
make_policy_stub_gh "$stub_allpre" \
"# window_total 2
# page_runs 2
111	PR Verifier	2026-12-09T15:01:24Z	ops/dec9
112	PR Verifier	2026-12-09T15:14:28Z	scanner/fix
" "2026-12-09T15:27:20Z" "pull_request_target"
output=$(GH="$stub_allpre/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs all-pre-policy exit" 0 "$code"
assert_not_contains "list-runs all-pre-policy window reads clean" "$output" \
  $'111\t'
assert_not_contains "list-runs all-pre-policy no second run either" "$output" \
  $'112\t'

# --- 4d. a DISALLOWING policy sets no cutoff from the API (the event
# must be in the policy's allowed_events allow-list; a policy without
# it contributes nothing and the fallbacks carry the window). ---
stub_disallow="$work_dir/stub_disallow"
make_policy_stub_gh "$stub_disallow" \
"# window_total 1
# page_runs 1
111	PR Verifier	2026-12-09T15:01:24Z	br-old
" "2026-12-09T15:27:20Z" "issues"
output=$(GH="$stub_disallow/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=2026-12-09T15:27:20Z "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs disallowing-policy exit" 0 "$code"
assert_not_contains "list-runs disallowing policy falls back to POLICY_CUTOFF" "$output" \
  $'111\tPR Verifier'
assert_contains "list-runs disallowing policy fallback is loud" "$output" \
  "no active policy allows pull_request_target"

# --- 4e. an unreadable policies endpoint (the 403 shape the
# repository token gets live) falls back to POLICY_CUTOFF loudly, and
# the default cutoff drops settled history with no env set. ---
stub_403="$work_dir/stub_403"
make_stub_gh "$stub_403" \
"# window_total 1
# page_runs 1
111	PR Verifier	2026-12-09T15:01:24Z	br-old
" 0
output=$(GH="$stub_403/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 POLICY_CUTOFF=2026-12-09T15:27:20Z "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs 403-fallback exit" 0 "$code"
assert_not_contains "list-runs 403 fallback still drops settled history" "$output" \
  $'111\tPR Verifier'
assert_contains "list-runs 403 fallback is loud" "$output" \
  "policy lookup failed"
output=$(GH="$stub_403/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs default-cutoff exit" 0 "$code"
assert_not_contains "list-runs default cutoff drops settled history" "$output" \
  $'111\tPR Verifier'
assert_contains "list-runs default cutoff names the recorded instant" "$output" \
  "using the recorded activation instant 2026-12-09T15:27:20Z"

# --- 4f. a malformed POLICY_CUTOFF exits 1 instead of widening the
# window (the same refusal contract LOOKBACK_HOURS carries). ---
output=$(GH="$stub_403/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LOOKBACK_HOURS=20000 POLICY_CUTOFF="not-a-date" "$SCRIPT" list-runs 2>&1)
code=$?
assert_exit_code "list-runs malformed-cutoff exit" 1 "$code"
assert_contains "list-runs malformed-cutoff diagnostic" "$output" \
  "invalid POLICY_CUTOFF 'not-a-date'"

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
assert_contains "unknown mode names all modes" "$output" \
  'expected list-runs|patrol-body|clean-window-body|patrol-summary|canary-summary|patrol-liveness-count|liveness-migration-gap|stuck-queued-count|event-caller-failure-count|stuck-queued-cancel|stuck-queued-residue-count|stuck-inprogress-count|audit-tracker-closes|ensure-label|select-tracker'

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
# The action values are the workflow's real binding set (mcp #1818):
# clean-window-* on the pass arms, commented/filed on the burst arms
# - the kebab-case words the summary step's PATROL_ACTION expression
# writes, not the pre-validation snake_case corpus values.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 LOOKBACK_HOURS=26 PATROL_ACTION=clean-window-no-tracker \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary pass exit" 0 "$code"
assert_contains "patrol-summary pass line" "$output" \
  'PATROL_SUMMARY: {"status":"pass","run_count":"0","lookback_hours":26,"action":"clean-window-no-tracker"}'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=commented \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary burst exit" 0 "$code"
assert_contains "patrol-summary burst line" "$output" \
  'PATROL_SUMMARY: {"status":"burst","run_count":"83","lookback_hours":26,"action":"commented"}'

output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=filed \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary filed exit" 0 "$code"
assert_contains "patrol-summary filed line" "$output" \
  'PATROL_SUMMARY: {"status":"burst","run_count":"83","lookback_hours":26,"action":"filed"}'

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
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=commented \
  GITHUB_STEP_SUMMARY="$summary_file" \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary summary-file exit" 0 "$code"
assert_contains "patrol-summary stdout line" "$output" \
  'PATROL_SUMMARY: {"status":"burst","run_count":"83","lookback_hours":26,"action":"commented"}'
assert_contains "patrol-summary step-summary heading" "$(cat "$summary_file")" \
  '### Patrol summary'
assert_contains "patrol-summary step-summary table" "$(cat "$summary_file")" \
  '| burst | 83 | 26 | commented |'
assert_not_contains "patrol-summary step-summary not on stdout" "$output" \
  '### Patrol summary'
rm -f "$summary_file"

# --- 19b. patrol-summary refuses an out-of-vocabulary action before ---
# --- any emission (mcp #1818: a partial record is worse than none) ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 LOOKBACK_HOURS=26 PATROL_ACTION=total-garbage \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary garbage-action exit" 1 "$code"
assert_contains "patrol-summary garbage-action message" "$output" \
  "PATROL_ACTION must be one of"
assert_not_contains "patrol-summary garbage-action emits nothing" "$output" \
  'PATROL_SUMMARY:'

# The usage block's old snake_case value is exactly the drift the
# validation closes: clean_window names no binding the workflow ever
# wrote, so it must refuse like any other out-of-vocabulary word.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 LOOKBACK_HOURS=26 PATROL_ACTION=clean_window \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary snake_case-action exit" 1 "$code"
assert_contains "patrol-summary snake_case-action message" "$output" \
  "PATROL_ACTION must be one of"
assert_not_contains "patrol-summary snake_case-action emits nothing" "$output" \
  'PATROL_SUMMARY:'

# --- 19c. patrol-summary refuses an incoherent status/action pair ---
# --- (the #1595 shape: a pass window cannot have filed anything) ---
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=pass RUN_COUNT=0 LOOKBACK_HOURS=26 PATROL_ACTION=filed \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary pass-filed exit" 1 "$code"
assert_contains "patrol-summary pass-filed message" "$output" \
  'a pass PATROL_STATUS requires a clean-window PATROL_ACTION'
assert_not_contains "patrol-summary pass-filed emits nothing" "$output" \
  'PATROL_SUMMARY:'

# A burst window cannot read as the clean-window no-op either.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=clean-window-all-clear \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary burst-cleanwindow exit" 1 "$code"
assert_contains "patrol-summary burst-cleanwindow message" "$output" \
  'a burst PATROL_STATUS requires a filing PATROL_ACTION'

# A dead query cannot have done anything about a window it never read.
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=query_error RUN_COUNT=unknown LOOKBACK_HOURS=26 PATROL_ACTION=filed \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary queryerror-filed exit" 1 "$code"
assert_contains "patrol-summary queryerror-filed message" "$output" \
  'a query_error PATROL_STATUS requires PATROL_ACTION skipped or unknown'

# The by-hand command's comment word stays accepted on burst (the
# documented manual backstop predates the kebab-case set).
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_STATUS=burst RUN_COUNT=83 LOOKBACK_HOURS=26 PATROL_ACTION=comment \
  "$SCRIPT" patrol-summary 2>&1)
code=$?
assert_exit_code "patrol-summary handrun-comment exit" 0 "$code"
assert_contains "patrol-summary handrun-comment line" "$output" \
  'PATROL_SUMMARY: {"status":"burst","run_count":"83","lookback_hours":26,"action":"comment"}'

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


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (burst part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (burst part)"
