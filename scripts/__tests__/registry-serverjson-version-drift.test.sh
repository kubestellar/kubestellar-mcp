#!/bin/bash
# scripts/__tests__/registry-serverjson-version-drift.test.sh
#
# Drift test pinning server.json's committed version/identifier pair to
# the repository's newest stable git tag (folded finding on
# kubestellar-mcp#1887, the [operations] server.json stale-version arm).
#
# The class, two paid instances: server.json declares the version and
# OCI identifier a manual publish ships, but the scheduled release path
# never reads the committed pair - release.yml passes the computed tag
# and publish-mcp-registry.yml's "Sync server.json version to release
# tag" step rewrites version and identifier from the tag in the runner
# before publishing. The pair is therefore rewritten by the only
# consumer that matters and nothing else reads it, so it rots silently:
# #950's Defect 2 found it at 0.9.0 (never built), PR #951 bumped it by
# hand to 0.9.15 ("the current stable release" of that day), and it sat
# at 0.9.15 for fourteen stables while v0.9.29 shipped - the committed
# identifier naming an image tag that returns 404 from GHCR (the image
# publish began at 0.9.16) and a version the MCP Registry has no record
# of. The manual workflow_dispatch path is where the stale pair becomes
# live: the dispatch input is documented as optional ("Leave empty to
# publish server.json as committed") and the sync step is gated
# `if: inputs.tag != ''`, so an empty-input dispatch - the shape an
# operator reaches for when recovering a missing registry publish by
# runbooks/release-rollback.md §0 step 4's own documented recovery -
# publishes the stale pair. validate-server-json checks only JSON
# validity and field presence; registry-discovery-drift.test.sh pins the
# ROADMAP rows, the publish wiring and the description cap, and its case
# 7 comment explicitly scopes the version OUT ("the publish workflow
# rewrites version and identifier from the release tag"). The pair was
# hand-maintained with no source-driven check - the same
# hand-maintained-fact rot the count-drift ruling names
# (kubestellar-mcp#1754) and roadmap-cadence-drift.test.sh (#1815)
# already closed for ROADMAP's cadence row.
#
# The fix source is unambiguous: `git tag` in the same checkout, the
# same derivation roadmap-cadence-drift.test.sh uses (stable shape
# vX.Y.Z with no -nightly. suffix, newest by version sort). The
# committed pair is what the "as committed" dispatch publishes, so it
# must name the newest stable the repository has shipped.
#
# What the checker verifies:
#   1. the committed version equals the newest stable tag (the founding
#      defect: 0.9.15 committed while v0.9.29 is the newest stable);
#   2. packages[0].identifier ends in a colon followed by that same
#      version string, so the version and the image tag cannot split
#      (a bumped version with an unbumped identifier publishes a
#      version record whose image pull 404s - the exact #950 Defect 2
#      shape at one remove);
#   3. the identifier still names this repository's GHCR image
#      (ghcr.io/kubestellar/kubestellar-mcp) - a rename of the image
#      is a release-path change this suite must re-pin;
#   4. the publish workflow still carries BOTH halves of the contract
#      this file rides on: the tag-driven sync step (the reason the
#      scheduled path needs no committed-pair bump at publish time)
#      and its `if: inputs.tag != ''` gate (the reason the committed
#      pair is what an empty-input dispatch publishes). Dropping the
#      sync step makes every publish read the committed pair; dropping
#      the gate makes the dispatch input mandatory and changes what
#      "as committed" means - either way this suite's case-1 pin changes
#      meaning and must be re-pinned in the same PR, which is what the
#      red forces.
#
# Checkout-depth awareness (the #1628 lesson, the same shape
# roadmap-cadence-drift.test.sh carries): the real-tree check needs
# tags, and a CI actions/checkout default is a shallow, tagless fetch
# in which nothing resolves - a vacuous green. So this suite (a)
# verifies the CHECKER LOGIC against a synthetic repository it builds
# in the sandbox (git init + commits + annotated tags, independent of
# the outer checkout's depth), red-first, and (b) runs the real-tree
# check only when the outer repo actually carries tags, skipping with
# a loud SKIPPED notice otherwise. build-test.yml's build job checks
# out with fetch-depth: 0 (issue #1649), so the scheduled and PR runs
# carry tags and the real-tree check runs for real.
#
# These tests verify (synthetic repository unless noted):
#   1. a server.json one stable behind the newest tag fails, both the
#      committed and the correct version named;
#   2. the same server.json refreshed to the newest stable passes;
#   3. a version/identifier split (version bumped, identifier not)
#      fails naming the split;
#   4. an identifier naming a different image fails;
#   5. a missing version field fails as unparsable, never a silent
#      pass (the loud-extraction contract every source-driven gate
#      here carries);
#   6. a publish workflow missing the sync step fails the wiring pin;
#   7. a publish workflow whose sync step lost the inputs.tag gate
#      fails the wiring pin;
#   8. a tag-stripped checkout skips the real-tree check with a named
#      notice, never a silent pass;
#   9. real tree: clean when the checkout carries tags; loud SKIPPED
#      notice when it does not.
#
# Usage:
#   bash scripts/__tests__/registry-serverjson-version-drift.test.sh
#
# Requirements: bash 4+, git, python3. No network, no test framework -
# same minimal built-in harness as the neighboring *.test.sh suites.

