#!/bin/bash
# scripts/__tests__/startup-failure-patrol.audit.test.sh
#
# The audit-tracker-closes sections (21-36): the close-event observer for the burst tracker close contract.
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

# --- 21. audit-tracker-closes: the close-event observer ---
# make_stub_gh_audit <dir> <closed_listing_json> <comments_json> [exit_code]
#                  [open_listing_json] [events_json]
# Writes a fake gh that answers ONLY `gh api` invocations (argv recorded
# per call: the closed listing first, the open listing second, then one
# comments and one events call per tracker), so the audit's four query
# shapes and their projections are pinnable. The listing fixtures are
# the POST-projection page (the map({number, title, closed_at, state})
# result gh applies itself); the comments fixture is the same for
# map({body, created_at}); the events fixture is the same for
# map({event, created_at}). The open listing and the events history
# default to empty (a repository with no reopened tracker and
# finally-closed trackers whose close events are read from the history
# the caller supplies).

# A closed tracker with no clean-window all-clear on its timeline is a
# VIOLATION: this is the collateral-close shape (keyword, sweep, or
# silent) the audit exists to observe. Reported, exit 0 (recorded fact,
# not a gate regression). The tracker's TWO close events both carry
# verdicts (#1533): the collateral close at 17:47:59Z and the final
# close at 20:21:02Z - the finally-closed listing read judged only the
# final one.
audit_dir="$work_dir/audit_violation"
make_stub_gh_audit "$audit_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-07T17:29:55Z"}]' \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-07T17:47:59Z"},{"event":"reopened","created_at":"2026-12-07T17:48:00Z"},{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
output=$(GH="$audit_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit violation exit" 0 "$code"
assert_contains "audit violation verdict" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T20:21:02Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit violation per-close verdict" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T17:47:59Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit violation summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"closes":2,"violations":2}'

# The listing query shape: closed state, page size and page number.
audit_argv="$(cat "$audit_dir/gh.argv.1")"
assert_contains "audit listing argv" "$audit_argv" \
  'repos/kubestellar/kubestellar-mcp/issues?state=closed&per_page=100&page=1'
assert_contains "audit listing projection" "$audit_argv" \
  'map({number, title, closed_at, state})'

# The open-listing query shape (#1533): a collateral-closed tracker a
# lane reopens returns to state=open and vanishes from the closed walk,
# so a second listing is walked beside the first, same page contract.
audit_argv_open="$(cat "$audit_dir/gh.argv.2")"
assert_contains "audit open-listing argv" "$audit_argv_open" \
  'repos/kubestellar/kubestellar-mcp/issues?state=open&per_page=100&page=1'
assert_contains "audit open-listing projection" "$audit_argv_open" \
  'map({number, title, closed_at, state})'

# The comments query shape, keyed on the tracker number from the listing.
audit_argv2="$(cat "$audit_dir/gh.argv.3")"
assert_contains "audit comments argv" "$audit_argv2" \
  'repos/kubestellar/kubestellar-mcp/issues/1472/comments?per_page=100'
assert_contains "audit comments projection" "$audit_argv2" \
  'map({body, created_at})'

# The close-event history query shape (#1533): the events endpoint is
# the only read that carries a tracker's PAST closes, projected to the
# two fields the per-close classification reads.
audit_argv3="$(cat "$audit_dir/gh.argv.4")"
assert_contains "audit events argv" "$audit_argv3" \
  'repos/kubestellar/kubestellar-mcp/issues/1472/events?per_page=100&page=1'
assert_contains "audit events projection" "$audit_argv3" \
  'map({event, created_at})'

# A closed tracker whose timeline carries the clean-window all-clear
# (the heading the clean-window-body mode renders) is OK. The body is a
# single-quoted string with literal backslash-n escapes, not embedded
# newlines: the fixtures below interpolate it inside a JSON string, and
# raw control characters make that JSON unparsable by jq. The tracker
# carries two closes in its history, both judged OK by the shared
# timeline evidence.
audit_ok_dir="$work_dir/audit_ok"
ALL_CLEAR_BODY='## Clean window: pull_request_target startup_failure burst\n\nThe scheduled Actions-API patrol found **zero** `pull_request_target` workflow runs.'
make_stub_gh_audit "$audit_ok_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-06T09:00:00Z","state":"closed"}]' \
  "[{\"body\":\"$ALL_CLEAR_BODY\",\"created_at\":\"2026-12-06T08:00:00Z\"}]" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-06T07:00:00Z"},{"event":"reopened","created_at":"2026-12-06T07:30:00Z"},{"event":"closed","created_at":"2026-12-06T09:00:00Z"}]'
