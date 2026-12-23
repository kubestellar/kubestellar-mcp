#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/dedup.sh
#
# The tracker-state family: audit-tracker-closes (the close-event
# observer for the burst tracker's close contract), ensure-label
# (the incident-template labeling half) and select-tracker (the
# dedup-selection leg four alerting sites share). Moved verbatim
# from the pre-split `case "$mode"` dispatch (issue #1796, the
# patrol split).
#
# Sourced, never executed: the arms run in the entry script's own
# shell, so the verdict/label/number stdout contracts are unchanged
# by the split.

patrol_run_audit_tracker_closes() {
    # The post-hoc close-event observer for the tracker-state contract
    # (the console-kb spec 9 port, #1502's reopen ask): a closed
    # burst-tracking issue is compliant only when its comment timeline
    # carries the clean-window all-clear the clean-window-body mode
    # renders. Whatever closed it - a PR-body closing keyword, the
    # PR-claim metadata sweep over a merged PR, a Development-side
    # connection, or the silent no-comment close the runbook's Dec-7/8
    # record documents (three instances on this tracker line alone) -
    # the audit reports the violation, so the collateral-close war is
    # observable by more than a lane reading the tracker by hand.
    #
    # The audit judges EVERY close a tracker's history carries, not
    # only the finally-closed state (#1533, the console-kb #4131
    # contract ported): a collateral-closed tracker that a lane
    # reopens - the established remediation for the class, and what
    # happened to this tracker line all week - returns to
    # state=open, vanishes from the closed-only listing, and takes its
    # past closes with it, while the events endpoint still carries
    # every one of them. Measured 2026-12-10 on this repository: the
    # Dec-9 patrol run audited 2 finally-closed trackers (2 verdicts)
    # while the API's event history held 14 close events across 3
    # trackers - including all 4 on the then-live, reopened #1502,
    # the one tracker the burst actually ran on. The audit therefore
    # walks an open listing beside the closed one (deduped by number,
    # closed walk first, so a close landing between the two reads
    # judges a tracker once) and reads each tracker's close-event
    # history, emitting one verdict per close event; a state=closed
    # tracker whose event history returns no close events (endpoint
    # lag) falls back to the listing's closed_at so the
    # finally-closed verdicts cannot silently disappear.
    #
    # Every walk pages to its end with a loud page cap (the #1515
    # polarity rule: a truncated read must never read as a clean
    # audit). Historical violations are reported and exit 0 -
    # recorded facts, not gate regressions; only a failed query exits
    # 1, so a dead query can never read as a clean audit.
    require REPOSITORY
    gh_bin="${GH:-gh}"
    LISTING_PAGE_SIZE=100
    LISTING_PAGE_CAP=50
    # Per-tracker comment read page size (the #1520 fix, console-kb
    # #4118's contract applied to this port): a page that comes back
    # exactly full can hold more comments past page 1, and the
    # all-clear the classification keys on can be among them, so a
    # possibly truncated timeline is refused below instead of judged -
    # the same truncation-polarity rule the listing walk's cap and the
    # list-runs window cap (#1515) carry. Measured 2026-12-08 on this
    # repository's closed tracker chain: 5-15 comments per tracker,
    # far below the page size.
    COMMENTS_PAGE_SIZE=100
    # Per-tracker close-event history page size and cap (the #1533
    # walk): the events endpoint carries every label churn,
    # cross-reference and timeline event, not only closes (measured
    # 2026-12-10: 46 events on #1502, 28 on #1472, 21 on #1463, and
    # the burst days churned faster), so the history is walked with a
    # loud cap rather than assumed short. A missed close event is a
    # missed verdict, so a history still full at the cap fails loudly
    # instead of auditing a possibly-truncated read - the same
    # polarity the listing walk's cap carries.
    EVENTS_PAGE_SIZE=100
    EVENTS_PAGE_CAP=20
    trackers_found=0
    closes_judged=0
    violations=0
    audit_records=""
    # The tracker accumulator, one TSV line per tracker:
    # <number>\t<closed_at-or-empty>\t<state>. Both listing walks
    # append to it; the per-tracker dedup below skips a number already
    # seen, so a close landing between the closed and open reads (the
    # tracker appears in both) is judged once, on its closed-listing
    # state.
    all_trackers=""
    walk_state() {
      # Walks one listing state (closed or open) to its end and
      # appends this repository's burst trackers to all_trackers.
      local state="$1"
      local page=1
      local page_json page_trackers page_count
      while [ "$page" -le "$LISTING_PAGE_CAP" ]; do
        # Server-side projection (#1515's shape applied to the audit's
        # own read): only the four fields the audit consumes cross the
        # pipe. 2>&1 inside the substitution captures the error text;
        # a failed query is fatal so a dead query can never read as a
        # clean audit.
        if ! page_json="$("$gh_bin" api \
          "repos/${REPOSITORY}/issues?state=${state}&per_page=${LISTING_PAGE_SIZE}&page=${page}" \
          --jq 'map({number, title, closed_at, state})' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: gh api failed for repo=${REPOSITORY} state=${state} page=${page}: ${page_json}" >&2
          exit 1
        fi
        # Select this page's burst trackers by the exact title (the
        # same dedup key the workflow's dedup step searches for). A
        # failed parse of the projected JSON is fatal for the same
        # reason as a failed query.
        page_trackers="$(printf '%s\n' "$page_json" | jq -r --arg title "$BURST_TRACKER_TITLE" \
          '.[] | select(.title == $title) | [.number, (.closed_at // ""), .state] | @tsv' 2>&1)" || {
          echo "startup_failure_patrol.sh: audit-tracker-closes: listing parse failed for state=${state} page=${page}: ${page_trackers}" >&2
          exit 1
        }
        all_trackers="${all_trackers}${page_trackers}
"
        # A short page is the listing's end; a full page at the cap is
        # a truncated read and must fail loudly, never audit as
        # clean. An unparsable page count is fatal for the same
        # reason as a failed query: reading it as a short page would
        # audit a truncated listing as complete.
        if ! page_count="$(printf '%s\n' "$page_json" | jq 'length' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: page count parse failed for state=${state} page=${page}: ${page_count}" >&2
          exit 1
        fi
        if [ "$page_count" -lt "$LISTING_PAGE_SIZE" ]; then
          break
        fi
        if [ "$page" -ge "$LISTING_PAGE_CAP" ]; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: ${state} issue listing for ${REPOSITORY} still full at page ${page} (> $(( (LISTING_PAGE_CAP - 1) * LISTING_PAGE_SIZE )) items); refusing to audit a truncated read" >&2
          exit 1
        fi
        page=$((page + 1))
      done
    }
    walk_state closed
    walk_state open
    seen_numbers=""
    while IFS="$(printf '\t')" read -r tracker_number closed_at tracker_state; do
      [ -n "$tracker_number" ] || continue
      # The per-tracker dedup between the two listing walks: a tracker
      # that appears in both (a close landing between the reads, or a
      # listing race) is judged once, on its first appearance.
      if grep -qxF "$tracker_number" <<< "$seen_numbers"; then
        continue
      fi
      seen_numbers="${seen_numbers}${tracker_number}
"
      trackers_found=$((trackers_found + 1))
      # The tracker's comment timeline, projected to body+created_at
      # (the two fields the classification reads). A possibly-
      # truncated timeline is not judged: the comments listing caps
      # at COMMENTS_PAGE_SIZE per page here, and a page that comes
      # back exactly full is refused loudly below rather than
      # audited (the #1515 polarity rule applied to the timeline
      # read; console-kb #4118 found the same gap in its audit and
      # landed the refusal as #4119 - the all-clear the
      # classification keys on is the LAST comment on a correctly
      # closed tracker, the one most likely past page 1).
      if ! comments_json="$("$gh_bin" api \
        "repos/${REPOSITORY}/issues/${tracker_number}/comments?per_page=${COMMENTS_PAGE_SIZE}" \
        --jq 'map({body, created_at})' 2>&1)"; then
        echo "startup_failure_patrol.sh: audit-tracker-closes: gh api failed for issue=${tracker_number}: ${comments_json}" >&2
        exit 1
      fi
      # The full-page refusal the comment block above states
      # (#1520: the claim existed, the code did not): a page that
      # returns exactly COMMENTS_PAGE_SIZE items may hold the
      # all-clear past page 1, so the audit refuses to judge it
      # rather than reporting a compliant close as a VIOLATION (or
      # the reverse) on a read it cannot see the end of. A short
      # page audits as below.
      comments_count="$(printf '%s\n' "$comments_json" | jq 'length' 2>&1)" || {
        echo "startup_failure_patrol.sh: audit-tracker-closes: comments count parse failed for issue=${tracker_number}: ${comments_count}" >&2
        exit 1
      }
      if [ "$comments_count" -ge "$COMMENTS_PAGE_SIZE" ]; then
        echo "startup_failure_patrol.sh: audit-tracker-closes: comment timeline for #${tracker_number} possibly truncated: the page returned exactly ${COMMENTS_PAGE_SIZE} comments, so the timeline may hold more past page 1 and the all-clear can be among them; walk the timeline by hand (or raise COMMENTS_PAGE_SIZE) before judging this close (#1520, the console-kb #4118/#4119 contract)" >&2
        exit 1
      fi
      # The tracker's close-event history, projected to
      # event+created_at (the two fields the per-close classification
      # reads), walked to its end with the loud cap the block on
      # EVENTS_PAGE_CAP states (#1533). The events endpoint is the
      # only read that carries a tracker's PAST closes - the issue
      # object and the listings expose only the current state - so a
      # reopened tracker's violations are here or nowhere.
      close_events=""
      events_page=1
      while [ "$events_page" -le "$EVENTS_PAGE_CAP" ]; do
        if ! events_json="$("$gh_bin" api \
          "repos/${REPOSITORY}/issues/${tracker_number}/events?per_page=${EVENTS_PAGE_SIZE}&page=${events_page}" \
          --jq 'map({event, created_at})' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: gh api failed for issue=${tracker_number} events page=${events_page}: ${events_json}" >&2
          exit 1
        fi
        page_events="$(printf '%s\n' "$events_json" | jq -r \
          '.[] | select(.event == "closed") | [.created_at] | @tsv' 2>&1)" || {
          echo "startup_failure_patrol.sh: audit-tracker-closes: events parse failed for issue=${tracker_number} page=${events_page}: ${page_events}" >&2
          exit 1
        }
        close_events="${close_events}${page_events}
"
        if ! events_count="$(printf '%s\n' "$events_json" | jq 'length' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: events count parse failed for issue=${tracker_number} page=${events_page}: ${events_count}" >&2
          exit 1
        fi
        if [ "$events_count" -lt "$EVENTS_PAGE_SIZE" ]; then
          break
        fi
        if [ "$events_page" -ge "$EVENTS_PAGE_CAP" ]; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: close-event history for #${tracker_number} still full at page ${events_page} (> $(( (EVENTS_PAGE_CAP - 1) * EVENTS_PAGE_SIZE )) events); refusing to audit a possibly truncated read - a missed close event is a missed verdict (#1533)" >&2
          exit 1
        fi
        events_page=$((events_page + 1))
      done
      close_event_count="$(printf '%s' "$close_events" | grep -c . || true)"
      # Classification: only a comment whose body STARTS with the
      # clean-window heading (after leading whitespace) counts as
      # the all-clear - prose describing the close condition, the
      # shape every collateral close's reopen comment took, does
      # not. The all-clear is not time-ordered against the close:
      # the contract is "closed WITH that comment as the evidence",
      # so an all-clear present on the timeline is the evidence
      # regardless of which second each event landed in.
      if ! compliant="$(printf '%s\n' "$comments_json" | jq -r --arg heading "$CLEAN_WINDOW_HEADING" \
        '[.[] | select(((.body // "") | sub("^\\s+"; "") | startswith($heading)))] | if any then "true" else "false" end' 2>&1)"; then
        echo "startup_failure_patrol.sh: audit-tracker-closes: comments parse failed for issue=${tracker_number}: ${compliant}" >&2
        exit 1
      fi
      # One verdict per close event (#1533, the console-kb #4131
      # rule): a collateral-closed tracker that was reopened carries
      # its violations in its PAST closes, and each close is judged
      # by the same all-clear rule. The fallback: a state=closed
      # tracker whose event history returns no close events (the
      # events endpoint can lag or page oddly) is still judged once,
      # on the listing's closed_at, so the finally-closed verdicts
      # cannot silently disappear; a state=open tracker with no
      # close events has nothing to judge (it is compliant by being
      # open - the reopen is the remediation, not the violation).
      if [ "$close_event_count" -eq 0 ]; then
        if [ "$tracker_state" != "closed" ]; then
          continue
        fi
        close_events="${closed_at}
"
        close_event_count=1
      fi
      while IFS="$(printf '\t')" read -r close_at; do
        [ -n "$close_at" ] || continue
        closes_judged=$((closes_judged + 1))
        if [ "$compliant" = "true" ]; then
          audit_records="${audit_records}burst-tracker close audit: #${tracker_number} closed ${close_at}: OK - clean-window all-clear present on the timeline
"
        else
          violations=$((violations + 1))
          audit_records="${audit_records}burst-tracker close audit: #${tracker_number} closed ${close_at}: VIOLATION - closed with no clean-window all-clear comment on its timeline (the clean-window-body mode is the only evidence the close contract accepts)
"
        fi
      done <<EOF6
$close_events
EOF6
    done <<EOF5
$all_trackers
EOF5
    if [ "$trackers_found" -eq 0 ]; then
      printf 'burst-tracker close audit: no %s issues found\n' "$BURST_TRACKER_TITLE"
    fi
    printf '%s' "$audit_records"
    if [ "$violations" -gt 0 ]; then
      audit_status='violations'
      audit_level='warn'
    else
      audit_status='pass'
      audit_level='info'
    fi
    # The closes field (distinct from trackers: a reopened tracker
    # can carry several) keeps "N trackers, M closes" distinguishable
    # from "N trackers, N closes" - the under-judging this mode fixed
    # (#1533) was exactly that collapse, read as complete.
    printf 'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"%s","status":"%s","trackers":%s,"closes":%s,"violations":%s}\n' \
      "$audit_level" "$audit_status" "$trackers_found" "$closes_judged" "$violations"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Burst tracker close audit\n\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| status | trackers | close events judged | violations |\n' >> "$GITHUB_STEP_SUMMARY"
      printf '|--------|----------|--------------------|------------|\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| %s | %s | %s | %s |\n' \
        "$audit_status" "$trackers_found" "$closes_judged" "$violations" \
        >> "$GITHUB_STEP_SUMMARY"
    fi
}

