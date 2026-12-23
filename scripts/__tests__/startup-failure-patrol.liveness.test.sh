#!/bin/bash
# scripts/__tests__/startup-failure-patrol.liveness.test.sh
#
# The patrol-liveness-count sections (37-46b): the patrol and its sibling scheduled workflows own never-runs observer.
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


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (liveness part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (liveness part)"
