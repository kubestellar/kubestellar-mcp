#!/bin/bash
# scripts/__tests__/homebrew-skip-upload.test.sh
#
# Guard the Homebrew nightly-overwrite withhold (kubestellar-mcp#1414, the
# port of kubestellar/console#25207): a nightly release must not overwrite
# the stable Formula/kubestellar-{ops,deploy}.rb in kubestellar/homebrew-tap.
#
# The gate is split across three files with a deliberate division of labor:
#
#   - .goreleaser.yaml's `brews` entries carry
#     skip_upload: '{{ if .Env.HOMEBREW_TAP_TOKEN }}false{{ else }}true{{ end }}'
#     so GoReleaser skips the Homebrew publish whenever the tap token env
#     var is empty, whatever emptied it.
#   - release.yml withholds HOMEBREW_TAP_TOKEN on nightly releases
#     (release_type == 'nightly' -> empty string), which is what actually
#     empties it per release type.
#   - goreleaser.yml (the manual re-run fallback for an existing tag) gates
#     the same withhold on the tag itself (a '-nightly.' tag -> empty
#     string), because it has no release-type job to read from.
#
# These tests fail if any half regresses: removing skip_upload from a
# brews entry, flipping its polarity, renaming the env var, or dropping
# the token withhold from either workflow.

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
GORELEASER="$ROOT/.goreleaser.yaml"
RELEASE_WF="$ROOT/.github/workflows/release.yml"
GORELEASER_WF="$ROOT/.github/workflows/goreleaser.yml"

if [ ! -f "$GORELEASER" ]; then
  echo "homebrew-skip-upload.test.sh: .goreleaser.yaml not found at $GORELEASER" >&2
  exit 2
fi
if [ ! -f "$RELEASE_WF" ]; then
  echo "homebrew-skip-upload.test.sh: release workflow not found at $RELEASE_WF" >&2
  exit 2
fi
if [ ! -f "$GORELEASER_WF" ]; then
  echo "homebrew-skip-upload.test.sh: goreleaser workflow not found at $GORELEASER_WF" >&2
  exit 2
fi

echo ""
echo "homebrew-skip-upload gate (kubestellar-mcp#1414)"
echo "────────────────────────────────────────────────"

# The exact GoReleaser template the gate relies on, same shape console
# pinned in kubestellar/console#25207. Stored without the single quotes:
# YAML strips them when parsing the value, so compare the bare template.
SKIP_UPLOAD_LINE="{{ if .Env.HOMEBREW_TAP_TOKEN }}false{{ else }}true{{ end }}"

# -- every brews entry carries skip_upload with the right polarity --------
python3 - "$GORELEASER" "$SKIP_UPLOAD_LINE" <<'PY'
import sys
import yaml

path, expected = sys.argv[1], sys.argv[2]
with open(path) as f:
    config = yaml.safe_load(f)

brews = config.get("brews") or []
if not brews:
    print("no brews entries found")
    sys.exit(1)

failures = []
for entry in brews:
    name = entry.get("name", "<unnamed>")
    got = entry.get("skip_upload")
    if got is None:
        failures.append(f"brews entry {name}: skip_upload missing")
    elif got != expected:
        failures.append(f"brews entry {name}: skip_upload is {got!r}, expected the token-empty -> skip template")

# The template must be false when the token is set and true when it is not;
# a polarity flip (true/false) silently publishes only on nightlies, the
# exact inversion of the intended gate.
if failures:
    for f in failures:
        print(f)
    sys.exit(1)

print(f"ok: {len(brews)} brews entries carry skip_upload")
PY
if [ $? -eq 0 ]; then
  pass "every .goreleaser.yaml brews entry carries skip_upload"
else
  fail "skip_upload coverage" "see python output above"
fi

# -- the tap token reference and its consumer stay paired ------------------
# skip_upload reads .Env.HOMEBREW_TAP_TOKEN; release.yml must keep exporting
# that exact name (withheld on nightlies) or the template never sees the
# stable-release token and no release ever publishes.
python3 - "$GORELEASER" <<'PY'
import sys
import yaml