output=$(GH="$audit_ok_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit ok exit" 0 "$code"
assert_contains "audit ok verdict" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T09:00:00Z: OK - clean-window all-clear present on the timeline'
assert_contains "audit ok earlier-close verdict" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T07:00:00Z: OK - clean-window all-clear present on the timeline'
assert_contains "audit ok summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":1,"closes":2,"violations":0}'

# Prose describing the close condition does not count as the all-clear
# (every collateral close's reopen comment described it); only the
# heading the clean-window-body mode renders does.
audit_prose_dir="$work_dir/audit_prose"
make_stub_gh_audit "$audit_prose_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"The close condition: the burst clears AND a patrol window reports a clean pass. Both must hold before closing.","created_at":"2026-12-07T17:29:55Z"}]' \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
output=$(GH="$audit_prose_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit prose exit" 0 "$code"
assert_contains "audit prose is a violation" "$output" \
  'burst-tracker close audit: #1472 closed 2026-12-07T20:21:02Z: VIOLATION'

# An all-clear heading after leading whitespace still counts. The
# backslash-n before the two spaces survives double quoting as the
# two-character JSON escape, so the decoded body starts with a real
# newline plus indentation before the heading.
audit_ws_dir="$work_dir/audit_ws"
make_stub_gh_audit "$audit_ws_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-06T09:00:00Z","state":"closed"}]' \
  "[{\"body\":\"\n  $ALL_CLEAR_BODY\",\"created_at\":\"2026-12-06T08:00:00Z\"}]" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-06T09:00:00Z"}]'