patrol_run_ensure_label() {
    # The incident-template labeling half (#1581, #886's unheld
    # follow-up): creates the `kind/incident` label when missing and
    # verifies it is present, printing one `label=kind/incident
    # status=present|absent|created` line. The Incident Report issue
    # template binds the label in its front matter, and GitHub
    # silently drops a front-matter label that does not exist (the
    # phantom-label defect #886 filed) - the drift suite
    # incident-template-label-drift.test.sh holds the template and the
    # label together in both directions, and this mode is the half a
    # workflow token can do: label creation is denied to agent tokens
    # (POST /repos/<repo>/labels is 403 mode_denied) while the
    # repository's own GITHUB_TOKEN in the incident-label-ensure
    # workflow's job (issues: write) is not - the same
    # repository-token-over-agent-token shape the stuck-queued-cancel
    # sweep (#1578) carries. The label's name, description and color
    # are the ones #1581's issue body specced. Idempotent: the create
    # fails harmlessly when the label already exists, and the verify
    # re-read always decides the reported state, so a delete between
    # runs is caught by the next run (a present-then-absent flip reds
    # the workflow job). Exit contract: 0 when the label is present
    # after the attempt (created or already there), 1 when it is
    # still absent (a permissions change on the token) or the
    # label-list read failed (a dead query must never read as
    # label-present).
    require REPOSITORY
    gh_bin="${GH:-gh}"
    label_name="${ENSURE_LABEL_NAME:-kind/incident}"
    label_description="${ENSURE_LABEL_DESCRIPTION:-Service-impacting incident per docs/severity-levels.md}"
    label_color="${ENSURE_LABEL_COLOR:-d93f0b}"
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    # The create: idempotent by the API's own duplicate-label failure,
    # which the || true arm absorbs (the patrol's Ensure-label step
    # uses the same shape for workflow-failure). The create's stderr
    # is captured to a scratch file and shown when the verify reads
    # absent, so a permission or validation failure names its own
    # error instead of only the generic absent diagnostic.
    create_stderr="$(mktemp)"
    "$gh_bin" label create "$label_name" \
      --repo "$REPOSITORY" \
      --description "$label_description" \
      --color "$label_color" \
      2>"$create_stderr" || true
    # The verify: re-read the live list and decide the state from it,
    # never from the create's exit code (a duplicate-label failure is
    # the healthy already-exists path, so only the list can tell the
    # two apart). The list read uses --limit 1000, gh label list's own
    # pagination bound (its default is 30 and this repository crossed
    # that count long ago: kind/* sorts after agent/*, ai-*,
    # alert-canary, ..., so a default read never reaches kind/* and
    # would report the just-created label absent - the exact
    # false-absent the first CI run of the ensure workflow red on).
    # A dead list query is fatal: an unknown label state must never
    # read as present.
    if ! label_list="$("$gh_bin" label list --repo "$REPOSITORY" \
      --limit 1000 --json name --jq '.[].name' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: ensure-label: gh label list failed for repo=${REPOSITORY}: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    if grep -qx "$label_name" <<< "$label_list"; then
      printf 'label=%s status=present\n' "$label_name"
      exit 0
    fi
    printf 'label=%s status=absent\n' "$label_name"
    echo "startup_failure_patrol.sh: ensure-label: label '${label_name}' still absent after the create attempt for repo=${REPOSITORY} (check the token's issues: write permission; the create's own error, if any, follows)" >&2
    if [ -s "$create_stderr" ]; then
      cat "$create_stderr" >&2
    fi
    rm -f "$create_stderr"
    exit 1
}

