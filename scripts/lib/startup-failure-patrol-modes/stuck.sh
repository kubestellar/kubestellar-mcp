#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/stuck.sh
#
# The stuck family: stuck-queued-count (the run-that-never-starts
# observer, #1551), event-caller-failure-count (the event-triggered
# reusable-caller observer, #1712/#1715), stuck-queued-cancel (the
# self-heal sweep, #1578/#1598) and stuck-queued-residue-count (the
# post-sweep re-measure, #1599). Moved verbatim from the pre-split
# `case "$mode"` dispatch (issue #1796, the patrol split); the
# shared classify_cancel_status helper both cancel-side modes route
# through lives in patrol-common.sh.
#
# Sourced, never executed: the arms run in the entry script's own
# shell, so the run_count/status/cancelled stdout contracts are
# unchanged by the split.

patrol_run_stuck_queued_count() {
    # The stuck-run observer (#1551, the run-that-never-starts class):
    # counts the repository's workflow runs that are STILL `queued`
    # older than STUCK_THRESHOLD_HOURS. No existing detector can see
    # this class - the canary reads scheduled runs' notify-job
    # conclusions, list-runs reads runs that CONCLUDED
    # `startup_failure`, patrol-liveness-count counts the patrol's own
    # runs, and every notify job fires on a failure conclusion - a run
    # that never starts has no conclusion, no jobs and no events. The
    # live instance: Label Helper run 47900771092, created
    # 2026-12-07T19:29:27Z, still `queued` with zero jobs days later.
    # The threshold window is stated once, server-side, in the
    # `created=*..<before>` parameter (the same single-source-of-truth
    # shape list-runs and patrol-liveness-count use), so a young run
    # legitimately waiting in queue is excluded by the API, not by a
    # client-side filter that could drift from the query.
    require REPOSITORY
    # A non-numeric STUCK_THRESHOLD_HOURS would make `date -u -d` fail
    # silently, the API would answer the empty window with
    # total_count: 0, and the mode would report a clean queue it never
    # checked - the exact false all-clear the exit-1 contract exists to
    # prevent (the LOOKBACK_HOURS guard above, applied here, the same
    # way patrol-liveness-count applies it to LIVENESS_WINDOW_HOURS).
    stuck_threshold_hours="${STUCK_THRESHOLD_HOURS:-6}"
    case "$stuck_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: STUCK_THRESHOLD_HOURS must be a positive integer (got '${stuck_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    stuck_before="$(date -u -d "${stuck_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # A failed query is fatal: a dead query must never read as a clean
    # queue. gh's stderr goes to a scratch file, NOT into the captured
    # count, for the same reason patrol-liveness-count documents above:
    # gh can exit 0 while warning on stderr, and merging the streams
    # made the landed sibling mode's captured value multi-line (the
    # #1538 review finding, homebrew-tap's patrol-canary-run-count
    # false-alarm). The scratch file also keeps the failure diagnostic
    # exact: it shows gh's own error text.
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    if ! stuck_runs="$("$gh_bin" api \
      "repos/${REPOSITORY}/actions/runs?status=queued&created=*..${stuck_before}&per_page=1" \
      --jq '.total_count' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: stuck-queued-count: gh api failed for repo=${REPOSITORY} status=queued window=*..${stuck_before}: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    # gh warned but succeeded: keep the warning visible in the job log
    # while the stdout contract stays one clean line.
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    # An unparsable response must not print as a count: total_count is
    # a JSON number, so anything non-numeric is a corrupt or
    # stub-drifted response and fails loudly rather than reading as a
    # clean queue.
    case "$stuck_runs" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-count: unparsable total_count for repo=${REPOSITORY} status=queued (got '${stuck_runs}')" >&2
        exit 1
        ;;
    esac
    printf 'run_count=%s\n' "$stuck_runs"
}
patrol_run_event_caller_failure_count() {
    # The event-triggered reusable-caller observer (#1712, widened
    # to the seven-member class by #1715, the console-kb #4311 /
    # console #26039 sibling class): counts the window's
    # startup_failure runs whose workflow name is in
    # EVENT_CALLER_WATCH_TABLE. No other detector can see this
    # class - the four-layer blindness the mode's header comment
    # documents - so the count is the only signal a stale infra pin
    # or a callee contract change on one of the seven callers can
    # produce. The query is ONE repository-wide runs call (the
    # `?workflow_id=` form would need seven), with the name filter
    # riding in the --jq projection (the same split the burst class
    # established) and BOTH window ends bounded server-side:
    # `created=<since>..<until>` (an open-ended `..*` page serves
    # the repository's newest matching runs, which would serve
    # December Greetings runs on page 1 of a June-window by-hand
    # query and count zero watched names - the exact false clean
    # this mode exists to prevent; Greetings is itself a watched
    # name since #1715, so a stale page cannot skip it either).
    require REPOSITORY
    # A non-numeric EVENT_CALLER_WINDOW_HOURS would make `date -u -d`
    # fail silently, the API would answer the empty window with
    # total_count: 0, and the mode would report a clean window it
    # never checked - the exact false all-clear the exit-1 contract
    # exists to prevent (the LOOKBACK_HOURS guard, applied here the
    # same way stuck-queued-count applies it to STUCK_THRESHOLD_HOURS).
    event_caller_window_hours="${EVENT_CALLER_WINDOW_HOURS:-26}"
    case "$event_caller_window_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: event-caller-failure-count: EVENT_CALLER_WINDOW_HOURS must be a positive integer (got '${event_caller_window_hours}')" >&2
        exit 1
        ;;
    esac
    event_caller_max_pages="${EVENT_CALLER_MAX_PAGES:-10}"
    case "$event_caller_max_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: event-caller-failure-count: EVENT_CALLER_MAX_PAGES must be a positive integer (got '${event_caller_max_pages}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    event_caller_since="$(date -u -d "${event_caller_window_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # The window's upper bound is NOW: the same `date -u` the lower
    # bound reads, so both ends come from one clock (a runner clock
    # skewed ahead of the API's created timestamps would otherwise
    # leave a sliver the server-side window cuts off at <until>).
    event_caller_until="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    # The page walk is the list-runs shape: per_page=100, a partial
    # page is the last, MAX pages bounds the loop, and a
    # cap-exhausted walk is FATAL (the #1515 polarity: a truncated
    # window must never read as a clean one) when the API's own
    # total_count for the same window query exceeds the fetched
    # total. The projection counts each page's watched-name runs
    # client-side (the API exposes no server-side name filter), so
    # the count is the SUM of the walked pages, verified against
    # the server-computed total the same way list-runs verifies its
    # window.
    event_caller_count=0
    event_caller_page=1
    event_caller_window_total=""
    event_caller_fetched_total=0
    while [ "$event_caller_page" -le "$event_caller_max_pages" ]; do
      # The projection emits the page's bookkeeping before the
      # count line: `# window_total <n>` (the server-computed
      # total_count, when the response carries it) and `# page_runs
      # <n>` (this page's in-window run count, so the stop condition
      # compares like with like), then the page's watched-name
      # count. No quotes around the command substitution, and 2>&1
      # inside it so a failed query's error text is captured in the
      # output (the list-runs capture shape); a failure is fatal
      # (a dead query must never read as a clean window). gh's
      # stderr warnings merge into the same capture, so the marker
      # reads below take only their own lines.
      if ! event_caller_page_out="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=startup_failure&created=${event_caller_since}..${event_caller_until}&per_page=100&page=${event_caller_page}" \
        --jq "(if .total_count then \"# window_total \" + (.total_count | tostring) else empty end),
              (.workflow_runs | (length | \"# page_runs \" + tostring),
                ([.[] | select(.name as \$n | ${EVENT_CALLER_WATCH_NAMES_JQ} | index(\$n))] | length | tostring))" 2>&1)"; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: gh api failed for repo=${REPOSITORY} status=startup_failure window=${event_caller_since}..${event_caller_until} page=${event_caller_page}: ${event_caller_page_out}" >&2
        exit 1
      fi
      event_caller_page_total="$(printf '%s\n' "$event_caller_page_out" | sed -n 's/^# window_total //p' | tail -1)"
      if [ -n "$event_caller_page_total" ]; then
        event_caller_window_total="$event_caller_page_total"
      fi
      event_caller_page_runs="$(printf '%s\n' "$event_caller_page_out" | sed -n 's/^# page_runs //p' | tail -1)"
      event_caller_page_count="$(printf '%s\n' "$event_caller_page_out" | sed -n '/^# /d; /^[0-9][0-9]*$/p' | tail -1)"
      # An unparsable page must not silently truncate the window:
      # fail loudly instead (the same polarity the cancel mode's
      # unparsable-id guard carries).
      case "$event_caller_page_runs" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: event-caller-failure-count: unparsable page_runs marker for repo=${REPOSITORY} status=startup_failure (got '${event_caller_page_runs}')" >&2
          exit 1
          ;;
      esac
      case "$event_caller_page_count" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: event-caller-failure-count: unparsable watched-name count for repo=${REPOSITORY} status=startup_failure (got '${event_caller_page_count}')" >&2
          exit 1
          ;;
      esac
      event_caller_count=$((event_caller_count + event_caller_page_count))
      event_caller_fetched_total=$((event_caller_fetched_total + event_caller_page_runs))
      if [ "$event_caller_page_runs" -lt 100 ]; then
        break
      fi
      event_caller_page=$((event_caller_page + 1))
    done
    # The cap check (the #1515 contract, the list-runs port): a walk
    # that consumed every allowed page without a partial one may
    # have left runs behind, and the API's total_count is the exact
    # in-window total, so when it exceeds the fetched total the mode
    # fails loudly with both numbers instead of reporting a
    # truncated window as clean. A response with no total_count
    # cannot be verified either way: the walk is reported unverified
    # rather than assumed complete, so no silent path remains.
    if [ "$event_caller_page" -gt "$event_caller_max_pages" ]; then
      case "$event_caller_window_total" in
        ''|*[!0-9]*) event_caller_window_total="" ;;
      esac
      if [ -n "$event_caller_window_total" ] && [ "$event_caller_window_total" -gt "$event_caller_fetched_total" ]; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: page cap truncated the window for repo=${REPOSITORY}: the API reports ${event_caller_window_total} startup_failure runs in ${event_caller_since}..${event_caller_until} but the ${event_caller_max_pages}-page walk fetched only ${event_caller_fetched_total}; raise EVENT_CALLER_MAX_PAGES so the mode counts the whole window - a truncated window must never read as a clean one (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
      if [ -z "$event_caller_window_total" ]; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: page cap reached for repo=${REPOSITORY} and the API response carried no total_count to verify the window against: fetched ${event_caller_fetched_total} runs in ${event_caller_max_pages} full pages; raise EVENT_CALLER_MAX_PAGES or verify the window total by hand - a capped walk must not report a truncated window as complete (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
    fi
    # A non-zero count is the DETECTED state and still exits 0 (the
    # alarm branch - filing the event-caller tracker - belongs to
    # the caller, the same polarity every count mode carries for its
    # window).
    printf 'run_count=%s\n' "$event_caller_count"
    if [ "$event_caller_count" -eq 0 ]; then
      printf 'status=clean\n'
    else
      printf 'status=detected\n'
    fi
}

patrol_run_event_caller_failure_count() {
    # The event-triggered reusable-caller observer (#1712, widened
    # to the seven-member class by #1715, the console-kb #4311 /
    # console #26039 sibling class): counts the window's
    # startup_failure runs whose workflow name is in
    # EVENT_CALLER_WATCH_TABLE. No other detector can see this
    # class - the four-layer blindness the mode's header comment
    # documents - so the count is the only signal a stale infra pin
    # or a callee contract change on one of the seven callers can
    # produce. The query is ONE repository-wide runs call (the
    # `?workflow_id=` form would need seven), with the name filter
    # riding in the --jq projection (the same split the burst class
    # established) and BOTH window ends bounded server-side:
    # `created=<since>..<until>` (an open-ended `..*` page serves
    # the repository's newest matching runs, which would serve
    # December Greetings runs on page 1 of a June-window by-hand
    # query and count zero watched names - the exact false clean
    # this mode exists to prevent; Greetings is itself a watched
    # name since #1715, so a stale page cannot skip it either).
    require REPOSITORY
    # A non-numeric EVENT_CALLER_WINDOW_HOURS would make `date -u -d`
    # fail silently, the API would answer the empty window with
    # total_count: 0, and the mode would report a clean window it
    # never checked - the exact false all-clear the exit-1 contract
    # exists to prevent (the LOOKBACK_HOURS guard, applied here the
    # same way stuck-queued-count applies it to STUCK_THRESHOLD_HOURS).
    event_caller_window_hours="${EVENT_CALLER_WINDOW_HOURS:-26}"
    case "$event_caller_window_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: event-caller-failure-count: EVENT_CALLER_WINDOW_HOURS must be a positive integer (got '${event_caller_window_hours}')" >&2
        exit 1
        ;;
    esac
    event_caller_max_pages="${EVENT_CALLER_MAX_PAGES:-10}"
    case "$event_caller_max_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: event-caller-failure-count: EVENT_CALLER_MAX_PAGES must be a positive integer (got '${event_caller_max_pages}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    event_caller_since="$(date -u -d "${event_caller_window_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # The window's upper bound is NOW: the same `date -u` the lower
    # bound reads, so both ends come from one clock (a runner clock
    # skewed ahead of the API's created timestamps would otherwise
    # leave a sliver the server-side window cuts off at <until>).
    event_caller_until="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    # The page walk is the list-runs shape: per_page=100, a partial
    # page is the last, MAX pages bounds the loop, and a
    # cap-exhausted walk is FATAL (the #1515 polarity: a truncated
    # window must never read as a clean one) when the API's own
    # total_count for the same window query exceeds the fetched
    # total. The projection counts each page's watched-name runs
    # client-side (the API exposes no server-side name filter), so
    # the count is the SUM of the walked pages, verified against
    # the server-computed total the same way list-runs verifies its
    # window.
    event_caller_count=0
    event_caller_page=1
    event_caller_window_total=""
    event_caller_fetched_total=0
    while [ "$event_caller_page" -le "$event_caller_max_pages" ]; do
      # The projection emits the page's bookkeeping before the
      # count line: `# window_total <n>` (the server-computed
      # total_count, when the response carries it) and `# page_runs
      # <n>` (this page's in-window run count, so the stop condition
      # compares like with like), then the page's watched-name
      # count. No quotes around the command substitution, and 2>&1
      # inside it so a failed query's error text is captured in the
      # output (the list-runs capture shape); a failure is fatal
      # (a dead query must never read as a clean window). gh's
      # stderr warnings merge into the same capture, so the marker
      # reads below take only their own lines.
      if ! event_caller_page_out="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=startup_failure&created=${event_caller_since}..${event_caller_until}&per_page=100&page=${event_caller_page}" \
        --jq "(if .total_count then \"# window_total \" + (.total_count | tostring) else empty end),
              (.workflow_runs | (length | \"# page_runs \" + tostring),
                ([.[] | select(.name as \$n | ${EVENT_CALLER_WATCH_NAMES_JQ} | index(\$n))] | length | tostring))" 2>&1)"; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: gh api failed for repo=${REPOSITORY} status=startup_failure window=${event_caller_since}..${event_caller_until} page=${event_caller_page}: ${event_caller_page_out}" >&2
        exit 1
      fi
      event_caller_page_total="$(printf '%s\n' "$event_caller_page_out" | sed -n 's/^# window_total //p' | tail -1)"
      if [ -n "$event_caller_page_total" ]; then
        event_caller_window_total="$event_caller_page_total"
      fi
      event_caller_page_runs="$(printf '%s\n' "$event_caller_page_out" | sed -n 's/^# page_runs //p' | tail -1)"
      event_caller_page_count="$(printf '%s\n' "$event_caller_page_out" | sed -n '/^# /d; /^[0-9][0-9]*$/p' | tail -1)"
      # An unparsable page must not silently truncate the window:
      # fail loudly instead (the same polarity the cancel mode's
      # unparsable-id guard carries).
      case "$event_caller_page_runs" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: event-caller-failure-count: unparsable page_runs marker for repo=${REPOSITORY} status=startup_failure (got '${event_caller_page_runs}')" >&2
          exit 1
          ;;
      esac
      case "$event_caller_page_count" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: event-caller-failure-count: unparsable watched-name count for repo=${REPOSITORY} status=startup_failure (got '${event_caller_page_count}')" >&2
          exit 1
          ;;
      esac
      event_caller_count=$((event_caller_count + event_caller_page_count))
      event_caller_fetched_total=$((event_caller_fetched_total + event_caller_page_runs))
      if [ "$event_caller_page_runs" -lt 100 ]; then
        break
      fi
      event_caller_page=$((event_caller_page + 1))
    done
    # The cap check (the #1515 contract, the list-runs port): a walk
    # that consumed every allowed page without a partial one may
    # have left runs behind, and the API's total_count is the exact
    # in-window total, so when it exceeds the fetched total the mode
    # fails loudly with both numbers instead of reporting a
    # truncated window as clean. A response with no total_count
    # cannot be verified either way: the walk is reported unverified
    # rather than assumed complete, so no silent path remains.
    if [ "$event_caller_page" -gt "$event_caller_max_pages" ]; then
      case "$event_caller_window_total" in
        ''|*[!0-9]*) event_caller_window_total="" ;;
      esac
      if [ -n "$event_caller_window_total" ] && [ "$event_caller_window_total" -gt "$event_caller_fetched_total" ]; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: page cap truncated the window for repo=${REPOSITORY}: the API reports ${event_caller_window_total} startup_failure runs in ${event_caller_since}..${event_caller_until} but the ${event_caller_max_pages}-page walk fetched only ${event_caller_fetched_total}; raise EVENT_CALLER_MAX_PAGES so the mode counts the whole window - a truncated window must never read as a clean one (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
      if [ -z "$event_caller_window_total" ]; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: page cap reached for repo=${REPOSITORY} and the API response carried no total_count to verify the window against: fetched ${event_caller_fetched_total} runs in ${event_caller_max_pages} full pages; raise EVENT_CALLER_MAX_PAGES or verify the window total by hand - a capped walk must not report a truncated window as complete (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
    fi
    # A non-zero count is the DETECTED state and still exits 0 (the
    # alarm branch - filing the event-caller tracker - belongs to
    # the caller, the same polarity every count mode carries for its
    # window).
    printf 'run_count=%s\n' "$event_caller_count"
    if [ "$event_caller_count" -eq 0 ]; then
      printf 'status=clean\n'
    else
      printf 'status=detected\n'
    fi
}

patrol_run_stuck_queued_cancel() {
    # The remediation half of the run-that-never-starts class (#1578,
    # the owner-approved self-heal): lists the repository's runs still
    # `queued` older than STUCK_THRESHOLD_HOURS (the same
    # server-side window stuck-queued-count reads, so the two modes
    # can never disagree about which runs are stuck) and cancels each
    # one through the Actions cancel endpoint, printing one
    # `cancelled=<run-id>` line per run plus a final
    # `cancelled_count=<N>` line. Only a run that is still `queued`
    # past the threshold AND has zero jobs is cancelled: the zero-jobs
    # predicate is the class signature the runbook documents (the
    # burst signature), verified per run through
    # `actions/runs/<id>/jobs` before each cancel POST (#1598, the
    # console #25788/#25790 port - #1551's census measured 0 jobs on
    # every zombie it saw, but that is an observation about the
    # dispatch-rejected cohort, not a property of the API window; a
    # run queued with jobs under a GitHub-side capacity incident is
    # legitimate work in flight, and the sweep skips it with a
    # `skipped=<id> jobs=<n>` line instead of cancelling it). The
    # mode exists
    # because the cancel endpoint is denied to agent tokens
    # (HTTP 403 mode_denied, re-verified on #1578) while the
    # repository's own GITHUB_TOKEN in the scheduled canary job
    # carries actions:write - the automation that detects the zombie
    # is the one identity that can also clear it, which is what the
    # owner's approved direction on #1578 asked for: the queue heals
    # itself instead of waiting for a maintainer's manual sweep.
    # Safety rails, all borrowed from the count mode's contract:
    #   - the run list comes from the SAME server-side
    #     created=*..<before> window (a young, legitimately-queued
    #     run is excluded by the API, never by a client-side filter);
    #   - pagination is per_page=100 with a page walk bounded by
    #     MAX_CANCEL_PAGES (a count beyond the walk is cancelled in
    #     later canary runs; the window is the same each day, so a
    #     partial sweep converges);
    #   - a failed LIST query exits 1 before any cancel (a dead
    #     query must never read as a clean queue);
    #   - a failed CANCEL of one run is reported on stderr and
    #     counted in failed_count, but does not abort the sweep (the
    #     remaining zombies still get their cancel), and any
    #     failed_count > 0 exits 1 so the canary run stays red until
    #     every zombie is gone;
    #   - a run with jobs is skipped, never cancelled (#1598): the
    #     jobs pre-check answers total_count, and any value > 0 means
    #     the run is not of this class. A dead or unparsable jobs
    #     query is a failure (the run is not cancelled, the sweep
    #     reds), never a skip - the same polarity a failed cancel
    #     carries;
    #   - the mode is idempotent on a GONE run (404 counts as done,
    #     under cancelled_count), and a 409 is a refusal counted on
    #     its own refused_count leg (#1599): terminal residue the
    #     endpoint cannot move, never read as cancelled - the alarm
    #     branch is the caller's re-measure;
    require REPOSITORY
    stuck_threshold_hours="${STUCK_THRESHOLD_HOURS:-6}"
    case "$stuck_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-cancel: STUCK_THRESHOLD_HOURS must be a positive integer (got '${stuck_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    cancel_before="$(date -u -d "${stuck_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    max_cancel_pages="${STUCK_CANCEL_MAX_PAGES:-10}"
    case "$max_cancel_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-cancel: STUCK_CANCEL_MAX_PAGES must be a positive integer (got '${max_cancel_pages}')" >&2
        exit 1
        ;;
    esac
    # The run list: same window as stuck-queued-count, but the ids are
    # needed (not the total), so per_page=100 and a bounded page walk.
    # A dead list query is fatal before any cancel attempt.
    cancel_ids=""
    cancel_page=1
    while [ "$cancel_page" -le "$max_cancel_pages" ]; do
      if ! cancel_page_runs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=queued&created=*..${cancel_before}&per_page=100&page=${cancel_page}" \
        --jq '.workflow_runs[].id' 2>"$gh_stderr")"; then
        echo "startup_failure_patrol.sh: stuck-queued-cancel: gh api failed for repo=${REPOSITORY} status=queued window=*..${cancel_before}: $(cat "$gh_stderr")" >&2
        exit 1
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      # An unparsable page (an id that is not a number) must not
      # silently truncate the sweep: fail loudly instead.
      case "$cancel_page_runs" in
        *[!0-9[:space:]]*)
          echo "startup_failure_patrol.sh: stuck-queued-cancel: unparsable run id page for repo=${REPOSITORY} status=queued (got '${cancel_page_runs}')" >&2
          exit 1
          ;;
      esac
      if [ -z "$cancel_page_runs" ]; then
        break
      fi
      cancel_ids="${cancel_ids}${cancel_page_runs}"$'\n'
      cancel_page_count="$(printf '%s\n' "$cancel_page_runs" | grep -c . || true)"
      if [ "$cancel_page_count" -lt 100 ]; then
        break
      fi
      cancel_page=$((cancel_page + 1))
    done
    # Cancel each stuck run. Only a 404 answer is already-done (the
    # idempotence rail above); a 409 answer is a refusal the server
    # still lists queued (terminal residue, counted on its own
    # refused_count leg, #1599), and any other failure counts to
    # failed_count and reds the canary run after the sweep.
    # The zero-jobs guard (#1598, the console #25788/#25790 port):
    # age alone does not define this class - the runbook's burst
    # signature is "zero jobs (`GET /actions/runs/<id>/jobs` is
    # empty), zero check runs, and 404 on the run-logs endpoint", so
    # the sweep must apply the class signature it documents before
    # each destructive POST. A run still queued past the threshold
    # WITH jobs is a runner-capacity problem (a GitHub-side incident
    # queueing hosted-runner jobs for hours), not the run-that-never-
    # starts class: it is skipped with a `skipped=<id> jobs=<n>` line
    # (so the sweep's output shows why it did not act) and never
    # counted as cancelled. A jobs query that fails or answers a
    # non-numeric value is NOT a skip (a dead query must never read
    # as a measured-clean window): it counts to failed_count, the run
    # is not cancelled, and the sweep reds after it finishes - the
    # same polarity a failed cancel carries. The canary job's
    # actions:write subsumes the jobs read, so no new permission.
    # A 409 is NOT "already cancelled" (#1599, the console #25804
    # sibling): this repository's first record-bearing sweep
    # (2026-12-13 canary run 49085096806) answered 409 on its one
    # zombie minutes after the sweep's own first-ever cancel attempt
    # (no other identity could have cancelled it: agent tokens are
    # 403 on the endpoint, and no earlier canary run carried the
    # sweep), and the run still read queued with unchanged
    # updated_at afterwards. A 409 on a run the server still lists
    # queued is terminal residue the endpoint cannot move, counted
    # on its own refused_count leg so it can never read as
    # cancelled; the re-measure that follows is the caller's alarm.
    cancelled_count=0
    refused_count=0
    failed_count=0
    while IFS= read -r cancel_run_id; do
      [ -z "$cancel_run_id" ] && continue
      if ! cancel_jobs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs/${cancel_run_id}/jobs?per_page=1" \
        --jq '.total_count' 2>"$gh_stderr")"; then
        failed_count=$((failed_count + 1))
        echo "startup_failure_patrol.sh: stuck-queued-cancel: jobs query failed for run ${cancel_run_id}: $(cat "$gh_stderr")" >&2
        continue
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      case "$cancel_jobs" in
        ''|*[!0-9]*)
          failed_count=$((failed_count + 1))
          echo "startup_failure_patrol.sh: stuck-queued-cancel: unparsable job count for run ${cancel_run_id} (got '${cancel_jobs}')" >&2
          continue
          ;;
      esac
      if [ "$cancel_jobs" -gt 0 ]; then
        printf 'skipped=%s jobs=%s\n' "$cancel_run_id" "$cancel_jobs"
        continue
      fi
      if "$gh_bin" api -X POST "repos/${REPOSITORY}/actions/runs/${cancel_run_id}/cancel" >/dev/null 2>"$gh_stderr"; then
        cancelled_count=$((cancelled_count + 1))
        printf 'cancelled=%s\n' "$cancel_run_id"
      else
        cancel_err="$(cat "$gh_stderr")"
        # The rails are anchored to the HTTP status line gh prints
        # through the shared classify_cancel_status helper (the same
        # classification the residue re-measure's probe carries, so
        # the sweep and the re-measure cannot disagree), never bare
        # substrings (the console #25788 optional step 4): an
        # unanchored /409|Conflict|already/ shape counted ANY error
        # text mentioning "Conflict" or "Not Found" - including a
        # live 500 whose hint carries the words - as a refusal or a
        # gone, silently dropping a failed cancel from the sweep's
        # failure count. Only 409 carries the refusal leg, only 404
        # counts as gone, and every other failure still reds the
        # canary run.
        case "$(classify_cancel_status "$cancel_err")" in
          refused)
            refused_count=$((refused_count + 1))
            printf 'refused=%s\n' "$cancel_run_id"
            echo "startup_failure_patrol.sh: stuck-queued-cancel: run ${cancel_run_id} cancel refused (409), server still lists it queued" >&2
            ;;
          gone)
            cancelled_count=$((cancelled_count + 1))
            printf 'cancelled=%s\n' "$cancel_run_id"
            echo "startup_failure_patrol.sh: stuck-queued-cancel: run ${cancel_run_id} gone (404), counted as done" >&2
            ;;
          *)
            failed_count=$((failed_count + 1))
            echo "startup_failure_patrol.sh: stuck-queued-cancel: cancel failed for run ${cancel_run_id}: ${cancel_err}" >&2
            ;;
        esac
      fi
    done <<< "$cancel_ids"
    printf 'cancelled_count=%s\n' "$cancelled_count"
    printf 'refused_count=%s\n' "$refused_count"
    if [ "$failed_count" -gt 0 ]; then
      echo "startup_failure_patrol.sh: stuck-queued-cancel: ${failed_count} cancel(s) failed for repo=${REPOSITORY} window=*..${cancel_before}" >&2
      exit 1
    fi
}

patrol_run_stuck_queued_residue_count() {
    # The post-sweep re-measure (issue #1599, the console #25807 and
    # docs #7947 sibling port; the re-measure defect canary run
    # 49085096806 exposed): the sweep's cancel POST is asynchronous on
    # GitHub's side - a run keeps status=queued until the cancel
    # LANDS, and for runs that never started (zero jobs) the
    # transition can take arbitrarily long or never complete, because
    # the run sits in a terminal-but-immutable state the list
    # endpoint keeps reporting as queued. Measured live: this
    # repository's one zombie (Label Helper run 47900771092) answered
    # 409 on every sweep attempt yet still read status=queued days
    # later, so the pre-#1605 re-measure with stuck-queued-count
    # re-read the pre-transition state by construction and filed a
    # self-contradictory tracker body ("cancelled 1 of them and 1
    # remain queued") daily with no end state.
    #
    # This mode reads the SAME server-side window and the SAME
    # bounded page walk the cancel mode reads (so the sweep and the
    # re-measure can never disagree about which runs are in the
    # window) but classifies each run by the sweep's own convergent
    # semantics instead of by the list endpoint's stale status field:
    # a run counts as RESOLVED RESIDUE when it has zero jobs AND its
    # cancel endpoint answers 409 (a refusal the server still lists
    # queued, the terminal-residue class #1599 named) or 404 (gone) -
    # the exact statuses stuck-queued-cancel counts as done or
    # refused forever. A run still queued with a live cancel path
    # (any other status, or any query failure) counts as remaining:
    # the alarm contract is unchanged for anything the sweep could
    # not clear. A run with jobs is counted as remaining too - a
    # runner-capacity wait is not this class (#1598's distinction),
    # and the tracker body's manual fallback addresses it.
    #
    # Exit and output contract mirror stuck-queued-count: prints
    # run_count=<N> where N is the count of runs still needing
    # action, exits 0 on a successful walk whether N is zero or
    # non-zero (the alarm branch belongs to the caller), exits 1 on a
    # dead list query so a dead re-measure can never read as a
    # resolved window.
    require REPOSITORY
    stuck_threshold_hours="${STUCK_THRESHOLD_HOURS:-6}"
    case "$stuck_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: STUCK_THRESHOLD_HOURS must be a positive integer (got '${stuck_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    residue_before="$(date -u -d "${stuck_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    max_residue_pages="${STUCK_CANCEL_MAX_PAGES:-10}"
    case "$max_residue_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: STUCK_CANCEL_MAX_PAGES must be a positive integer (got '${max_residue_pages}')" >&2
        exit 1
        ;;
    esac
    # The run list: same window and same bounded page walk the cancel
    # mode reads (the ids are needed for the per-run classification).
    # A dead list query is fatal before any classification.
    residue_ids=""
    residue_page=1
    while [ "$residue_page" -le "$max_residue_pages" ]; do
      if ! residue_page_runs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=queued&created=*..${residue_before}&per_page=100&page=${residue_page}" \
        --jq '.workflow_runs[].id' 2>"$gh_stderr")"; then
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: gh api failed for repo=${REPOSITORY} status=queued window=*..${residue_before}: $(cat "$gh_stderr")" >&2
        exit 1
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      case "$residue_page_runs" in
        *[!0-9[:space:]]*)
          echo "startup_failure_patrol.sh: stuck-queued-residue-count: unparsable run id page for repo=${REPOSITORY} status=queued (got '${residue_page_runs}')" >&2
          exit 1
          ;;
      esac
      if [ -z "$residue_page_runs" ]; then
        break
      fi
      residue_ids="${residue_ids}${residue_page_runs}"$'\n'
      residue_page_count="$(printf '%s\n' "$residue_page_runs" | grep -c . || true)"
      if [ "$residue_page_count" -lt 100 ]; then
        break
      fi
      residue_page=$((residue_page + 1))
    done
    # Classify each run: resolved residue (zero jobs + 409/404 on the
    # cancel probe) no longer needs action; everything else (jobs
    # present, live cancel path, or any query failure) counts as
    # remaining. A per-run jobs query failure counts the run as
    # remaining, never resolved (the same polarity the cancel mode's
    # class guard carries: an unmeasured run must never read as
    # resolved).
    residue_remaining=0
    while IFS= read -r residue_run_id; do
      [ -z "$residue_run_id" ] && continue
      if ! residue_jobs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs/${residue_run_id}/jobs?per_page=1" \
        --jq '.total_count' 2>"$gh_stderr")"; then
        residue_remaining=$((residue_remaining + 1))
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: jobs query failed for run ${residue_run_id}, counted as remaining: $(cat "$gh_stderr")" >&2
        continue
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      case "$residue_jobs" in
        ''|*[!0-9]*)
          residue_remaining=$((residue_remaining + 1))
          echo "startup_failure_patrol.sh: stuck-queued-residue-count: unparsable job count for run ${residue_run_id} (got '${residue_jobs}'), counted as remaining" >&2
          continue
          ;;
      esac
      if [ "$residue_jobs" -gt 0 ]; then
        # A runner-capacity wait, not this class: it stays counted so
        # the tracker's manual fallback (find it a free runner) still
        # fires.
        residue_remaining=$((residue_remaining + 1))
        printf 'jobs_waiting=%s jobs=%s\n' "$residue_run_id" "$residue_jobs"
        continue
      fi
      # Zero jobs: probe the cancel endpoint the same way the sweep
      # does, through the same anchored classification helper, so the
      # sweep and the re-measure can never disagree about what a 409,
      # a 404 or any other answer means (a drift here would let the
      # sweep refuse a run the re-measure reads as still actionable,
      # or vice versa). A 2xx answer means the cancel just landed
      # (the run transitioned between the list read and this probe):
      # it is resolved, not remaining. 409 (a refusal the server
      # still lists queued) and 404 (gone) are the convergent
      # statuses - resolved residue, not remaining. Any other answer
      # (a live cancel path the sweep could not clear) keeps the run
      # counted: the alarm contract is unchanged.
      if "$gh_bin" api -X POST "repos/${REPOSITORY}/actions/runs/${residue_run_id}/cancel" >/dev/null 2>"$gh_stderr"; then
        printf 'resolved=%s cancel_accepted\n' "$residue_run_id"
      else
        residue_err="$(cat "$gh_stderr")"
        case "$(classify_cancel_status "$residue_err")" in
          refused)
            printf 'resolved=%s already_refused\n' "$residue_run_id"
            ;;
          gone)
            printf 'resolved=%s gone\n' "$residue_run_id"
            ;;
          *)
            residue_remaining=$((residue_remaining + 1))
            echo "startup_failure_patrol.sh: stuck-queued-residue-count: run ${residue_run_id} still actionable (cancel probe answered: ${residue_err})" >&2
            ;;
        esac
      fi
    done <<< "$residue_ids"
    printf 'run_count=%s\n' "$residue_remaining"
}
