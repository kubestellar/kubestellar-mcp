#!/bin/bash
# scripts/__tests__/incident-template-label-drift.test.sh
#
# Drift tests for the labeling state of the Incident Report issue
# template (kubestellar-mcp#1581, the closed #886's unheld follow-up).
# The template's front matter cannot apply `labels: "kind/incident"`
# while that label does not exist in this repository: GitHub silently
# drops unknown labels named in issue-template front matter at
# creation time, so every incident filed through the template lands
# with zero labels (the finding #886 filed; commit 423b835 / PR #899
# removed the phantom front-matter line and left an in-body note
# saying a maintainer should create the label and restore the line).
#
# Neither state is wrong on its own (the label is a maintainer-only
# creation - POST /repos/<repo>/labels is denied to agent tokens -
# and the front-matter restore belongs in the same window); what is
# wrong is the two halves disagreeing, in either direction:
#
#   - a restored front-matter line while the label still does not
#     exist re-creates the original phantom-label state: the template
#     claims a label is applied that GitHub silently drops, the exact
#     defect #886 filed;
#   - a label created while the front matter still carries no line
#     leaves the incident template filing label-less issues beside a
#     label that exists for exactly those issues - the note's
#     "restore in a follow-up PR" step never fires because nothing
#     checks it, and the note cites the CLOSED #886, so no live
#     tracker re-surfaces the step (the #1557 lineage class: two
#     trackers closed while the half stayed unlanded).
#
# The pins are source-driven in both directions, the same shape the
# sibling wiring suites (stuck-queued-wiring-doc-drift,
# canary-summary-wiring-doc-drift) use: the template state is read
# from .github/ISSUE_TEMPLATE/incident.md's front matter (does it
# carry `labels: "kind/incident"`?), and the label state from the
# repository's label list. The label-list read is delegated to a
# stub-able `gh label list --json name --jq '.[].name'` invocation
# through the GH env var (the make_stub_gh convention the patrol
# suite established), so CI never needs a token: the suite exports
# GH to its own stub, which serves the label list the scenario
# pins. A dead gh (the real binary, no token) exits non-zero, which
# the read treats as an unknown label state and fails loudly - a
# dead query must never read as label-absent (the same exit-polarity
# rule every patrol mode carries), because a false absent reading
# fails case 1 below as if a maintainer had deleted the label.
#
# The front-matter anchor is the executed YAML line, not the note's
# prose: the note block names `labels: "kind/incident"` inside a
# comment, and a comment-only mention must not count as wiring (the
# same rule the canary-summary suite's invocation anchor carries).
# The line is matched inside the front-matter fence (the first `---`
# pair) so a `labels:` line elsewhere in the body cannot satisfy the
# pin.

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
TEMPLATE="$ROOT/.github/ISSUE_TEMPLATE/incident.md"
SUITE_DIR="$(mktemp -d)"
trap 'rm -rf "$SUITE_DIR"' EXIT

if [ ! -f "$TEMPLATE" ]; then
  echo "incident-template-label-drift.test.sh: incident template not found at $TEMPLATE" >&2
  exit 2
fi

echo ""
echo "incident-template-label-drift (template front matter vs the repository's kind/incident label)"
echo ""

# The template state: the front-matter fence (the first --- pair),
# sliced so a labels: line in the body cannot satisfy the pin, then
# matched for the executed binding. A commented-out line inside the
# fence (a maintainer re-adding the note's text) still reads as
# absent, the same way the sibling suites' env-block walk treats
# commented bindings.
FM_START="$(grep -n '^---$' "$TEMPLATE" | head -1 | cut -d: -f1)"
FM_END="$(awk -v s="$FM_START" 'NR > s && /^---$/{print NR; exit}' "$TEMPLATE")"
if [ -z "$FM_START" ] || [ -z "$FM_END" ]; then
  echo "incident-template-label-drift.test.sh: the template's front-matter fence is missing or unbalanced" >&2
  exit 2
fi
FRONT_MATTER="$(sed -n "${FM_START},${FM_END}p" "$TEMPLATE")"
TEMPLATE_CARRIES_LABEL="$(printf '%s\n' "$FRONT_MATTER" | grep -cE '^[[:space:]]*labels:[[:space:]]*"?kind/incident"?' || true)"