with open(sys.argv[1]) as f:
    config = yaml.safe_load(f)

names = set()
for entry in config.get("brews") or []:
    token = (entry.get("repository") or {}).get("token", "")
    if ".Env.HOMEBREW_TAP_TOKEN" not in token:
        names.add(entry.get("name", "<unnamed>"))
if names:
    print("brews entries no longer reference .Env.HOMEBREW_TAP_TOKEN: " + ", ".join(sorted(names)))
    sys.exit(1)
print("ok: repository tokens still read the HOMEBREW_TAP_TOKEN env var")
PY
if [ $? -eq 0 ]; then
  pass "brews repository tokens still read .Env.HOMEBREW_TAP_TOKEN"
else
  fail "token/env pairing" "see python output above"
fi

# -- release.yml withholds the tap token on nightlies ----------------------
# The primary release pipeline empties HOMEBREW_TAP_TOKEN on nightly
# releases; without that withhold, skip_upload above never fires on a
# nightly and every nightly run rewrites the stable formulas.
RELEASE_WF_WITHHOLD="HOMEBREW_TAP_TOKEN: \${{ needs.determine-version.outputs.release_type != 'nightly' && secrets.HOMEBREW_TAP_TOKEN || '' }}"
if grep -qF "$RELEASE_WF_WITHHOLD" "$RELEASE_WF"; then
  pass "release.yml withholds HOMEBREW_TAP_TOKEN on nightly releases"
else
  fail "release.yml withhold" "the Run GoReleaser step no longer gates HOMEBREW_TAP_TOKEN on release_type != 'nightly'; nightlies will overwrite the stable formulas"
fi

# The job id it reads must keep exporting release_type, or the expression
# above silently evaluates against an empty output and withholds the token
# on every release, stable included.
if grep -qF "release_type: \${{ steps.type.outputs.release_type }}" "$RELEASE_WF"; then
  pass "release.yml still exports the release_type output it gates on"
else
  fail "release_type output wiring" "release.yml no longer exports steps.type.outputs.release_type from the determine-version job; the withhold expression reads a dangling output"
fi

# -- goreleaser.yml (manual fallback) withholds on nightly tags ------------
# The manual re-run fallback has no release-type job, so it gates on the
# tag name: a vX.Y.Z-nightly.DATE tag must not touch the stable formulas
# either.
GORELEASER_WF_WITHHOLD="HOMEBREW_TAP_TOKEN: \${{ !contains(github.event.inputs.tag, '-nightly.') && secrets.HOMEBREW_TAP_TOKEN || '' }}"
if grep -qF "$GORELEASER_WF_WITHHOLD" "$GORELEASER_WF"; then
  pass "goreleaser.yml withholds HOMEBREW_TAP_TOKEN on nightly tags"
else
  fail "goreleaser.yml withhold" "the manual fallback no longer gates HOMEBREW_TAP_TOKEN on the tag name; re-running a nightly tag overwrites the stable formulas"
fi

# No Run GoReleaser step in either workflow may carry the unconditional
# form anymore: the grep above pins the conditional line, but a second
# unconditional occurrence (e.g. added to a new job) would quietly
# reintroduce the overwrite.
UNCONDITIONAL="HOMEBREW_TAP_TOKEN: \${{ secrets.HOMEBREW_TAP_TOKEN }}"
for wf in "$RELEASE_WF" "$GORELEASER_WF"; do
  if grep -qF "$UNCONDITIONAL" "$wf"; then
    fail "no unconditional tap token in $(basename "$wf")" "$(basename "$wf") still passes HOMEBREW_TAP_TOKEN unconditionally somewhere; every Run GoReleaser env must gate on release type or tag"
  else
    pass "no unconditional HOMEBREW_TAP_TOKEN in $(basename "$wf")"
  fi
done

echo ""
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✅ homebrew-skip-upload: ${TESTS_PASSED} / ${TESTS_RUN} checks passed"
else
  echo "❌ homebrew-skip-upload: ${TESTS_FAILED} of ${TESTS_RUN} checks failed"
  exit 1
fi
