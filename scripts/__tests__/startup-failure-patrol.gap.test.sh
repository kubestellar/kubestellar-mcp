#!/bin/bash
# scripts/__tests__/startup-failure-patrol.gap.test.sh
#
# The liveness-migration-gap sections (47+): the cron-migration gap observer for the zero-count liveness alarm.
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

# --- 47+. liveness-migration-gap (issue #1771: the #1769 fold-leg
# guard factored into a mode for all four liveness legs). The stub
# serves both queries the mode makes: a `run list` newest-run read
# (createdAt) and a path-scoped `api commits` last-change read
# (committer date), keyed by the first argument so one stub answers
# both call shapes.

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

# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (gap part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (gap part)"
