#!/bin/bash
# scripts/__tests__/scheduled-workflow-liveness-doc-drift.test.sh
#
# Drift test pinning the never-runs coverage map for every scheduled
# workflow (kubestellar-mcp#1636's gate proper - the structural close of
# the #1536/#1575/#1624 never-runs class). A scheduled workflow that
# silently stops running (GitHub's 60-day scheduled-workflow inactivity
# auto-disable, a `schedule:` block dropped or renamed in a refactor, a
# manual disable in the Actions UI) produces zero `workflow_run` events
# and zero signal, and the last run's green record sits in the Actions
# log forever. Three prior instances were closed per-workflow by adding
# ONE liveness leg to alert-canary.yml (#1536 patrol, #1575 audit, #1624
# label-ensure); this suite is the rule that makes the next scheduled
# workflow unable to land without never-runs coverage - the gate, whose
# backlog the per-workflow legs burn down.
#
# #1636's table verified the seven auto-alerted workflows
# (actionlint, build-test, codeql, fuzz, release, scorecard, stale)
# against notify-job coverage only and filed them as having "no
# never-runs watch"; on main they DO have one - the #1432 staleness leg
# inside the canary's notify-health step, which compares each WATCHED
# workflow's newest scheduled run's age against its cron period plus a
# 36h grace window (for the weekly rows the same 7d+36h=204h arithmetic
# a dedicated liveness leg would use) and files an `Alert canary:
# scheduled run overdue for ...` issue on an overdue workflow. This
# suite therefore recognizes BOTH coverage forms - a dedicated
# `LIVENESS_WORKFLOW` liveness leg (the shape the patrol, the audit and
# label-ensure carry, for workflows with no `notify` job) and a WATCHED
# staleness-set entry (the shape the seven carry) - plus the single
# documented exemption (alert-canary.yml itself: watching the watcher is
# out of scope per #1432's ruling).
#
# The pins are source-driven in both directions, the same shape the
# dependency-audit-liveness-wiring-doc-drift (#1575) and
# incident-label-liveness-wiring-doc-drift (#1624) suites use:
#
#   1. every workflow file with a `schedule:` block carries one of the
#      two coverage forms or is the documented exemption - a scheduled
#      workflow with neither a liveness leg nor a staleness-set entry is
#      the exact silent-stop exposure #1636 filed;
#   2. every `LIVENESS_WORKFLOW` binding in alert-canary.yml names a
#      workflow that exists and triggers on schedule - a liveness leg
#      for a workflow with no cron is a false all-clear, and one for a
#      renamed or removed workflow counts zero runs forever and alarms
#      daily (a stale leg);
#   3. every WATCHED staleness-set entry names a workflow that exists
#      and triggers on schedule - a staleness entry for a renamed
#      workflow reads the dead name's aging last run and files overdue
#      issues forever;
#   4. the runbook's never-runs map (the "Every scheduled workflow
#      therefore carries a never-runs watch" paragraph) names every
#      scheduled workflow in the repository, and every workflow it
#      names exists and triggers on schedule;
#   5. the exemption half of the map stays true: alert-canary.yml
#      itself carries neither a liveness leg nor a staleness-set entry
#      (the #1432 out-of-scope ruling the runbook records), and the
#      runbook paragraph documents the exemption - once the ruling is
#      reversed (a future maintainer wires the watcher's watcher), the
#      paragraph and this pin must flip together.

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
EXEMPT_WORKFLOW="alert-canary.yml"

if [ ! -f "$RUNBOOK" ]; then
  echo "scheduled-workflow-liveness-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$CANARY" ]; then
  echo "scheduled-workflow-liveness-doc-drift.test.sh: canary not found at $CANARY" >&2
  exit 2
fi

echo ""
echo "scheduled-workflow-liveness-doc-drift (never-runs coverage map vs repository scheduled workflows)"
echo ""