patrol_run_select_tracker() {
    # The dedup-selection leg (issue #1543, the accepted
    # console-marketplace#1245 class, this repository's instance): the
    # search-then-reduce block four alerting workflow sites each
    # pasted inline (startup-failure-patrol.yml's open-issue check and
    # alert-canary.yml's liveness, notify-failure and staleness legs)
    # lives once here instead, so the copies cannot drift - the class
    # already fired in three sibling repositories (console-marketplace
    # #1244's four copies drifted between two commits of one PR,
    # homebrew-tap's #577/#912 lineage, console's five-site #25598),
    # and three of this repository's four sites landed within 72
    # hours of each other, each re-pasting rather than invoking a
    # shared mode. Contract: the selected number on stdout, exit 1 on
    # a dead query (a broken dedup must never read as no-open-issue -
    # the same exit-1 shape every other mode here carries), and a
    # multi-match reduced to the OLDEST open tracker with a warning on
    # stderr: a same-titled pair reaching a comment step breaks its
    # single-issue assumption, and this repository's own flap history
    # (the tracker collateral-closed and reopened nine times during
    # the Dec 7-9 burst, splitting the count record across #1472 and
    # #1502) is exactly what a second open tracker costs. The env
    # binding, not --arg, is deliberate and load-bearing: gh's --jq
    # rejects the external jq binary's --arg flag, so any port of an
    # inline jq pipeline into a gh --jq invocation must rebind
    # variables to env.VAR and export them to the gh child (the
    # docs#7861 porting rule); the title can interpolate workflow
    # names or other repo-controlled text, and the env form is the
    # shell-injection hardening console's #13720 fix established for
    # this same query.
    require REPOSITORY
    require SEARCH_TITLE
    gh_bin="${GH:-gh}"
    label="${LABEL:-workflow-failure}"
    export SEARCH_TITLE
    # The reduce-to-one projection: the jq program is a constant, the
    # title crosses via env.SEARCH_TITLE, and a multi-match emits a
    # [number, warning] pair whose warning names every match and
    # cites the runbook section documenting why a second open tracker
    # is load-bearing (the reopens record). 2>&1 inside the command
    # substitution captures a failed query's error text; a failure is
    # fatal (exit 1) with the exact gh diagnostic.
    if ! matches="$("$gh_bin" issue list \
      --repo "$REPOSITORY" \
      --state open \
      --label "$label" \
      --search "in:title \"${SEARCH_TITLE}\"" \
      --json number,title \
      --jq '[.[] | select(.title == env.SEARCH_TITLE) | .number] | if length > 1 then [ (sort | .[0]), ("::warning::title dedup matched " + (length | tostring) + " open issues (" + (sort | map(tostring) | join(", ")) + "); acting on the oldest only - see runbooks/mcp-server-operations/ci-incidents-and-escalation.md, the tracker-line reopens record, on why a second open tracker splits the burst record") ] elif length == 1 then [ .[0] ] else [] end' 2>&1)"; then
      echo "startup_failure_patrol.sh: select-tracker: gh issue list failed for repo=${REPOSITORY} title=\"${SEARCH_TITLE}\": ${matches}" >&2
      exit 1
    fi
    # Split the [number, warning] pair: the warning goes to stderr
    # (the run log), only the number to stdout, so a caller's
    # single-number assumption cannot be broken by output mixing.
    # An unparsable shape (a bare number, an object, a plain error
    # string) reads as a corrupt response and fails loudly rather
    # than printing as a selection - the same total-parser contract
    # patrol-liveness-count carries.
    existing="$(printf '%s\n' "$matches" | jq -r 'if type == "array" then (if length == 2 then .[1], (.[0] | tostring) elif length == 1 then (.[0] | tostring) else empty end) else error("unparsable select result") end' 2>&1)" || {
      echo "startup_failure_patrol.sh: select-tracker: unparseable gh issue list result for repo=${REPOSITORY} title=\"${SEARCH_TITLE}\": ${existing}" >&2
      exit 1
    }
    if grep -q '^::warning::' <<< "$existing"; then
      printf '%s\n' "$existing" | sed -n 's/^::warning:://p' >&2
      existing="$(printf '%s\n' "$existing" | grep -v '^::warning::')"
    fi
    if [ -n "$existing" ]; then
      printf '%s\n' "$existing"
    fi
}
