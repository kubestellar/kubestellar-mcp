#!/bin/bash
# scripts/__tests__/shellcheck-pin-doc-drift.test.sh
#
# Drift test pinning the ShellCheck version pin in
# .github/workflows/shellcheck.yml to the tree's actual cleanliness under
# that version, and pinning the two-gate record the #1382/#1430/#1453
# incident class is documented with (filed as kubestellar-mcp#1453 by the
# quality lane; this is the operational follow-on the issue's "why it
# matters" paragraph calls for).
#
# The class, three times over: the advisory shellcheck gate is the only
# automated check that catches new ShellCheck findings on unchanged files
# before the runner image moves (#1382, SC2337, gate pinned to survive it;
# #1430, three merged PRs reintroduced 11 pipe-into-grep sites while the
# pin sat at v0.11.0 and no gate noticed; #1453, the unblocked bump back
# to v0.12.0 sat unowned because #1430 closed when its rewrites landed and
# recorded the bump only as prose in a closed issue). Every link in that
# chain is a coupling no existing gate holds: the pin itself, the comment
# above it that records why it moves, and `make shell-lint`'s coverage in
# the required build job, which runs the runner image's distro ShellCheck
# and goes red on unchanged files the moment that image moves past the
# pinned version - the #1382 replay against a merge-gating check.
#
# Cases:
#   1. the workflow pins an explicit vX.Y.Z version, not "stable" (the
#      unpinned form is what turned the gate red on every scripts-touching
#      PR in #1382);
#   2. the pin comment still records the bump condition and the two
#      incident numbers, so an editor reads the coupling before moving the
#      pin (the comment is the only place the bump contract lives);
#   3. the pin comment still names SC2337 or the moving-"stable" hazard -
#      whichever rationale the comment carries, dropping it entirely means
#      the next pin edit looks like a version bump with no history;
#   4. `make shell-lint` still exists and still shells out to
#      `shellcheck --severity=warning` over scripts/*.sh AND
#      scripts/__tests__/*.sh, matching the advisory gate's scandir, so
#      the two gates keep watching the same tree (a make target that
#      silently narrows to scripts/*.sh only would un-watch every test
#      file the advisory gate watches);
#   5. the runbook's scheduled-workflow section still documents the pin
#      gap with #1453 (the record cannot be dropped while the bump it
#      tracks is in flight or after it lands);
#   6. the runbook's stated pin matches the workflow's actual pin,
#      version-agnostically - whichever version either moves to, the two
#      must move together. This is the durable coupling: the runbook's
#      "(currently `vX.Y.Z` ...)" sentence and the workflow's version:
#      line cannot drift apart, so the #1454 bump (or any future pin
#      change) carries its runbook edit or fails CI here.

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
WF="$ROOT/.github/workflows/shellcheck.yml"
MAKEFILE="$ROOT/Makefile"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/ci-incidents-and-escalation.md"

if [ ! -f "$WF" ]; then
  echo "shellcheck-pin-doc-drift.test.sh: workflow not found at $WF" >&2
  exit 2
fi
if [ ! -f "$MAKEFILE" ]; then
  echo "shellcheck-pin-doc-drift.test.sh: Makefile not found at $MAKEFILE" >&2
  exit 2
fi
if [ ! -f "$RUNBOOK" ]; then
  echo "shellcheck-pin-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi

echo ""
echo "shellcheck-pin-doc-drift (workflow pin vs comment vs make target vs runbook)"
echo ""

# The pin line. Anchored to the start of the line so a comment mentioning
# `version:` cannot satisfy the extraction.
pin_line="$(grep -E '^\s+version:' "$WF" | tail -1)"
if [ -z "$pin_line" ]; then
  echo "shellcheck-pin-doc-drift.test.sh: no 'version:' input line found in $WF" >&2
  exit 2
fi
pin="$(printf '%s' "$pin_line" | sed -E 's/.*version:[[:space:]]*//')"

# Case 1: the pin is an explicit vX.Y.Z, never "stable" or empty. An
# unpinned gate is what #1382 filed: "stable" moved 0.11.0 -> 0.12.0 and
# the new SC2337 turned the gate red on unchanged files.
if grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$' <<< "$pin"; then
  pass "shellcheck gate pins an explicit version ($pin), not 'stable'"
else
  fail "shellcheck gate's version input is '$pin'" \
    "the pin must be an explicit vX.Y.Z ('stable' moves under the gate on every release, #1382); if the pin was dropped deliberately, update this test and the runbook's two-gate record in the same PR"
fi

# Case 2: the comment above the pin still records the bump contract -
# both incident numbers and the bump-together phrasing. The comment is
# the only place a future editor learns that script rewrites and pin
# bumps are one change, not two. The comment is matched as one joined
# line (comment markers stripped, lines space-joined) because the
# bump-together phrasing legitimately wraps across comment lines - both
# the current form ("after which bump this pin together") and the #1454
# replacement form ("Bump this / pin together with any script change")
# carry it, and a line-scoped grep would miss the wrapped one.
comment_block="$(sed -n '/Run ShellCheck/,$p' "$WF" | sed -n '/# Pin the ShellCheck version/,/version:/p')"
comment_joined="$(printf '%s\n' "$comment_block" | sed 's/^[[:space:]]*#[[:space:]]*//' | tr '\n' ' ')"
comment_ok=1
grep -q '#1382' <<< "$comment_joined" || comment_ok=0
grep -qE '#1381|#1431|#1430' <<< "$comment_joined" || comment_ok=0
grep -qE '[Bb]ump this( pin)? together' <<< "$comment_joined" || comment_ok=0
if [ "$comment_ok" -eq 1 ]; then
  pass "pin comment still records the bump contract (#1382, the SC2337 rewrites, bump-together)"
