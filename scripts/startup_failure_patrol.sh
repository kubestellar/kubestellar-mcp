#!/bin/bash
# scripts/startup_failure_patrol.sh - the tested half of the scheduled
# Actions-API patrol for the correlated `pull_request_target`
# `startup_failure` burst class (runbooks/mcp-server-operations.md,
# "Incident class: correlated startup_failure bursts across all
# pull_request_target workflows", response step 5).
#
# Why this exists: a `workflow_run`-triggered arm can never observe a
# source run that concluded `startup_failure` - GitHub does not start
# the downstream run for such a source (kubestellar/console-kb#3980;
# in this repository, 22 post-merge exposures of the alert watch list
# produced 81 downstream alert runs, all skipped, zero issues) - so no
# watch-list addition to an existing monitor can detect this class.
# The only viable detector is a scheduled workflow querying the Actions
# API over a lookback window, which is what
# .github/workflows/startup-failure-patrol.yml runs (when it lands;
# issue #1440 carries its exact replacement text, because the lane
# that lands this script cannot push workflow files). This script is
# its tested half: the query, the window filter and the body rendering live
# here, not inline in the workflow, mirroring how the landed sibling
# implementations in kubestellar/homebrew-tap and
# kubestellar/console-marketplace structure theirs.
#
# Modes:
#   startup_failure_patrol.sh list-runs
#     Queries the Actions API for runs concluded `startup_failure` in
#     this repository, filters to the documented burst class (event
#     `pull_request_target`) and to the last LOOKBACK_HOURS hours
#     (default 26, slightly more than a day so a daily patrol never
#     misses a burst that straddles two patrol runs), and prints one
#     TSV line per run: `<run-id>\t<workflow-name>\t<created-at>\t<branch>`.
#     Prints nothing (exit 0) when the window is clean.
#   startup_failure_patrol.sh patrol-body
#     Renders the markdown body for the burst issue from the TSV on
#     stdin (the output of list-runs): the lookback window, the run
#     count, the run table, and the runbook link.
#
# Required env vars:
#   REPOSITORY        - e.g. "kubestellar/kubestellar-mcp" (both modes)
# Optional:
#   LOOKBACK_HOURS    - lookback window for list-runs / window line in
#                       the body (default 26)
#   GH                - override the gh binary (used by tests)
#   NOW               - override the timestamp line (used by tests)
#   PATROL_RUN_URL    - link to the patrol run itself, appended to the
#                       body when set (used by the workflow)
#
# list-runs exit status: 0 on a successful query whether or not any runs
# were found (an empty window is a clean window, not a failure), 1 on a
# failed query so a dead patrol never reports a false all-clear.
# patrol-body exit status: 0 on success, 1 on missing env var.
#
# Pagination: pages are fetched until one returns fewer than PER_PAGE
# runs (that partial page is the last), capped at MAX_PAGES so a
# pathological result set cannot loop a scheduled job forever. The
# 2026-12-04 burst put 82 in-window runs in this repository and the
# 2026-12-05 recurrence more than that org-wide; a single per_page=100
# page is not a safe ceiling, and the window is ALSO passed server-side
# (created=<since>..*) so a page is bounded to the window by the API
# rather than by newest-first ordering.
#
# Stdout-only structured output: no exporter, metrics backend, or
# off-box data flow is added.

# shellcheck disable=SC2016  # literal backtick/markdown strings in single quotes, not variable expansion
set -uo pipefail

mode="${1:-}"
now="${NOW:-$(date -u '+%Y-%m-%d %H:%M UTC')}"
lookback_hours="${LOOKBACK_HOURS:-26}"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=scripts/md_escape.sh
. "$repo_root/scripts/md_escape.sh"

require() {
  local var_name="$1"
  if [ -z "${!var_name:-}" ]; then
    echo "startup_failure_patrol.sh: missing required env var $var_name" >&2
    exit 1
  fi
}

case "$mode" in
  list-runs)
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
    runs_json=""
    page=1
    while [ "$page" -le "$MAX_PAGES" ]; do
      page_json=""
      # No quotes around the command substitution, and 2>&1 inside it so a
      # failed query's error text is captured in page_json. A failure is
      # fatal: the patrol must not report a false all-clear.
      if ! page_json="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=startup_failure&event=pull_request_target&created=${since_iso}..*&per_page=${PER_PAGE}&page=${page}" \
        --jq '.workflow_runs
              | map([(.id | tostring), .name, .created_at, .head_branch // ""] | @tsv)
              | .[]' 2>&1)"; then
        echo "startup_failure_patrol.sh: list-runs: gh api failed for repo=${REPOSITORY} page=${page}: ${page_json}" >&2
        exit 1
      fi
      runs_json="${runs_json}${page_json}
"
      page_lines="$(printf '%s' "$page_json" | grep -c . || true)"
      if [ "$page_lines" -lt "$PER_PAGE" ]; then
        break
      fi
      page=$((page + 1))
    done
    # Defense-in-depth window filter: the created= parameter already
    # bounds the server-side result, but the client-side datediff loop
    # keeps LOOKBACK_HOURS exactly authoritative (tests override it
    # without their fixtures caring) and guards against clock skew
    # between the runner and the API's created timestamps.
    since_epoch="$(date -u -d "${lookback_hours} hours ago" +%s)"
    while IFS="$(printf '\t')" read -r run_id wf_name created_at branch; do
      [ -n "$run_id" ] || continue
      created_epoch="$(date -u -d "$created_at" +%s 2>/dev/null)" || continue
      if [ "$created_epoch" -ge "$since_epoch" ]; then
        printf '%s\t%s\t%s\t%s\n' "$run_id" "$wf_name" "$created_at" "$branch"
      fi
    done <<EOF2
$runs_json
EOF2
    ;;
  patrol-body)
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
    printf 'Follow the incident-class section of the MCP Server Operations runbook (https://github.com/%s/blob/main/runbooks/mcp-server-operations.md#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows): correlate across sibling repositories before changing anything, verify the burst signature, and do not change any `.github/workflows/` file in response to a sibling-correlated burst.\n\n' "$REPOSITORY"
    printf -- '---\n'
    printf '*This issue was automatically created by the startup-failure patrol workflow.*\n'
    ;;
  *)
    echo "startup_failure_patrol.sh: unknown mode '$mode' (expected list-runs|patrol-body)" >&2
    exit 1
    ;;
esac
