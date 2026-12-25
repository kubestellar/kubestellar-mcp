#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/burst.sh
#
# The burst family: list-runs (the Actions-API window walk and its
# burst-cutoff filter), patrol-body and clean-window-body (the issue
# bodies rendered from the walk output), and patrol-summary (the
# patrol run's own outcome record). Moved verbatim from the
# pre-split `case "$mode"` dispatch (issue #1796, the patrol split);
# the entry sources this module and dispatches into these arms.
#
# Sourced, never executed: the arms run in the entry script's own
# shell (one process, one stdout/stderr, one exit status), so every
# workflow capture of list-runs output and every suite assertion over
# these modes is unchanged by the split.
# shellcheck disable=SC2154  # lookback_hours and now are assigned by the sourcing entry (one shell instance - the #1796 split's sourcing contract)


patrol_run_list_runs() {
    require REPOSITORY
    # A non-numeric LOOKBACK_HOURS makes both `date -u -d` calls fail
    # silently (since_iso/since_epoch come back empty), the API answers
    # the empty `created=..*` window with total_count: 0, and the patrol
    # reports a clean window it never checked: a false all-clear, the
    # exact failure the exit-1 contract exists to prevent. Fail loudly
    # instead.
    case "$lookback_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: LOOKBACK_HOURS must be a positive integer (got '${lookback_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    PER_PAGE=100
    MAX_PAGES=10
    since_iso="$(date -u -d "${lookback_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"

    # The burst cutoff (the console #25668 canonical fix, ported): a run
    # created before the repository Actions policy that allows
    # `pull_request_target` existed cannot evidence a current failure
    # and must not count toward a burst. The 2026-12-10 re-filing was
    # exactly this shape: each sibling's patrol re-filed a settled burst
    # because its 26-hour lookback still held runs created 15:01-15:14Z
    # Dec 9, before the policy (ids 28092-28097) existed at 15:27Z.
    # Pre-fix history was being counted as current failure. Resolution
    # order (see policy_cutoff_epoch_ms above): the policy API's earliest
    # active enabling created_at; then POLICY_CUTOFF; then the recorded
    # activation instant. Resolved BEFORE the walk so the policy reads
    # do not interleave with the run pages. Every burst step downstream
    # is gated on run_count != '0', so filtering the runs in the loop
    # below makes "at least one post-policy startup_failure before
    # filing" hold by construction - a window of only pre-policy runs
    # reads as a clean window.
    # The malformed-POLICY_CUTOFF exit inside the helper cannot cross
    # the command substitution, so the helper prints the literal
    # "invalid" marker for that case and the caller fails the mode.
    cutoff_epoch="$(policy_cutoff_epoch_ms "$gh_bin" "$REPOSITORY")"
    if [ "$cutoff_epoch" = "invalid" ]; then
      exit 1
    fi
    runs_json=""
    page=1
    window_total=""
    fetched_total=0
    while [ "$page" -le "$MAX_PAGES" ]; do
      page_json=""
      # No quotes around the command substitution, and 2>&1 inside it so a
      # failed query's error text is captured in page_json. A failure is
      # fatal: the patrol must not report a false all-clear.
      #
      # The projection emits the page's own bookkeeping before the run
      # lines: `# page_runs <n>` (this page's in-class run count, after
      # the server-side event filter, so the stop condition compares
      # like with like) and, when the API response carries it,
      # `# window_total <n>` (the server-computed total_count for the
      # same window query, read by the cap check below). Both are
      # stripped from the page before the runs are appended.
      if ! page_json="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=startup_failure&event=pull_request_target&created=${since_iso}..*&per_page=${PER_PAGE}&page=${page}" \
        --jq '(if .total_count then "# window_total " + (.total_count | tostring) else empty end),
              (.workflow_runs
              | (. | length | "# page_runs " + tostring),
                (map([(.id | tostring), .name, .created_at, .head_branch // ""] | @tsv)
                | .[]))' 2>&1)"; then
        echo "startup_failure_patrol.sh: list-runs: gh api failed for repo=${REPOSITORY} page=${page}: ${page_json}" >&2
        exit 1
      fi
      # Marker lines are pagination bookkeeping, not runs: read them,
      # then strip them from the page before appending.
      page_lines="$(printf '%s\n' "$page_json" | sed -n 's/^# page_runs //p')"
      page_window_total="$(printf '%s\n' "$page_json" | sed -n 's/^# window_total //p')"
      if [ -n "$page_window_total" ]; then
        window_total="$page_window_total"
      fi
      # In-class runs collected so far, summed per page (page_lines is
      # the current page's in-class count): this is the number the cap
      # check below compares against the API's total_count, so it must
      # count every fetched page exactly once.
      fetched_total=$(( fetched_total + ${page_lines:-0} ))
      runs_json="${runs_json}$(printf '%s\n' "$page_json" | grep -v '^# \(page_runs\|window_total\) ')
"
      if [ "${page_lines:-0}" -lt "$PER_PAGE" ]; then
        break
      fi
      page=$((page + 1))
    done
    # The cap must not truncate silently (kubestellar-mcp#1515, the
    # port of homebrew-tap#905): when the walk consumed MAX_PAGES full
    # pages without a partial one, the window may hold more runs than
    # were fetched. The API's total_count (the same server-computed
    # field the tap's canary-run-count mode reads since its #903) is
    # the exact in-window in-class total, so when it exceeds the
    # fetched total the mode fails loudly with both numbers instead of
    # reporting a truncated window as complete - the burst body's
    # counts, the workflow's run_count and the PATROL_SUMMARY record
    # would all otherwise carry a ceiling as if it were the window. A
    # stub or API variant that omits total_count cannot be checked
    # this way; the walk is then reported unverified rather than
    # assumed complete, so no silent path remains either way.
    if [ "$page" -gt "$MAX_PAGES" ]; then
      # A non-numeric total_count marker (corrupt response, stub drift)
      # must not crash the comparison: treat it as absent so the
      # unverified-capped branch below reports it rather than a bash
      # arithmetic error mid-diagnostic.
      case "$window_total" in
        ''|*[!0-9]*) window_total="" ;;
      esac
      if [ -n "$window_total" ] && [ "$window_total" -gt "$fetched_total" ]; then
        echo "startup_failure_patrol.sh: list-runs: page cap truncated the window for repo=${REPOSITORY}: the API reports ${window_total} startup_failure pull_request_target runs since ${since_iso} but the ${MAX_PAGES}-page walk fetched only ${fetched_total}; raise MAX_PAGES (currently ${MAX_PAGES} pages x ${PER_PAGE} runs) so the patrol reports the whole window - the burst class's oldest runs, which establish burst duration, are the ones a cap drops first (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
      if [ -z "$window_total" ]; then
        echo "startup_failure_patrol.sh: list-runs: page cap reached for repo=${REPOSITORY} and the API response carried no total_count to verify the window against: fetched ${fetched_total} runs in ${MAX_PAGES} full pages; raise MAX_PAGES (currently ${MAX_PAGES} pages x ${PER_PAGE} runs) or verify the window total by hand - a capped walk must not report a truncated window as complete (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
    fi
    # Defense-in-depth window filter: the created= parameter already
    # bounds the server-side result, but the client-side datediff loop
    # keeps LOOKBACK_HOURS exactly authoritative (tests override it
    # without their fixtures caring) and guards against clock skew
    # between the runner and the API's created timestamps.
    since_epoch="$(date -u -d "${lookback_hours} hours ago" +%s)"
    while IFS="$(printf '\t')" read -r run_id wf_name created_at branch; do
      [ -n "$run_id" ] || continue
      created_epoch="$(date -u -d "$created_at" +%s 2>/dev/null)" || continue
      if [ "$created_epoch" -ge "$since_epoch" ] && \
         [ "$created_epoch" -ge "$cutoff_epoch" ]; then
        printf '%s\t%s\t%s\t%s\n' "$run_id" "$wf_name" "$created_at" "$branch"
      fi
    done <<EOF2
$runs_json
EOF2
}
patrol_run_patrol_body() {
    require REPOSITORY
    printf '## pull_request_target startup_failure burst\n\n'
    printf 'The scheduled Actions-API patrol found `pull_request_target` workflow runs that concluded `startup_failure` in the last %s hours.\n\n' "$lookback_hours"
    printf '| Detail | Value |\n'
    printf '|--------|-------|\n'
    printf '| **Repository** | `%s` |\n' "$REPOSITORY"
    printf '| **Detected** | %s |\n' "$now"
    if [ -n "${PATROL_RUN_URL:-}" ]; then
      printf '| **Patrol run** | %s |\n' "$PATROL_RUN_URL"
    fi
    printf '\n'
    run_count=0
    branch_summary=""
    while IFS="$(printf '\t')" read -r run_id wf_name created_at branch; do
      [ -n "$run_id" ] || continue
      if [ "$run_count" -eq 0 ]; then
        printf '| Run | Workflow | Created | Branch |\n'
        printf '|-----|----------|---------|--------|\n'
      fi
      # wf_name and branch are escaped: both can carry markdown
      # metacharacters, and branch is attacker-chosen via a PR source
      # branch (Git ref-name rules allow backticks, pipes, brackets,
      # <, > and &). run_id and created_at come from the API and are
      # inert.
      printf '| [%s](https://github.com/%s/actions/runs/%s) | %s | %s | `%s` |\n' \
        "$run_id" "$REPOSITORY" "$run_id" "$(md_escape_field "$wf_name")" \
        "$created_at" "$(md_escape_field "$branch")"
      run_count=$((run_count + 1))
      if ! grep -qxF "$branch" <<< "$branch_summary"; then
        branch_summary="${branch_summary}${branch}
"
      fi
    done
    branch_count="$(printf '%s' "$branch_summary" | grep -c .)"
    printf '\n**%s run(s) across %s branch(es).**\n\n' \
      "$run_count" "$branch_count"
    printf 'Follow the incident-class section of the MCP Server Operations runbook (https://github.com/%s/blob/main/runbooks/mcp-server-operations/ci-incidents-and-escalation.md#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows): correlate across sibling repositories before changing anything, verify the burst signature, and do not change any `.github/workflows/` file in response to a sibling-correlated burst.\n\n' "$REPOSITORY"
    printf -- '---\n'
    printf '*This issue was automatically created by the startup-failure patrol workflow.*\n'
}
patrol_run_clean_window_body() {
    # The resolution half of the burst-tracking issue's close condition:
    # the burst half was always covered (the steps above), but "and a
    # patrol window reports a clean pass" (the runbook's
    # collateral-close section) had no detector - on a clean window
    # every one of those steps is skipped, so the issue waited forever
    # for an all-clear the patrol never delivered. The workflow calls
    # this mode from its clean-window resolution step (run_count == 0 &&
    # an open dedup issue exists) and posts the body as one comment.
    # The issue is not closed here: a human closes it with this
    # evidence, keeping a person in the loop on ending an incident.
    # Mirrors the landed kubestellar/homebrew-tap implementation
    # (clean-window-body mode, PR #879), the hardened sibling this
    # patrol's script half was cut from.
    require REPOSITORY
    printf '## Clean window: pull_request_target startup_failure burst\n\n'
    printf 'The scheduled Actions-API patrol found **zero** `pull_request_target` workflow runs that concluded `startup_failure` in the last %s hours.\n\n' "$lookback_hours"
    printf '| Detail | Value |\n'
    printf '|--------|-------|\n'
    printf '| **Repository** | `%s` |\n' "$REPOSITORY"
    printf '| **Clean window reported** | %s |\n' "$now"
    if [ -n "${PATROL_RUN_URL:-}" ]; then
      printf '| **Patrol run** | %s |\n' "$PATROL_RUN_URL"
    fi
    printf '\n'
    printf "This is the close condition this issue was waiting on: the runbook's collateral-close section keeps the auto-filed burst issue open until the burst clears **and** a patrol window reports a clean pass. Both halves now hold: the burst steps of the patrol stopped firing, and this run's %s-hour lookback found no in-class run.\n\n" "$lookback_hours"
    printf "A maintainer can close this issue with this comment as the evidence (the patrol deliberately does not close it itself, so ending an incident stays a human act). If the burst recurs, the patrol files or comments on this issue again within its next %s-hour window.\n\n" "$lookback_hours"
    printf -- '---\n'
    printf '*This comment was automatically created by the startup-failure patrol workflow.*\n'
}
patrol_run_patrol_summary() {
    # The single-line, machine-readable outcome record for the patrol
    # run itself, emitted on every exit path (the workflow calls this
    # from an if: always() final step). Without it a clean window, a
    # detected burst and a dead query are indistinguishable in the job
    # log: the patrol is the ONLY detector for this burst class (see
    # the workflow header), so its own outcome record is the one place
    # a silently skipped or failing patrol would otherwise leave
    # nothing grep-able behind. run_count keeps its caller-given form -
    # 0 for a clean window, N for a burst, or the literal "unknown"
    # after a failed query - and is forced through the string type so
    # "unknown" cannot be read as a clean zero by anything parsing the
    # record numerically. The key order is the stable grep marker.
    # A query_error (or an unexpected status value) must not read as a
    # passing patrol: the record is emitted first (so the failure is
    # still grep-able), then the exit status carries it to the job
    # conclusion. Mirrors the landed kubestellar/homebrew-tap
    # implementation (patrol-summary mode via its lib_emit_summary.sh,
    # PR #845); this repository has no shared emit-summary lib, so this
    # mode owns its one-line JSON emission itself.
    require REPOSITORY
    require PATROL_STATUS
    require RUN_COUNT
    # The action leg's fail-fast vocabulary check (mcp #1818, the
    # #1595 shape canary-summary carries for every one of its legs):
    # the leg is the one grep-able word distinguishing a clean
    # window, a filing and a dead query, and the workflow's binding
    # is the only writer - a typo'd rebind (clean-window-notracker,
    # file instead of filed) would otherwise emit a corrupted record
    # on every run with nothing red, because nothing validated the
    # leg and no suite pinned the vocabulary. Out-of-vocabulary
    # values exit 1 BEFORE any emission: a partial record is worse
    # than none (the exact contract the canary mode documents), so
    # the refusal shape matches it. The closed set is the shared
    # PATROL_ACTION_VOCABULARY constant (patrol-common.sh), the
    # workflow's actual binding set plus the unbound default - not
    # the usage block's old snake_case set, which named four values
    # no wiring ever emitted.
    patrol_action="${PATROL_ACTION:-unknown}"
    case "$patrol_action" in
      unknown|skipped|commented|filed|comment|clean-window-all-clear|clean-window-no-tracker) ;;
      *)
        echo "startup_failure_patrol.sh: patrol-summary: PATROL_ACTION must be one of ${PATROL_ACTION_VOCABULARY} (got '${patrol_action}')" >&2
        exit 1
        ;;
    esac
    # The status/action coherence cross-checks (the #1595/#1599 pair
    # canary-summary carries): a measured status pins what its action
    # leg may say, because the workflow writes the action on the exit
    # path its measurement selected - a pass only reaches the
    # clean-window arms, a burst only the filing arms, and a dead
    # query cannot have done anything about a window it never read.
    # An unknown action with a measured status is a dropped binding,
    # not a did-nothing reading (the absent-measurement polarity).
    # `comment` stays accepted on burst for a hand-run record (the
    # pre-validation corpus's comment word) - the workflow binds
    # commented, but the by-hand command in the runbook predates the
    # kebab-case set and refusing it would break the documented
    # manual backstop without a runbook flip this change does not
    # carry.
    if [ "$PATROL_STATUS" = "query_error" ]; then
      case "$patrol_action" in
        skipped|unknown) ;;
        *)
          echo "startup_failure_patrol.sh: patrol-summary: a query_error PATROL_STATUS requires PATROL_ACTION skipped or unknown (got '${patrol_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$PATROL_STATUS" = "pass" ]; then
      case "$patrol_action" in
        clean-window-all-clear|clean-window-no-tracker|unknown) ;;
        *)
          echo "startup_failure_patrol.sh: patrol-summary: a pass PATROL_STATUS requires a clean-window PATROL_ACTION (got '${patrol_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$PATROL_STATUS" = "burst" ]; then
      case "$patrol_action" in
        commented|filed|comment|unknown) ;;
        *)
          echo "startup_failure_patrol.sh: patrol-summary: a burst PATROL_STATUS requires a filing PATROL_ACTION (got '${patrol_action}')" >&2
          exit 1
          ;;
      esac
    fi
    printf 'PATROL_SUMMARY: {"status":"%s","run_count":"%s","lookback_hours":%s,"action":"%s"}\n' \
      "$PATROL_STATUS" "$RUN_COUNT" "$lookback_hours" "$patrol_action"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Patrol summary\n\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| status | run_count | lookback_hours | action |\n' >> "$GITHUB_STEP_SUMMARY"
      printf '|--------|-----------|----------------|--------|\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| %s | %s | %s | %s |\n' \
        "$PATROL_STATUS" "$RUN_COUNT" "$lookback_hours" "$patrol_action" \
        >> "$GITHUB_STEP_SUMMARY"
    fi
    if [ "$PATROL_STATUS" != "pass" ] && [ "$PATROL_STATUS" != "burst" ]; then
      exit 1
    fi
}
