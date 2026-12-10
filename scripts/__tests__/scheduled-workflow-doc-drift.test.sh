#!/bin/bash
# scripts/__tests__/scheduled-workflow-doc-drift.test.sh
#
# Drift test pinning the repository's scheduled-workflow set to the
# "Detecting a Failed Scheduled Workflow" section of
# runbooks/mcp-server-operations/ci-incidents-and-escalation.md (filed as kubestellar-mcp#1425, folded
# there, re-filed into the closed #1432's comments, and now tracked by
# kubestellar-mcp#1484 after both earlier trackers were closed by other
# PRs' closing keywords while this half stayed open).
#
# Every workflow with a `schedule:` trigger is an unattended run that can
# fail or stop with no symptom surfaced. The runbook section is the map an
# on-call responder starts from, and it stayed pinned at six workflows after
# `bc618cb` added `actionlint.yml` as the seventh (weekly, Monday 12:00
# UTC) in October 2026 - a responder following it would conclude the
# repository has six scheduled workflows and that all of them are
# auto-alerted, neither of which was true. No existing gate catches that
# class of drift: `pr-target-burst-doc-drift.test.sh` pins the
# pull_request_target set, `scrape-down-job-drift.test.sh` pins the
# alert/README job-name coupling, and the Go-side tests only cover
# mcpserver_* metric names.
#
# Cases:
#   1. every workflow with a schedule: trigger is named in the runbook
#      section's intro enumeration (both directions: unnamed scheduled
#      workflow, or runbook naming a workflow with no schedule: trigger);
#   2. every scheduled workflow appears in manual safeguard 2's
#      `gh run list` block, so the documented manual backstop covers the
#      whole scheduled set;
#   3. every scheduled workflow either has a notify job or is documented as
#      not auto-alerted in the runbook intro - a scheduled workflow with no
#      notify job, no canary watch, and no doc saying so is the exact
#      silent-failure configuration the #1425/#1484 chain filed;
#   4. alert-canary.yml's watched list names only workflows that actually
#      exist and trigger on schedule (a canary entry for a workflow with no
#      schedule: never matches a scheduled run and always reports missing);
#   5. actionlint.yml carries a notify job and a canary watch entry (#1484's
#      workflow half landed) and the runbook no longer documents it as not
#      auto-alerted - the flipped form of the pre-landing open-gap pins, the
#      same pin-then-flip pattern #1432's canary-staleness drift test used
#      for the alert-canary replacement it tracks;
#   7. no sentence anywhere in the section (body included, not just the
#      intro slice the cases above read) may claim a workflow that has a
#      notify job has none, or that it has no canary watch - the
#      pre-#1489 world that survived its own landing PR in safeguard 2's
#      closing sentence because no case read the section body (#1546).

set -euo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  echo "  ✗ $1"
  echo "    → $2"
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"
CANARY="$ROOT/.github/workflows/alert-canary.yml"
WORKFLOWS_DIR="$ROOT/.github/workflows"

if [ ! -f "$RUNBOOK" ]; then
  echo "scheduled-workflow-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "scheduled-workflow-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "scheduled-workflow-doc-drift (runbook vs repository scheduled workflows)"
echo ""