set -uo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
FAILURES=""

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  FAILURES="${FAILURES}\n  ✗ $1: $2"
  echo "  ✗ $1"
  echo "    → $2"
}

skip() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
  echo "  ↷ SKIP: $1"
}

summary() {
  echo ""
  echo "──────────────────────────────────────────"
  echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed, ${TESTS_SKIPPED} skipped (${TESTS_RUN} total)"
  if [ "$TESTS_FAILED" -gt 0 ]; then
    echo ""
    echo "  Failed tests:"
    echo -e "$FAILURES"
  fi
  echo "──────────────────────────────────────────"
  [ "$TESTS_FAILED" -eq 0 ]
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SERVER_JSON="$ROOT/server.json"
PUBLISH_WF="$ROOT/.github/workflows/publish-mcp-registry.yml"
CHECKER="$(mktemp /tmp/serverjson-version-check.XXXXXX.py)"
SANDBOX="$(mktemp -d /tmp/serverjson-version-sandbox.XXXXXX)"
trap 'rm -f "$CHECKER"; rm -rf "$SANDBOX"' EXIT

for f in "$SERVER_JSON" "$PUBLISH_WF"; do
  if [ ! -f "$f" ]; then
    echo "registry-serverjson-version-drift.test.sh: required file not found at $f" >&2
    exit 2
  fi
done

# The server.json pair check as a standalone python3 script. argv:
#   1. server.json path to check
#   2. git repository root to resolve tags against
#   3. the publish workflow path to check the wiring pins against
#      (optional; when empty or absent the wiring pins are skipped -
#      used by the synthetic tests that exercise only the pair)
# Prints one line per finding ("<what>: <finding>") and exits 1 if
# any, 0 if none.
cat > "$CHECKER" << 'PY'
import json
import re
import subprocess
import sys

server_json_path = sys.argv[1]
root = sys.argv[2]
publish_wf_path = sys.argv[3] if len(sys.argv) > 3 else ""

findings = []

# --- the committed pair ------------------------------------------------

try:
    with open(server_json_path, encoding="utf-8") as f:
        data = json.load(f)
except json.JSONDecodeError as e:
    print(f"server.json does not parse as JSON: {e}")
    sys.exit(1)

version = data.get("version")
if not isinstance(version, str) or not version:
    print(
        "server.json's version field is missing or not a string: the "
        "committed pair cannot be checked; a manual publish would ship "
        "whatever mcp-publisher makes of it - fix the field and keep "
        "this suite's extraction working"
    )
    sys.exit(1)

try:
    identifier = data["packages"][0]["identifier"]
except (KeyError, IndexError, TypeError):
    print(
        "server.json's packages[0].identifier is missing: the OCI image "
        "tag a manual publish ships is unbound from the version - the "
        "shape #950's Defect 2 landed in"
    )
    sys.exit(1)

# --- the newest stable tag ---------------------------------------------

r = subprocess.run(
    ["git", "-C", root, "for-each-ref", "refs/tags",
     "--format=%(refname:short)"],
    capture_output=True, text=True,
)
tags = [l for l in r.stdout.strip().split("\n") if l]
stables = sorted(
    (t for t in tags if re.fullmatch(r"v\d+\.\d+\.\d+", t)),
    key=lambda t: [int(p) for p in t[1:].split(".")],
)

if not stables:
    print(
        "no stable tags in this checkout: the version pin cannot be "
        "verified (a shallow or tag-stripped fetch); CI asserts the "
        "real tree - build-test.yml's build job checks out with "
        "fetch-depth: 0 (issue #1649)"
    )
    sys.exit(0)

newest_stable = stables[-1]
newest_version = newest_stable[1:]  # strip the v

# Case 1: the committed version IS the newest stable. The founding
# defect: 0.9.15 committed while v0.9.29 had shipped - fourteen
# stables of silent rot, invisible because the scheduled publish
# rewrites the pair from the tag.
if version != newest_version:
    findings.append(
        f"server.json's committed version is {version} but the newest "
        f"stable tag in this repository is {newest_stable}: the pair "
        "a manual (empty-tag) workflow_dispatch of "
        "publish-mcp-registry.yml ships is stale - bump the "
        "committed version and identifier in the same PR that follows "
        "a stable release"
    )

# Case 2: the identifier carries the same version as the version
# field. A bumped version with an unbumped identifier publishes a
# version record whose image pull 404s (#950's Defect 2 shape).
expected_suffix = ":" + version
if not identifier.endswith(expected_suffix):
    findings.append(
        f"server.json's packages[0].identifier ({identifier}) does not "
        f"end in {expected_suffix}: the version field and the OCI image "
        "tag have split - a manual publish registers version "
        f"{version} against an image tag the identifier does not carry; "
        "bump both in the same edit"
    )

# Case 3: the identifier still names this repository's image. A rename
# is a release-path change that must re-pin this suite.
if not identifier.startswith("ghcr.io/kubestellar/kubestellar-mcp:"):
    findings.append(
        f"server.json's identifier ({identifier}) no longer names "
        "ghcr.io/kubestellar/kubestellar-mcp: the image moved or was "
        "renamed; update this checker's pinned prefix in the same PR"
    )

# --- the publish workflow's wiring -------------------------------------

if publish_wf_path:
    try:
        with open(publish_wf_path, encoding="utf-8") as f:
            wf = f.read()
    except OSError:
        print(f"publish workflow not readable at {publish_wf_path}")
        sys.exit(1)

    # Case 4a: the tag-driven sync step still exists. It is the reason
    # the scheduled path publishes the correct pair regardless of the
    # committed one; without it every publish reads the committed pair
    # and the version pin above changes meaning (the committed pair
    # would then be the ONLY pair).
    if "Sync server.json version to release tag" not in wf:
        findings.append(
            "publish-mcp-registry.yml no longer carries the 'Sync "
            "server.json version to release tag' step: every publish "
            "would now read the committed pair, and this suite's "
            "newest-stable pin becomes the only guard on what ships - "
            "re-pin this suite in the same PR that changes the sync"
        )

    # Case 4b: the sync step stays gated on a non-empty tag input. The
    # gate is what makes the committed pair live on the empty-input
    # dispatch ("Leave empty to publish server.json as committed"); it
    # and the committed-pair pin are two halves of one contract.
    if "inputs.tag != ''" not in wf:
        findings.append(
            "publish-mcp-registry.yml's sync step no longer carries the "
            "`if: inputs.tag != ''` gate: the empty-input dispatch "
            "shape changed (it would now rewrite from an empty tag or "
            "fail), so the committed pair's role changed with it - "
            "re-pin this suite in the same PR"
        )

if findings:
    print("\n".join(findings))
    sys.exit(1)

print(
    f"serverjson-version-drift: the committed pair ({version} / "
    f"{identifier}) matches the newest stable tag {newest_stable}"
)
PY


# ─── Build the synthetic repository ─────────────────────────────────────────
#
# A miniature repo with the founding defect's shape:
#   - five stable tags v1.0.0 .. v1.2.0 plus nightlies, the newest
#     stable being v1.2.0
#   - a server.json carrying a pair to mutate per case
#   - a copy of the real publish workflow (only for the wiring cases)
# The synthetic repo makes the mutation cases independent of the outer
# checkout's fetch depth.

SYNREPO="$SANDBOX/repo"
git init --quiet "$SYNREPO"
git -C "$SYNREPO" config user.email "test@example.com"
git -C "$SYNREPO" config user.name "Version Drift Test"

syn_commit() {
  local what="$1"
  echo "$what" > "$SYNREPO/f.txt"
  git -C "$SYNREPO" add -A
  git -C "$SYNREPO" commit --quiet -m "chore: $what"
}

syn_tag() {
  local tag="$1"
  git -C "$SYNREPO" tag -a "$tag" -m "release $tag"
}

syn_commit "c1"; syn_tag v1.0.0
syn_commit "c2"; syn_tag v1.0.1
syn_commit "c3"; syn_tag v1.0.2
syn_commit "c4"; syn_tag v1.1.0
syn_commit "c5"; syn_tag v1.2.0
syn_commit "n1"; syn_tag v1.2.0-nightly.20260316
syn_commit "n2"; syn_tag v1.2.1-nightly.20260317

write_syn_serverjson() {
  # $1 = version, $2 = identifier
  cat > "$SYNREPO/server.json" << JSON
{
  "name": "io.github.kubestellar/kubestellar-mcp",
  "description": "synthetic",
  "version": "$1",
  "packages": [
    {
      "registryType": "oci",
      "identifier": "$2",
      "transport": { "type": "stdio" }
    }
  ]
}
JSON
}

# server.json must be a tracked file of the synthetic repo: the
# tag-stripped clone case (test 9) clones the working tree, and an
# untracked server.json would not travel with it.
write_syn_serverjson "1.2.0" "ghcr.io/kubestellar/kubestellar-mcp:1.2.0"
git -C "$SYNREPO" add server.json
git -C "$SYNREPO" commit --quiet -m "chore: server.json"

echo ""
echo "registry-serverjson-version-drift (server.json committed pair vs newest stable tag)"
echo ""

# ─── Test 1: the stale pair is caught, both versions named ──────────────────

echo "── synthetic: a committed version one stable behind fails, named"

# The founding defect replayed: 1.1.0 committed while v1.2.0 shipped.
write_syn_serverjson "1.1.0" "ghcr.io/kubestellar/kubestellar-mcp:1.1.0"

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO")"; then
  fail "a stale committed version fails" "check passed on the stale pair"
else
  if grep -qF "1.1.0" <<< "$out" && grep -qF "v1.2.0" <<< "$out"; then
    pass "a stale committed version fails, both versions named"
  else
    fail "a stale committed version fails, both versions named" "wrong output: $out"
  fi
fi

# ─── Test 2: the refreshed pair passes ──────────────────────────────────────

echo "── synthetic: the pair refreshed to the newest stable passes"

write_syn_serverjson "1.2.0" "ghcr.io/kubestellar/kubestellar-mcp:1.2.0"

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO")"; then
  if grep -qF "matches the newest stable tag" <<< "$out"; then
    pass "the refreshed pair passes, clean summary"
  else
    fail "the refreshed pair passes, clean summary" "passed but wrong summary: $out"
  fi
else
  fail "the refreshed pair passes, clean summary" "$out"
fi

# ─── Test 3: a version/identifier split fails ───────────────────────────────

echo "── synthetic: a version/identifier split fails, the split named"

# #950's Defect 2 at one remove: version bumped, identifier not.
write_syn_serverjson "1.2.0" "ghcr.io/kubestellar/kubestellar-mcp:1.1.0"

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO")"; then
  fail "a version/identifier split fails" "check passed on the split pair"
else
  if grep -qF "split" <<< "$out"; then
    pass "a version/identifier split fails, the split named"
  else
    fail "a version/identifier split fails, the split named" "wrong output: $out"
  fi
fi

# ─── Test 4: an identifier naming another image fails ───────────────────────

echo "── synthetic: an identifier naming a different image fails"

write_syn_serverjson "1.2.0" "ghcr.io/other/namespace:1.2.0"

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO")"; then
  fail "a foreign identifier fails" "check passed on the foreign identifier"
else
  if grep -qF "ghcr.io/kubestellar/kubestellar-mcp" <<< "$out"; then
    pass "a foreign identifier fails, the pinned prefix named"
  else
    fail "a foreign identifier fails, the pinned prefix named" "wrong output: $out"
  fi
fi

# ─── Test 5: a missing version fails loudly, never a silent pass ────────────

echo "── synthetic: a missing version field fails as unparsable"

cat > "$SYNREPO/server.json" << 'JSON'
{
  "name": "io.github.kubestellar/kubestellar-mcp",
  "packages": [
    {
      "registryType": "oci",
      "identifier": "ghcr.io/kubestellar/kubestellar-mcp:1.2.0",
      "transport": { "type": "stdio" }
    }
  ]
}
JSON

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO")"; then
  fail "a missing version field fails" "check passed without a version field"
else
  if grep -qF "version field is missing" <<< "$out"; then
    pass "a missing version field fails, the missing field named"
  else
    fail "a missing version field fails, the missing field named" "wrong output: $out"
  fi
fi

# ─── Test 6: a publish workflow missing the sync step fails ─────────────────

echo "── wiring: a publish workflow without the sync step fails"

# A workflow with the gate but no sync step.
cat > "$SANDBOX/wf-no-sync.yml" << 'WF'
name: Publish to MCP Registry
on:
  workflow_dispatch:
    inputs:
      tag:
        description: 'tag'
jobs:
  publish:
    steps:
      - name: Publish server metadata
        if: inputs.tag != ''
        run: ./mcp-publisher publish
WF

write_syn_serverjson "1.2.0" "ghcr.io/kubestellar/kubestellar-mcp:1.2.0"

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO" "$SANDBOX/wf-no-sync.yml")"; then
  fail "a workflow without the sync step fails" "check passed without the sync step"
else
  if grep -qF "Sync server.json version to release tag" <<< "$out"; then
    pass "a workflow without the sync step fails, the step named"
  else
    fail "a workflow without the sync step fails, the step named" "wrong output: $out"
  fi
fi

# ─── Test 7: a publish workflow missing the tag gate fails ──────────────────

echo "── wiring: a sync step without the inputs.tag gate fails"

cat > "$SANDBOX/wf-no-gate.yml" << 'WF'
name: Publish to MCP Registry
on:
  workflow_dispatch:
    inputs:
      tag:
        description: 'tag'
jobs:
  publish:
    steps:
      - name: Sync server.json version to release tag
        run: |
          VERSION="${TAG_INPUT#v}"
          jq --arg v "$VERSION" '.version = $v' server.json > server.json.tmp
          mv server.json.tmp server.json
      - name: Publish server metadata
        run: ./mcp-publisher publish
WF

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO" "$SANDBOX/wf-no-gate.yml")"; then
  fail "a sync step without the gate fails" "check passed without the gate"
else
  if grep -qF "inputs.tag" <<< "$out"; then
    pass "a sync step without the gate fails, the gate named"
  else
    fail "a sync step without the gate fails, the gate named" "wrong output: $out"
  fi
fi

# ─── Test 8: the real publish workflow passes the wiring pins ──────────────

echo "── wiring: the real publish-mcp-registry.yml passes the pins"

if out="$(python3 "$CHECKER" "$SYNREPO/server.json" "$SYNREPO" "$PUBLISH_WF")"; then
  pass "the real publish workflow carries both halves of the contract"
else
  fail "the real publish workflow carries both halves of the contract" "the wiring pins reddened on the real workflow: $out"
fi

# ─── Test 9: a tag-stripped checkout skips with a named notice ──────────────

echo "── synthetic: a tag-stripped checkout skips with a notice, never silently"

NOTAGS="$SANDBOX/notags"
git clone --quiet --no-hardlinks "$SYNREPO" "$NOTAGS"
if [ ! -f "$NOTAGS/server.json" ]; then
  fail "a tag-stripped checkout skips with the notice named" "the clone lost server.json: fixture setup broke"
else
  for t in $(git -C "$NOTAGS" tag -l); do
    git -C "$NOTAGS" tag -d "$t" >/dev/null
  done
  cp "$SYNREPO/server.json" "$NOTAGS/server.json"
  if out="$(python3 "$CHECKER" "$NOTAGS/server.json" "$NOTAGS")"; then
    if grep -qF "no stable tags in this checkout" <<< "$out"; then
      pass "a tag-stripped checkout skips with the notice named in the summary"
    else
      fail "a tag-stripped checkout skips with the notice named in the summary" "passed but the skip is not named: $out"
    fi
  else
    fail "a tag-stripped checkout skips with the notice named in the summary" "$out"
  fi
fi

# ─── Test 10: the real tree, when the checkout can verify it ─────────────────

echo "── the real server.json (full-checkout assertion, loud skip when shallow)"

if [ -z "$(git -C "$ROOT" tag -l 2>/dev/null)" ]; then
  skip "real-tree pair: no tags in this checkout (shallow fetch); the checker itself was verified on the synthetic repo above. CI asserts the real tree: build-test.yml's build job checks out with fetch-depth: 0 (issue #1649), so this checkout is shallow for a reason other than the CI default - check how this checkout was made"
elif out="$(python3 "$CHECKER" "$SERVER_JSON" "$ROOT" "$PUBLISH_WF")"; then
  if grep -qF "matches the newest stable tag" <<< "$out"; then
    pass "real tree is clean: the committed pair matches the newest stable tag"
  else
    pass "real tree is clean"
  fi
else
  fail "real tree is clean" "$out"
fi

summary