output=$(GH="$audit_ws_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit leading-ws exit" 0 "$code"
assert_contains "audit leading-ws all-clear counts" "$output" \
  'burst-tracker close audit: #1463 closed 2026-12-06T09:00:00Z: OK'

# Issues closed under other titles are not burst trackers and are
# skipped (no comments call is made for them).
audit_skip_dir="$work_dir/audit_skip"
make_stub_gh_audit "$audit_skip_dir" \
  '[{"number":1405,"title":"docs: some unrelated record","closed_at":"2026-12-05T12:00:00Z","state":"closed"}]' \
  '[]'
output=$(GH="$audit_skip_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit skip exit" 0 "$code"
assert_contains "audit no-trackers line" "$output" \
  'burst-tracker close audit: no Workflow failure: pull_request_target startup_failure burst issues found'
assert_contains "audit skip summary record" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":0,"closes":0,"violations":0}'
assert_not_contains "audit skips other titles" "$output" '#1405'

# A failed listing query exits 1 so a dead query can never read as a
# clean audit. The diagnostic names the state whose walk died (the
# closed walk runs first), so a dead open-listing read is
# distinguishable from a dead closed-listing one.
audit_dead_dir="$work_dir/audit_dead"
make_stub_gh_audit "$audit_dead_dir" '[]' '[]' 1
output=$(GH="$audit_dead_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit dead-query exit" 1 "$code"
assert_contains "audit dead-query diagnostic" "$output" \
  'audit-tracker-closes: gh api failed for repo=kubestellar/kubestellar-mcp state=closed page=1'

# A comment page that comes back exactly full (100 items) is refused
# (#1520): the all-clear the classification keys on is the LAST
# comment on a correctly-closed tracker, the one most likely past
# page 1, so a possibly-truncated timeline is never judged (console-kb
# #4118's finding, landed there as #4119). Without the refusal this
# fixture would audit as a VIOLATION on a read that cannot see a
# page-2 all-clear. jq builds the 100-item fixture (the projection
# the stub serves is the POST-jq page).
audit_fullpage_dir="$work_dir/audit_fullpage"
audit_fullpage_comments="$(jq -cn '[range(0;100) | {body: ("patrol table row " + tostring), created_at: "2026-12-07T08:22:27Z"}]')"
make_stub_gh_audit "$audit_fullpage_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  "$audit_fullpage_comments" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
output=$(GH="$audit_fullpage_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit full comment page refused" 1 "$code"
assert_contains "audit full-page diagnostic names the tracker" "$output" \
  'comment timeline for #1472 possibly truncated'
assert_contains "audit full-page diagnostic names the page size" "$output" \
  'the page returned exactly 100 comments'
assert_not_contains "audit full page not judged" "$output" \
  '#1472 closed 2026-12-07T20:21:02Z: VIOLATION'

# The boundary just below the page size (99 comments, the all-clear
# among them) audits normally: a short page is a complete read.
audit_99_dir="$work_dir/audit_99"
audit_99_comments="$(jq -cn --arg h "## Clean window: pull_request_target startup_failure burst" \
  '[range(0;98) | {body: ("patrol table row " + tostring), created_at: "2026-12-07T08:22:27Z"}] + [{body: $h, created_at: "2026-12-08T08:24:00Z"}]')"
make_stub_gh_audit "$audit_99_dir" \
  '[{"number":1463,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-08T09:00:00Z","state":"closed"}]' \
  "$audit_99_comments" \
  0 \
  '[]' \
  '[{"event":"closed","created_at":"2026-12-08T09:00:00Z"}]'
output=$(GH="$audit_99_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit 99-comment boundary exit" 0 "$code"
assert_contains "audit 99-comment boundary audits" "$output" \
  '#1463 closed 2026-12-08T09:00:00Z: OK'

# A partial (short) listing page ends the walk after one page. A
# state=closed tracker with NO close events in its history falls back
# to the listing's closed_at (#1533), so the finally-closed verdicts
# cannot silently disappear when the events endpoint lags or pages
# oddly.
audit_partial_dir="$work_dir/audit_partial"
make_stub_gh_audit "$audit_partial_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[]'
output=$(GH="$audit_partial_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit partial-page exit" 0 "$code"
assert_contains "audit partial-page one verdict" "$output" '#1472 closed'

# The step-summary table appends when GITHUB_STEP_SUMMARY is set.
audit_summary_file="$(mktemp)"
output=$(GH="$audit_ok_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  GITHUB_STEP_SUMMARY="$audit_summary_file" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit step-summary exit" 0 "$code"
assert_contains "audit step-summary heading" "$(cat "$audit_summary_file")" \
  '### Burst tracker close audit'
assert_contains "audit step-summary table row" "$(cat "$audit_summary_file")" \
  '| pass | 1 | 2 | 0 |'
assert_not_contains "audit step-summary not on stdout" "$output" \
  '### Burst tracker close audit'
rm -f "$audit_summary_file"

# Missing REPOSITORY exits 1 with the required-env-var message.
output=$("$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit missing env exit" 1 "$code"
assert_contains "audit missing env message" "$output" \
  'missing required env var REPOSITORY'

# The audit's classification key is the SAME heading constant the
# clean-window-body mode renders (the console-kb spec 9 cross-mode
# pin): the two modes cannot drift apart silently. Since the #1796
# patrol split the renderer (burst.sh) and the audit (dedup.sh) read
# the one constant in patrol-common.sh; the pin counts occurrences
# across the entry and every module it sources, so the split cannot
# leave one mode on a restated copy.
script_text="$(cat "$SCRIPT")"
for module in "$ROOT"/scripts/lib/startup-failure-patrol-modes/*.sh; do
  script_text="$script_text
$(cat "$module")"
done
cw_heading_count="$(printf '%s' "$script_text" | grep -cF '## Clean window: pull_request_target startup_failure burst')"
if [ "$cw_heading_count" -ge 2 ]; then
  pass "audit shares the clean-window heading constant"
else
  fail "audit shares the clean-window heading constant" \
    "expected the heading to appear in both the renderer and the audit's classification constant; found $cw_heading_count occurrence(s)"
fi

# --- 32. the reopened tracker (#1533, the console-kb #4131 contract):
# a collateral-closed tracker a lane reopens returns to state=open,
# vanishes from the closed-only listing, and takes its past closes with
# it. The audit walks the open listing beside the closed one and reads
# the tracker's close-event history, so all four of #1502's closes
# carry verdicts and the summary counts trackers and closes
# separately. Without this walk the mode reported zero verdicts over
# exactly the live incident shape (measured 2026-12-10: the Dec-9
# patrol run's audit step read 2 trackers / 2 closes while the API
# held 14 close events across 3 trackers, 4 of them on the then-open
# #1502). The stub serves the same events history to both trackers
# (the make_stub_gh_audit shape), so each carries the four closes.
audit_reopened_dir="$work_dir/audit_reopened"
make_stub_gh_audit "$audit_reopened_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-08T11:35:29Z"}]' \
  0 \
  '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]' \
  '[{"event":"closed","created_at":"2026-12-08T10:30:17Z"},{"event":"reopened","created_at":"2026-12-08T11:34:44Z"},{"event":"closed","created_at":"2026-12-08T11:43:45Z"},{"event":"reopened","created_at":"2026-12-08T11:45:15Z"},{"event":"closed","created_at":"2026-12-08T11:55:20Z"},{"event":"reopened","created_at":"2026-12-09T03:15:26Z"},{"event":"closed","created_at":"2026-12-09T03:16:16Z"},{"event":"reopened","created_at":"2026-12-09T03:18:06Z"}]'
output=$(GH="$audit_reopened_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit reopened-tracker exit" 0 "$code"
assert_contains "audit reopened tracker first close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T10:30:17Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened tracker second close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T11:43:45Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened tracker third close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T11:55:20Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened tracker fourth close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-09T03:16:16Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit reopened summary counts trackers and closes" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":2,"closes":8,"violations":8}'

# The dedup between the two listing walks (#1533): a tracker that
# appears in BOTH the closed and the open listing (a close landing
# between the two reads, or a listing race) is judged once, on its
# closed-listing appearance - the closed_at fallback keys the verdict
# and the events history supplies the close list either way.
audit_dup_dir="$work_dir/audit_dup"
make_stub_gh_audit "$audit_dup_dir" \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":"2026-12-07T20:21:02Z","state":"closed"}]' \
  '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-07T17:29:55Z"}]' \
  0 \
  '[{"number":1472,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]' \
  '[{"event":"closed","created_at":"2026-12-07T20:21:02Z"}]'
output=$(GH="$audit_dup_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit dedup exit" 0 "$code"
dup_verdicts="$(printf '%s' "$output" | grep -c '#1472 closed' || true)"
if [ "$dup_verdicts" -eq 1 ]; then
  pass "audit dedups a tracker that appears in both listings"
else
  fail "audit dedups a tracker that appears in both listings" \
    "expected exactly 1 verdict line for #1472, found $dup_verdicts (a close landing between the two listing reads must judge the tracker once)"
fi
assert_contains "audit dedup summary" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"closes":1,"violations":1}'

# An open tracker with NO close events in its history has nothing to
# judge (#1533): the reopen is the remediation, not the violation, and
# a never-closed tracker is compliant by being open.
audit_open_clean_dir="$work_dir/audit_open_clean"
make_stub_gh_audit "$audit_open_clean_dir" \
  '[]' \
  '[{"body":"Triage comment.","created_at":"2026-12-08T11:35:29Z"}]' \
  0 \
  '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]' \
  '[]'
output=$(GH="$audit_open_clean_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit open-never-closed exit" 0 "$code"
assert_not_contains "audit open-never-closed yields no verdict" "$output" \
  '#1502 closed'
assert_contains "audit open-never-closed summary" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"info","status":"pass","trackers":1,"closes":0,"violations":0}'

# A close-event history still full at the events page cap is refused
# (#1533): a missed close event is a missed verdict, so a
# possibly-truncated history is never judged - the same polarity the
# listing walk's cap carries. The events walk must actually request
# page 2 before refusing (a single full page at the cap is the walk's
# end only when the NEXT page comes back short).
audit_events_cap_dir="$work_dir/audit_events_cap"
mkdir -p "$audit_events_cap_dir"
cat > "$audit_events_cap_dir/gh" <<'STUB'
#!/bin/bash
case "$2" in
  *"state=open"*)
    printf '%s' '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]'
    ;;
  *"state=closed"*)
    printf '%s' '[]'
    ;;
  *"/comments"*)
    printf '%s' '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-08T11:35:29Z"}]'
    ;;
  *"/events"*)
    # Every page comes back exactly full: the walk refuses at the cap
    # rather than judging a read it cannot see the end of.
    jq -cn '[range(0;100) | {event: "labeled", created_at: "2026-12-08T10:00:00Z"}]'
    ;;
  *)
    echo "unexpected api path: $*" >&2
    exit 98
    ;;
esac
exit 0
STUB
chmod +x "$audit_events_cap_dir/gh"
output=$(GH="$audit_events_cap_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit events-cap refusal exit" 1 "$code"
assert_contains "audit events-cap diagnostic names the tracker" "$output" \
  'close-event history for #1502 still full at page 20'
assert_contains "audit events-cap diagnostic names the miss" "$output" \
  'a missed close event is a missed verdict'
assert_not_contains "audit events-cap not judged" "$output" \
  '#1502 closed'

# A close-event history that pages (page 1 full, page 2 short) is
# walked to its end and judged on every close it carries: the events
# walk stops on a short page, exactly like the listing walk.
audit_events_paged_dir="$work_dir/audit_events_paged"
mkdir -p "$audit_events_paged_dir"
cat > "$audit_events_paged_dir/gh" <<'STUB'
#!/bin/bash
case "$2" in
  *"state=open"*)
    printf '%s' '[{"number":1502,"title":"Workflow failure: pull_request_target startup_failure burst","closed_at":null,"state":"open"}]'
    ;;
  *"state=closed"*)
    printf '%s' '[]'
    ;;
  *"/comments"*)
    printf '%s' '[{"body":"Reopened: the close condition is unmet.","created_at":"2026-12-08T11:35:29Z"}]'
    ;;
  *"/events"*)
    # The page number is the URL's last query parameter, so the
    # patterns anchor on the suffix (a bare *page=1* would also match
    # page=10..19).
    case "$2" in
      *"page=1")
        jq -cn '[range(0;99) | {event: "labeled", created_at: "2026-12-08T10:00:00Z"}] + [{event: "closed", created_at: "2026-12-08T10:30:17Z"}]'
        ;;
      *"page=2")
        jq -cn '[{event: "reopened", created_at: "2026-12-08T11:34:44Z"},{event: "closed", created_at: "2026-12-08T11:43:45Z"}]'
        ;;
      *)
        echo "unexpected events page: $*" >&2
        exit 97
        ;;
    esac
    ;;
  *)
    echo "unexpected api path: $*" >&2
    exit 98
    ;;
esac
exit 0
STUB
chmod +x "$audit_events_paged_dir/gh"
output=$(GH="$audit_events_paged_dir/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" audit-tracker-closes 2>&1)
code=$?
assert_exit_code "audit events-paged exit" 0 "$code"
assert_contains "audit events-paged page-1 close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T10:30:17Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit events-paged page-2 close judged" "$output" \
  'burst-tracker close audit: #1502 closed 2026-12-08T11:43:45Z: VIOLATION - closed with no clean-window all-clear comment on its timeline'
assert_contains "audit events-paged summary" "$output" \
  'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"warn","status":"violations","trackers":1,"closes":2,"violations":2}'


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (audit part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (audit part)"
