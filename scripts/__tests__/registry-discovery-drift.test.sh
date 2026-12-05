#!/bin/bash
# scripts/__tests__/registry-discovery-drift.test.sh
#
# Drift test pinning ROADMAP.md's "Discovery and distribution" registry rows
# to the repository facts they cite (kubestellar-mcp#1409).
#
# Issue #1409 was filed on the belief that the MCP Registry submission and
# the glama.ai listing were both unstarted, proposing a draft PR to
# modelcontextprotocol/servers. All three premises were stale: the Registry
# has carried io.github.kubestellar/kubestellar-mcp since 2026-09-25
# (release run 35959099025's 422 description-length failure was fixed by
# #979 and publishing has run on every release since), glama.ai's directory
# page is live and auto-ingested, and modelcontextprotocol/servers' own
# README now routes community servers to the Registry instead of accepting
# directory PRs. The ROADMAP rows were ticked with that evidence (#1409).
#
# A ticked checkbox whose evidence is repository files can silently rot the
# same way the alert job-name drift did (#1420): nothing else in CI reads
# ROADMAP.md. This test fails when either side drifts, mirroring
# pr-target-burst-doc-drift.test.sh's role for the runbook. Cases:
#
#   1. both discovery rows are ticked ([x]) — unticking one means the
#      discovery state changed and the evidence citations must be updated
#      in the same edit, not left half-done;
#   2. the registry row still cites the publish workflow and #951, the PR
#      that wired it into release.yml;
#   3. the registry row still cites #979, the fix for the one publish
#      failure the Registry's 100-char description cap caused;
#   4. the glama row still carries the live listing URL;
#   5. the publish workflow exists and still publishes server.json via
#      mcp-publisher (the artifact the registry entry is built from);
#   6. release.yml still calls publish-mcp-registry.yml after publish-ghcr
#      (the sequencing #951 established — the Registry verifies the OCI
#      image, so publishing before the image push fails);
#   7. server.json's description stays within the Registry's 100-char
#      cap, so the committed artifact cannot reintroduce the 422.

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
ROADMAP="$ROOT/ROADMAP.md"
PUBLISH_WF="$ROOT/.github/workflows/publish-mcp-registry.yml"
RELEASE_WF="$ROOT/.github/workflows/release.yml"
SERVER_JSON="$ROOT/server.json"

for f in "$ROADMAP" "$PUBLISH_WF" "$RELEASE_WF" "$SERVER_JSON"; do
  if [ ! -f "$f" ]; then
    echo "registry-discovery-drift.test.sh: required file not found at $f" >&2
    exit 2
  fi
done

echo ""
echo "registry-discovery-drift (ROADMAP discovery rows vs registry pipeline)"
echo ""

# The two discovery rows, scoped to the Discovery and distribution section
# so a future roadmap edit cannot move a checkbox out from under the pins.
discovery_section="$(sed -n '/^### Discovery and distribution/,/^### /p' "$ROADMAP" | sed '$d')"

# Case 1: both rows are ticked. The registry row cites the Registry entry
# and the glama row cites the glama listing; match on the distinguishing
# link targets, not the whole (long) line.
registry_row="$(printf '%s\n' "$discovery_section" | grep -F 'registry.modelcontextprotocol.io' | head -1)"
glama_row="$(printf '%s\n' "$discovery_section" | grep -F 'glama.ai/mcp/servers' | head -1)"

if printf '%s' "$registry_row" | grep -qE '^- \[x\] Publish to the' && \
   printf '%s' "$glama_row" | grep -qE '^- \[x\] List on'; then
  pass "both discovery rows (Registry publish, glama listing) are ticked"
else
  fail "a discovery row is no longer ticked" \
    "the registry publish or glama listing state changed; update the row's evidence citations together with the checkbox, and this test's pins, in the same PR"
fi

# Case 2: the registry row still cites the publish workflow and #951.
if printf '%s' "$registry_row" | grep -q 'publish-mcp-registry.yml' && \
   printf '%s' "$registry_row" | grep -q '#951'; then
  pass "registry row still cites publish-mcp-registry.yml and #951"
else
  fail "registry row no longer cites the publish workflow or #951" \
    "the row's evidence says which workflow keeps the Registry entry current; keep the citation or record what replaced it"
fi

# Case 3: the registry row still cites #979 (the description-length fix).
if printf '%s' "$registry_row" | grep -q '#979'; then
  pass "registry row still cites #979 for the one publish failure"
else
  fail "registry row no longer cites #979" \
    "the 100-char description cap failure and its fix are part of the evidence the row is built on; see case 7 for the gate that keeps it fixed"
fi

# Case 4: the glama row still carries the live listing URL.
if printf '%s' "$glama_row" | grep -qF 'https://glama.ai/mcp/servers/kubestellar/kubestellar-mcp'; then
  pass "glama row still carries the live listing URL"
else
  fail "glama row no longer links the live listing" \
    "the checked state's evidence is the listing URL; if the listing moved or vanished, the checkbox needs re-verifying, not just the link"
fi

# Case 5: the publish workflow exists and still publishes server.json via
# mcp-publisher. The "Publish server metadata" step name is pinned because
# it is the step whose failure (run 35959099025) the ROADMAP row records.
if grep -q 'run: ./mcp-publisher publish' "$PUBLISH_WF" && \
   grep -q 'name: Publish server metadata' "$PUBLISH_WF" && \
   grep -q 'server.json' "$PUBLISH_WF"; then
  pass "publish-mcp-registry.yml still publishes server.json via mcp-publisher"
else
  fail "publish-mcp-registry.yml no longer publishes server.json via mcp-publisher" \
    "the Registry entry's source of truth changed; update the ROADMAP row's workflow citation in the same PR"
fi

# Case 6: release.yml still invokes the publish workflow after the GHCR
# image push, the sequencing #951 established.
if grep -q 'uses: ./.github/workflows/publish-mcp-registry.yml' "$RELEASE_WF" && \
   grep -q 'uses: ./.github/workflows/ghcr-publish.yml' "$RELEASE_WF"; then
  pass "release.yml still wires publish-mcp-registry after the GHCR push"
else
  fail "release.yml no longer wires the registry publish into the release" \
    "an unwired publish workflow is exactly the never-runs state #950 was filed to close; if the wiring moved, update the ROADMAP evidence with it"
fi

# Case 7: server.json's description stays within the Registry's 100-char
# cap. The publish workflow rewrites version and identifier from the release
# tag but passes the committed description through verbatim, so a long
# description reintroduces the 422 only at release time (run 35959099025,
# fixed by #979). Enforce the cap where the file lives instead.
desc_len="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["description"]))' "$SERVER_JSON")"
if [ "$desc_len" -le 100 ]; then
  pass "server.json description is ${desc_len} chars (Registry cap: 100)"
else
  fail "server.json description is ${desc_len} chars, over the Registry's 100-char cap" \
    "shorten it before the next release: the 422 lands on the publish job, not in build-test (fixed once by #979)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
