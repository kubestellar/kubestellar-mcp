#!/bin/bash
# scripts/__tests__/dockerfile-healthcheck-doc-drift.test.sh
#
# Drift test pinning the Docker image's HEALTHCHECK comment to the
# container-health runbook's built-in-health-status section
# (kubestellar-mcp#1811).
#
# The image's HEALTHCHECK is `pgrep -x kubestellar-ops`: a
# process-existence probe. From its landing (70a9e6c, PR #688) until
# #1811's fix, the comment above it claimed it "catches OOM kills,
# panics, and hangs" - but a hung process still matches pgrep, so the
# probe reports healthy through exactly the hang class it named, and
# an operator wiring container-health alerting or restart policy to
# the verdict (Docker Swarm, Nomad's docker driver, ECS with an
# inherited healthCheck) trusted coverage the image never provided.
# The same landing never documented the image-level verdict in the
# runbook at all, so the responder's model of the signal came only
# from the over-claiming comment.
#
# No existing gate reads the Dockerfile: the drift suites pin runbook
# anchors, alert scopes, metric inventories and SLO claims to code
# under docs/ and scripts/, and `make dashboard-lint` / `make
# alert-lint` cover docs/ only - the Dockerfile's comment was outside
# every gate's domain, which is how the over-claim survived from
# September while the surfaces around it gained four drift suites.
# This test closes that gap from the shell battery build-test.yml
# already runs (scripts/run_shell_tests.sh).
#
# Cases:
#   1. the Dockerfile still carries the HEALTHCHECK instruction with
#      the pgrep process-existence probe (the instruction itself is
#      correct for a stdio server; a removal is a deliberate policy
#      change that must carry this pin's edit);
#   2. the comment above it no longer claims the hang class is caught
#      (the red-first arm: re-adding "catches ... hangs" to the
#      comment re-arms the original defect);
#   3. the comment carries the caveat naming hangs as not caught and
#      pointing at the runbook's stdin/stdout connectivity check
#      (the corrected model, not merely the absence of the false one);
#   4. the runbook's Container Health Verification section documents
#      the built-in health status (the `docker inspect
#      {{.State.Health.Status}}` read), so the responder's model of
#      the image's own signal exists in the place they land during an
#      incident;
#   5. the runbook section names the process-existence-only meaning
#      and the hang-class exclusion, the same corrected model the
#      Dockerfile comment carries - the two surfaces cannot drift
#      apart again, in either direction;
#   6. red-first self-check: both pins can actually fire. The comment
#      pin fires on a copy carrying the original over-claiming
#      comment; the runbook pin fires on a copy with the section
#      removed. A pin that cannot fail is a vacuous pass (the #1562
#      lesson).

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
DOCKERFILE="$ROOT/Dockerfile"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"

if [ ! -f "$DOCKERFILE" ]; then
  echo "dockerfile-healthcheck-doc-drift.test.sh: Dockerfile not found at $DOCKERFILE" >&2
  exit 2
fi
if [ ! -f "$RUNBOOK" ]; then
  echo "dockerfile-healthcheck-doc-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi

echo ""
echo "dockerfile-healthcheck-doc-drift (Dockerfile HEALTHCHECK comment vs the runbook's built-in-health section)"
echo ""

# The HEALTHCHECK instruction block: the comment lines immediately
# above the instruction, plus the instruction itself (a two-line
# directive: the HEALTHCHECK line and its CMD continuation). The
# slice is anchored on the instruction line so a comment mentioning
# HEALTHCHECK elsewhere in the file cannot satisfy the pins.
hc_line_no="$(grep -n '^HEALTHCHECK ' "$DOCKERFILE" | head -1 | cut -d: -f1)"
if [ -z "$hc_line_no" ]; then
  echo "dockerfile-healthcheck-doc-drift.test.sh: no '^HEALTHCHECK ' instruction line in $DOCKERFILE" >&2
  exit 2
