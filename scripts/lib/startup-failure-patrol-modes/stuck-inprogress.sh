#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/stuck-inprogress.sh
#
# The finished-jobs residue observer (issue #1853, the sibling
# class of the stuck-queued detector #1551 one status value over,
# org-proven by console's Label Helper run 30165202220): counts
# this repository's workflow runs that are STILL `in_progress`
# older than STUCK_INPROGRESS_THRESHOLD_HOURS while their jobs ran
# and completed - the run-level record never closed. Split into its
# own module at landing (the #1796 patrol-split convention: a new
# mode past its family module's seeded ceiling lands as a new
# module, one dispatch arm, one registry name and one suite
# section, never a raised ratchet row).
#
# Sourced, never executed: the arm runs in the entry script's own
# shell, so the run_count/status stdout contract is unchanged.

patrol_run_stuck_inprogress_count() {
    # The finished-jobs residue observer (issue #1853, the sibling
    # class of the stuck-queued detector #1551 and the org-proven
    # instance console #26612): counts this repository's workflow
    # runs that are STILL `in_progress` older than
    # STUCK_INPROGRESS_THRESHOLD_HOURS. The class it hunts is a run
    # whose jobs ran and completed while the run-level record never
    # closed - a stuck `in_progress` run has a non-null job history
    # behind it, which is what distinguishes it from the queued
    # zombie (zero jobs, nothing started) and what makes it strictly
    # worse to leave undetected on a PR-gating workflow: the check
    # sits in progress forever with green jobs behind it, silently
    # blocking the merge with no failure to alert on. No existing
    # detector can see this class - the canary reads the newest
    # scheduled run's `notify` job conclusion, the patrol reads runs
    # that CONCLUDED `startup_failure`, every `notify` job fires on
    # a failure conclusion (a run stuck in_progress never concludes
    # at all), and stuck-queued-count queries `status=queued`, which
    # a run stuck in_progress is outside by definition - while the
    # liveness legs read each watched workflow's NEWEST run's
    # created_at, which a stuck in_progress run UPDATES, so a
    # workflow whose runs stick reads as alive to the liveness leg
    # (the same blind spot the stuck-queued class documents for its
    # own shape, one status value over). The class is proven real in
    # the org, not hypothetical: kubestellar/console's Label Helper
    # run 30165202220 has sat `status=in_progress`, `conclusion=null`
    # since 2026-07-25T16:13:43Z while its one and only job
    # completed success seven seconds after the run was created
    # (jobs endpoint: 1 job, started 16:13:45Z, completed
    # 16:13:50Z, conclusion success) - five months invisible to
    # every layer of console's own patrol, found only because
    # console issue #26612 replayed the patrol's query WITH the
    # status filter the endpoint provides (console's hourly
    # stuck-detection patrol had been printing "No stuck workflow
    # runs found" the whole time: it queries the runs endpoint
    # WITHOUT the status filter, so it only ever inspects the newest
    # 30 runs and a run that stops producing newer entries sinks
    # below the default page within hours - the exact structural
    # blindness the server-side `status=in_progress` filter here
    # closes by construction). This repository held zero
    # in_progress zombies at the mode's landing (verified
    # 2026-12-28: the same server-side query returns total_count: 0
    # here and in console-kb, docs, console-marketplace and
    # homebrew-tap), so the mode is preventive coverage: land it
    # before the class's next org-wide event, the same reasoning the
    # stuck-queued detector (#1551) and the liveness job used. The
    # threshold window is stated once, server-side, in the
    # `created=*..<before>` parameter (the same single-source-of-
    # truth shape stuck-queued-count uses), so a young run
    # legitimately still executing is excluded by the API, not by a
    # client-side filter that could drift from the query; and
    # `per_page=1` reads the API's server-computed `total_count`, so
    # a residue set larger than any client page still counts
    # exactly (the #846 page-ceiling class, closed by
    # construction).
    require REPOSITORY
    # A non-numeric STUCK_INPROGRESS_THRESHOLD_HOURS would make
    # `date -u -d` fail, the API would answer the empty window with
    # total_count: 0, and the mode would report a clean window it
    # never checked - the exact false all-clear the exit-1 contract
    # exists to prevent (the malformed-STUCK_THRESHOLD_HOURS
    # refusal, applied here the same way).
    stuck_inprogress_threshold_hours="${STUCK_INPROGRESS_THRESHOLD_HOURS:-6}"
    case "$stuck_inprogress_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-inprogress-count: STUCK_INPROGRESS_THRESHOLD_HOURS must be a positive integer (got '${stuck_inprogress_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    stuck_inprogress_before="$(date -u -d "${stuck_inprogress_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # A failed query is fatal: a dead query must never read as a
    # clean window. gh's stderr goes to a scratch file, NOT into the
    # captured count, because gh can exit 0 while warning on stderr
    # and merging the streams would make the captured value
    # multi-line (the #1538 review finding, homebrew-tap's
    # patrol-canary-run-count false alarm). The scratch file also
    # keeps the failure diagnostic exact: it shows gh's own error
    # text.
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    if ! stuck_inprogress_runs="$("$gh_bin" api \
      "repos/${REPOSITORY}/actions/runs?status=in_progress&created=*..${stuck_inprogress_before}&per_page=1" \
      --jq '.total_count' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: stuck-inprogress-count: gh api failed for repo=${REPOSITORY} status=in_progress window=*..${stuck_inprogress_before}: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    # gh warned but succeeded: keep the warning visible in the job
    # log while the stdout contract stays clean.
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    # An unparsable response must not print as a count: total_count
    # is a JSON number, so anything non-numeric is a corrupt or
    # stub-drifted response and fails loudly rather than reading as
    # a clean window.
    case "$stuck_inprogress_runs" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-inprogress-count: unparsable total_count for repo=${REPOSITORY} status=in_progress (got '${stuck_inprogress_runs}')" >&2
        exit 1
        ;;
    esac
    # A non-zero count is the DETECTED state and still exits 0: the
    # alarm branch (filing the stuck-inprogress tracker) belongs to
    # the caller - the same polarity stuck-queued-count,
    # stuck-queued-residue-count and event-caller-failure-count
    # carry for their windows. The status line rides beside the
    # count so the two-line stdout contract cannot read a detected
    # window as an ambiguous bare number (the #1618 multi-line
    # lesson, stated up front: any future caller must read
    # run_count through the anchored line read, never a prefix
    # strip).
    printf 'run_count=%s\n' "$stuck_inprogress_runs"
    if [ "$stuck_inprogress_runs" -gt 0 ]; then
      printf 'status=detected\n'
    else
      printf 'status=clean\n'
    fi
}