# The scheduled-workflow set, read from the repository: every workflow file
# with a top-level `schedule:` trigger. The anchor is `^  schedule:` at the
# `on:` block's two-space indentation, matching pr-target-burst-doc-drift's
# `^  pull_request_target:` pattern; a `schedule:` nested deeper (none exist
# today) would be a workflow structure worth failing on rather than silently
# counting.
scheduled_workflows=""
for f in "$WORKFLOWS_DIR"/*.yml; do
  if grep -Eq '^  schedule:' "$f"; then
    scheduled_workflows="$scheduled_workflows $(basename "$f")"
  fi
done
scheduled_workflows="$(printf '%s' "$scheduled_workflows" | tr ' ' '\n' | sed '/^$/d' | sort -u)"

if [ -z "$scheduled_workflows" ]; then
  echo "scheduled-workflow-doc-drift.test.sh: no scheduled workflows found - the repository must have lost every cron trigger, which would make this test's subject meaningless" >&2
  exit 2
fi

# The runbook's "Detecting a Failed Scheduled Workflow" section, sliced once
# and grepped as a herestring (not a sed pipe into grep -q, which races
# SIGPIPE under set -euo pipefail - the SC2337 pattern #1382/#1431 swept out
# of this repository, and the same fix alert-canary-staleness-doc-drift
# case 6 already applied).
section_start="$(grep -nF '## Detecting a Failed Scheduled Workflow' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$section_start" ]; then
  echo "scheduled-workflow-doc-drift.test.sh: section heading not found in $RUNBOOK" >&2
  exit 2
fi
section_end="$(awk -v s="$section_start" 'NR > s && /^## /{print NR; exit}' "$RUNBOOK")"
if [ -z "$section_end" ]; then section_end="$(wc -l < "$RUNBOOK")"; fi
section="$(sed -n "${section_start},${section_end}p" "$RUNBOOK")"

# The section's intro enumeration: the paragraph beginning "**Symptom:**",
# with line breaks joined so multi-line sentences match as units.
intro="$(printf '%s' "$section" | sed -n '/^\*\*Symptom:\*\*/,/^$/p' | tr '\n' ' ')"

# Case 1a: every scheduled workflow is named in the section intro.
unnamed=""
for w in $scheduled_workflows; do
  if ! grep -qF "$w" <<< "$intro"; then
    unnamed="$unnamed $w"
  fi
done
if [ -z "$unnamed" ]; then
  pass "the section intro names every scheduled workflow"
else
  fail "scheduled workflows not named in the section intro:$unnamed" \
    "a workflow gaining a schedule: trigger (or losing one) must update the section intro enumeration and this test in the same PR"
fi

# Case 1b: every workflow the intro names exists and triggers on schedule.
named_but_not_scheduled=""
for w in $(printf '%s' "$intro" | grep -oE '[a-z][a-z-]*\.yml' | sort -u); do
  wf_file="$WORKFLOWS_DIR/$w"
  if [ ! -f "$wf_file" ]; then
    named_but_not_scheduled="$named_but_not_scheduled $w(no-such-file)"
    continue
  fi
  if ! grep -Eq '^  schedule:' "$wf_file"; then
    named_but_not_scheduled="$named_but_not_scheduled $w"
  fi
done
if [ -z "$named_but_not_scheduled" ]; then
  pass "every workflow the intro names exists and triggers on schedule"
else
  fail "intro names workflows that are not scheduled:$named_but_not_scheduled" \
    "either the workflow lost its schedule: trigger or was renamed; update the intro enumeration and this test together"
fi

# Case 2: manual safeguard 2's gh run list block names every scheduled
# workflow, so the documented manual backstop covers the whole set.
backstop="$(printf '%s' "$section" | grep -A 20 'gh run list --repo' | grep -oE '\-\-workflow [a-z-]+\.yml' | awk '{print $2}' | sort -u)"
missing_from_backstop=""
for w in $scheduled_workflows; do
  if ! grep -qxF "$w" <<< "$backstop"; then
    missing_from_backstop="$missing_from_backstop $w"
  fi
done
if [ -z "$missing_from_backstop" ]; then
  pass "manual safeguard 2's gh run list block names every scheduled workflow"
else
  fail "scheduled workflows missing from the gh run list backstop:$missing_from_backstop" \
    "the manual backstop is the only failure signal for un-auto-alerted workflows; add each one to the block in the same PR"
fi

