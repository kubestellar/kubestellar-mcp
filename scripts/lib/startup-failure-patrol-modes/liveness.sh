#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/liveness.sh
#
# The liveness family: patrol-liveness-count (the never-runs
# observer for the patrol and its sibling scheduled workflows,
# #1536/#1575) and liveness-migration-gap (the cron-migration gap
# observer for the zero-count alarm, #1771/#1791). Moved verbatim
# from the pre-split `case "$mode"` dispatch (issue #1796, the
# patrol split).
#
# Sourced, never executed: the arms run in the entry script's own
# shell, so the run_count and verdict stdout contracts are unchanged
# by the split.

patrol_run_patrol_liveness_count() {
    # The liveness observer for the patrol itself (#1536): counts the
    # PATROL WORKFLOW'S OWN runs over a server-side window. Every other
    # mode in this file runs only when the patrol runs, so none of them
    # can observe the patrol's absence - and the alert canary cannot
    # either, because its per-entry check reads a `notify` job
    # conclusion the patrol does not have (adding the patrol to
    # WATCHED as-is would fire a false no-notify-job alarm daily).
    # The count is the API's server-computed total_count for the same
    # window query (the #1515 mechanism), read with per_page=1: a
    # fetched-page count is capped by whatever limit fetched it, so the
    # exact total must come from the API, not from a page. The window is
    # stated once, server-side, in the created= parameter - the same
    # single-source-of-truth shape list-runs uses.
    require REPOSITORY
    # A non-numeric LIVENESS_WINDOW_HOURS would make `date -u -d` fail
    # silently, the API would answer the empty `created=..*` window with
    # total_count: 0, and the mode would report a clean liveness window
    # it never checked - the exact false all-clear the exit-1 contract
    # exists to prevent (the LOOKBACK_HOURS guard above, applied here).
    liveness_window_hours="${LIVENESS_WINDOW_HOURS:-24}"
    case "$liveness_window_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: LIVENESS_WINDOW_HOURS must be a positive integer (got '${liveness_window_hours}')" >&2
        exit 1
        ;;
    esac
    # The workflow file whose runs are counted (#1575): the mode was
    # born hardcoded to the patrol's own file (#1536), and the
    # dependency-audit gate needs the same never-runs watch (the
    # runbook documents it as self-signaling "the same way the patrol
    # is", but that self-signaling covers a run that fails, not one
    # that never happens - the exact hole #1536 closed for the patrol).
    # The default keeps every existing caller (the canary's
    # Check startup-failure patrol ran in last 24h step) and test
    # stub argv assertions byte-identical, so the override is purely
    # additive. A value with no `.yml` suffix or containing a `/` is
    # refused rather than queried: a typo'd override would otherwise
    # count some other workflow's runs (or 404 into the failed-query
    # exit) while the caller believes it counted its own - the same
    # false-all-clear class the numeric guards above exist to prevent.
    liveness_workflow="${LIVENESS_WORKFLOW:-startup-failure-patrol.yml}"
    case "$liveness_workflow" in
      *.yml)
        ;;
      *)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a workflow file name ending in .yml (got '${liveness_workflow}')" >&2
        exit 1
        ;;
    esac
    case "$liveness_workflow" in
      */*)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a bare file name, not a path (got '${liveness_workflow}'); the mode queries .github/workflows/<name> itself" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    liveness_since="$(date -u -d "${liveness_window_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # A failed query is fatal: a dead query must never read as a clean
    # liveness window. gh's stderr goes to a scratch file, NOT into the
    # captured count: gh can exit 0 while warning on stderr (rate-limit
    # notices, deprecation warnings), and merging the streams (2>&1
    # inside the substitution) made the captured value multi-line, so
    # the numeric guard below read a healthy patrol as an unparsable
    # total and the canary's set -euo pipefail reded a healthy window -
    # the exact failure the landed sibling mode hit in practice and
    # hardened against (homebrew-tap's patrol-canary-run-count,
    # scripts/workflow_failure_notify.sh: canary-run-count, whose
    # comment block documents the multi-line false-alarm). The scratch
    # file keeps the diagnostic exact too: the failure message below
    # shows gh's own error text, not the count interleaved with it.
    # The trap removes the scratch file, so no cleanup on the success
    # path is needed.
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    if ! liveness_runs="$("$gh_bin" api \
      "repos/${REPOSITORY}/actions/workflows/${liveness_workflow}/runs?created=${liveness_since}..*&per_page=1" \
      --jq '.total_count' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: patrol-liveness-count: gh api failed for repo=${REPOSITORY} workflow=${liveness_workflow} window=${liveness_since}..*: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    # gh warned but succeeded: keep the warning visible in the canary
    # job's log (stderr passes through untouched by command
    # substitution) while the stdout contract stays one clean line.
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    # An unparsable response must not print as a count: total_count is a
    # JSON number, so anything non-numeric is a corrupt or stub-drifted
    # response and fails loudly rather than reading as a clean window.
    case "$liveness_runs" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: patrol-liveness-count: unparsable total_count for repo=${REPOSITORY} workflow=${liveness_workflow} (got '${liveness_runs}')" >&2
        exit 1
        ;;
    esac
    printf 'run_count=%s\n' "$liveness_runs"
}

patrol_run_liveness_migration_gap() {
    # The cron-migration gap observer (issue #1771, generalizing the
    # guard #1769 landed inline on the canary's fold-liveness step):
    # a zero-count liveness reading is a real never-runs stop OR the
    # one-day gap a cron move leaves when it lands after the day's
    # old slot has passed and before the new slot arrives - the live
    # instance being 408f8ec (moving the fold from 06:43 to 04:12
    # UTC) landing at 04:14:17Z Dec 21 2026, two minutes after the
    # new slot and ~90 minutes before the old one, so the canary's
    # 08:04 firing filed 'changelog-unreleased-fold stopped running'
    # for a workflow that was active with its schedule block intact.
    # #1769's guard answered that for the fold leg only; the other
    # three zero-count liveness legs (the patrol's own, the
    # dependency-audit's, the incident-label-ensure's) carry the same
    # alarm branch with no guard, so the next cron move on any of
    # their workflows repeats the false alarm exactly once. This mode
    # is the guard factored once, so all four legs read the same
    # verdict through the same regression-tested code instead of
    # four inline copies of the ordering comparison.
    #
    # Contract: LIVENESS_WORKFLOW names the watched workflow file
    # (the same override patrol-liveness-count reads, same refusal
    # shapes). The verdict is the ordering between the workflow's
    # NEWEST scheduled run (createdAt, from the runs endpoint, event
    # filter schedule) and the workflow FILE's last change on main
    # (committer date, from the path-scoped commits API), BOUNDED in
    # time (issue #1791's class: the gap is one day wide by
    # construction - a cron move lands after the day's old slot and
    # before the new one - so an ordering alone would read
    # verdict=gap forever on a workflow whose schedule died at its
    # last file edit, disarming the only never-runs detector it
    # has; any later unrelated edit to the file resets the false
    # gap for another unbounded window):
    #   - newest run PREDATES the file's last change by LESS than
    #     the gap bound (LIVENESS_GAP_MAX_HOURS, default 48 - the
    #     migration window is at most one day, so 48h covers the
    #     whole class with the next slot's jitter) -> gap: the
    #     zero count is the migration window, informational until
    #     the next scheduled slot carries a run (exit 0,
    #     verdict=gap). The same shape the staleness leg uses for a
    #     notify job that predates its landing.
    #   - newest run predates the change by the bound OR MORE ->
    #     stop: the schedule has had far more than the migration
    #     window to fire after the last file change and did not,
    #     which is the never-runs class (a dropped or renamed
    #     schedule: block in that same edit, a manual disable, the
    #     60-day inactivity auto-disable), not a migration gap -
    #     the alarm branch belongs to the caller.
    #   - newest run POSTDATES the change (or equals it) -> stop:
    #     the schedule had a full window to fire after the last file
    #     change and did not (exit 0, verdict=stop). The alarm
    #     branch belongs to the caller, as with the count modes.
    #   - a workflow whose runs endpoint holds NO scheduled run at
    #     all is also stop: with no newest run to compare, the file
    #     has never had a scheduled firing after its last change,
    #     which is the never-runs class the liveness legs exist to
    #     catch (an empty newest-run read on an unchanged file says
    #     the same thing - there is no run postdating the change).
    #   - a failed or unparsable query is fatal (exit 1, no verdict
    #     line): a dead query must never read as either verdict -
    #     the dead-query-reds-the-detector convention every mode
    #     here carries, applied to the guard itself, because a guard
    #     whose queries are silently swallowed converts a dead API
    #     into a permanent false gap (the exact false-all-clear class
    #     the exit-1 contract exists to prevent).
    # Output: exactly one 'verdict=<gap|stop>' line on stdout.
    require REPOSITORY
    # The same override contract patrol-liveness-count reads: a bare
    # .yml file name, refused rather than queried when malformed, so
    # a typo'd override cannot count some other workflow's runs (or
    # 404 into the failed-query exit) while the caller believes it
    # judged its own.
    gap_workflow="${LIVENESS_WORKFLOW:-startup-failure-patrol.yml}"
    case "$gap_workflow" in
      *.yml)
        ;;
      *)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a workflow file name ending in .yml (got '${gap_workflow}')" >&2
        exit 1
        ;;
    esac
    case "$gap_workflow" in
      */*)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a bare file name, not a path (got '${gap_workflow}'); the mode queries .github/workflows/<name> itself" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    # The newest scheduled run's createdAt. gh's stderr goes to a
    # scratch file, not into the captured value (the #1538 shape
    # patrol-liveness-count carries: gh can exit 0 while warning, and
    # a merged stream would make the timestamp multi-line).
    gap_run_stderr="$(mktemp)"
    gap_commits_stderr="$(mktemp)"
    trap 'rm -f "$gap_run_stderr" "$gap_commits_stderr"' EXIT
    if ! gap_newest_run="$("$gh_bin" run list \
      --repo "$REPOSITORY" \
      --workflow "$gap_workflow" \
      --event schedule \
      --limit 1 \
      --json createdAt \
      --jq '.[0].createdAt // empty' 2>"$gap_run_stderr")"; then
      echo "startup_failure_patrol.sh: liveness-migration-gap: gh run list failed for repo=${REPOSITORY} workflow=${gap_workflow}: $(cat "$gap_run_stderr")" >&2
      exit 1
    fi
    if [ -s "$gap_run_stderr" ]; then
      cat "$gap_run_stderr" >&2
    fi
    # The workflow file's last change on main, path-scoped. The run
    # list above reads the default branch's schedule; the commits
    # query must read the same branch, so ref=main is explicit (a
    # repository whose default branch is renamed carries its own
    # drift, loudly, rather than silently comparing against another
    # branch's history).
    if ! gap_last_change="$("$gh_bin" api \
      "repos/${REPOSITORY}/commits?path=.github/workflows/${gap_workflow}&ref=main&per_page=1" \
      --jq '.[0].commit.committer.date // empty' 2>"$gap_commits_stderr")"; then
      echo "startup_failure_patrol.sh: liveness-migration-gap: gh api commits failed for repo=${REPOSITORY} workflow=${gap_workflow}: $(cat "$gap_commits_stderr")" >&2
      exit 1
    fi
    if [ -s "$gap_commits_stderr" ]; then
      cat "$gap_commits_stderr" >&2
    fi
    # Both reads must carry a timestamp, or the verdict is not
    # derivable and the mode fails loudly rather than guessing: a
    # missing committer date (an API change, a squash with no
    # committer metadata) is a corrupt read, not a gap and not a
    # stop. An empty newest-run read is the no-scheduled-run-at-all
    # arm documented above (stop), so only the change side is
    # required here.
    case "$gap_last_change" in
      '')
        echo "startup_failure_patrol.sh: liveness-migration-gap: no last-change commit returned for .github/workflows/${gap_workflow} on main (repo=${REPOSITORY}); cannot derive the verdict" >&2
        exit 1
        ;;
    esac
    # A malformed timestamp must not compare silently: the ISO-8601
    # shape is what the lexicographic ordering below relies on (both
    # sides are GitHub-API createdAt/committer-date strings in the
    # same format), so anything else is a corrupt read.
    for gap_ts_name in gap_newest_run gap_last_change; do
      gap_ts="${!gap_ts_name}"
      if [ -n "$gap_ts" ]; then
        case "$gap_ts" in
          [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]*Z)
            ;;
          *)
            echo "startup_failure_patrol.sh: liveness-migration-gap: unparsable timestamp for ${gap_ts_name} (got '${gap_ts}'); expected the GitHub API's ISO-8601 shape" >&2
            exit 1
            ;;
        esac
      fi
    done
    # The gap bound (issue #1791): the migration window is one day
    # wide by construction, so a newest run predating the file's
    # last change by the bound or more is not the migration window
    # - the schedule has had far longer than one slot to fire after
    # the change and did not, which is the never-runs class the
    # liveness legs exist to catch. Without the bound the ordering
    # alone reads verdict=gap forever on exactly that class (no new
    # run can ever postdate the change, so nothing re-arms the
    # alarm), and any later unrelated edit to the workflow file
    # resets the false gap for another unbounded window. A
    # non-numeric override fails loudly exactly like
    # LIVENESS_WINDOW_HOURS, for the same false-all-clear reason: a
    # broken bound computation must not read as a bounded gap.
    gap_max_hours="${LIVENESS_GAP_MAX_HOURS:-48}"
    case "$gap_max_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: liveness-migration-gap: LIVENESS_GAP_MAX_HOURS must be a positive integer (got '${gap_max_hours}')" >&2
        exit 1
        ;;
    esac
    # The bound's cutoff on the run side: a newest run older than
    # (last change minus the bound) is beyond the migration window
    # even though it predates the change. date -u -d reads the
    # GitHub-API ISO-8601 timestamps the validation above pinned,
    # and a malformed date expression (not a corrupt read - the
    # timestamps are already validated) fails loudly rather than
    # reading as either verdict.
    gap_bound_cutoff="$(date -u -d "${gap_last_change} ${gap_max_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" || {
      echo "startup_failure_patrol.sh: liveness-migration-gap: could not compute the gap bound (last change '${gap_last_change}', LIVENESS_GAP_MAX_HOURS '${gap_max_hours}')" >&2
      exit 1
    }
    if [ -n "$gap_newest_run" ] \
       && [ "$gap_newest_run" \< "$gap_last_change" ] \
       && [ "$gap_newest_run" \> "$gap_bound_cutoff" ]; then
      printf 'verdict=gap\n'
    else
      printf 'verdict=stop\n'
    fi
}
