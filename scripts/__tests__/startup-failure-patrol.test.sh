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
#     4b. (the #25668 port) the burst cutoff drops runs created before
#         the repository Actions policy allowing pull_request_target
#         existed (earliest active enabling created_at from the
#         policies API), keeping post-policy runs - the 2026-12-10
#         re-filing was pre-policy history counted as current failure.
#         The scenario's stub policy instant is distinct from the
#         recorded default and a run sits between the two, so the
#         assertion discriminates a LIVE primary arm from a fallback
#         that merely agrees with it (the console-marketplace #1285
#         review finding, named for this sibling), and the stub
#         evaluates the --jq argument so a projection that does not
#         compile fails the stub instead of passing raw JSON through;
#     4c. (the #25668 port) a window holding ONLY pre-policy runs
#         reads as a clean window (empty stdout, exit 0) - the exact
#         live shape of the five-repo re-filing;
#     4d. (the #25668 port) a policy that does not allow the event
#         sets no cutoff from the API and the fallback is loud;
#     4e. (the #25668 port) an unreadable policies endpoint (the 403
#         shape the repository token gets live) falls back loudly to
#         POLICY_CUTOFF, and the recorded default cutoff drops settled
#         history with no env set;
#     4f. (the #25668 port) a malformed POLICY_CUTOFF exits 1 instead
#         of widening the window (the LOOKBACK_HOURS refusal contract);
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
#   port; #1533 widened it to the #4131 per-close-event contract):
#    21. a closed tracker with no clean-window all-clear on its
#        timeline is reported as a VIOLATION (the collateral-close
#        shape - keyword, sweep, or silent) and still exits 0
#        (recorded fact, not a gate regression);
#    22. the listing queries carry state=closed and state=open, per_page
#        and page, with the server-side projection; the comments and
#        events queries are keyed on the tracker number the listing
#        returned;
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
#        the clean-window-body mode renders (cross-mode pin);
#    32. (#1533) a reopened tracker - open-state listing, its closes in
#        the events history - gets one verdict per close event, and the
#        summary record counts trackers and closes separately (the
#        closed-only walk reported zero verdicts over exactly this
#        live shape);
#    33. (#1533) a tracker that appears in both listing walks (a close
#        landing between the reads) is judged once;
#    34. (#1533) an open tracker with no close events yields no
#        verdicts (the reopen is the remediation, not the violation);
#    35. (#1533) a close-event history still full at the events page
#        cap exits 1 unjudged - a missed close event is a missed
#        verdict;
#    36. (#1533) an events history that pages (full page 1, short page
#        2) is walked to its end and judged on every close it carries.
#   patrol-liveness-count (#1536, the patrol's own liveness half):
#    37. the query targets the PATROL WORKFLOW'S OWN runs endpoint
#        (actions/workflows/startup-failure-patrol.yml/runs, never the
#        repository-wide runs endpoint list-runs uses - counting the
#        wrong endpoint would report a healthy repo while the patrol is
#        dead), with the server-side created=<since>..* window, the
#        open-ended ..* form, and per_page=1;
#    38. prints one `run_count=<N>` line whose N is the API's
#        server-computed total_count (a window holding more runs than any
#        client page still counts exactly);
#    39. a failed gh query exits 1 with a diagnostic naming the repo and
#        the workflow, and prints NO count line - a dead query must never
#        read as a clean window;
#    40. an unparsable (non-numeric) total_count exits 1 with no count
#        line - a corrupt or stub-drifted response must not print as a
#        count;
#    41. a zero count still exits 0 and prints run_count=0 (the alarm
#        branch belongs to the caller);
#    42. a non-numeric LIVENESS_WINDOW_HOURS exits 1 with the same
#        refusal shape LOOKBACK_HOURS carries (a broken window
#        computation must not read as a clean window);
#    43. missing REPOSITORY exits 1 with the required-env-var message;
#    44. LIVENESS_WINDOW_HOURS overrides the default window in the query
#        (the caller can widen or narrow the window without editing the
#        script);
#    45. (the #1538 review) a gh that succeeds while WARNING on stderr
#        keeps the single-line stdout contract: the count line stays
#        exactly one line and the warning passes through to stderr -
#        a capture that merged the streams read the multi-line value
#        as an unparsable total and reded the canary for a healthy
#        patrol (the landed sibling mode's documented false-alarm
#        shape, homebrew-tap patrol-canary-run-count);
#    46. (the #1538 review) a failed query's diagnostic carries gh's
#        own stderr error text, so the failure message names the cause
#        and not only the endpoint (stderr is captured to a scratch
#        file, never into the count variable).
#   stuck-queued-count (#1551, the run-that-never-starts class):
#    47. the query targets the repository-wide runs endpoint with the
#        status=queued filter and the server-side closed created
#        window (created=*..<before>, the form that excludes young
#        legitimately-queued runs server-side rather than by a
#        client-side filter that could drift from the query), with
#        per_page=1;
#    48. prints one `run_count=<N>` line whose N is the API's
#        server-computed total_count;
#    49. a non-zero count still exits 0 (the alarm branch belongs to
#        the caller);
#    50. a zero count exits 0 and prints run_count=0 (a clean queue);
#    51. a failed gh query exits 1 with a diagnostic naming the repo
#        and the window, and prints NO count line - a dead query must
#        never read as a clean queue;
#    52. an unparsable (non-numeric) total_count exits 1 with no count
#        line;
#    53. a non-numeric STUCK_THRESHOLD_HOURS exits 1 with the same
#        refusal shape LOOKBACK_HOURS carries;
#    54. missing REPOSITORY exits 1 with the required-env-var message;
#    55. STUCK_THRESHOLD_HOURS overrides the default threshold in the
#        query (the caller can widen or narrow the window without
#        editing the script);
#    56. a gh that succeeds while warning on stderr keeps the
#        single-line stdout contract (the #1538 review shape, applied
#        to this mode's capture).
#   canary-summary (#1572, the homebrew-tap #978 / console-kb #4183
#   class, this repository's instance - the canary's own outcome
#   record; both halves landed, the mode here and the
#   `Write canary outcome record` step in alert-canary.yml, held to
#   each other by canary-summary-wiring-doc-drift.test.sh):
#    57. an all-clean measured window emits the single CANARY_SUMMARY
#        line with the stable key order (patrol_liveness,
#        audit_liveness, label_liveness, stuck_status,
#        stuck_run_count, notify_status,
#        notify_run_count, action) and exit 0;
#    58. an unbound leg defaults to the literal "unknown" - never
#        "success"/"clean"/"pass"/"0" - so an absent measurement
#        cannot read as a measured-clean window (the absent-measurement
#        polarity the tap #978 and kb #4183 script halves landed);
#    59. a detected window (a failed patrol-liveness step, a failed
#        audit-liveness step - #1575's record half, bound verbatim
#        from its step outcome - a failed label-liveness step
#        (#1624's record half, the same verbatim shape) - a stuck
#        run, a failing or overdue notify job) is the canary DETECTING
#        its class, not a record error: the record carries it, the
#        mode exits 0, the alarm belongs to the step that filed it -
#        the same polarity patrol-summary's "burst" status carries;
#    60. a dead query on any leg (the literal "query_error") emits the
#        record first, then exits 1 - the workflow's summary step runs
#        if: always() and is the step that can wash a red out;
#    61. an out-of-vocabulary bound value exits 1 BEFORE any emission
#        (a partial record is worse than none - it reads as a run that
#        happened), for each leg's vocabulary (the audit and label
#        legs' vocabulary is the step-outcome set without query_error -
#        their steps write no status output to derive one from);
#    62. the status/count cross-checks reject a broken binding pair
#        before emission: clean requires 0, stuck requires a positive
#        integer, query_error requires the literal "unknown", pass
#        requires an integer;
#    63. the $GITHUB_STEP_SUMMARY table is appended when the variable
#        is set (one header row, one value row, every leg present) and
#        not touched when it is unset;
#    64. missing REPOSITORY exits 1 with the required-env-var message;
#    65. no other mode's stdout gains a CANARY_SUMMARY line (the
#        patrol-summary mode's own record stays the only summary line
#        it prints - a stray canary line in a captured command
#        substitution would corrupt the workflow's capture);
#    66. the unknown-mode error message lists canary-summary.
#   stuck-queued-residue-count stdout capture (issue #1618, the live
#   wiring defect of the #1614 switch):
#    67. on a window with resolved-residue classification lines, the
#        canary's anchored `sed -n 's/^run_count=//p'` line read over
#        the mode's real multi-line stdout yields exactly the integer
#        the `[ -eq 0 ]` test needs (the pre-#1618 whole-stdout
#        prefix strip held `resolved=<id> already_refused` + newline
#        + `run_count=0` in COUNT_AFTER and died with `integer
#        expected`, redding the canary on the refused cohort the
#        mode exists to stop redding on - canary run 49240910463);
#    68. the run_count line stays the LAST stdout line, so
#        line-oriented captures keep working.
#   event-caller-failure-count (#1712, widened to the seven-member
#   class by #1715, the console-kb #4311 / console #26039 sibling
#   class, this repository's instance):
#    56b. the query targets the repository-wide runs endpoint with
#         status=startup_failure, a server-side created=<since>..<until>
#         window CLOSED AT BOTH ENDS (an open-ended ..* page serves the
#         repository's newest matching runs and counts zero watched
#         names on an old window - the exact false clean the mode
#         exists to prevent), per_page=100, and the watch table's name
#         filter riding the --jq projection as a JSON array (never a
#         ?workflow_id= per-file fan-out);
#    56c. a non-zero count is the detected state, not a failure: exit
#         0 (the alarm branch belongs to the caller);
#    56d. a zero count is a clean window: exit 0, run_count=0,
#         status=clean;
#    56e. a failed query exits 1 with a diagnostic naming the repo,
#         and prints NO count line;
#    56f. an unparsable page (no page_runs marker) exits 1 rather
#         than silently truncating the window;
#    56g/56g2. a non-numeric EVENT_CALLER_WINDOW_HOURS or
#         EVENT_CALLER_MAX_PAGES exits 1 with the LOOKBACK_HOURS
#         refusal shape;
#    56h. missing REPOSITORY exits 1 with the required-env-var
#         message;
#    56i. the EVENT_CALLER_WINDOW_HOURS override moves the created=
#         window;
#    56j. pagination: a full page followed by a partial page sums
#         both pages' watched-name counts, and page=2 is requested;
#    56k. a window the page cap cannot cover (the API's total_count
#         above the fetched total) is exit 1 naming both numbers
#         (#1515);
#    56l. a capped window with no total_count is exit 1 unverified;
#    56m. no other mode's stdout gains a status= line;
#   canary-summary event-caller legs (#1712, the #1595 shape one
#   window over):
#    62e. a measured detected pair with its filing action rides the
#         record at info level, exit 0 (the alarm belongs to the step
#         that filed it);
#    62f. a dead event-caller query (query_error) emits the record
#         first, then exits 1;
#    62g. an out-of-vocabulary status or action exits 1 before any
#         emission;
#    62h. the status/count and status/action cross-checks reject
#         broken pairs (clean requires 0 and none; detected requires
#         a positive integer and a filing action; query_error and
#         unknown require the literal unknown pair).
#   error contract:
#    12. unknown or missing mode exits 1 with the expected message
#        (the message names every mode).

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
# The policies endpoint answers the 403 shape the repository token
# gets live (list-runs resolves its burst cutoff there first and falls
# back loudly); serving the run TSV for it would make the helper parse
# run rows as policies.
for arg in "\$@"; do
  case "\$arg" in
    repos/*/actions/policies*)
      echo "gh: Resource not accessible by integration (HTTP 403)" >&2
      exit 1 ;;
  esac
done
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
# The policies endpoint answers the 403 shape the repository token
# gets live and does NOT consume a numbered page slot (list-runs
# resolves its burst cutoff there first; the walk's page numbering
# must stay keyed on run-page requests only).
for arg in "\$@"; do
  case "\$arg" in
    repos/*/actions/policies*)
      echo "gh: Resource not accessible by integration (HTTP 403)" >&2
      exit 1 ;;
  esac
