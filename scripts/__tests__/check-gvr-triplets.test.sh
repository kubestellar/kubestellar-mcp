#!/bin/bash
# scripts/__tests__/check-gvr-triplets.test.sh
#
# Behavior suite for scripts/check_gvr_triplets.py
# (kubestellar-mcp#1836 option A, the architect lane's gate proposal
# accepted 2026-12-28): a hand-built schema.GroupVersionResource
# literal's (group, version, resource) triple may appear at exactly
# one non-test site under pkg/, cmd/ and internal/.
#
# The class the gate closes: literal blocks of 4-10 lines pasted by
# hand at N sites sit under .jscpd.json's minLines: 10 / minTokens:
# 50, so the clone-pair duplication gate never fires while the copies
# drift. The founding live instance: the two Gatekeeper GVRs pasted
# at nine sites across pkg/mcp/server/policy (gatekeeper.go,
# lifecycle.go, status.go), beside API-version string constants that
# exist because the same strings drifted once before (#1027).
#
# This suite pins the gate's contract on synthetic fixtures plus the
# real repo, red-first:
#
#   1. exit 0 on a tree where every triple is unique;
#   2. exit 1 (strict) naming the triple, the site count and both
#      file:line positions when the same triple is pasted twice -
#      the founding nine-site direction;
#   3. non-strict mode prints the findings but exits 0 (the
#      warning-only shape other print-mode gates carry);
#   4. a triple whose field values are NOT all string literals (a
#      variable, the dynamic RESTMapper shapes) is ignored - only a
#      fully-literal block is a hand-copied constant;
#   5. single-line literal form (gvr.go's switch returns) counts the
#      same as the multi-line block form;
#   6. _test.go files are out of scope (a test's fixture copy is not
#      a paste);
#   7. exit 2 on a missing root;
#   8. the real-repo run is green (requires the nine-site
#      consolidation in the same PR - red-first on the pre-fix tree,
#      named as such).
#
# Run by scripts/run_shell_tests.sh (auto-discovered, *.test.sh), so
# build-test.yml runs it on every PR with no workflow edit (the same
# no-wiring shape the count-drift suite used); the CONTRIBUTING.md
# suite count moves with it in the same PR.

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

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="${SCRIPT_DIR}/check_gvr_triplets.py"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ ! -f "$SUT" ]; then
  echo "check-gvr-triplets.test.sh: SUT not found at $SUT" >&2
  exit 2
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo ""
echo "check-gvr-triplets (hand-copied GVR triples below jscpd's per-clone floor)"
echo ""

# Case 1: every triple unique - exit 0 with the OK summary.
D="$WORK/case1-unique"; mkdir -p "$D/pkg/example"
cat > "$D/pkg/example/a.go" <<'GO'
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

var first = schema.GroupVersionResource{
	Group:    "one.example.com",
	Version:  "v1",
	Resource: "firsts",
}
GO
cat > "$D/pkg/example/b.go" <<'GO'
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

var second = schema.GroupVersionResource{
	Group:    "two.example.com",
	Version:  "v1",
	Resource: "seconds",
}
GO
out="$(python3 "$SUT" --root "$D" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -q "no duplicates" <<< "$out"; then
  pass "Case 1: unique triples - exit 0, ratchet-holds summary"
else
  fail "Case 1: unique triples - exit 0" "exit=$rc out=$out"
fi

# Case 2: the same triple pasted at two sites - exit 1 in strict mode
# naming the triple, the count, and both file:line positions. The
# founding nine-site direction (one per function, three files).
D="$WORK/case2-dupe"; mkdir -p "$D/pkg/example"
for f in a b; do
cat > "$D/pkg/example/$f.go" <<GO
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

func use$f() schema.GroupVersionResource {
	return schema.GroupVersionResource{
		Group:    "constraints.gatekeeper.sh",
		Version:  "v1beta1",
		Resource: "k8srequiredlabels",
	}
}
GO
done
out="$(python3 "$SUT" --root "$D" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 1 ] \
  && grep -q "constraints.gatekeeper.sh, v1beta1, k8srequiredlabels" <<< "$out" \
  && grep -q "built by hand at 2 sites" <<< "$out" \
  && grep -q "pkg/example/a.go" <<< "$out" \
  && grep -q "pkg/example/b.go" <<< "$out" \
  && grep -q "collapse them into one package-level constant" <<< "$out"; then
  pass "Case 2: pasted triple - exit 1, triple + sites + fix named"
else
  fail "Case 2: pasted triple - exit 1 naming everything" "exit=$rc out=$out"
fi

# Case 3: non-strict prints and exits 0 (print mode never blocks).
out="$(python3 "$SUT" --root "$D" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -q "built by hand at 2 sites" <<< "$out"; then
  pass "Case 3: non-strict mode prints the finding, exits 0"
else
  fail "Case 3: non-strict mode prints and exits 0" "exit=$rc out=$out"