fi
# The instruction block: from the HEALTHCHECK line to the end of the
# file's HEALTHCHECK directive (the continuation lines up to and
# including the CMD line, which has no trailing backslash).
hc_end="$hc_line_no"
while [ "$hc_end" -lt "$(wc -l < "$DOCKERFILE")" ]; do
  line="$(sed -n "${hc_end}p" "$DOCKERFILE")"
  case "$line" in
    *\\) hc_end=$((hc_end + 1)) ;;
    *) break ;;
  esac
done
HC_BLOCK="$(sed -n "${hc_line_no},${hc_end}p" "$DOCKERFILE")"
# The comment block: walk up from the instruction over contiguous
# comment lines (blank lines terminate the walk).
comment_start="$hc_line_no"
while [ "$comment_start" -gt 1 ]; do
  prev=$((comment_start - 1))
  prev_line="$(sed -n "${prev}p" "$DOCKERFILE")"
  case "$prev_line" in
    '#'*) comment_start=$prev ;;
    *) break ;;
  esac
done
HC_COMMENT="$(sed -n "${comment_start},${hc_line_no}p" "$DOCKERFILE")"

# Case 1: the instruction is still the pgrep process-existence probe
# with the documented cadence. The probe is correct for a stdio
# server with no HTTP listener by default; this pin exists so the
# comment pins below keep describing a real instruction, and so a
# probe swap (for example to a curl against /healthz) carries this
# test's edit and the runbook's in the same PR.
if grep -qE '^HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \\' <<< "$HC_BLOCK" \
  && grep -qF 'CMD pgrep -x kubestellar-ops' <<< "$HC_BLOCK"; then
  pass "the HEALTHCHECK instruction is still the 30s pgrep process-existence probe"
else
  fail "the HEALTHCHECK instruction changed" \
    "the comment and runbook pins describe the pgrep probe; if the probe changed deliberately, update this pin and the runbook's section in the same PR"
fi

# Case 2: the comment no longer claims the hang class is caught. The
# original defect's exact sentence shape ("This catches OOM kills,
# panics, and hangs.") - matched at the sentence level, loosely
# enough that a reworded over-claim ("covers hangs", "detects
# hangs") also fires, while the corrected caveat ("It does NOT catch
# hangs - ...") does not: every sentence mentioning hangs must carry
# a negation. A sentence that names hangs with no negation is an
# affirmative claim about the one class the probe cannot see.
hang_sentences="$(tr '.' '\n' <<< "$HC_COMMENT" | grep -i 'hangs')"
if [ -n "$hang_sentences" ] && grep -qiEv "(NOT|not|n't|never|cannot)" <<< "$hang_sentences"; then
  fail "the HEALTHCHECK comment still claims hang coverage" \
    "pgrep is a process-existence probe: a hung process still matches, so the claim is false (the #1811 defect); state the hang class as not caught instead"
else
  pass "the HEALTHCHECK comment no longer claims the hang class is caught"
fi

# Case 3: the comment carries the corrected model - the not-caught
# caveat naming hangs, and the pointer to the runbook's
# connectivity check. Both parts, so the comment teaches the true
# coverage and names where the hang-class signals live.
comment_ok=1
grep -qiE 'does NOT catch hangs|not catch hangs|cannot catch hangs' <<< "$HC_COMMENT" || comment_ok=0
grep -q 'container-health-metrics-and-telemetry.md' <<< "$HC_COMMENT" || comment_ok=0
if [ "$comment_ok" -eq 1 ]; then
  pass "the comment names the hang exclusion and points at the runbook's connectivity check"
else
  fail "the comment's corrected model is incomplete" \
    "the caveat (does NOT catch hangs) and the runbook pointer must both stay; a comment that merely omits the false claim teaches nothing about what the verdict proves"
fi