done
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
make_policy_stub_gh() {
  local dir="$1" runs_tsv="$2" policy_created="$3" allow_event="$4"
  mkdir -p "$dir"
  cat > "$dir/gh" <<STUB
#!/bin/bash
url=""
jqexpr=""
prev=""
for a in "\$@"; do
  case "\$a" in
    repos/*) url="\$a" ;;
  esac
  if [ "\$prev" = "--jq" ]; then jqexpr="\$a"; fi
  prev="\$a"
done
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
run_jq() {
  # run_jq <json> - apply the captured --jq expression to <json> the
  # way real gh does (jq -r over the response body). A compile error
  # is the stub's failure, not a silent passthrough: the patrol
  # parses the projection's TSV fields, so raw JSON on stdout would
  # corrupt the parse (the gap the #1285 review found in the first
  # cut: a jq projection that did not compile, its error swallowed
  # by 2>/dev/null || true in the script, kept the whole suite green
  # because the stub printed raw JSON and the fallback arms carried
  # every assertion - a jq regression could not turn the suite red).
  if [ -z "\$jqexpr" ]; then
    printf '%s' "\$1"
    return 0
  fi
  if ! printf '%s' "\$1" | jq -r "\$jqexpr"; then
    echo "stub gh: --jq expression failed to compile: \$jqexpr" >&2
    exit 98
  fi
}
case "\$url" in
  repos/kubestellar/kubestellar-mcp/actions/policies)
    run_jq '{"total_count":1,"policies":[{"id":28096,"created_at":"$policy_created","enforcement":"active"}]}'
    exit 0 ;;
  repos/kubestellar/kubestellar-mcp/actions/policies/28096)
    run_jq '{"id":28096,"created_at":"$policy_created","enforcement":"active","rules":[{"type":"restrict_action_events","parameters":{"allowed_events":["issues","$allow_event","workflow_dispatch"]}}]}'
    exit 0 ;;
  *"actions/runs"*)
    printf '%s' "$runs_tsv"
    exit 0 ;;
esac
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
  chmod +x "$dir/gh"
}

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
  'expected list-runs|patrol-body|clean-window-body|patrol-summary|canary-summary|patrol-liveness-count|liveness-migration-gap|stuck-queued-count|event-caller-failure-count|stuck-queued-cancel|stuck-queued-residue-count|audit-tracker-closes|ensure-label|select-tracker'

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
# make_stub_gh_audit <dir> <closed_listing_json> <comments_json> [exit_code]
#                  [open_listing_json] [events_json]
# Writes a fake gh that answers ONLY `gh api` invocations (argv recorded
# per call: the closed listing first, the open listing second, then one
# comments and one events call per tracker), so the audit's four query
# shapes and their projections are pinnable. The listing fixtures are
# the POST-projection page (the map({number, title, closed_at, state})
# result gh applies itself); the comments fixture is the same for
# map({body, created_at}); the events fixture is the same for
# map({event, created_at}). The open listing and the events history
# default to empty (a repository with no reopened tracker and
# finally-closed trackers whose close events are read from the history
# the caller supplies).
make_stub_gh_audit() {
  local dir="$1" listing="$2" comments="$3" exit_code="${4:-0}" open_listing="${5:-[]}" events="${6:-[]}"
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
# the path shape is matched against \$2, never \$3. state=open is
# matched before state=closed because the closed URL carries no other
# state token but the open one must not fall through to it.
case "\$2" in
  *"state=open"*)
    printf '%s' '$open_listing'
    ;;
  *"state=closed"*)
    printf '%s' '$listing'
    ;;
  *"/events"*)
    printf '%s' '$events'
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
# not a gate regression). The tracker's TWO close events both carry
# verdicts (#1533): the collateral close at 17:47:59Z and the final
# close at 20:21:02Z - the finally-closed listing read judged only the
# final one.
audit_dir="$work_dir/audit_violation"
make_stub_gh_audit "$audit_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-07T17:29:55Z"}]' \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-07T17:47:59Z"},{"event":"reopened","created_at":"2026-12-07T17:48:00Z"},{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
output=$(GH="$audit_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit violation exit" 0 "$code"
assert_contains "audit violation verdict" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T20:21:02Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit violation per-close verdict" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T17:47:59Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit violation summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"closes":2,"violations":2}'

# The listing query shape: closed state, page size and page number.
audit_argv="$(cat "$audit_dir/gh.argv.1")"
assert_contains "audit listing argv" "$audit_argv" \
  'repos/kubestellar/kubestellar-mcp/issues?state=closed&per_page=100&page=1'
assert_contains "audit listing projection" "$audit_argv" \
  'map({number, title, closed_at, state})'

# The open-listing query shape (#1533): a collateral-closed tracker a
# lane reopens returns to state=open and vanishes from the closed walk,
# so a second listing is walked beside the first, same page contract.
audit_argv_open="$(cat "$audit_dir/gh.argv.2")"
assert_contains "audit open-listing argv" "$audit_argv_open" \
  'repos/kubestellar/kubestellar-mcp/issues?state=open&per_page=100&page=1'
assert_contains "audit open-listing projection" "$audit_argv_open" \
  'map({number, title, closed_at, state})'

# The comments query shape, keyed on the tracker number from the listing.
audit_argv2="$(cat "$audit_dir/gh.argv.3")"
assert_contains "audit comments argv" "$audit_argv2" \
  'repos/kubestellar/kubestellar-mcp/issues/1472/comments?per_page=100'
assert_contains "audit comments projection" "$audit_argv2" \
  'map({body, created_at})'

# The close-event history query shape (#1533): the events endpoint is
# the only read that carries a tracker's PAST closes, projected to the
# two fields the per-close classification reads.
audit_argv3="$(cat "$audit_dir/gh.argv.4")"
assert_contains "audit events argv" "$audit_argv3" \
  'repos/kubestellar/kubestellar-mcp/issues/1472/events?per_page=100&page=1'
assert_contains "audit events projection" "$audit_argv3" \
  'map({event, created_at})'

# A closed tracker whose timeline carries the clean-window all-clear
# (the heading the clean-window-body mode renders) is OK. The body is a
# single-quoted string with literal backslash-n escapes, not embedded
# newlines: the fixtures below interpolate it inside a JSON string, and
# raw control characters make that JSON unparsable by jq. The tracker
# carries two closes in its history, both judged OK by the shared
# timeline evidence.
audit_ok_dir="$work_dir/audit_ok"
ALL_CLEAR_BODY='## Clean window: pull_request_target startup_failure burst\n\nThe scheduled Actions-API patrol found **zero** `pull_request_target` workflow runs.'
make_stub_gh_audit "$audit_ok_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-06T09:00:00Z","state":"closed"}]' \
  "[{\"body\":\"$ALL_CLEAR_BODY\",\"created_at\":\"2026-12-06T08:00:00Z\"}]" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-06T07:00:00Z"},{"event":"reopened","created_at":"2026-12-06T07:30:00Z"},{"event":"closed","created_at":"2026-12-06T09:00:00Z"}]'
output=$(GH="$audit_ok_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit ok exit" 0 "$code"
assert_contains "audit ok verdict" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T09:00:00Z: OK - clean-window all-clear present on the timeline'
assert_contains "audit ok earlier-close verdict" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T07:00:00Z: OK - clean-window all-clear present on the timeline'
assert_contains "audit ok summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":1,"closes":2,"violations":0}'

# Prose describing the close condition does not count as the all-clear
# (every collateral close's reopen comment described it); only the
# heading the clean-window-body mode renders does.
audit_prose_dir="$work_dir/audit_prose"
make_stub_gh_audit "$audit_prose_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"The close condition: the burst clears AND a patrol window reports a clean pass. Both must hold before closing.","created_at":"2026-12-07T17:29:55Z"}]' \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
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
  "[{\"body\":\"\n  $ALL_CLEAR_BODY\",\"created_at\":\"2026-12-06T08:00:00Z\"}]" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-06T09:00:00Z"}]'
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
  'burst-tracker close audit: no Workflow failure: pull_request_target startup_failure burst issues found'
assert_contains "audit skip summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":0,"closes":0,"violations":0}'
assert_not_contains "audit skips other titles" "$output" '#1405'

# A failed listing query exits 1 so a dead query can never read as a
# clean audit. The diagnostic names the state whose walk died (the
# closed walk runs first), so a dead open-listing read is
# distinguishable from a dead closed-listing one.
audit_dead_dir="$work_dir/audit_dead"
make_stub_gh_audit "$audit_dead_dir" '[]' '[]' 1
output=$(GH="$audit_dead_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit dead-query exit" 1 "$code"
assert_contains "audit dead-query diagnostic" "$output" \
  'audit-tracker-closes: gh api failed for repo=kubestellar/kubestellar-mcp state=closed page=1'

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
  "$audit_fullpage_comments" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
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
  "$audit_99_comments" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-08T09:00:00Z"}]'
output=$(GH="$audit_99_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit 99-comment boundary exit" 0 "$code"
assert_contains "audit 99-comment boundary audits" "$output" \
  '#1463 closed 2026-12-08T09:00:00Z: OK'

# A partial (short) listing page ends the walk after one page. A
# state=closed tracker with NO close events in its history falls back
# to the listing's closed_at (#1533), so the finally-closed verdicts
# cannot silently disappear when the events endpoint lags or pages
# oddly.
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
  '| pass | 1 | 2 | 0 |'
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

# --- 32. the reopened tracker (#1533, the console-kb #4131 contract):
# a collateral-closed tracker a lane reopens returns to state=open,
# vanishes from the closed-only listing, and takes its past closes with
# it. The audit walks the open listing beside the closed one and reads
# the tracker's close-event history, so all four of #1502's closes
# carry verdicts and the summary counts trackers and closes
# separately. Without this walk the mode reported zero verdicts over
# exactly the live incident shape (measured 2026-12-10: the Dec-9
# patrol run's audit step read 2 trackers / 2 closes while the API
# held 14 close events across 3 trackers, 4 of them on the then-open
# #1502). The stub serves the same events history to both trackers
# (the make_stub_gh_audit shape), so each carries the four closes.
audit_reopened_dir="$work_dir/audit_reopened"
make_stub_gh_audit "$audit_reopened_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-08T11:35:29Z"}]' \
  0 \
  '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]' \
  '[{"event":"closed","created_at":"2026-12-08T10:30:17Z"},{"event":"reopened","created_at":"2026-12-08T11:34:44Z"},{"event":"closed","created_at":"2026-12-08T11:43:45Z"},{"event":"reopened","created_at":"2026-12-08T11:45:15Z"},{"event":"closed","created_at":"2026-12-08T11:55:20Z"},{"event":"reopened","created_at":"2026-12-09T03:15:26Z"},{"event":"closed","created_at":"2026-12-09T03:16:16Z"},{"event":"reopened","created_at":"2026-12-09T03:18:06Z"}]'
output=$(GH="$audit_reopened_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit reopened-tracker exit" 0 "$code"
assert_contains "audit reopened tracker first close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T10:30:17Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened tracker second close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T11:43:45Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened tracker third close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T11:55:20Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened tracker fourth close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-09T03:16:16Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened summary counts trackers and closes" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":2,"closes":8,"violations":8}'

# The dedup between the two listing walks (#1533): a tracker that
# appears in BOTH the closed and the open listing (a close landing
# between the two reads, or a listing race) is judged once, on its
# closed-listing appearance - the closed_at fallback keys the verdict
# and the events history supplies the close list either way.
audit_dup_dir="$work_dir/audit_dup"
make_stub_gh_audit "$audit_dup_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-07T17:29:55Z"}]' \
  0 \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]' \
  '[{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
output=$(GH="$audit_dup_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit dedup exit" 0 "$code"
dup_verdicts="$(printf '%s' "$output" | grep -c '#1472 closed' || true)"
if [ "$dup_verdicts" -eq 1 ]; then
  pass "audit dedups a tracker that appears in both listings"
else
  fail "audit dedups a tracker that appears in both listings" \
    "expected exactly 1 verdict line for #1472, found $dup_verdicts (a close landing between the two listing reads must judge the tracker once)"
fi
assert_contains "audit dedup summary" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"closes":1,"violations":1}'

# An open tracker with NO close events in its history has nothing to
# judge (#1533): the reopen is the remediation, not the violation, and
# a never-closed tracker is compliant by being open.
audit_open_clean_dir="$work_dir/audit_open_clean"
make_stub_gh_audit "$audit_open_clean_dir" \
  '[]' \
  '[{"body":"Triage comment.","created_at":"2026-12-08T11:35:29Z"}]' \
  0 \
  '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]' \
  '[]'
output=$(GH="$audit_open_clean_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit open-never-closed exit" 0 "$code"
assert_not_contains "audit open-never-closed yields no verdict" "$output" \
  '#1502 closed'
assert_contains "audit open-never-closed summary" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":1,"closes":0,"violations":0}'

# A close-event history still full at the events page cap is refused
# (#1533): a missed close event is a missed verdict, so a
# possibly-truncated history is never judged - the same polarity the
# listing walk's cap carries. The events walk must actually request
# page 2 before refusing (a single full page at the cap is the walk's
# end only when the NEXT page comes back short).
audit_events_cap_dir="$work_dir/audit_events_cap"
mkdir -p "$audit_events_cap_dir"
cat > "$audit_events_cap_dir/gh" <<'STUB'
#!/bin/bash
case "$2" in
  *"state=open"*)
    printf '%s' '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]'
    ;;
  *"state=closed"*)
    printf '%s' '[]'
    ;;
  *"/comments"*)
    printf '%s' '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-08T11:35:29Z"}]'
    ;;
  *"/events"*)
    # Every page comes back exactly full: the walk refuses at the cap
    # rather than judging a read it cannot see the end of.
    jq -cn '[range(0;100) | {event: "labeled", created_at: "2026-12-08T10:00:00Z"}]'
    ;;
  *)
    echo "unexpected api path: $*" >&2
    exit 98
    ;;
esac
exit 0
STUB
chmod +x "$audit_events_cap_dir/gh"
output=$(GH="$audit_events_cap_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit events-cap refusal exit" 1 "$code"
assert_contains "audit events-cap diagnostic names the tracker" "$output" \
  'close-event history for #1502 still full at page 20'
assert_contains "audit events-cap diagnostic names the miss" "$output" \
  'a missed close event is a missed verdict'
assert_not_contains "audit events-cap not judged" "$output" \
  '#1502 closed'

# A close-event history that pages (page 1 full, page 2 short) is
# walked to its end and judged on every close it carries: the events
# walk stops on a short page, exactly like the listing walk.
audit_events_paged_dir="$work_dir/audit_events_paged"
mkdir -p "$audit_events_paged_dir"
cat > "$audit_events_paged_dir/gh" <<'STUB'
#!/bin/bash
case "$2" in
  *"state=open"*)
    printf '%s' '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]'
    ;;
  *"state=closed"*)
    printf '%s' '[]'
    ;;
  *"/comments"*)
    printf '%s' '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-08T11:35:29Z"}]'
    ;;
  *"/events"*)
    # The page number is the URL's last query parameter, so the
    # patterns anchor on the suffix (a bare *page=1* would also match
    # page=10..19).
    case "$2" in
      *"page=1")
        jq -cn '[range(0;99) | {event: "labeled", created_at: "2026-12-08T10:00:00Z"}] + [{event: "closed", created_at: "2026-12-08T10:30:17Z"}]'
        ;;
      *"page=2")
        jq -cn '[{event: "reopened", created_at: "2026-12-08T11:34:44Z"},{event: "closed", created_at: "2026-12-08T11:43:45Z"}]'
        ;;
      *)
        echo "unexpected events page: $*" >&2
        exit 97
        ;;
    esac
    ;;
  *)
    echo "unexpected api path: $*" >&2
    exit 98
    ;;
esac
exit 0
STUB
chmod +x "$audit_events_paged_dir/gh"
output=$(GH="$audit_events_paged_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit events-paged exit" 0 "$code"
assert_contains "audit events-paged page-1 close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T10:30:17Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit events-paged page-2 close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T11:43:45Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit events-paged summary" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"closes":2,"violations":2}'

# --- 37-44. patrol-liveness-count (#1536: the patrol's own liveness) ---
# The stub serves the raw total_count the --jq projection extracts; a
# window holding more runs than any client page (per_page=1) still
# counts exactly because the number is the API's server-computed total.
stub_liveness="$work_dir/stub_liveness"
make_stub_gh "$stub_liveness" "3" 0
output=$(GH="$stub_liveness/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness base exit" 0 "$code"
assert_contains "liveness prints the run_count line" "$output" "run_count=3"
argv="$(cat "$stub_liveness/gh.argv")"
assert_contains "liveness argv targets the patrol workflow's own runs endpoint" "$argv" \
  "repos/kubestellar/kubestellar-mcp/actions/workflows/startup-failure-patrol.yml/runs"
assert_not_contains "liveness argv never the repository-wide runs endpoint" "$argv" \
  "actions/runs?"
assert_contains "liveness argv server-side created window" "$argv" "created="
assert_contains "liveness argv open-ended window" "$argv" "..*"
assert_contains "liveness argv page size" "$argv" "per_page=1"
liveness_line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$liveness_line_count" -eq 1 ]; then
  pass "liveness single-line contract"
else
  fail "liveness single-line contract" "expected exactly one output line, got $liveness_line_count:
--- output ---
$output
--------------"
fi

# The window override reaches the query (the default is 24h).
stub_liveness_win="$work_dir/stub_liveness_win"
make_stub_gh "$stub_liveness_win" "0" 0
output=$(GH="$stub_liveness_win/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WINDOW_HOURS=48 "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness window-override exit" 0 "$code"
assert_contains "liveness window override reaches the query" "$(cat "$stub_liveness_win/gh.argv")" "created="
# A date 48h ago is strictly earlier than one 24h ago, so the two argv
# windows must differ: the override is live, not ignored.
argv_default="$(cat "$stub_liveness/gh.argv")"
argv_overridden="$(cat "$stub_liveness_win/gh.argv")"
win_default="$(printf '%s' "$argv_default" | sed -n 's/.*created=\([^..]*\)\.\..*/\1/p')"
win_overridden="$(printf '%s' "$argv_overridden" | sed -n 's/.*created=\([^..]*\)\.\..*/\1/p')"
if [ -n "$win_default" ] && [ -n "$win_overridden" ] && [ "$win_default" != "$win_overridden" ]; then
  pass "liveness window override changes the window"
else
  fail "liveness window override changes the window" \
    "LIVENESS_WINDOW_HOURS=48 must move the created= window (default 24h); read default=$win_default overridden=$win_overridden"
fi

# A zero count is the detected state, not a failure: exit 0, run_count=0
# (the alarm branch belongs to the caller).
output=$(GH="$stub_liveness_win/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness zero-run exit" 0 "$code"
assert_contains "liveness zero-run count line" "$output" "run_count=0"

# A failed query is fatal and prints NO count line.
stub_liveness_dead="$work_dir/stub_liveness_dead"
make_stub_gh "$stub_liveness_dead" "gh: authentication failed" 1
output=$(GH="$stub_liveness_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness failed-query exit" 1 "$code"
assert_contains "liveness failed-query diagnostic names the repo" "$output" \
  "repo=kubestellar/kubestellar-mcp"
assert_contains "liveness failed-query diagnostic names the workflow" "$output" \
  "workflow=startup-failure-patrol.yml"
assert_not_contains "liveness failed-query prints no count line" "$output" "run_count="

# An unparsable total_count must not print as a count.
stub_liveness_badjson="$work_dir/stub_liveness_badjson"
make_stub_gh "$stub_liveness_badjson" "null" 0
output=$(GH="$stub_liveness_badjson/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness unparsable-total exit" 1 "$code"
assert_contains "liveness unparsable-total diagnostic" "$output" "unparsable total_count"
assert_not_contains "liveness unparsable-total prints no count line" "$output" "run_count="

# A non-numeric window fails loudly (the LOOKBACK_HOURS refusal shape).
output=$(GH="$stub_liveness/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WINDOW_HOURS="twenty-four" "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness non-numeric-window exit" 1 "$code"
assert_contains "liveness non-numeric-window message" "$output" \
  "LIVENESS_WINDOW_HOURS must be a positive integer"
assert_not_contains "liveness non-numeric-window prints no count line" "$output" "run_count="

# Missing REPOSITORY is the required-env-var refusal.
output=$(GH="$stub_liveness/gh" "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness missing-env exit" 1 "$code"
assert_contains "liveness missing-env message" "$output" \
  "missing required env var REPOSITORY"

# --- 45. a gh that succeeds while warning on stderr keeps the
# single-line stdout contract (#1538 review finding): gh can exit 0
# and still write to stderr (rate-limit notices, deprecation
# warnings), and the landed sibling mode (homebrew-tap's
# patrol-canary-run-count) documents exactly this capture merging a
# healthy patrol's count into a multi-line value that the numeric
# guard read as unparsable - reding the canary for a patrol that is
# alive. The stub prints a warning to stderr and the count to stdout,
# both on a successful exit, which no earlier stub in this block
# exercises (every current stub is silent on stderr).
stub_liveness_warn="$work_dir/stub_liveness_warn"
mkdir -p "$stub_liveness_warn"
cat > "$stub_liveness_warn/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_liveness_warn/gh.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
echo "gh: warning: rate limit approaching" >&2
printf '%s' "3"
exit 0
STUB
chmod +x "$stub_liveness_warn/gh"
output=$(GH="$stub_liveness_warn/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness warn-on-stderr exit" 0 "$code"
assert_contains "liveness warn-on-stderr count line" "$output" "run_count=3"
assert_contains "liveness warn-on-stderr warning passes through" "$output" \
  "gh: warning: rate limit approaching"
assert_not_contains "liveness warn-on-stderr no unparsable diagnostic" "$output" \
  "unparsable total_count"
warn_line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$warn_line_count" -eq 2 ]; then
  pass "liveness warn-on-stderr stdout stays one line plus the warning"
else
  fail "liveness warn-on-stderr stdout stays one line plus the warning" \
    "expected exactly two output lines (the count line and the passed-through warning), got $warn_line_count:
--- output ---
$output
--------------"
fi
# The warning must never reach the COUNT the caller strips: capture
# stdout alone (no 2>&1) and assert it is exactly the one count line,
# the contract the canary's COUNT=${COUNT#run_count=} strip and
# [ "$COUNT" -gt 0 ] guard consume.
stdout_only=$(GH="$stub_liveness_warn/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>/dev/null)
code=$?
assert_exit_code "liveness warn-on-stderr stdout-only exit" 0 "$code"
if [ "$stdout_only" = "run_count=3" ]; then
  pass "liveness warn-on-stderr stdout is exactly the count line"
else
  fail "liveness warn-on-stderr stdout is exactly the count line" \
    "expected 'run_count=3' on stdout alone, got '$stdout_only'"
fi

# --- 46. a failed query's diagnostic carries gh's own error text
# (#1538 review finding): stderr is captured to a scratch file, so the
# failure message shows the cause (gh's error), not the count variable
# interleaved with it. The stub exits 1 with the error on stderr only.
stub_liveness_deadtext="$work_dir/stub_liveness_deadtext"
mkdir -p "$stub_liveness_deadtext"
cat > "$stub_liveness_deadtext/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_liveness_deadtext/gh.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
echo "gh: HTTP 502 bad gateway from the Actions API" >&2
exit 1
STUB
chmod +x "$stub_liveness_deadtext/gh"
output=$(GH="$stub_liveness_deadtext/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness failed-query error-text exit" 1 "$code"
assert_contains "liveness failed-query diagnostic names gh's own error" "$output" \
  "gh: HTTP 502 bad gateway from the Actions API"
assert_contains "liveness failed-query diagnostic names the repo" "$output" \
  "repo=kubestellar/kubestellar-mcp"
assert_not_contains "liveness failed-query prints no count line" "$output" "run_count="

# --- 46b-46e. LIVENESS_WORKFLOW (#1575: the counted workflow is the
# env var, default the patrol's own file). The dependency-audit gate
# needs the same never-runs watch #1536 gave the patrol, and the mode
# generalizes instead of growing a second copy: the override must
# reach the query (so a caller binding the audit's file counts the
# audit's runs, not the patrol's), the default must stay byte-stable
# (the canary's existing Check startup-failure patrol ran in last 24h
# step and the base-exit assertions above read it), a value that is
# not a bare .yml file name must fail loudly BEFORE any query (a
# typo'd override would otherwise 404 into the failed-query exit or,
# worse, silently count some other workflow's runs while the caller
# believes it counted its own - the same false-all-clear class the
# numeric window guard exists to prevent), and the failure
# diagnostics must name the overridden workflow (a responder reading
# a dead query must see WHICH workflow's liveness is unreadable).
stub_liveness_wf="$work_dir/stub_liveness_wf"
make_stub_gh "$stub_liveness_wf" "2" 0
output=$(GH="$stub_liveness_wf/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=dependency-audit.yml "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness workflow-override exit" 0 "$code"
assert_contains "liveness workflow override prints the count line" "$output" "run_count=2"
assert_contains "liveness workflow override targets the overridden workflow's runs endpoint" \
  "$(cat "$stub_liveness_wf/gh.argv")" \
  "repos/kubestellar/kubestellar-mcp/actions/workflows/dependency-audit.yml/runs"
assert_not_contains "liveness workflow override never the patrol's endpoint" \
  "$(cat "$stub_liveness_wf/gh.argv")" "startup-failure-patrol.yml"

# The default stays the patrol's own file with no env bound (the
# #1536 callers' argv, asserted again here so a future default change
# fails THIS block, not only the base-exit assertions above).
stub_liveness_default="$work_dir/stub_liveness_default"
make_stub_gh "$stub_liveness_default" "3" 0
output=$(GH="$stub_liveness_default/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness default-workflow exit" 0 "$code"
assert_contains "liveness default workflow is still the patrol's own file" \
  "$(cat "$stub_liveness_default/gh.argv")" \
  "repos/kubestellar/kubestellar-mcp/actions/workflows/startup-failure-patrol.yml/runs"

# A non-.yml name is refused before any query (no argv is written).
stub_liveness_badwf="$work_dir/stub_liveness_badwf"
make_stub_gh "$stub_liveness_badwf" "3" 0
output=$(GH="$stub_liveness_badwf/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=dependency-audit "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness non-yml-workflow exit" 1 "$code"
assert_contains "liveness non-yml-workflow message" "$output" \
  "LIVENESS_WORKFLOW must be a workflow file name ending in .yml"
assert_not_contains "liveness non-yml-workflow prints no count line" "$output" "run_count="
if [ ! -e "$stub_liveness_badwf/gh.argv" ]; then
  pass "liveness non-yml-workflow fails before any query"
else
  fail "liveness non-yml-workflow fails before any query" \
    "the guard must run before the gh call; the stub was invoked with: $(cat "$stub_liveness_badwf/gh.argv")"
fi

# A path is refused too: the mode queries .github/workflows/<name>
# itself, so a directory-bearing value would double-prefix or 404.
output=$(GH="$stub_liveness_badwf/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=".github/workflows/dependency-audit.yml" "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness path-workflow exit" 1 "$code"
assert_contains "liveness path-workflow message" "$output" \
  "LIVENESS_WORKFLOW must be a bare file name, not a path"
assert_not_contains "liveness path-workflow prints no count line" "$output" "run_count="

# The dead-query and unparsable diagnostics name the OVERRIDDEN
# workflow (46's stubs read the default; a responder triaging a dead
# audit-liveness query must see dependency-audit.yml in the message).
stub_liveness_wf_dead="$work_dir/stub_liveness_wf_dead"
make_stub_gh "$stub_liveness_wf_dead" "gh: authentication failed" 1
output=$(GH="$stub_liveness_wf_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=dependency-audit.yml "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness overridden-workflow failed-query exit" 1 "$code"
assert_contains "liveness overridden-workflow diagnostic names the workflow" "$output" \
  "workflow=dependency-audit.yml"
assert_not_contains "liveness overridden-workflow failed-query prints no count line" "$output" "run_count="
stub_liveness_wf_badjson="$work_dir/stub_liveness_wf_badjson"
make_stub_gh "$stub_liveness_wf_badjson" "null" 0
output=$(GH="$stub_liveness_wf_badjson/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=dependency-audit.yml "$SCRIPT" patrol-liveness-count 2>&1)
code=$?
assert_exit_code "liveness overridden-workflow unparsable-total exit" 1 "$code"
assert_contains "liveness overridden-workflow unparsable diagnostic names the workflow" "$output" \
  "workflow=dependency-audit.yml"

# --- 47-53. select-tracker (#1543, the accepted console-marketplace#1245
# class, this repository's instance): the dedup selection the four
# alerting workflow sites pasted inline, extracted into one tested
# mode. The suite pins the mode's contract: the query shape (the
# exact argv the inline block built, with the label filter and the
# env-bound jq - gh's --jq rejects external jq's --arg, the docs#7861
# porting rule), the reduce-to-one selection, the multi-match
# warning, the dead-query exit-1, the unparsable refusal, and the
# missing-env contract.
# --- 47. the query shape: repo, state, label, search, json fields ---
stub_select_single="$work_dir/stub_select_single"
mkdir -p "$stub_select_single"
cat > "$stub_select_single/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_select_single/gh.argv"
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '[1502]'
STUB
chmod +x "$stub_select_single/gh"
output=$(GH="$stub_select_single/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="Workflow failure: pull_request_target startup_failure burst" \
  "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker single-match exit" 0 "$code"
assert_contains "select-tracker single-match prints the number" "$output" "1502"
select_argv="$(cat "$stub_select_single/gh.argv")"
assert_contains "select-tracker argv repo" "$select_argv" \
  "issue list --repo kubestellar/kubestellar-mcp"
assert_contains "select-tracker argv state open" "$select_argv" "--state open"
assert_contains "select-tracker argv default label" "$select_argv" "--label workflow-failure"
assert_contains "select-tracker argv title search" "$select_argv" \
  '--search in:title "Workflow failure: pull_request_target startup_failure burst"'
assert_contains "select-tracker argv json fields" "$select_argv" "--json number,title"
assert_contains "select-tracker argv jq binds env not --arg" "$select_argv" \
  "select(.title == env.SEARCH_TITLE)"
assert_not_contains "select-tracker argv carries no jq --arg" "$select_argv" "--arg"

# --- 47b. LABEL overrides the default filter (alert-canary's legs) ---
stub_select_label="$work_dir/stub_select_label"
mkdir -p "$stub_select_label"
cat > "$stub_select_label/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_select_label/gh.argv"
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '[1510]'
STUB
chmod +x "$stub_select_label/gh"
output=$(GH="$stub_select_label/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="Alert canary: scheduled run overdue for fuzz.yml" \
  LABEL=alert-canary "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker label-override exit" 0 "$code"
assert_contains "select-tracker label override applied" "$(cat "$stub_select_label/gh.argv")" \
  "--label alert-canary"
assert_contains "select-tracker label override selects" "$output" "1510"

# --- 48. a multi-match reduces to the oldest and warns on stderr ---
stub_select_multi="$work_dir/stub_select_multi"
mkdir -p "$stub_select_multi"
cat > "$stub_select_multi/gh" <<STUB
#!/bin/bash
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '[1502, "::warning::title dedup matched 2 open issues (1502, 1543); acting on the oldest only - see runbooks/mcp-server-operations/ci-incidents-and-escalation.md, the tracker-line reopens record, on why a second open tracker splits the burst record"]'
STUB
chmod +x "$stub_select_multi/gh"
select_stdout="$(GH="$stub_select_multi/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="Workflow failure: pull_request_target startup_failure burst" \
  "$SCRIPT" select-tracker 2>"$work_dir/select_multi.stderr")"
code=$?
select_stderr="$(cat "$work_dir/select_multi.stderr")"
assert_exit_code "select-tracker multi-match exit" 0 "$code"
assert_contains "select-tracker multi-match prints only the oldest" "$select_stdout" "1502"
assert_not_contains "select-tracker multi-match stdout carries no warning" "$select_stdout" "::warning::"
assert_contains "select-tracker multi-match warning on stderr names every match" "$select_stderr" \
  "title dedup matched 2 open issues (1502, 1543)"
assert_contains "select-tracker multi-match warning cites the runbook record" "$select_stderr" \
  "runbooks/mcp-server-operations/ci-incidents-and-escalation.md"

# --- 49. a no-match prints nothing and exits 0 (no-open-issue is a
# known state, not an error) ---
stub_select_none="$work_dir/stub_select_none"
mkdir -p "$stub_select_none"
cat > "$stub_select_none/gh" <<STUB
#!/bin/bash
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf '[]'
STUB
chmod +x "$stub_select_none/gh"
output=$(GH="$stub_select_none/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="Nothing open" "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker no-match exit" 0 "$code"
if [ -z "$output" ]; then
  pass "select-tracker no-match prints nothing"
else
  fail "select-tracker no-match prints nothing" "expected empty output, got: $output"
fi

# --- 50. a dead query exits 1 with the repo and title named, so a
# broken dedup never reads as no-open-issue ---
stub_select_dead="$work_dir/stub_select_dead"
mkdir -p "$stub_select_dead"
cat > "$stub_select_dead/gh" <<STUB
#!/bin/bash
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
echo "gh: HTTP 502 bad gateway from the issues API" >&2
exit 1
STUB
chmod +x "$stub_select_dead/gh"
output=$(GH="$stub_select_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="Workflow failure: pull_request_target startup_failure burst" \
  "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker dead-query exit" 1 "$code"
assert_contains "select-tracker dead-query diagnostic names repo and title" "$output" \
  'repo=kubestellar/kubestellar-mcp title="Workflow failure: pull_request_target startup_failure burst"'
assert_contains "select-tracker dead-query diagnostic carries gh's error text" "$output" \
  "gh: HTTP 502 bad gateway from the issues API"

# --- 51. an unparsable result exits 1, never prints as a selection ---
stub_select_garbage="$work_dir/stub_select_garbage"
mkdir -p "$stub_select_garbage"
cat > "$stub_select_garbage/gh" <<STUB
#!/bin/bash
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
printf 'not json at all'
STUB
chmod +x "$stub_select_garbage/gh"
output=$(GH="$stub_select_garbage/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="X" "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker unparsable exit" 1 "$code"
assert_contains "select-tracker unparsable diagnostic" "$output" "unparseable gh issue list result"

# --- 52. missing REPOSITORY or SEARCH_TITLE exits 1 with the
# required-env-var message ---
output=$(GH=true SEARCH_TITLE="X" "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker missing REPOSITORY exit" 1 "$code"
assert_contains "select-tracker missing REPOSITORY message" "$output" \
  "missing required env var REPOSITORY"
output=$(GH=true REPOSITORY="kubestellar/kubestellar-mcp" "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker missing SEARCH_TITLE exit" 1 "$code"
assert_contains "select-tracker missing SEARCH_TITLE message" "$output" \
  "missing required env var SEARCH_TITLE"

# --- 53. the inline env-binding is load-bearing (the docs#7861
# porting rule): the jq program reads env.SEARCH_TITLE, so the title
# must reach the gh child through the environment, not the argv.
# A stub whose environment lacks SEARCH_TITLE makes the embedded jq
# fail (env.SEARCH_TITLE unbound), proving the export happened. ---
stub_select_envcheck="$work_dir/stub_select_envcheck"
mkdir -p "$stub_select_envcheck"
cat > "$stub_select_envcheck/gh" <<STUB
#!/bin/bash
if [ "\$1" != "issue" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
if [ -z "\${SEARCH_TITLE:-}" ]; then
  echo "gh: embedded jq failed: env.SEARCH_TITLE is not defined" >&2
  exit 1
fi
printf '[7]'
STUB
chmod +x "$stub_select_envcheck/gh"
output=$(GH="$stub_select_envcheck/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  SEARCH_TITLE="Env bound title" "$SCRIPT" select-tracker 2>&1)
code=$?
assert_exit_code "select-tracker env-binding probe exit" 0 "$code"
assert_contains "select-tracker env-binding probe selects" "$output" "7"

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

# --- 56b-56m. event-caller-failure-count (#1712, widened to the
# seven-member class by #1715, the console-kb #4311 / console
# #26039 sibling class: the seven event-triggered
# reusable-caller workflows whose event runs no startup-failure
# detector can see; the widening added ai-fix and greetings,
# whose issues-event startup_failure runs the burst projection's
# server-side event filter drops).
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
  '["Add Help Wanted Label","AI Fix with Copilot","Assignment Helper","Copilot DCO","Feedback Wanted","Greetings","Label Helper"]'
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
  'CANARY_SUMMARY: {"patrol_liveness":"success","audit_liveness":"success","label_liveness":"success","fold_liveness":"success","stuck_status":"clean","stuck_run_count":"0","notify_status":"pass","notify_run_count":"7","stuck_action":"none","unvalidated_action":"unknown","event_caller_status":"clean","event_caller_run_count":"0","event_caller_action":"none","action":"none"}'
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
  'CANARY_SUMMARY: {"patrol_liveness":"success","audit_liveness":"success","label_liveness":"success","fold_liveness":"unknown","stuck_status":"stuck","stuck_run_count":"1","notify_status":"pass","notify_run_count":"7","stuck_action":"comment","unvalidated_action":"none","event_caller_status":"unknown","event_caller_run_count":"unknown","event_caller_action":"unknown","action":"issue"}'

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

# --- 63. the GITHUB_STEP_SUMMARY table appends when set ---
summary_file="$(mktemp)"
output=$(REPOSITORY="kubestellar/kubestellar-mcp" \
  PATROL_LIVENESS=success AUDIT_LIVENESS=success LABEL_LIVENESS=success FOLD_LIVENESS=success \
  STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
  EVENT_CALLER_STATUS=clean EVENT_CALLER_RUN_COUNT=0 EVENT_CALLER_ACTION=none \
  NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
  GITHUB_STEP_SUMMARY="$summary_file" \
  "$SCRIPT" canary-summary 2>&1)
code=$?
assert_exit_code "canary-summary summary-file exit" 0 "$code"
assert_contains "canary-summary step-summary heading" "$(cat "$summary_file")" \
  '### Canary summary'
assert_contains "canary-summary step-summary header row" "$(cat "$summary_file")" \
  '| patrol_liveness | audit_liveness | label_liveness | fold_liveness | stuck_status | stuck_run_count | notify_status | notify_run_count | stuck_action | unvalidated_action | event_caller_status | event_caller_run_count | event_caller_action | action |'
assert_contains "canary-summary step-summary value row" "$(cat "$summary_file")" \
  '| success | success | success | success | clean | 0 | pass | 7 | none | unknown | clean | 0 | none | none |'
assert_not_contains "canary-summary step-summary not on stdout" "$output" \
  '### Canary summary'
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

# --- 67-72. ensure-label (#1581, the incident-template labeling
# half): the create is idempotent, the verify re-reads the live list,
# and the exit polarity mirrors every mode (a dead query must never
# read as label-present). The stub serves the label list and records
# the create's argv, so both call shapes are pinned. ---
# --- 67. the base shape: create then verify, present on stdout ---
stub_ensure="$work_dir/stub_ensure"
mkdir -p "$stub_ensure"
cat > "$stub_ensure/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_ensure/gh.argv"
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  printf '%s\n' "\$*" > "$stub_ensure/create.argv"
  exit 0
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "kind/bug"
  printf '%s\n' "kind/incident"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure/gh"
output=$(GH="$stub_ensure/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label base exit" 0 "$code"
assert_contains "ensure-label prints the present line" "$output" "label=kind/incident status=present"
create_argv="$(cat "$stub_ensure/create.argv")"
assert_contains "ensure-label create names the label" "$create_argv" "kind/incident"
assert_contains "ensure-label create targets the repository" "$create_argv" "--repo kubestellar/kubestellar-mcp"
assert_contains "ensure-label create carries the specced description" "$create_argv" \
  "Service-impacting incident per docs/severity-levels.md"
assert_contains "ensure-label create carries the specced color" "$create_argv" "--color d93f0b"

# --- 68. an already-existing label: the create fails harmlessly
# (duplicate) and the verify still reports present ---
stub_ensure_dup="$work_dir/stub_ensure_dup"
mkdir -p "$stub_ensure_dup"
cat > "$stub_ensure_dup/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  echo "gh: already exists (HTTP 422)" >&2
  exit 1
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "kind/incident"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_dup/gh"
output=$(GH="$stub_ensure_dup/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label duplicate-label exit" 0 "$code"
assert_contains "ensure-label duplicate still reports present" "$output" "status=present"

# --- 69. an absent-after-create state exits 1 (permissions change) ---
stub_ensure_absent="$work_dir/stub_ensure_absent"
mkdir -p "$stub_ensure_absent"
cat > "$stub_ensure_absent/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  echo "gh: Forbidden (HTTP 403)" >&2
  exit 1
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "kind/bug"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_absent/gh"
output=$(GH="$stub_ensure_absent/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label absent-after-create exit" 1 "$code"
assert_contains "ensure-label absent line" "$output" "status=absent"
assert_contains "ensure-label absent diagnostic names the permission check" "$output" \
  "issues: write permission"

# --- 70. a dead label-list query is fatal (never reads as present) ---
stub_ensure_dead="$work_dir/stub_ensure_dead"
make_stub_gh "$stub_ensure_dead" "gh: authentication failed" 1
output=$(GH="$stub_ensure_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label dead-list exit" 1 "$code"
assert_contains "ensure-label dead-list diagnostic" "$output" "gh label list failed"

# --- 71. missing REPOSITORY is the required-env-var refusal ---
output=$(GH="$stub_ensure/gh" "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label missing-env exit" 1 "$code"
assert_contains "ensure-label missing-env message" "$output" \
  "missing required env var REPOSITORY"

# --- 72. the ENSURE_LABEL_* overrides reach the create ---
stub_ensure_ovr="$work_dir/stub_ensure_ovr"
mkdir -p "$stub_ensure_ovr"
cat > "$stub_ensure_ovr/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  printf '%s\n' "\$*" > "$stub_ensure_ovr/create.argv"
  exit 0
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "custom/label"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_ovr/gh"
output=$(GH="$stub_ensure_ovr/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  ENSURE_LABEL_NAME="custom/label" ENSURE_LABEL_DESCRIPTION="Custom" ENSURE_LABEL_COLOR="112233" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label overrides exit" 0 "$code"
assert_contains "ensure-label override name reaches the create" \
  "$(cat "$stub_ensure_ovr/create.argv")" "custom/label"
assert_contains "ensure-label override color reaches the create" \
  "$(cat "$stub_ensure_ovr/create.argv")" "112233"

# --- 73. the verify reads past gh label list's 30-default (this
# repository carries 100+ labels and kind/* sorts late, so a
# default-limit read never reaches kind/incident and reports the
# just-created label absent - the exact false-absent the first CI run
# of the ensure workflow red on; the mode must pass a limit that
# covers the whole list) ---
stub_ensure_paged="$work_dir/stub_ensure_paged"
mkdir -p "$stub_ensure_paged"
cat > "$stub_ensure_paged/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  exit 0
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  limit_seen=""
  for arg in "\$@"; do
    case "\$arg" in
      --limit) : ;;
      1000) limit_seen="yes" ;;
    esac
  done
  if [ "\$limit_seen" = "yes" ]; then
    printf '%s\n' "kind/bug"
    printf '%s\n' "kind/incident"
  fi
  printf '%s\n' "\$*" > "$stub_ensure_paged/gh.argv"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_paged/gh"
output=$(GH="$stub_ensure_paged/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label limit-verify exit" 0 "$code"
assert_contains "ensure-label limit-verify reads past the 30-default" "$output" \
  "status=present"
assert_contains "ensure-label limit-verify passes the 1000 limit" \
  "$(cat "$stub_ensure_paged/gh.argv" 2>/dev/null || echo missing)" "--limit 1000"

# --- 47+. liveness-migration-gap (issue #1771: the #1769 fold-leg
# guard factored into a mode for all four liveness legs). The stub
# serves both queries the mode makes: a `run list` newest-run read
# (createdAt) and a path-scoped `api commits` last-change read
# (committer date), keyed by the first argument so one stub answers
# both call shapes.
make_gap_stub() {
  # make_gap_stub <dir> <newest_run> <last_change> <exit_code>
  # Both calls' --jq projections are applied by the caller, so the
  # stub serves the POST-jq values (the make_stub_gh convention: the
  # raw total_count, not the JSON array, is what the count stub
  # serves). An empty newest_run stands for jq's `// empty` on an
  # empty run array; an empty last_change for the same on an empty
  # commits array.
  local dir="$1" newest="$2" last_change="$3" exit_code="$4"
  mkdir -p "$dir"
  : > "$dir/gh.argv"
  cat > "$dir/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$dir/gh.argv"
if [ "\$1" = "run" ]; then
  # run list --repo R --workflow W --event schedule --limit 1
  # --json createdAt --jq '.[0].createdAt // empty'
  if [ -n "$newest" ]; then
    printf '%s\n' "$newest"
  fi
  exit 0
fi
if [ "\$1" = "api" ]; then
  if [ -n "$last_change" ]; then
    printf '%s\n' "$last_change"
  fi
  exit $exit_code
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
  chmod +x "$dir/gh"
}

# The gap verdict: the newest scheduled run predates the workflow
# file's last change, so the zero count is the migration window.
stub_gap="$work_dir/stub_gap"
make_gap_stub "$stub_gap" "2026-12-20T06:45:38Z" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "gap verdict exit" 0 "$code"
assert_contains "gap verdict line" "$output" "verdict=gap"
assert_not_contains "gap verdict is not stop" "$output" "verdict=stop"
gap_argc="$(cat "$stub_gap/gh.argv")"
assert_contains "gap argv reads the newest scheduled run" "$gap_argc" "--event schedule"
assert_contains "gap argv reads exactly one run" "$gap_argc" "--limit 1"
assert_contains "gap argv reads the watched workflow" "$gap_argc" \
  "--workflow changelog-unreleased-fold.yml"
gap_line_count="$(printf '%s\n' "$output" | grep -c . || true)"
if [ "$gap_line_count" -eq 1 ]; then
  pass "gap single-line contract"
else
  fail "gap single-line contract" "expected exactly one output line, got $gap_line_count:
--- output ---
$output
--------------"
fi

# The stop verdict: the newest scheduled run postdates the file's
# last change, so the schedule had a window after the change and
# did not fire - the real never-runs class.
stub_gap_stop="$work_dir/stub_gap_stop"
make_gap_stub "$stub_gap_stop" "2026-12-21T04:12:38Z" "2026-12-20T06:45:38Z" 0
output=$(GH="$stub_gap_stop/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "stop verdict exit" 0 "$code"
assert_contains "stop verdict line" "$output" "verdict=stop"
assert_not_contains "stop verdict is not gap" "$output" "verdict=gap"

# The no-scheduled-run-at-all arm reads stop: with no newest run to
# compare there is no run postdating the file's last change, which
# is the never-runs class the liveness legs exist to catch (an
# empty newest-run read on an unchanged file says the same thing).
stub_gap_norun="$work_dir/stub_gap_norun"
make_gap_stub "$stub_gap_norun" "" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap_norun/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "no-run verdict exit" 0 "$code"
assert_contains "no-run verdict is stop" "$output" "verdict=stop"

# The equality boundary reads stop: a newest run created at the
# same instant as the file's last change does not predate it, so
# the verdict must fall on the alarmed side (a run AT the change
# instant cannot be the pre-change run the gap class names).
stub_gap_equal="$work_dir/stub_gap_equal"
make_gap_stub "$stub_gap_equal" "2026-12-21T04:14:17Z" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap_equal/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "equal-timestamps verdict exit" 0 "$code"
assert_contains "equal timestamps read stop, never gap" "$output" "verdict=stop"

# The commits query is path-scoped and branch-pinned: the argv must
# name the workflow file's path and ref=main, so the ordering never
# silently compares against another branch's history.
stub_gap_path="$work_dir/stub_gap_path"
make_gap_stub "$stub_gap_path" "2026-12-20T06:45:38Z" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap_path/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "path-scoped query exit" 0 "$code"
assert_contains "commits query is path-scoped to the workflow file" "$gap_argc" \
  "path=.github/workflows/changelog-unreleased-fold.yml"
assert_contains "commits query is branch-pinned" "$gap_argc" "ref=main"

# A failed commits query is fatal and prints NO verdict line (a dead
# query must never read as either verdict).
stub_gap_deadapi="$work_dir/stub_gap_deadapi"
make_gap_stub "$stub_gap_deadapi" "2026-12-20T06:45:38Z" "2026-12-21T04:14:17Z" 1
output=$(GH="$stub_gap_deadapi/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "dead commits query exit" 1 "$code"
assert_contains "dead commits query diagnostic names the repo" "$output" \
  "repo=kubestellar/kubestellar-mcp"
assert_not_contains "dead commits query prints no verdict" "$output" "verdict="

# A failed run-list query is fatal too (the first query dies before
# the second runs).
stub_gap_deadrun="$work_dir/stub_gap_deadrun"
mkdir -p "$stub_gap_deadrun"
cat > "$stub_gap_deadrun/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_gap_deadrun/gh.argv"
if [ "\$1" = "run" ]; then
  echo "gh: authentication failed" >&2
  exit 1
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_gap_deadrun/gh"
output=$(GH="$stub_gap_deadrun/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "dead run-list query exit" 1 "$code"
assert_contains "dead run-list query diagnostic" "$output" \
  "gh run list failed"
assert_not_contains "dead run-list query prints no verdict" "$output" "verdict="

# An empty commits read (no last-change commit returned) is fatal:
# the verdict is not derivable, so the mode fails loudly rather than
# guessing gap or stop.
stub_gap_nocommit="$work_dir/stub_gap_nocommit"
mkdir -p "$stub_gap_nocommit"
cat > "$stub_gap_nocommit/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_gap_nocommit/gh.argv"
if [ "\$1" = "run" ]; then
  printf '2026-12-20T06:45:38Z\n'
  exit 0
fi
if [ "\$1" = "api" ]; then
  printf '\n'
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_gap_nocommit/gh"
output=$(GH="$stub_gap_nocommit/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "no-commit-read exit" 1 "$code"
assert_contains "no-commit-read diagnostic" "$output" "cannot derive the verdict"
assert_not_contains "no-commit-read prints no verdict" "$output" "verdict="

# An unparsable timestamp must not compare silently: a non-ISO
# newest-run read is a corrupt response, not a gap and not a stop.
stub_gap_badts="$work_dir/stub_gap_badts"
mkdir -p "$stub_gap_badts"
cat > "$stub_gap_badts/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_gap_badts/gh.argv"
if [ "\$1" = "run" ]; then
  printf 'yesterday, maybe\n'
  exit 0
fi
if [ "\$1" = "api" ]; then
  printf '[{"commit":{"committer":{"date":"2026-12-21T04:14:17Z"}}}]\n'
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_gap_badts/gh"
output=$(GH="$stub_gap_badts/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "unparsable-timestamp exit" 1 "$code"
assert_contains "unparsable-timestamp diagnostic" "$output" "unparsable timestamp"
assert_not_contains "unparsable-timestamp prints no verdict" "$output" "verdict="

# The LIVENESS_WORKFLOW override contract: a non-.yml value is
# refused rather than queried, and a path is refused too (the same
# refusal shapes patrol-liveness-count carries).
output=$(GH="$stub_gap/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW="changelog-unreleased-fold" \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "non-yml override exit" 1 "$code"
assert_contains "non-yml override message" "$output" \
  "LIVENESS_WORKFLOW must be a workflow file name ending in .yml"
output=$(GH="$stub_gap/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW="sub/dir/changelog-unreleased-fold.yml" \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "path override exit" 1 "$code"
assert_contains "path override message" "$output" \
  "must be a bare file name, not a path"

# Missing REPOSITORY is the required-env-var refusal.
output=$(GH="$stub_gap/gh" LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "gap missing-env exit" 1 "$code"
assert_contains "gap missing-env message" "$output" \
  "missing required env var REPOSITORY"

# The mode's default LIVENESS_WORKFLOW is the patrol's own file
# (the same default patrol-liveness-count keeps, so a bare call
# judges the patrol's workflow).
stub_gap_default="$work_dir/stub_gap_default"
make_gap_stub "$stub_gap_default" "2026-12-20T06:45:38Z" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap_default/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "gap default-workflow exit" 0 "$code"
assert_contains "gap default argv targets the patrol's own file" \
  "$(cat "$stub_gap_default/gh.argv")" \
  "--workflow startup-failure-patrol.yml"

# --- The gap bound (issue #1791): the verdict is BOUNDED in time,
# not ordering alone. The migration window is one day wide by
# construction, so a newest scheduled run predating the file's last
# change by the bound (LIVENESS_GAP_MAX_HOURS, default 48) or more
# reads stop - the never-runs class - because the schedule has had
# far longer than one slot to fire after the change and did not.
# Without the bound, the ordering alone reads verdict=gap FOREVER on
# exactly that class (no new run can ever postdate the change, so
# nothing re-arms the alarm), and any later unrelated edit to the
# workflow file resets the false gap for another unbounded window -
# disarming the only never-runs detector the workflow has.

# A predating run BEYOND the bound (20 days before the change)
# reads stop, not gap: the defect shape #1791 filed. On pristine
# (pre-bound) main this same stub read verdict=gap.
stub_gap_beyond="$work_dir/stub_gap_beyond"
make_gap_stub "$stub_gap_beyond" "2026-12-01T06:45:38Z" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap_beyond/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "beyond-bound verdict exit" 0 "$code"
assert_contains "beyond-bound predating run reads stop" "$output" "verdict=stop"
assert_not_contains "beyond-bound predating run is not gap" "$output" "verdict=gap"

# The sub-bound distance keeps the gap: the Dec 21 2026 live
# instance's exact shape (newest run 2026-12-20T06:45:38Z, change
# 2026-12-21T04:14:17Z - a 21.5h distance under the 48h default),
# so the bound changes no recorded instance's verdict.
stub_gap_within="$work_dir/stub_gap_within"
make_gap_stub "$stub_gap_within" "2026-12-20T06:45:38Z" "2026-12-21T04:14:17Z" 0
output=$(GH="$stub_gap_within/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "within-bound verdict exit" 0 "$code"
assert_contains "within-bound predating run keeps gap" "$output" "verdict=gap"

# The bound is overridable: a 1h bound turns the 21.5h instance
# into stop (the schedule had a window after the change and did not
# fire, past a bound tighter than the migration window), and a
# 2000h bound keeps the 20-day shape gap (a deliberately loose
# bound restores the old reading for a caller that wants it).
output=$(GH="$stub_gap_within/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  LIVENESS_GAP_MAX_HOURS=1 \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "tight-bound override exit" 0 "$code"
assert_contains "tight-bound override reads stop" "$output" "verdict=stop"
output=$(GH="$stub_gap_beyond/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  LIVENESS_GAP_MAX_HOURS=2000 \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "loose-bound override exit" 0 "$code"
assert_contains "loose-bound override reads gap" "$output" "verdict=gap"

# A non-numeric bound fails loudly (the same refusal shape
# LIVENESS_WINDOW_HOURS and STUCK_THRESHOLD_HOURS carry): a broken
# bound computation must not read as a bounded gap.
output=$(GH="$stub_gap_within/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  LIVENESS_WORKFLOW=changelog-unreleased-fold.yml \
  LIVENESS_GAP_MAX_HOURS=abc \
  "$SCRIPT" liveness-migration-gap 2>&1)
code=$?
assert_exit_code "non-numeric bound exit" 1 "$code"
assert_contains "non-numeric bound diagnostic" "$output" \
  "LIVENESS_GAP_MAX_HOURS must be a positive integer"
assert_not_contains "non-numeric bound prints no verdict" "$output" "verdict="

# --- The suite tally (moved here from its old mid-file position,
# where families added below it never gated the exit code): every
# family above now counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed"