else
  fail "pin comment no longer records the bump contract" \
    "the comment above version: is the only record that script rewrites and pin bumps land together; restore the #1382 reference and the bump-together phrasing in the same PR as any pin edit"
fi

# Case 3: the comment still carries a rationale for WHY the pin exists -
# the moving "stable" hazard or SC2337. Dropping both means the pin
# reads as preference, not incident response, and the next editor has no
# reason not to unpin it.
if grep -q 'stable' <<< "$comment_joined" && { grep -q 'SC2337' <<< "$comment_joined" || grep -q '#1382' <<< "$comment_joined"; }; then
  pass "pin comment still carries the pin rationale (moving 'stable' + SC2337/#1382)"
else
  fail "pin comment lost its rationale" \
    "the comment must keep naming what the pin defends against (moving 'stable' releases, the SC2337 incident) or the next edit can unpin it with no visible cost"
fi

# Case 4: `make shell-lint` still exists and still checks both trees at
# --severity=warning, matching the advisory gate's scandir. The two gates
# disagreeing about WHICH files they watch is the quiet half of the
# #1382/#1453 record: the required build job runs the distro ShellCheck,
# so when the runner image moves past the pinned version, every file only
# this target watches goes red on unchanged files.
make_body="$(sed -n '/^shell-lint:/,/^\./p' "$MAKEFILE")"
make_ok=1
grep -q 'shellcheck --severity=warning\|shellcheck .*--severity=warning' <<< "$make_body" || make_ok=0
grep -q 'scripts/\*\.sh' <<< "$make_body" || make_ok=0
grep -q 'scripts/__tests__/\*\.sh' <<< "$make_body" || make_ok=0
if [ "$make_ok" -eq 1 ]; then
  pass "make shell-lint still checks scripts/*.sh and scripts/__tests__/*.sh at --severity=warning"
else
  fail "make shell-lint no longer mirrors the advisory gate's coverage" \
    "the Makefile target must keep checking both script trees at warning severity, or the required build job and the advisory gate stop watching the same files; update this pin together with any narrowing"
fi

# Case 5: the runbook's shellcheck-pin paragraph lives in the
# scheduled-workflow safeguards section (safeguard 11); scoped the same way
# the other drift tests scope theirs, so a mention elsewhere cannot satisfy
# it.
section_start="$(grep -nF '## Detecting a Failed Scheduled Workflow' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$section_start" ]; then
  echo "shellcheck-pin-doc-drift.test.sh: scheduled-workflow section heading not found in $RUNBOOK" >&2
  exit 2
fi
section_end="$(awk -v s="$section_start" 'NR > s && /^## /{print NR; exit}' "$RUNBOOK")"
if [ -z "$section_end" ]; then section_end="$(wc -l < "$RUNBOOK")"; fi
# Capture the section once and grep the herestring, per the SC2337/SIGPIPE
# convention from 0988e4b and #1431: piping sed into grep -q races grep's
# early exit against sed's write under set -o pipefail.
section="$(sed -n "${section_start},${section_end}p" "$RUNBOOK")"

if grep -q 'shellcheck' <<< "$section" && grep -q '#1453' <<< "$section"; then
  pass "runbook's scheduled-workflow section documents the shellcheck pin gap with #1453"
else
  fail "runbook's scheduled-workflow section no longer documents the shellcheck pin gap" \
    "the shellcheck-pin paragraph (safeguard 11) must keep naming #1453 and the two-gate disagreement, or the next pin incident starts from an undocumented state"
fi

# Case 6: the runbook must state the current pin so a responder reading it
# mid-incident knows which version the advisory gate runs. The pin is read
# from the runbook's own "(currently `vX.Y.Z` ...)" phrasing and compared
# against the workflow's actual pin, so the check is version-agnostic: it
# holds whichever version the pin sits at, and a pin change without the
# matching runbook edit fails it. That is the durable form of the coupling -
# the runbook statement and the workflow pin cannot drift apart, whatever
# version either moves to.
runbook_pin="$(printf '%s' "$section" | grep -oE 'currently `v[0-9]+\.[0-9]+\.[0-9]+`' | head -1 | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+')"
if [ -z "$runbook_pin" ]; then
  fail "runbook no longer states the current pin" \
    "the safeguard-11 paragraph must name the advisory gate's current version pin as (currently \`vX.Y.Z\`, ...); update it in the same PR as any pin change"
elif [ "$runbook_pin" = "$pin" ]; then
  pass "runbook's stated pin ($runbook_pin) matches the workflow's pin"
else
  fail "runbook states pin $runbook_pin but the workflow pins $pin" \
    "the workflow pin moved without the runbook following (or vice versa); update both in the same PR - the runbook's '(currently \`vX.Y.Z\` ...)' sentence and .github/workflows/shellcheck.yml's version: line"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