# Case 3: every scheduled workflow either has a notify job (its scheduled
# failures are auto-alerted) or is documented as not auto-alerted in the
# section intro. A scheduled workflow with no notify job and no such doc is
# exactly the silent-failure configuration the #1425/#1484 chain filed. The doc check is
# per-workflow and positional: the workflow must be named in backticks as
# the SUBJECT of a "not auto-alerted" clause ("`<workflow>` ... is ...
# not auto-alerted"), not merely mentioned near the phrase - the actionlint
# sentence legitimately contains `alert-canary.yml` in a possessive role
# ("is not in `alert-canary.yml`'s watched set"), which a proximity check
# would misread as documenting the canary itself. awk does the positional
# match: for each occurrence of the phrase, the up-to-80 characters before
# it must contain both the backticked workflow name and "is ", the verb of
# the doc sentence (the possessive mention is preceded by "not in ", not
# "is ", so it cannot satisfy this). The intro was newline-joined above so
# a wrapped sentence is still one record.
undocumented=""
for w in $scheduled_workflows; do
  wf_file="$WORKFLOWS_DIR/$w"
  if grep -qE '^  notify:' "$wf_file"; then
    continue
  fi
  if printf '%s' "$intro" | awk -v wf="$w" '
    {
      n = index($0, "not auto-alerted")
      while (n > 0) {
        head = substr($0, 1, n - 1)
        tail = substr(head, length(head) - 80 + 1)
        if (index(tail, "`" wf "`") > 0 && index(tail, "is ") > 0) { found = 1; exit }
        $0 = substr($0, n + 16)
        n = index($0, "not auto-alerted")
      }
    }
    END { exit !found }
  '; then
    continue
  fi
  undocumented="$undocumented $w"
done
if [ -z "$undocumented" ]; then
  pass "every scheduled workflow is auto-alerted or documented as not auto-alerted"
else
  fail "scheduled workflows with no notify job and no not-auto-alerted doc:$undocumented" \
    "add a notify job (see #1484's replacement text), or document the workflow as not auto-alerted in the section intro, in the same PR"
fi