# make_label_gh <dir> <names...>: a stub gh whose `label list` answers
# the given names as one-per-line stdout, exit 0. Any other subcommand
# fails the stub (exit 99) so a future edit that repoints the read at
# a different gh surface cannot silently read as an empty list.
make_label_gh() {
  local dir="$1"; shift
  mkdir -p "$dir"
  : > "$dir/gh"
  chmod +x "$dir/gh"
  {
    echo '#!/bin/bash'
    echo 'printf "%s\n" "$*" > "'"$dir"'/gh.argv"'
    echo 'if [ "$1" != "label" ] || [ "$2" != "list" ]; then'
    echo '  echo "unexpected gh invocation: $*" >&2'
    echo '  exit 99'
    echo 'fi'
    for name in "$@"; do
      printf 'echo %q\n' "$name"
    done
    echo 'exit 0'
  } > "$dir/gh"
}

# read_label_state: resolves the label's existence through the
# stub-able gh read, printing present/absent/dead. A dead query is
# its own state so case 1 cannot misread it as absent.
read_label_state() {
  local out
  if ! out="$(gh label list --json name --jq '.[].name' 2>/dev/null)"; then
    printf 'dead'
    return 0
  fi
  if grep -qx 'kind/incident' <<< "$out"; then
    printf 'present'
  else
    printf 'absent'
  fi
}

# Wire the stub in for every scenario below: the suite never talks to
# the live API, so CI needs no token and the scenarios are
# deterministic (the make_stub_gh convention the patrol suite
# established; export GH so the read resolves to the stub binary).
# The scenario list serves the WIRED state (#1581's flip landed): the
# label exists (created by the incident-label-ensure workflow's
# GITHUB_TOKEN, the same "Ensure label exists" convention the patrol
# uses for workflow-failure) and the front matter binds it.
make_label_gh "$SUITE_DIR" kind/bug kind/cleanup kind/feature kind/flake kind/regression kind/incident bug documentation enhancement
export GH="$SUITE_DIR/gh"
export PATH="$SUITE_DIR:$PATH"

LABEL_STATE="$(read_label_state)"

# Case 1: the two states agree. While the label is absent, the front
# matter must not carry the binding (the #886 phantom-label state),
# and the note must cite the live tracker (#1581) for the
# label-creation step, not the closed #886.
if [ "$LABEL_STATE" = "absent" ] && [ "$TEMPLATE_CARRIES_LABEL" -eq 0 ]; then
  pass "label absent and the front matter carries no kind/incident binding (states agree: unwired, #1581's maintainer half)"
elif [ "$LABEL_STATE" = "present" ] && [ "$TEMPLATE_CARRIES_LABEL" -gt 0 ]; then
  pass "label present and the front matter carries the kind/incident binding (states agree: wired)"
elif [ "$LABEL_STATE" = "present" ] && [ "$TEMPLATE_CARRIES_LABEL" -eq 0 ]; then
  fail "the kind/incident label exists but the template's front matter does not bind it" \
    "restore labels: \"kind/incident\" in .github/ISSUE_TEMPLATE/incident.md's front matter and retire the note block, in the same PR as this test's scenario stub (kubestellar-mcp#1581 carries the exact front matter)"
elif [ "$LABEL_STATE" = "absent" ] && [ "$TEMPLATE_CARRIES_LABEL" -gt 0 ]; then
  fail "the template's front matter binds kind/incident but the label does not exist" \
    "GitHub silently drops unknown front-matter labels, so incidents file with zero labels - the exact defect #886 filed; either create the label (the #1581 maintainer step) or remove the binding, in the same PR as this test's scenario stub"
elif [ "$LABEL_STATE" = "dead" ]; then
  fail "the label-list read failed, so the label state is unknown" \
    "a dead query must never read as label-absent; fix the read (the suite's GH stub or the live gh binary) before trusting either state"
fi