# The scheduled-workflow set, read from the repository with the same
# anchor scheduled-workflow-doc-drift uses: `^  schedule:` at the `on:`
# block's two-space indentation.
scheduled_workflows=""
for f in "$WORKFLOWS_DIR"/*.yml; do
  if grep -Eq '^  schedule:' "$f"; then
    scheduled_workflows="$scheduled_workflows $(basename "$f")"
  fi
done
scheduled_workflows="$(printf '%s' "$scheduled_workflows" | tr ' ' '\n' | sed '/^$/d' | sort -u)"

if [ -z "$scheduled_workflows" ]; then
  echo "scheduled-workflow-liveness-doc-drift.test.sh: no scheduled workflows found - the repository must have lost every cron trigger, which would make this test's subject meaningless" >&2
  exit 2
fi

# Coverage form 1: a dedicated liveness leg. The anchor is the env
# binding itself (either the workflow's env-map form
# `LIVENESS_WORKFLOW: <wf>.yml` or a by-hand inline
# `LIVENESS_WORKFLOW=<wf>.yml`), not the step's `- name:` line - the
# name is presentation, the binding is the wiring (the same rule the
# dependency-audit wiring suite carries). The patrol's own leg (#1536,
# the first instance of the class) predates the LIVENESS_WORKFLOW
# override (#1575's script half): it invokes patrol-liveness-count with
# no binding and relies on the mode's default
# (`${LIVENESS_WORKFLOW:-startup-failure-patrol.yml}`), so the default
# counts as a startup-failure-patrol.yml leg - the same recognition
# the mode's own documentation carries.
liveness_legs="$(grep -oE 'LIVENESS_WORKFLOW[=:][[:space:]]*[a-z0-9.-]+\.yml' "$CANARY" | sed -E 's/^LIVENESS_WORKFLOW[=:][[:space:]]*//' | sort -u)"
if grep -qF 'scripts/startup_failure_patrol.sh patrol-liveness-count' "$CANARY"; then
  liveness_legs="$(printf '%s\n%s' "$liveness_legs" startup-failure-patrol.yml | sed '/^$/d' | sort -u)"
fi

# Coverage form 2: the staleness set. The WATCHED list inside the
# canary's notify-health step, `WATCHED="name:period ..."`; strip the
# period suffix per entry (the extraction shape
# scheduled-workflow-doc-drift case 4 uses).
staleness_set="$(grep -oE 'WATCHED="[^"]+"' "$CANARY" | sed 's/^WATCHED="//; s/"$//' | tr ' ' '\n' | sed 's/:[0-9]*$//; /^$/d' | sort -u)"
if [ -z "$staleness_set" ]; then
  echo "scheduled-workflow-liveness-doc-drift.test.sh: could not extract the canary's staleness set (WATCHED list)" >&2
  exit 2
fi

# The runbook's never-runs map paragraph, sliced from its stable opening
# to the "For the seven auto-alerted workflows" sentence break, then
# newline-joined so a wrapped sentence matches as a unit (the same join
# the sibling wiring suites use).
map_start="$(grep -nF 'Every scheduled workflow therefore carries a never-runs watch' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$map_start" ]; then
  echo "scheduled-workflow-liveness-doc-drift.test.sh: the never-runs map paragraph not found in $RUNBOOK" >&2
  exit 2
fi
map_end="$(awk -v s="$map_start" 'NR > s && /stale leg or staleness entry behind/ {print NR; exit}' "$RUNBOOK")"
if [ -z "$map_end" ]; then map_end="$(wc -l < "$RUNBOOK")"; fi
map_paragraph="$(sed -n "${map_start},${map_end}p" "$RUNBOOK")"
map_joined="$(printf '%s' "$map_paragraph" | tr '\n' ' ' | tr -s ' ')"

# Case 1: every scheduled workflow carries one of the two coverage
# forms or is the documented exemption. This is the gate: a new
# scheduled workflow landing without a liveness leg, a staleness-set
# entry or the exemption fails here, in the same PR that added it.
uncovered=""
for w in $scheduled_workflows; do
  if [ "$w" = "$EXEMPT_WORKFLOW" ]; then
    continue
  fi
  if grep -qxF "$w" <<< "$liveness_legs"; then
    continue
  fi
  if grep -qxF "$w" <<< "$staleness_set"; then
    continue
  fi
  uncovered="$uncovered $w"
done
if [ -z "$uncovered" ]; then
  pass "every scheduled workflow carries a never-runs watch (liveness leg or staleness-set entry) or is the documented exemption"
else
  fail "scheduled workflows with no never-runs coverage:$uncovered" \
    "add the workflow to alert-canary.yml's WATCHED staleness set (if it has a notify job) or a Check <workflow> ran in last <window> liveness leg binding LIVENESS_WORKFLOW (if it does not), or extend the runbook's exemption list with a ruling, in the same PR that adds the schedule: trigger"
fi

# Case 2: every liveness leg names an existing, scheduled workflow. A
# leg bound to a workflow with no cron never fires; one bound to a
# renamed or removed workflow counts zero runs in its window forever
# and alarms daily.
stale_legs=""
for w in $liveness_legs; do
  wf_file="$WORKFLOWS_DIR/$w"
  if [ ! -f "$wf_file" ]; then
    stale_legs="$stale_legs $w(no-such-file)"
    continue
  fi
  if ! grep -Eq '^  schedule:' "$wf_file"; then
    stale_legs="$stale_legs $w"
  fi
