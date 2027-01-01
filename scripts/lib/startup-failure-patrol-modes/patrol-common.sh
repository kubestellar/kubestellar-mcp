#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/patrol-common.sh
#
# Shared scaffold for the startup_failure_patrol.sh mode modules
# (issue #1796, the patrol split): the required-env refusal, the
# shared 409/404 cancel-status classification, the tracker-title and
# clean-window-heading constants, the canary-record action-leg
# vocabularies, the event-caller watch table, and the burst-cutoff
# resolver. Everything here stood verbatim in the pre-split monolith
# between the setup block and the `case "$mode"` dispatch; the split
# moves it once, unchanged, so the mode bodies and the drift suites
# that pin these helpers keep reading the same shapes.
#
# This file is SOURCED, never executed: it carries no main dispatch
# and no exit path of its own (require/policy_cutoff_epoch_ms are the
# callers' exit paths). The entry sources it before the dispatch, and
# every mode module may rely on its functions and constants being in
# scope, exactly as the case arms could when they all lived in one
# file. The one-shell-instance contract is load-bearing: the patrol's
# stdout/stderr and its exit status stay the entry script's own, so
# every workflow capture (`RUNS=$(scripts/startup_failure_patrol.sh
# list-runs)`) and every suite assertion over output and exit codes
# is unchanged by the split.
# shellcheck disable=SC2034  # the constants here are read by the other sourced modules (one shell instance - the #1796 split's sourcing contract)


# require <var_name>
# The required-env refusal every mode shares: missing means exit 1
# with the var named on stderr (a mode that cannot read its config
# must never run half-configured - the same polarity the query
# contracts carry).
require() {
  local var_name="$1"
  if [ -z "${!var_name:-}" ]; then
    echo "startup_failure_patrol.sh: missing required env var $var_name" >&2
    exit 1
  fi
}

# classify_cancel_status <gh-stderr-text>
# The shared 409/404/other classification behind the cancel mode's
# status rails (issue #1599) and the residue re-measure's cancel probe
# (the console #25807 / docs #7947 sibling port): both modes must read
# the SAME cancel-endpoint answer the same way, or the sweep could
# refuse a run the re-measure reads as still actionable (or vice
# versa), splitting the tracker's record from its own alarm. The rails
# are anchored to the HTTP status line gh prints (`gh: Conflict (HTTP
# 409)`), not bare substrings (the console #25788 optional step 4, the
# docs #7947 port): an unanchored /409|Conflict|already/ shape counted
# ANY error text mentioning "Conflict" - including a live 500 whose
# hint carries the word - as a refusal, silently dropping a failed
# cancel from the sweep's failure count. Only a 409 answer classifies
# as `refused` (a refusal the server still lists queued: terminal
# residue the endpoint cannot move), only a 404 as `gone`, and every
# other answer as `other` (a live cancel path or an outright failure -
# the CALLER owns what that means: the sweep reds, the re-measure
# counts the run as remaining).
classify_cancel_status() {
  case "$1" in
    *"HTTP 409"*)
      printf 'refused\n'
      ;;
    *"HTTP 404"*)
      printf 'gone\n'
      ;;
    *)
      printf 'other\n'
      ;;
  esac
}

# The burst tracker's stable title (the patrol's own dedup key) and the
# clean-window all-clear heading the clean-window-body mode renders.
# Both live here, beside the only two modes that read them, so the
# audit's classification key and the renderer it validates against
# cannot drift apart (the console-kb spec 9 rule: one shared constant,
# cross-pinned by the test suite).
BURST_TRACKER_TITLE="Workflow failure: pull_request_target startup_failure burst"
CLEAN_WINDOW_HEADING="## Clean window: pull_request_target startup_failure burst"