# Case 4: every workflow the canary watches exists and triggers on
# schedule. A canary entry for a workflow with no schedule: trigger never
# matches a scheduled run, so the canary would report it missing (or, after
# #1432's staleness leg, overdue) forever.
canary_watched="$(grep -oE 'for WORKFLOW in [a-z.-]+\.yml( [a-z.-]+\.yml)*' "$CANARY" | sed 's/for WORKFLOW in //' | tr ' ' '\n' | sed '/^$/d' | sort -u)" || true
if [ -z "$canary_watched" ]; then
  # #1432's replacement form: WATCHED="name:period name:period ..." strips
  # the period suffix per entry. The leading grep gets `|| true` because it
  # legitimately matches nothing once only the WATCHED form exists, and a
  # no-match grep exit under set -o pipefail would abort the script here
  # (the SC2337 class #1382/#1431 swept out of this repository).
  canary_watched="$(grep -oE 'WATCHED="[^"]+"' "$CANARY" | sed 's/^WATCHED="//; s/"$//' | tr ' ' '\n' | sed 's/:[0-9]*$//; /^$/d' | sort -u)"
fi
if [ -z "$canary_watched" ]; then
  echo "scheduled-workflow-doc-drift.test.sh: could not extract the canary's watched list" >&2
  exit 2
fi
bad_watch=""
for w in $canary_watched; do
  wf_file="$WORKFLOWS_DIR/$w"
  if [ ! -f "$wf_file" ]; then
    bad_watch="$bad_watch $w(no-such-file)"
    continue
  fi
  if ! grep -Eq '^  schedule:' "$wf_file"; then
    bad_watch="$bad_watch $w"
  fi
done
if [ -z "$bad_watch" ]; then
  pass "every canary-watched workflow exists and triggers on schedule"
else
  fail "canary watches non-existent or non-scheduled workflows:$bad_watch" \
    "a canary entry for a workflow with no schedule: trigger can never match a scheduled run; fix the watched list and this test together"
fi

# Case 4b: every scheduled workflow that HAS a notify job must be in the
# canary's watched list (issue #1444). The canary is the only thing that
# watches the notify jobs themselves (#1245/#1264) - a notify job that
# silently breaks (bad token scope, GitHub API change, a typo) is caught by
# nothing else - so a scheduled workflow with a notify job but no canary
# entry is the exact silent-failure configuration this drift test exists to
# prevent, while case 3 above reads its notify job as "auto-alerted" and
# passes it. Case 4 checks only the reverse direction (watched entries
# exist and are scheduled); this arm closes the missing direction.
unwatched=""
for w in $scheduled_workflows; do
  wf_file="$WORKFLOWS_DIR/$w"
  if ! grep -qE '^  notify:' "$wf_file"; then
    continue
  fi
  if ! grep -qF "$w" <<< "$canary_watched"; then
    unwatched="$unwatched $w"
  fi
done
if [ -z "$unwatched" ]; then
  pass "every scheduled workflow with a notify job is canary-watched"
else
  fail "scheduled workflows with a notify job but no canary watch:$unwatched" \
    "add the workflow to alert-canary.yml's watched list, PINNED_WATCHED in alert-canary-staleness-doc-drift.test.sh, and the runbook's item 8 paragraph, all in the same PR (issue #1444)"
fi

# Case 5: actionlint.yml's alerting coverage landed (notify job + canary
# watch, #1484's workflow half), so the runbook no longer documents it as
# not auto-alerted. These pins are the flipped form of the pre-landing
# "still lacks" pins: they hold the coverage in place so the runbook's
# auto-alerted doc cannot silently regress to the old gap.
if grep -qE '^  notify:' "$WORKFLOWS_DIR/actionlint.yml"; then
  pass "actionlint.yml carries a notify job, as the runbook's auto-alerted doc states (#1484 landed)"
else
  fail "actionlint.yml lost its notify job" \
    "the runbook documents actionlint.yml as auto-alerted; restore the notify job (see #1484's replacement text) or flip this pin and update the runbook in the same PR"
fi
if grep -q 'actionlint.yml' <<< "$canary_watched"; then
  pass "alert-canary.yml watches actionlint.yml, as the runbook's auto-alerted doc states (#1484 landed)"
else
  fail "alert-canary.yml no longer watches actionlint.yml" \
    "the runbook documents actionlint.yml as canary-watched; restore the watch entry or flip this pin and update the runbook in the same PR"
fi
# Positional, like case 3: the intro legitimately keeps "not auto-alerted"
# for `alert-canary.yml` (the watcher) and `startup-failure-patrol.yml`
# (self-signaling), so a bare co-occurrence of the phrase with
# `actionlint.yml` anywhere in the intro would misfire. What must not exist
# is an occurrence of the phrase with `actionlint.yml` as its subject, i.e.
# named in the ~80 characters before it.
if printf '%s' "$intro" | awk '
    {
      n = index($0, "not auto-alerted")
      while (n > 0) {
        head = substr($0, 1, n - 1)
        tail = substr(head, length(head) - 80 + 1)
        if (index(tail, "`actionlint.yml`") > 0) { found = 1; exit }
        $0 = substr($0, n + 16)
        n = index($0, "not auto-alerted")
      }
    }
    END { exit !found }
  '; then
  fail "runbook intro still documents actionlint.yml as not auto-alerted" \
    "actionlint.yml gained coverage in #1484's workflow half; drop the not-auto-alerted phrasing or restore the coverage this doc claims is missing"
else
  pass "runbook intro no longer documents actionlint.yml as not auto-alerted"
fi

# Case 6: no unqualified live-tracker citation of the keyword-closed #1425
# or #1432 remains in this test's section of the runbook. #1425 was closed
# by PR #1426's `Closes #1425` keyword and #1432 by PR #1445's `Closes
# #1432`, both while the actionlint workflow half folded into them was
# still open, so any citation that reads as "the open gap lives in #1425 /
# #1432" sends a reader to a closed issue for a live gap - the exact
# dead-tracker state case 5 pins the gap against. The live tracker is
# kubestellar-mcp#1484. A citation of either closed issue is qualified
# when the same line names the closure or the supersession
# ("keyword-closed", "closed", "closing keywords") or
# states the landed fact in past tense ("landed", "as merged") - #1432's
# staleness replacement legitimately stays cited as the thing that landed,
# which is history, not a live-tracker claim. Every #1425- or
# #1432-bearing line in the section must carry one of those markers.
bad_dead_citations=""
while IFS= read -r line; do
  case "$line" in
    *keyword-closed*|*closed*|*"closing keywords"*|*landed*|*"as merged"*|*"Closes #1425"*|*"Closes #1432"*)
      continue
      ;;
    *"#1425"*|*"#1432"*)
      bad_dead_citations="$bad_dead_citations
