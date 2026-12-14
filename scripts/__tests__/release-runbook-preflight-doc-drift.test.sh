#!/bin/bash
# scripts/__tests__/release-runbook-preflight-doc-drift.test.sh
#
# Drift test pinning the release-alert chain's landing runbook to the
# `Changelog pre-flight` gate in `.github/workflows/release.yml`
# (kubestellar-mcp#1613, issue #1596's gate; the runbook gap filed as
# kubestellar-mcp#1616).
#
# The gate creates a deliberate failure class on the scheduled release
# path: `scripts/check-release-changelog.sh` fails the `release` job
# BEFORE the tag is pushed when entry bullets still sit under
# `## [Unreleased]` or the `## [vX.Y.Z]` section for the version being
# cut does not exist. When that happens on a scheduled run, the
# `notify` job opens a `release-alert`-labeled issue whose body says
# only "See runbooks/release-rollback.md §0 for triage steps" - §0 is
# the landing doc for this alert, and before #1616 it enumerated only
# the infrastructure failure modes (expired token, publish error,
# version-bump logic) and its generic steps sent the responder hunting
# a cause that does not exist, away from the actual one-step remedy
# (perform the promotion, re-dispatch `release_type=weekly`).
#
# Neither the gate nor a runbook paragraph is wrong on its own; what
# is wrong is the two halves disagreeing, in either direction:
#
#   - a release.yml carrying the gate while §0 does not name the
#     pre-flight class is an alert whose own landing doc misdirects
#     the responder - the exact class the stuck-queued and
#     scheduled-workflow drift suites exist to prevent for their
#     alert chains, and the reason this repository's other
#     failure-response docs are all pinned while release-rollback.md
#     was not (grep -rn "release-rollback" scripts/__tests__/ was
#     empty before this suite);
#   - a §0 that documents the pre-flight class while release.yml has
#     no `Changelog pre-flight` step (the gate removed or renamed
#     away) is false coverage - a responder trusting the section would
#     read a non-gate red as "the gate working" and skip the generic
#     triage steps that red actually needs.
#
# These pins are source-driven in both directions, the same shape the
# scheduled-workflow-doc-drift and stuck-queued-wiring-doc-drift suites
# use: the gated state is read from release.yml (the `Changelog
# pre-flight` step invoking check-release-changelog.sh), and the
# documented state from §0's pre-flight subsection. The subsection's
# heading fragment ("is the red step `Changelog pre-flight`?") is the
# stable anchor, not line numbers: the paragraph wraps, and the
# heading is what a responder skims for.
#
# The notify body's §0 pointer is pinned too (the alert's landing doc
# must be the doc that carries the class): if the pointer text drifts
# to a different section name, the pre-flight guidance stops being the
# first thing the alert's reader sees and this suite fails naming the
# two files to reconcile.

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
RUNBOOK="$ROOT/runbooks/release-rollback.md"
RELEASE_YML="$ROOT/.github/workflows/release.yml"

if [ ! -f "$RUNBOOK" ]; then
  echo "release-runbook-preflight-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$RELEASE_YML" ]; then
  echo "release-runbook-preflight-doc-drift.test.sh: release workflow not found at $RELEASE_YML" >&2
  exit 2
fi

echo ""
echo "release-runbook-preflight-doc-drift (release.yml pre-flight gate vs runbook §0)"
echo ""

# The gated state, read from the workflow: the pre-flight step exists
# AND invokes the checker. Both anchors are required - a step named
# "Changelog pre-flight" that no longer runs the checker is not the
# gate this runbook section describes, and the checker invoked by a
# differently-named step still needs the section (the wiring is the
# invocation, the name is what the responder reads in the job list;
# the section teaches both, so both are pinned).
GATE_STEP="$(grep -c 'name: Changelog pre-flight' "$RELEASE_YML" || true)"
GATE_INVOKE="$(grep -c 'check-release-changelog\.sh' "$RELEASE_YML" || true)"
if [ "$GATE_STEP" -gt 0 ] && [ "$GATE_INVOKE" -gt 0 ]; then
  GATED=1
else
  GATED=0
fi