# The canary-summary record's action-leg vocabularies (the mcp #1595
# class, the same shape the patrol-summary mode's PATROL_ACTION
# derivation carries): the record must name what each alarm arm DID,
# not only what it measured. STUCK_ACTION keys on the stuck step's
# outcome; `none` is a MEASURED clean window (the step ran, found
# zero, filed nothing), `issue`/`comment` are the alarm branch's
# filings, `cancel_clean` is the self-heal sweep's cleared exit (the
# step detected, swept, re-measured zero and exited green - a
# measured action, not an absent one), and `unknown` is the unbound
# default. `cancel_clean` is stuck-only: the unvalidated class has no
# sweep (the PR already merged, the runs cannot start now). The
# polarity rule every leg carries applies: `none` is never the
# absent-binding default - an unbound leg reads `unknown`, so a
# dropped binding surfaces as unmeasured, not as an all-clear.
STUCK_ACTION_VOCABULARY="none|issue|comment|cancel_clean|unknown"
UNVALIDATED_ACTION_VOCABULARY="none|issue|comment|unknown"
# The event-caller arm's action leg (#1712, the kb #4311 port, the
# #1595 shape one window over): the same closed vocabulary the stuck
# arm carries, including `cancel_clean` - the class has no sweep, but
# the reserved word keeps the arm's vocabulary identical to the
# shared STUCK_ACTION_VOCABULARY shape the stuck step's binding
# writes, so a future wiring edit cannot mis-bind one for the other
# and pass validation. `none` is a MEASURED clean window (the step
# ran, found zero, filed nothing), `issue`/`comment` the alarm
# branch's filings, `unknown` the unbound default - never `none`.
EVENT_CALLER_ACTION_VOCABULARY="none|issue|comment|cancel_clean|unknown"
# The fold-outcome window's legs (kubestellar-mcp#1830, the #1595
# shape two windows over; the record half of the fold-outcome step
# PR #1822 landed without): the status vocabulary mirrors the fold
# script's own UNRELEASED_FOLD_SUMMARY status field, which the
# canary's `Check the fold reached main (no armed pre-flight gate)`
# step prints as its two exit paths ("fold outcome: clean" on exit
# 0, "fold outcome: PENDING" on the exit-1 alarm branch that files
# the armed-gate tracker). `pending` is the armed-gate reading -
# bullets remain under [Unreleased] with a staged section present,
# the state the weekly stable's Changelog pre-flight reds on. The
# action vocabulary is the shared arm-leg set: `none` a measured
# clean gate, `issue`/`comment` the alarm branch's filings (the
# step dedups through select-tracker, so both paths exist), and
# `unknown` the unbound default - never `none`. `cancel_clean` is
# reserved (no sweep exists for the armed-gate class - the remedy
# is a fold PR, not a cancel), the same reservation the
# event-caller vocabulary carries. The polarity rule every leg
# carries applies: until the workflow half lands its
# FOLD_OUTCOME_* bindings, the legs read `unknown` on every record
# (an absent measurement, never an all-clear).
FOLD_OUTCOME_STATUS_VOCABULARY="unknown|clean|pending"
FOLD_OUTCOME_ACTION_VOCABULARY="none|issue|comment|cancel_clean|unknown"
# The stuck-inprogress window's legs (issue #1865, the #1830 shape one
# window over; the record half of the stuck-inprogress-count mode's
# workflow wiring, refiled there after #1854's closing keyword orphaned
# #1853's spec): the status vocabulary is the count mode's own two-line
# stdout contract (`status=clean|detected`), plus `query_error` for the
# dead-query mapping the workflow's derivation assigns a failed step
# with no status output - the same derivation shape the stuck-queued
# and event-caller status legs carry. The action vocabulary is the
# shared arm-leg set MINUS `cancel_clean`: the class has no self-heal
# sweep, and that absence is the vocabulary's own safety property - a
# run whose jobs still run is a runner-capacity wait and must NOT be
# cancelled (the runbook's jobs-endpoint discriminator), so no
# automation-side clear exists to record, and a mis-binding that tried
# to write `cancel_clean` here fails vocabulary validation instead of
# passing silently. `none` is a MEASURED clean window (the step ran,
# found zero, filed nothing), `issue`/`comment` the alarm branch's
# filings, `unknown` the unbound default - never `none`. The polarity
# rule every leg carries applies: until the workflow half lands its
# STUCK_INPROGRESS_* bindings (the spec on #1865), the legs read
# `unknown` on every record (an absent measurement, never an
# all-clear).
STUCK_INPROGRESS_STATUS_VOCABULARY="unknown|clean|detected|query_error"
STUCK_INPROGRESS_ACTION_VOCABULARY="none|issue|comment|unknown"