$line"
      ;;
  esac
done < <(grep -n '#14\(25\|32\)' <<< "$section" || true)
if [ -z "$bad_dead_citations" ]; then
  pass "no unqualified live-tracker citation of the closed #1425 or #1432 remains"
else
  fail "unqualified #1425/#1432 citations that read as a live tracker" \
    "#1425 was keyword-closed by PR #1426 and #1432 by PR #1445 while the actionlint workflow half was open; cite kubestellar-mcp#1484 as the live tracker, or qualify the closed-issue mention. Unqualified lines:$bad_dead_citations"
fi

# Case 7: no sentence in the SECTION (not just the intro) may claim a
# notify-job-carrying scheduled workflow has no notify job or no canary
# watch (#1546). Case 5's flipped pins read only the intro slice; the
# section body carries its own coverage claims (safeguard 2's closing
# sentence still stated the pre-#1489 world - "has no notify job and no
# canary watch" - months after the landing PR flipped the intro and
# safeguard 10, because that sentence uses none of the words the intro
# pins key on). Source-driven in both directions: the workflow set and
# each one's notify-job presence are read from the repository files, so
# a workflow that legitimately loses its notify job flips this arm only
# if the runbook still claims coverage. The alert-canary.yml and
# startup-failure-patrol.yml exceptions (the watcher and the
# self-signaling patrol) are excluded by the same notify-job source
# read: neither carries a `notify:` job, so neither is in the covered
# set this arm asserts documentation for. The section is newline-joined
# before the positional match, exactly like the intro in cases 3 and 5:
# the stale sentence this case was cut from wraps (the backticked
# workflow name ends one line, the claim phrase starts the next), so a
# per-line awk record can never see both halves of the sentence it must
# judge.
section_joined="$(printf '%s' "$section" | tr '\n' ' ')"
misdocumented_coverage=""
for w in $scheduled_workflows; do
  wf_file="$WORKFLOWS_DIR/$w"
  if ! grep -qE '^  notify:' "$wf_file"; then
    continue
  fi
  # Positional, like cases 3 and 5: the workflow must be the SUBJECT of
  # the no-notify/no-canary clause (named within ~80 characters before
  # it), not merely mentioned elsewhere in the sentence. awk walks every
  # occurrence of either claim phrase in the newline-joined section. Each
  # claim loop walks a copy of the record ($0 = line preserved at the
  # top, restored before the second loop) rather than mutating $0 and
  # leaving the next claim to search only the remainder after the last
  # occurrence of the first claim - without that, a canary-watch claim
  # preceding an innocent no-notify mention elsewhere in the section
  # would never be examined, a word-order-dependent hole in the exact
  # false-negative class this arm exists to close (#1546 review).
  if printf '%s' "$section_joined" | awk -v wf="$w" '
    {
      line = $0
      claim = "has no notify job"
      n = index($0, claim)
      while (n > 0) {
        head = substr($0, 1, n - 1)
        tail = substr(head, length(head) - 80 + 1)
        if (index(tail, "`" wf "`") > 0) { found = 1; exit }
        $0 = substr($0, n + length(claim))
        n = index($0, claim)
      }
      $0 = line
      claim = "no canary watch"
      n = index($0, claim)
      while (n > 0) {
        head = substr($0, 1, n - 1)
        tail = substr(head, length(head) - 80 + 1)
        if (index(tail, "`" wf "`") > 0) { found = 1; exit }
        $0 = substr($0, n + length(claim))
        n = index($0, claim)
      }
    }
    END { exit !found }
  '; then
    misdocumented_coverage="$misdocumented_coverage $w"
  fi
done
if [ -z "$misdocumented_coverage" ]; then
  pass "no section sentence claims a notify-job workflow lacks its notify job or canary watch"
else
  fail "section body claims these notify-job workflows are unwatched:$misdocumented_coverage" \
    "the workflow file carries a notify job and (per case 4b) a canary watch; the runbook section must not state the pre-landing coverage world anywhere, intro or body - fix the sentence or, if the coverage really was removed, flip this pin with the workflow file in the same PR"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