done
if [ -z "$stale_legs" ]; then
  pass "every liveness leg names a workflow that exists and triggers on schedule"
else
  fail "liveness legs naming non-existent or non-scheduled workflows:$stale_legs" \
    "a liveness leg for a renamed, removed or descheduled workflow is a stale detector (it alarms daily on zero runs); fix the LIVENESS_WORKFLOW binding and this pin in the same PR"
fi

# Case 3: every staleness-set entry names an existing, scheduled
# workflow. A WATCHED entry for a renamed workflow reads the dead
# name's aging last run and files overdue issues forever.
stale_entries=""
for w in $staleness_set; do
  wf_file="$WORKFLOWS_DIR/$w"
  if [ ! -f "$wf_file" ]; then
    stale_entries="$stale_entries $w(no-such-file)"
    continue
  fi
  if ! grep -Eq '^  schedule:' "$wf_file"; then
    stale_entries="$stale_entries $w"
  fi
done
if [ -z "$stale_entries" ]; then
  pass "every staleness-set entry names a workflow that exists and triggers on schedule"
else
  fail "staleness-set entries naming non-existent or non-scheduled workflows:$stale_entries" \
    "a WATCHED entry for a renamed, removed or descheduled workflow files false overdue alarms forever; fix the WATCHED list and this pin in the same PR"
fi

# Case 4: the runbook's never-runs map names every scheduled workflow
# (both directions). The map is the coverage claim an on-call responder
# starts from; a scheduled workflow missing from it is undocumented
# coverage (a responder would check by hand what the canary already
# checks), and a workflow the map names that is not scheduled is a
# stale claim.
unnamed_in_map=""
for w in $scheduled_workflows; do
  if ! grep -qF "$w" <<< "$map_joined"; then
    unnamed_in_map="$unnamed_in_map $w"
  fi
done
if [ -z "$unnamed_in_map" ]; then
  pass "the runbook's never-runs map names every scheduled workflow"
else
  fail "scheduled workflows missing from the runbook's never-runs map:$unnamed_in_map" \
    "the map paragraph must enumerate the whole scheduled set; add the workflow (and its coverage form) in the same PR that adds the schedule: trigger"
fi

named_not_scheduled=""
for w in $(printf '%s' "$map_joined" | grep -oE '[a-z0-9-]+\.yml' | sort -u); do
  wf_file="$WORKFLOWS_DIR/$w"
  if [ ! -f "$wf_file" ]; then
    named_not_scheduled="$named_not_scheduled $w(no-such-file)"
    continue
  fi
  if ! grep -Eq '^  schedule:' "$wf_file"; then
    named_not_scheduled="$named_not_scheduled $w"
  fi
done
if [ -z "$named_not_scheduled" ]; then
  pass "every workflow the never-runs map names exists and triggers on schedule"
else
  fail "never-runs map names workflows that are not scheduled:$named_not_scheduled" \
    "either the workflow lost its schedule: trigger or was renamed; update the map paragraph and this pin together"
fi

# Case 5: the exemption half. alert-canary.yml itself must carry
# neither coverage form (watching the watcher is out of scope, #1432's
# ruling), and the runbook map must document that exemption - the
# both-direction pin the issue's gate asks for: if a future maintainer
# reverses the ruling and wires a watcher's watcher, the map paragraph
# and this pin must flip together.
if grep -qxF "$EXEMPT_WORKFLOW" <<< "$liveness_legs"; then
  fail "alert-canary.yml carries a liveness leg watching itself" \
    "watching the watcher is out of scope per #1432's ruling; either remove the leg or reverse the ruling, flip the runbook's exemption sentence and this pin in the same PR"
else
  pass "alert-canary.yml carries no liveness leg watching itself (#1432's ruling)"
fi
if grep -qxF "$EXEMPT_WORKFLOW" <<< "$staleness_set"; then
  fail "alert-canary.yml appears in its own staleness set" \
    "the notify-health step reads a notify job conclusion the canary does not carry, and watching the watcher is out of scope per #1432's ruling; remove the entry or reverse the ruling with this pin and the runbook exemption in the same PR"
else
  pass "alert-canary.yml is not in its own staleness set (#1432's ruling)"
fi
if grep -qF 'watching the watcher is explicitly out of' <<< "$map_joined"; then
  pass "the never-runs map documents the alert-canary.yml exemption (#1432's ruling)"
else
  fail "the never-runs map no longer documents the alert-canary.yml exemption" \
    "the map paragraph must record why the one exempt workflow is exempt; restore the exemption sentence or flip it with the coverage in the same PR"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