# The patrol-summary mode's own action leg (mcp #1818, the #1595
# shape applied to the PATROL_SUMMARY record): the workflow's
# summary step binds PATROL_ACTION from the burst steps' outcomes -
# commented/filed on burst arms, clean-window-all-clear/
# clean-window-no-tracker on clean-window arms, skipped on a dead
# query - and the unbound default is the literal unknown (never
# none: an absent measurement is not a measured did-nothing, the
# same absent-measurement polarity every action leg carries). The
# kebab-case clean-window-* values are the workflow's actual
# binding set, not the usage block's old snake_case guess (the
# drift this constant closes). `comment` (snake_case, burst-only)
# is the documented by-hand command's word: the runbook's manual
# backstop predates the kebab-case set, so the mode accepts it on a
# burst window rather than breaking the backstop; the workflow
# binds the kebab-case `commented`. The case spelling in
# patrol_run_patrol_summary mirrors the members exactly.
PATROL_ACTION_VOCABULARY="unknown|skipped|commented|filed|comment|clean-window-all-clear|clean-window-no-tracker"

# The watch table for the event-caller-failure-count mode (#1712,
# the kb #4311 port, widened to the seven-member class by #1715
# and to eight by the tap-#1294-ported dispatch widening):
# the eight event-triggered workflows that delegate their entire
# job body to kubestellar/infra reusables at pinned SHAs and whose
# EVENT-TRIGGERED runs sit outside every startup-failure detector
# this repository runs. Two columns, both load-bearing:
#   file - the .github/workflows/<file> the drift suite joins on
#          (a deleted workflow file leaves a stale entry);
#   name - the workflow's top-level `name:` value, the field the
#          Actions API's runs endpoint reports and the mode's --jq
#          projection filters on (NOT the file name: the projection
#          keys on API names, the same split the burst class's
#          server-side event filter established; `?workflow_id=`
#          would need one call per watched workflow).
# Why these eight and not pr-verifier (the other
# pull_request_target infra caller): the class boundary
# keys on the EVENT a run fired on, not on the workflow's whole
# trigger set. A workflow whose only event triggers are
# `pull_request_target` (pr-verifier) has every
# event-driven run inside the patrol's burst projection
# (PATROL_EVENT, event=pull_request_target) and its 26-hour window,
# so list-runs already counts them. But a workflow that ALSO fires
# on `issues` (greetings, ai-fix - both added by #1715) has those
# runs dropped by the same server-side event filter: the burst
# projection's claim over them covers only their
# pull_request_target runs, never their `issues` ones, and the
# notify-job health watch reads only scheduled workflows while the
# liveness legs count the same - the exact four-layer blindness
# #1712 files, which #1712's own analysis originally scoped too
# narrowly by excluding any workflow carrying a
# pull_request_target trigger at all (#1715, the #1712 review's
# out-of-scope finding), and the #1294-ported widening added
# copilot-automation.yml for the same reason one layer over: a
# `workflow_dispatch` trigger produces dispatch runs the burst
# projection's event filter drops exactly like an `issues` run,
# so a prt-plus-dispatch caller is in class for its dispatched
# runs (no dispatched copilot-automation startup_failure run
# exists on record - the member is preventive). The class has confirmed instances in this
# repository on both sides of the widening: assignment-helper runs
# 47900382094 and 47900949422 (2026-12-07T19:2xZ, inside the Dec
# 5-7 burst window's run) both concluded startup_failure with the
# zero-jobs signature and nothing automated filed for either, and
# the #1715 widening's own: Greetings run 47900936443 and AI Fix
# with Copilot run 47900850232 (both 2026-12-07T19:3xZ,
# event=issues, conclusion=startup_failure) sat in the same hole.
# Pinned in BOTH directions by the drift suite
# scripts/__tests__/event-caller-watch-table-drift.test.sh: an
# entry whose file or name no longer matches the workflow tree
# fails, and a ninth event-triggered infra-delegating caller
# whose event runs no other detector covers lands un-enumerated.
EVENT_CALLER_WATCH_TABLE="add-help-wanted.yml|Add Help Wanted Label
ai-fix.yml|AI Fix with Copilot
assignment-helper.yml|Assignment Helper
copilot-automation.yml|Copilot PR Automation
copilot-dco.yml|Copilot DCO
feedback.yml|Feedback Wanted
greetings.yml|Greetings
label-helper.yml|Label Helper"

