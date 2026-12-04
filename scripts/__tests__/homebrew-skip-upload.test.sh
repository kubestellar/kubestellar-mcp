#!/bin/bash
# scripts/__tests__/homebrew-skip-upload.test.sh
#
# Guard the Homebrew nightly-overwrite withhold (kubestellar-mcp#1414, the
# port of kubestellar/console#25207): a nightly release must not overwrite
# the stable Formula/kubestellar-{ops,deploy}.rb in kubestellar/homebrew-tap.
#
# The gate is split across two files with a deliberate division of labor:
#
#   - .goreleaser.yaml's `brews` entries carry
#     skip_upload: '{{ if .Env.HOMEBREW_TAP_TOKEN }}false{{ else }}true{{ end }}'
#     so GoReleaser skips the Homebrew publish whenever the tap token env
#     var is empty, whatever emptied it.
#   - release.yml withholds HOMEBREW_TAP_TOKEN on nightly releases
#     (release_type == 'nightly' -> empty string), which is what actually
#     empties it per release type. That half lives under
#     .github/workflows/, so this test pins its exact replacement text in
#     runbooks/release-rollback.md instead of the workflow itself (see the
#     "Split release gate" note there).
#
# These tests fail if either half regresses: removing skip_upload from a
# brews entry, flipping its polarity, renaming the env var, or dropping
# the runbook's spec for the workflow half.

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
RUNBOOK="$ROOT/runbooks/release-rollback.md"

if [ ! -f "$GORELEASER" ]; then
  echo "homebrew-skip-upload.test.sh: .goreleaser.yaml not found at $GORELEASER" >&2
  exit 2
fi
if [ ! -f "$RUNBOOK" ]; then
  echo "homebrew-skip-upload.test.sh: runbook not found at $RUNBOOK" >&2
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

# -- the workflow half's spec stays in the runbook -------------------------
# The release.yml token-withhold is a workflow-file change this repo's
# scripts cannot pin directly; runbooks/release-rollback.md carries its
# exact replacement text so the change stays mechanical to apply. If that
# spec is dropped or edited into ambiguity, the goreleaser half above
# becomes a no-op gate (the token is never withheld, so skip_upload never
# fires on a nightly).
if grep -qF "needs.determine-version.outputs.release_type != 'nightly' && secrets.HOMEBREW_TAP_TOKEN || ''" "$RUNBOOK"; then
  pass "runbook still carries the release.yml token-withhold spec"
else
  fail "workflow-half spec" "runbooks/release-rollback.md no longer pins the exact release.yml replacement; the skip_upload gate has no nightly trigger without it"
fi

echo ""
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "✅ homebrew-skip-upload: ${TESTS_PASSED} / ${TESTS_RUN} checks passed"
else
  echo "❌ homebrew-skip-upload: ${TESTS_FAILED} of ${TESTS_RUN} checks failed"
  exit 1
fi