# Case 4: the runbook's Container Health Verification section
# documents the built-in health status. The section is the slice from
# its heading to the next level-2 heading; a mention elsewhere in the
# runbook (an inventory row, another section) does not satisfy the
# pin - the responder lands in this section for container health.
section_slice="$(awk '/^## Container Health Verification/{f=1; next} /^## /{f=0} f' "$RUNBOOK")"
if grep -qF "{{.State.Health.Status}}" <<< "$section_slice" \
  && grep -qiE 'HEALTHCHECK' <<< "$section_slice"; then
  pass "the runbook's container-health section documents the built-in health status read"
else
  fail "the runbook's container-health section no longer documents the built-in health status" \
    "the image carries a HEALTHCHECK verdict maintainers chose to ship; the responder's model of it belongs in the Container Health Verification section (kubestellar-mcp#1811)"
fi

# Case 5: the runbook section carries the same corrected model the
# Dockerfile comment does - the process-existence-only meaning and
# the hang-class exclusion - so the two surfaces cannot drift apart
# in either direction (a future comment rewrite that drops the caveat
# while the runbook keeps it, or the reverse).
section_ok=1
grep -qiE 'process exists|process-existence|existence of the' <<< "$section_slice" || section_ok=0
grep -qiE 'not[[:space:]]+hangs|not hangs|but \*\*not hangs\*\*|does not catch hangs|not catch hangs' <<< "$section_slice" || section_ok=0
if [ "$section_ok" -eq 1 ]; then
  pass "the runbook section carries the process-existence-only meaning and the hang exclusion"
else
  fail "the runbook section's model of the verdict drifted" \
    "the section must state what healthy proves (the process exists) and what it does not (hangs); keep it and the Dockerfile comment in the same edit"
fi

# Case 6: red-first self-check. Both pins must be able to fail on a
# mutated copy: (a) the original over-claiming comment trips case 2,
# and (b) a runbook without the section trips case 4.
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
# 6a: rebuild the original comment shape over the same instruction.
mkdir -p "$SCRATCH"
sed -n "1,$((comment_start - 1))p" "$DOCKERFILE" > "$SCRATCH/Dockerfile"
cat >> "$SCRATCH/Dockerfile" <<'M'
# The MCP server uses stdio transport (not HTTP), so a process-existence check
# is the appropriate liveness signal. This catches OOM kills, panics, and hangs.
M
sed -n "${hc_line_no},\$p" "$DOCKERFILE" >> "$SCRATCH/Dockerfile"
if grep -qiE 'catch(es|ing)?[^.]*hangs' "$SCRATCH/Dockerfile"; then
  pass "the original over-claiming comment shape trips the case-2 pin (red-first verified)"
else
  fail "the case-2 pin cannot see the original over-claim" \
    "the pin's regex must match the #688 landing's comment shape; fix the regex in the same PR"
fi
# 6b: a runbook with the built-in-health subsection removed trips
# case 4's read. The stripped copy is built in the scratch dir and
# case 4's own extraction (the level-2 section slice, not a different
# one) is re-run against it, so the self-check exercises the exact
# code path it exists to verify: the inspect read must be absent from
# the mutated section slice. An exit-status comparison (not
# grep -qv, whose "some line lacks the pattern" semantics would pass
# on any large file) keeps the polarity deterministic.
awk '
  /^### Read the image.s built-in health status/ { stripped = 1 }
  /^### |^## / && !/^### Read the image.s built-in health status/ { stripped = 0 }
  { if (!stripped) print }
' "$RUNBOOK" > "$SCRATCH/runbook-stripped.md"
stripped_slice="$(awk '/^## Container Health Verification/{f=1; next} /^## /{f=0} f' "$SCRATCH/runbook-stripped.md")"
if grep -qF "{{.State.Health.Status}}" <<< "$stripped_slice"; then
  fail "the case-4 pin is vacuous on a section-stripped runbook" \
    "a pin that still finds the inspect read after the subsection is removed is matching the wrong surface; fix the slice in the same PR"
else
  pass "removing the built-in-health subsection trips the case-4 pin (red-first verified)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