# The watch table's name column as a jq JSON array literal, built
# from the table itself (not hand-copied) so the projection's
# membership set cannot drift from the table the drift suite pins.
# The mode inlines this literal into its --jq projection.
EVENT_CALLER_WATCH_NAMES_JQ="$(printf '%s\n' "$EVENT_CALLER_WATCH_TABLE" | awk -F'|' '{printf "%s\"%s\"", (NR>1 ? "," : ""), $2}' | sed 's/^/[/; s/$/]/')"

# The burst class the patrol scopes to (the cutoff's event).
PATROL_EVENT="pull_request_target"
# Fallback burst cutoff (ISO-8601, whole seconds UTC), used only when
# neither the repository's Actions policy API nor POLICY_CUTOFF yields
# an instant: the earliest activation instant recorded for the fleet's
# "Allow pull_request_target for PR automation workflows" policies
# (2026-12-09T15:27:20Z), so a run created before the remediation can
# never re-file a settled burst even on a runner whose token cannot
# read the policies endpoint (this lane's token cannot: the endpoint
# needs an admin-scoped read the repository GITHUB_TOKEN lacks, which
# is why the fallback is loud, not silent).
DEFAULT_POLICY_CUTOFF_ISO="2026-12-09T15:27:20Z"

# policy_cutoff_epoch_ms <gh_bin> <repository>
# Resolves the burst cutoff, in epoch seconds, that list-runs filters
# the window against (the console #25668 canonical fix, ported to this
# shell copy). Resolution order:
#   1. Policy activation (primary): read
#      repos/<owner>/<repo>/actions/policies, then each policy's detail
#      for its allowed_events, and take the EARLIEST created_at among
#      active policies that allow $PATROL_EVENT. Earliest, not latest,
#      so a later enabling policy cannot push the cutoff past genuine
#      post-activation failures.
#   2. POLICY_CUTOFF env (fallback 1): an ISO-8601 instant. A malformed
#      value fails the patrol (exit 1) instead of widening the window -
#      reading it as "no cutoff" would re-open the re-filing bug, the
#      same contract LOOKBACK_HOURS carries.
#   3. DEFAULT_POLICY_CUTOFF_ISO (fallback 2), logged on stderr because
#      a silent fallback would hide a token-permission change that
#      quietly pins the cutoff to the built-in default.
# The policy lookup is best-effort BY DESIGN: the policies endpoint is
# not readable by the repository token the patrol runs with (a 403 is
# the expected live shape), so a failed lookup falls back loudly and
# the patrol still runs with the recorded instant - it never widens
# the window and never dies on the 403.
policy_cutoff_epoch_ms() {
  local gh_bin="$1" repository="$2" policy_ids detail_tsv earliest_ms ms
  earliest_ms=""
  # The list projection emits one line per policy: `id\tcreated_at`.
  # A failed or unparsable lookup is NOT fatal here (the policies
  # endpoint needs an admin-scoped read the repository token lacks, so
  # a 403 is the expected live shape on the runner): the fallbacks
  # below carry the window, loudly.
  if policy_ids="$("$gh_bin" api "repos/${repository}/actions/policies" \
      --jq '(.policies // []) | map([(.id | tostring), (.created_at // "")] | @tsv) | .[]' 2>/dev/null)"; then
    # Walk each policy's detail for its allowed_events (the list
    # endpoint omits the rules array, where the allow-list lives). The
    # detail projection emits one line per rule that allows the event:
    # `created_at\tenforcement` - so a policy without an allowing
    # restrict_action_events rule contributes no line at all.
    while IFS="$(printf '\t')" read -r policy_id _list_created; do
      [ -n "$policy_id" ] || continue
      # One detail read per policy: the projection emits exactly one
      # `created_at	enforcement	allows` line, where the third field
      # is the event name ONLY when a restrict_action_events rule's
      # allow-list names it (the collected stream is empty otherwise,
      # and join of an empty array is the empty string), so a policy
      # that does not allow the event still yields a parseable line
      # with an empty third field.
      detail_tsv="$("$gh_bin" api \
        "repos/${repository}/actions/policies/${policy_id}" \
        --jq "[.created_at, .enforcement, ([(.rules // []) | map(select(.type == \"restrict_action_events\") | (.parameters.allowed_events // []) | .[]) | .[] | select(. == \"${PATROL_EVENT}\")] | join(\"\"))] | @tsv" 2>/dev/null || true)"
      if [ -n "$detail_tsv" ]; then
        local pol_created pol_enforcement allows
        pol_created="$(printf '%s' "$detail_tsv" | cut -f1)"
        pol_enforcement="$(printf '%s' "$detail_tsv" | cut -f2)"
        allows="$(printf '%s' "$detail_tsv" | cut -f3)"
        if [ "$pol_enforcement" = "active" ] && [ "$allows" = "$PATROL_EVENT" ]; then
          ms="$(date -u -d "$pol_created" +%s 2>/dev/null)" || ms=""
          if [ -n "$ms" ] && [ "$ms" -gt 0 ] 2>/dev/null; then
            if [ -z "$earliest_ms" ] || [ "$ms" -lt "$earliest_ms" ]; then
              earliest_ms="$ms"
            fi
          fi
        fi
      fi
    done <<EOF3
$(printf '%s\n' "$policy_ids")
EOF3
  else
    echo "startup_failure_patrol.sh: list-runs: policy lookup failed for repo=${repository}; falling back to POLICY_CUTOFF / ${DEFAULT_POLICY_CUTOFF_ISO}" >&2
  fi
  if [ -n "$earliest_ms" ]; then
    printf '%s\n' "$earliest_ms"
    return 0
  fi
  # Loud in both fallback arms: a silent one would hide a token change
  # or a policy edit that quietly pins the cutoff to the fallback.
  if [ -z "${POLICY_CUTOFF:-}" ]; then
    echo "startup_failure_patrol.sh: list-runs: no active policy allows ${PATROL_EVENT} in repo=${repository}; using the recorded activation instant ${DEFAULT_POLICY_CUTOFF_ISO}" >&2
  else
    echo "startup_failure_patrol.sh: list-runs: no active policy allows ${PATROL_EVENT} in repo=${repository}; falling back to POLICY_CUTOFF / ${DEFAULT_POLICY_CUTOFF_ISO}" >&2
  fi
  if [ -n "${POLICY_CUTOFF:-}" ]; then
    # A parse failure is the only invalid shape: epoch 0 (1970-01-01) is
    # a legitimate "disable the cutoff" value the window-filter tests
    # use, so emptiness (not smallness) is the refusal condition.
    ms="$(date -u -d "${POLICY_CUTOFF}" +%s 2>/dev/null)" || ms=""
    case "$ms" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: invalid POLICY_CUTOFF '${POLICY_CUTOFF}' (expected an ISO-8601 instant)" >&2
        printf 'invalid\n'
        return 0
        ;;
    esac
    printf '%s\n' "$ms"
    return 0
  fi
  date -u -d "${DEFAULT_POLICY_CUTOFF_ISO}" +%s
}