# The documented state, sliced to §0's pre-flight subsection so a
# stale sentence elsewhere in the runbook cannot satisfy the pin (the
# #1546 lesson: a claim phrase in the wrong paragraph reads as
# coverage). The slice runs from the subsection heading to the next
# heading at any level, and from §0's own heading to the next `## `
# for the cases that read the whole section.
# `|| true` on both heading greps: an absent heading is a case verdict
# (case 1's red leg reads it as the undocumented state), not a usage
# error - under set -euo pipefail the bare grep exits 2 and kills the
# suite before any case prints, giving a correct exit code with zero
# diagnostics (the SC2337 lesson the sibling suites each paid for).
PREFLIGHT_START="$(grep -nF 'is the red step `Changelog pre-flight`?' "$RUNBOOK" | head -1 | cut -d: -f1 || true)"
if [ -n "$PREFLIGHT_START" ]; then
  PREFLIGHT_END="$(awk -v s="$PREFLIGHT_START" 'NR > s && /^#{2,3} /{print NR; exit}' "$RUNBOOK")"
  if [ -z "$PREFLIGHT_END" ]; then PREFLIGHT_END="$(wc -l < "$RUNBOOK")"; fi
  PREFLIGHT_SECTION="$(sed -n "${PREFLIGHT_START},${PREFLIGHT_END}p" "$RUNBOOK")"
else
  PREFLIGHT_SECTION=""
fi

SECTION0_START="$(grep -nF '## 0. Detecting a silently-failed' "$RUNBOOK" | head -1 | cut -d: -f1)"
if [ -z "$SECTION0_START" ]; then
  echo "release-runbook-preflight-doc-drift.test.sh: §0 heading not found in $RUNBOOK" >&2
  exit 2
fi
SECTION0_END="$(awk -v s="$SECTION0_START" 'NR > s && /^## /{print NR; exit}' "$RUNBOOK")"
if [ -z "$SECTION0_END" ]; then SECTION0_END="$(wc -l < "$RUNBOOK")"; fi
SECTION0="$(sed -n "${SECTION0_START},${SECTION0_END}p" "$RUNBOOK")"

# Newline-joined before matching, the same shape the sibling drift
# suites use for wrapped sentences: the subsection's sentences wrap
# mid-phrase ("not an\ninfrastructure fault"), so a per-line record
# can never see both halves of the sentence it must judge. Joining on
# spaces (not removing them) keeps fragment boundaries intact, and the
# follow-on squeeze collapses the hanging indentation so a fragment
# split by exactly one wrapped line still matches.
PREFLIGHT_JOINED="$(printf '%s' "$PREFLIGHT_SECTION" | tr '\n' ' ' | tr -s ' ')"
SECTION0_JOINED="$(printf '%s' "$SECTION0" | tr '\n' ' ' | tr -s ' ')"

# Case 1: the gate landed => §0 carries the pre-flight subsection.
# While release.yml runs the checker under its named step, the section
# the notify alert points at must name the class, or the alert's
# reader is misdirected (the #1616 finding).
if [ "$GATED" -eq 1 ]; then
  if grep -qF 'is the red step `Changelog pre-flight`?' <<< "$PREFLIGHT_JOINED"; then
    pass "release.yml's pre-flight gate has its failure class documented in §0"
  else
    fail "release.yml gates the stable tag on Changelog pre-flight but §0 documents no pre-flight failure class" \
      "add the pre-flight subsection to §0 (discriminator, promotion remedy, weekly re-dispatch) - the notify alert lands readers on §0"
  fi
else
  if grep -qF 'is the red step `Changelog pre-flight`?' <<< "$PREFLIGHT_JOINED"; then
    fail "§0 documents a Changelog pre-flight failure class but release.yml carries no such gate" \
      "either the gate was removed/renamed (update §0 to match) or the section documents coverage that does not exist"
  else
    pass "no pre-flight gate in release.yml and §0 claims none"
  fi
fi

# Case 2: the subsection (when present) carries the discriminator -
# the red step's name in the job list. Without it a responder cannot
# tell a gate red from an infrastructure red before opening logs.
if [ -n "$PREFLIGHT_JOINED" ]; then
  if grep -qF "the red step's name" <<< "$PREFLIGHT_JOINED" && grep -qF 'Changelog pre-flight' <<< "$PREFLIGHT_JOINED"; then
    pass "the pre-flight subsection names the discriminator (the red step's name)"
  else
    fail "the pre-flight subsection does not teach the discriminator" \
      "a responder must be able to tell a gate red from an infrastructure red from the job list alone"
  fi