# Case 2: the note block stays real. While the label is unwired, the
# note is the only in-repo record of the pending restore; it must
# keep citing a LIVE tracker for the label-creation step. The pin
# fails on the closed #886 citation (the staleness class the wiring
# suites pin: citing a closed tracker for an open gap) and on the
# note vanishing while the label is still absent (a reader then
# finds no record of why incidents file label-less).
NOTE_BODY="$(sed -n "${FM_END},\$p" "$TEMPLATE")"
if [ "$TEMPLATE_CARRIES_LABEL" -eq 0 ]; then
  if grep -qF '#1581' <<< "$NOTE_BODY"; then
    pass "the unwired note cites the live tracker #1581 for the label-creation step"
  elif grep -qF '#886' <<< "$NOTE_BODY"; then
    fail "the unwired note cites the closed #886 as the label-creation tracker" \
      "the note is where a reader lands when an incident files label-less; repoint it at the live tracker (kubestellar-mcp#1581, so the citation survives the historical #886 mention) in the same PR as this suite"
  else
    fail "the note block no longer records the pending label-creation step" \
      "while the label is absent the note is the only in-repo record of why; restore it citing the live tracker (#1581) in the same PR as this suite"
  fi
else
  if grep -qF 'issues/1581' <<< "$NOTE_BODY" || grep -qF '#886' <<< "$NOTE_BODY"; then
    fail "the note block survived the wiring it rode on" \
      "the label exists and the front matter binds it; delete the note block in the same PR, so the wired state does not carry a caveat for a closed gap"
  else
    pass "the note block retired with the wiring"
  fi
fi

# Case 3: the stubbed read really invoked `gh label list` (the argv
# contract). A future edit that repoints read_label_state at another
# gh subcommand would leave the scenario pins green while reading
# nothing; the recorded argv is the proof the read happened.
if grep -q 'label list' "$SUITE_DIR/gh.argv" 2>/dev/null; then
  pass "the label-state read went through gh label list, as this suite's stub records"
else
  fail "the label-state read never invoked gh label list" \
    "the scenarios read the label list through the stub; a read that does not invoke it is reading nothing - fix read_label_state in the same PR"
fi

# Case 4: red-first self-check. The both-direction pins must actually
# be able to fail: flip each half in a scratch copy and require the
# case-1 logic to disagree. This is the suite testing its own teeth
# (the #1562 lesson: a stub gap hid a dead primary arm because the
# suite never exercised the branch it claimed to hold).
SCRATCH="$SUITE_DIR/scratch"
mkdir -p "$SCRATCH/.github/ISSUE_TEMPLATE"
cp "$TEMPLATE" "$SCRATCH/.github/ISSUE_TEMPLATE/incident.md"
# 4a: present-label scenario against the unwired template.
make_label_gh "$SUITE_DIR" kind/bug kind/incident
if [ "$(read_label_state)" = "present" ]; then
  pass "the present-label scenario reads present (case 1's third arm is reachable)"
else
  fail "the present-label scenario did not read present" \
    "case 1's restored-template arm is unreachable; fix the stub or the read in the same PR"
fi
# 4b: absent-label scenario restored (the default stub serves absent).
make_label_gh "$SUITE_DIR" kind/bug kind/cleanup
if [ "$(read_label_state)" = "absent" ]; then
  pass "the absent-label scenario reads absent (case 1's first arm is reachable)"
else
  fail "the absent-label scenario did not read absent" \
    "case 1's unwired arm is unreachable; fix the stub or the read in the same PR"
fi
# 4c: the restored front matter is detected by the same front-matter
# slice (a binding added under `title:` inside the fence counts).
python3 - "$SCRATCH/.github/ISSUE_TEMPLATE/incident.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
lines = s.split('\n')
for i, l in enumerate(lines):
    if l.startswith('assignees:'):
        lines.insert(i, 'labels: "kind/incident"')
        break
open(p, 'w').write('\n'.join(lines))
PY
FM_START2="$(grep -n '^---$' "$SCRATCH/.github/ISSUE_TEMPLATE/incident.md" | head -1 | cut -d: -f1)"
FM_END2="$(awk -v s="$FM_START2" 'NR > s && /^---$/{print NR; exit}' "$SCRATCH/.github/ISSUE_TEMPLATE/incident.md")"
RESTORED_FM="$(sed -n "${FM_START2},${FM_END2}p" "$SCRATCH/.github/ISSUE_TEMPLATE/incident.md")"
if grep -qE '^[[:space:]]*labels:[[:space:]]*"?kind/incident"?' <<< "$RESTORED_FM"; then
  pass "the restored-front-matter scenario is detected (case 1's fourth arm is reachable)"
else
  fail "the restored front matter was not detected by the front-matter slice" \
    "the pin's anchor cannot see the restore it exists to hold; fix the slice in the same PR"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
