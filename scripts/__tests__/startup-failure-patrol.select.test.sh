#!/bin/bash
# scripts/__tests__/startup-failure-patrol.select.test.sh
#
# The select-tracker sections (47-53): the dedup-selection leg the alerting sites share.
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


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (select part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (select part)"