else
  if [ "$GATED" -eq 1 ]; then
    fail "the pre-flight subsection is absent so its discriminator cannot be checked" \
      "covered by case 1; this leg keeps the absent-subsection state explicit"
  else
    pass "no pre-flight subsection to carry a discriminator (no gate)"
  fi
fi

# Case 3: the subsection carries the remedy - the promotion plus the
# manual re-dispatch. The remedy is what distinguishes this class from
# the generic "fix the underlying cause" steps; a subsection without
# it still sends the responder bug-hunting.
if [ -n "$PREFLIGHT_JOINED" ]; then
  if grep -qF 'workflow_dispatch' <<< "$PREFLIGHT_JOINED" && grep -qF 'release_type=weekly' <<< "$PREFLIGHT_JOINED"; then
    pass "the pre-flight subsection carries the promotion remedy and the weekly re-dispatch"
  else
    fail "the pre-flight subsection does not carry the full remedy (promotion + release_type=weekly re-dispatch)" \
      "the remedy is the section's reason to exist; without it the responder follows the generic fix-the-cause steps"
  fi
else
  if [ "$GATED" -eq 1 ]; then
    fail "the pre-flight subsection is absent so its remedy cannot be checked" \
      "covered by case 1; this leg keeps the absent-subsection state explicit"
  else
    pass "no pre-flight subsection to carry a remedy (no gate)"
  fi
fi

# Case 4: the subsection must NOT fold the pre-flight red into the
# infrastructure enumeration without distinguishing it - the falsified
# reading #1616 filed. A sentence claiming the pre-flight red is an
# infrastructure fault (the pre-#1616 §0 world: the only failure modes
# named were token/publish/version-bump) is exactly the misdirection
# this suite exists to catch. The negative anchor is the section's own
# distinguishing sentence: while the gate is documented, §0 must say
# the red is the gate working, not a broken pipeline.
if [ "$GATED" -eq 1 ]; then
  if grep -qF 'gate working as designed' <<< "$PREFLIGHT_JOINED"; then
    pass "the pre-flight subsection distinguishes the gate red from an infrastructure fault"
  else
    fail "the pre-flight subsection does not say the gate red is the gate working as designed" \
      "without the distinction a responder treats a deliberate red as a broken pipeline (the #1616 finding's core)"
  fi
else
  if grep -qF 'gate working as designed' <<< "$PREFLIGHT_JOINED"; then
    fail "§0 says the pre-flight red is the gate working but release.yml carries no gate" \
      "the distinguishing sentence documents coverage that does not exist"
  else
    pass "no gate-distinguishing sentence without a gate"
  fi
fi

# Case 5: the notify alert's landing pointer must agree with §0 - the
# alert body names this section by number, so the section it names
# must be the one carrying the pre-flight class. A pointer drift to
# another section number (a future §0 renumber) strands the class.
NOTIFY_POINTER="$(grep -c 'runbooks/release-rollback.md §0' "$RELEASE_YML" || true)"
if [ "$NOTIFY_POINTER" -gt 0 ]; then
  if [ "$GATED" -eq 1 ] && grep -qF 'is the red step `Changelog pre-flight`?' <<< "$SECTION0_JOINED"; then
    pass "the notify alert's §0 pointer lands on the section that carries the pre-flight class"
  elif [ "$GATED" -eq 0 ]; then
    pass "the notify alert's §0 pointer exists and no gate needs a class landing"
  else
    fail "the notify alert points at §0 but the pre-flight class is not in §0" \
      "the alert's landing doc must cover every failure class the alert fires on - reconcile the pointer or the section"
  fi
else
  pass "no §0 pointer in the notify body (renamed or restructured); nothing to reconcile"
fi

# Case 6: §0's generic infrastructure enumeration stays present so
# the non-gate failure classes keep their triage steps - this suite
# adds a class to §0, it must not let a future edit drop the generic
# steps the other classes need.
if grep -qF 'expired' <<< "$SECTION0_JOINED" && grep -qF 'publish error' <<< "$SECTION0_JOINED"; then
  pass "§0 keeps the generic infrastructure-failure enumeration"
else
  fail "§0 lost the generic infrastructure-failure enumeration" \
    "the pre-flight class is additional, not a replacement; the token/publish/version-bump classes still need their steps"
fi

echo ""
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✓ $TESTS_PASSED drift checks passed"
  exit 0
else
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