fi

# Case 4: a non-literal field value (a variable) is not a hand-copied
# constant - the dynamic RESTMapper shapes are per-call by design.
D="$WORK/case4-dynamic"; mkdir -p "$D/pkg/example"
cat > "$D/pkg/example/dyn.go" <<'GO'
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

func mapping(group, version, resource string) schema.GroupVersionResource {
	return schema.GroupVersionResource{
		Group:    group,
		Version:  version,
		Resource: resource,
	}
}
GO
out="$(python3 "$SUT" --root "$D" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  pass "Case 4: variable-valued fields are out of scope"
else
  fail "Case 4: variable-valued fields are out of scope" "exit=$rc out=$out"
fi

# Case 5: the single-line literal form counts too (gvr.go's switch).
D="$WORK/case5-singleline"; mkdir -p "$D/pkg/k"
cat > "$D/pkg/k/one.go" <<'GO'
package k

import "k8s.io/apimachinery/pkg/runtime/schema"

func a() schema.GroupVersionResource {
	return schema.GroupVersionResource{Group: "apps", Version: "v1", Resource: "deployments"}, true
}
GO
cat > "$D/pkg/k/two.go" <<'GO'
package k

import "k8s.io/apimachinery/pkg/runtime/schema"

func b() schema.GroupVersionResource {
	return schema.GroupVersionResource{Group: "apps", Version: "v1", Resource: "deployments"}, true
}
GO
out="$(python3 "$SUT" --root "$D" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 1 ] && grep -q "apps, v1, deployments" <<< "$out"; then
  pass "Case 5: single-line literal form is detected the same"
else
  fail "Case 5: single-line literal form detected" "exit=$rc out=$out"
fi

# Case 6: _test.go files are out of scope (fixture copies in tests
# are not pastes).
D="$WORK/case6-tests"; mkdir -p "$D/pkg/example"
cat > "$D/pkg/example/a.go" <<'GO'
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

var first = schema.GroupVersionResource{
	Group:    "one.example.com",
	Version:  "v1",
	Resource: "firsts",
}
GO
cat > "$D/pkg/example/a_test.go" <<'GO'
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

var fixture = schema.GroupVersionResource{
	Group:    "one.example.com",
	Version:  "v1",
	Resource: "firsts",
}
GO
out="$(python3 "$SUT" --root "$D" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  pass "Case 6: _test.go fixture copies are out of scope"
else
  fail "Case 6: _test.go fixture copies out of scope" "exit=$rc out=$out"
fi

# Case 6b: a function signature return type followed by the body's
# opening brace (`func f() schema.GroupVersionResource {`) is NOT a
# literal - the founding false positive this suite's first draft had
# (the fixture's own func-use line matched, doubling every count).
D="$WORK/case6b-signature"; mkdir -p "$D/pkg/example"
cat > "$D/pkg/example/sig.go" <<'GO'
package example

import "k8s.io/apimachinery/pkg/runtime/schema"

func make() schema.GroupVersionResource {
	g := schema.GroupVersionResource{
		Group:    "one.example.com",
		Version:  "v1",
		Resource: "firsts",
	}
	return g
}
GO
out="$(python3 "$SUT" --root "$D" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -q "1 literal GVR" <<< "$out"; then
  pass "Case 6b: signature return type is not a literal (1 site, not 2)"
else
  fail "Case 6b: signature return type not counted" "exit=$rc out=$out"
fi

# Case 7: missing root - exit 2.
out="$(python3 "$SUT" --root "$WORK/does-not-exist" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 2 ]; then
  pass "Case 7: missing root - exit 2"
else
  fail "Case 7: missing root exits 2" "exit=$rc"
fi

# Case 8: the real-repo run. Requires the nine-site consolidation in
# the same PR as this suite: on the pre-fix tree the gate exits 1
# naming the two Gatekeeper triples at their nine sites - the
# red-first evidence - and with the constants in place the gate is
# green. A failure here after adding a GVR literal means a paste
# landed: collapse it into the existing constant or beside it.
out="$(python3 "$SUT" --root "$ROOT" --strict 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  pass "Case 8: real repo holds (no pasted triples at this HEAD)"
else
  fail "Case 8: real repo holds" \
    "the gate exited $rc on this checkout: $out - a GVR triple was pasted at a second site; collapse it into the existing constant (see pkg/mcp/server/policy/gatekeeper.go) or move the literal beside the first copy"
fi

echo ""
echo "──────────────────────────────────────────"
if [ "$TESTS_FAILED" -eq 0 ]; then
  echo "  ${TESTS_PASSED} passed, 0 failed (${TESTS_RUN} total)"
  echo "──────────────────────────────────────────"
  exit 0
fi
echo "  ${TESTS_PASSED} passed, ${TESTS_FAILED} failed (${TESTS_RUN} total)"
echo "──────────────────────────────────────────"
exit 1
