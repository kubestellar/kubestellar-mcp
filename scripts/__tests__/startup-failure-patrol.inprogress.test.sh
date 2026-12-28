#!/bin/bash
# scripts/__tests__/startup-failure-patrol.inprogress.test.sh
#
# The finished-jobs residue part (67-67i): stuck-inprogress-count
# (issue #1853, the sibling class of the stuck-queued detector one
# status value over). Part of the startup-failure-patrol suite,
# split by mode family in the #1796 patrol-split convention: the
# landing's section grew the stuck part past its seeded ceiling, so
# the new mode's regression arms land as their own part (a part of
# name.test.sh is name.<part>.test.sh, so the .test. suffix stays
# last and run_shell_tests.sh's flat discovery keeps finding it).
# The shared harness (counters, asserts, repo paths, gh stub
# factories) lives in startup-failure-patrol-helpers.sh; this part
# carries only its own family's section.
# shellcheck disable=SC2154  # work_dir (and other scaffold vars) are assigned by the sourced helpers module


set -uo pipefail

# shellcheck source=scripts/__tests__/startup-failure-patrol-helpers.sh
. "$(cd "$(dirname "$0")" && pwd)/startup-failure-patrol-helpers.sh"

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
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (inprogress part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (inprogress part)"
