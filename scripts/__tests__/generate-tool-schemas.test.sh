#!/bin/bash
# scripts/__tests__/generate-tool-schemas.test.sh
#
# Behavior tests for scripts/generate_tool_schemas.py — the generator
# behind docs/tool-schemas.md and the --check drift gate wired into
# `make docs-check` (kubestellar-mcp#1492, the "Publish tool schemas"
# half of the v1.0 stable-API roadmap line). The page is the readable
# form of what a live tools/list returns; before it existed, the only
# ways to read a tool's parameter contract were the Go registration
# sources or a running server.
#
# The tests exercise both Go shapes the generator reads (the ops
# server's typed protocol.Property maps and the deploy server's
# map[string]interface{} literals), the shared helper properties, and
# the drift gate's failure modes, so a registrar change that the
# parser can no longer follow fails here instead of on a live
# docs-check run.
#
# Cases:
#   1. generate into a fixture tree — page contains both servers'
#      tools with parameter tables, enum values and required flags.
#   2. --check passes against the freshly generated page.
#   3. --check exits 1 when a registrar's parameter was renamed
#      without regenerating (the drift the gate exists to catch).
#   4. --check exits 1 when the page is missing.
#   5. a required parameter absent from the properties map is a
#      usage error (exit 2), never a silently wrong table.
#   6. an unknown property helper is a usage error (exit 2) naming
#      the helper, so a new helper lands with its PROPERTY_HELPERS
#      entry in the same PR.
#   7. a missing registration source is a usage error (exit 2).
#   8. the real repository's docs/tool-schemas.md is current (the
#      page on main matches the registrars on main). Skipped when
#      run out-of-tree.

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
SUT="${SCRIPT_DIR}/generate_tool_schemas.py"

if [ ! -f "$SUT" ]; then
  echo "generate-tool-schemas.test.sh: SUT not found at $SUT" >&2
  exit 2
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Build a miniature source-driven fixture mirroring the real tree's
# shape: one ops registrar using the typed protocol.Property style,
# one deploy registrar using the map[string]interface{} style, both
# with a shared-helper property, a typed literal carrying an enum, and
# a required list.
build_fixture() {
  local d="$1"
  mkdir -p "$d/pkg/mcp/server/drift" "$d/pkg/mcp/tools/upgrades" \
    "$d/pkg/deploy/mcp/helm" "$d/docs"
  # Typed registrar (ops style): literal property with an enum, a
  # protocol helper property, and a required list.
  cat >"$d/pkg/mcp/server/drift/register.go" <<'GO'
package drift

func Register(reg *handlers.Registry) {
	reg.Register(protocol.Tool{
		Name:        "detect_drift",
		Description: "Detect drift between git and cluster state",
		InputSchema: protocol.InputSchema{
			Type: "object",
			Properties: map[string]protocol.Property{
				"repo_url": {
					Type:        "string",
					Description: "Git repository URL",
				},
				"mode": {
					Type:        "string",
					Description: "Drift mode",
					Enum:        []string{"dryrun", "enforce"},
				},
				"cluster": protocol.ClusterProperty(),
			},
			Required: []string{"repo_url"},
		},
	},
		toolDetectDrift,
	)
}
GO
  # Upgrades registrar (ops style, typed, no required).
  cat >"$d/pkg/mcp/tools/upgrades/register.go" <<'GO'
package upgrades

func Tools() []ToolDef {
	return []ToolDef{
		{
			Schema: protocol.Tool{
				Name:        "detect_cluster_type",
				Description: "Detect the distribution type",
				InputSchema: protocol.InputSchema{
					Type: "object",
					Properties: map[string]protocol.Property{
						"cluster": protocol.ClusterProperty(),
					},
				},
			},
			Handler: DetectClusterType,
		},
	}
}
GO
  # Map-literal registrar (deploy style): one literal property, one
  # tooldef helper with a description argument, one with an items map.
  cat >"$d/pkg/deploy/mcp/helm/register.go" <<'GO'
package helm

func (s *Server) Tools() []tooldef.ToolDef {
	return []tooldef.ToolDef{
		{
			Name:        "helm_install",
			Description: "Install a chart",
			InputSchema: map[string]interface{}{
				"type": "object",
				"properties": map[string]interface{}{
					"release_name": map[string]interface{}{
						"type":        "string",
						"description": "Name for the release",
					},
					"namespace": tooldef.NamespaceProperty("Target namespace"),
					"clusters":  tooldef.ClustersProperty("Target clusters"),
				},
				"required": []string{"release_name"},
			},
			Handler: s.handleHelmInstall,
		},
	}
}
GO
  # Empty-but-present registrars for the remaining sites: the SUT
  # requires at least one Name: literal per file (an empty registrar
  # is a usage error), so each carries one placeholder tool.
  local dom
  for dom in cluster diagnostics policy rbac workloads; do
    mkdir -p "$d/pkg/mcp/server/$dom"
    printf 'package %s\n\nfunc Register() {\n\treg.Register(protocol.Tool{\n\t\tName:        "%s_tool",\n\t\tDescription: "Placeholder",\n\t})\n}\n' \
      "$dom" "$dom" >"$d/pkg/mcp/server/$dom/register.go"
  done
  for dom in app deploy gitops kubectl labels; do
    mkdir -p "$d/pkg/deploy/mcp/$dom"
    printf 'package %s\n\nfunc Tools() []tooldef.ToolDef {\n\treturn []tooldef.ToolDef{\n\t\t{\n\t\t\tName:        "%s_tool",\n\t\t\tDescription: "Placeholder",\n\t\t},\n\t}\n}\n' \
      "$dom" "$dom" >"$d/pkg/deploy/mcp/$dom/register.go"
  done
  mkdir -p "$d/pkg/deploy/mcp/kustomize"
  printf 'package kustomize\n\nfunc (d Deps) Tools() []tooldef.ToolDef {\n\treturn []tooldef.ToolDef{\n\t\t{\n\t\t\tName:        "kustomize_build",\n\t\t\tDescription: "Build output",\n\t\t\tInputSchema: map[string]interface{}{\n\t\t\t\t"type": "object",\n\t\t\t\t"properties": map[string]interface{}{\n\t\t\t\t\t"path": tooldef.StringProperty("Path to kustomization"),\n\t\t\t\t},\n\t\t\t\t"required": []string{"path"},\n\t\t\t},\n\t\t},\n\t}\n}\n' \
    >"$d/pkg/deploy/mcp/kustomize/kustomize.go"
  echo "$d"
}

echo ""
echo "generate_tool_schemas.py"
echo ""

# Case 1: generation produces a page with both servers' tools, the
# enum, the required flags, and the resolved helper descriptions.
D=$(build_fixture "$WORK/case1-generate")
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
PAGE="$D/docs/tool-schemas.md"
if [ "$EXIT" -eq 0 ] && grep -q "wrote docs/tool-schemas.md (14 tools)" <<< "$OUT" \
  && grep -q '### `detect_drift`' "$PAGE" \
  && grep -q '### `helm_install`' "$PAGE" \
  && grep -qF '| `repo_url` | string | yes | Git repository URL |' "$PAGE" \
  && grep -qF '| `mode` | string (`dryrun`, `enforce`) | no | Drift mode |' "$PAGE" \
  && grep -qF '| `cluster` | string | no | Cluster name (uses current context if not specified) |' "$PAGE" \
  && grep -qF '| `namespace` | string | no | Target namespace |' "$PAGE" \
  && grep -qF '| `clusters` | array of strings | no | Target clusters |' "$PAGE" \
  && grep -q '## kubestellar-ops' "$PAGE" \
  && grep -q '## kubestellar-deploy' "$PAGE"; then
  pass "Case 1: generate — both styles, enum, required, helper descriptions"
else
  fail "Case 1: generate — both styles, enum, required, helper descriptions" "exit=$EXIT out=$OUT"
fi

# Case 2: --check passes against the freshly generated page.
set +e
OUT=$(python3 "$SUT" --root "$D" --check 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] && grep -q "docs/tool-schemas.md is current (14 tools)" <<< "$OUT"; then
  pass "Case 2: --check current page — exit 0"
else
  fail "Case 2: --check current page — exit 0" "exit=$EXIT out=$OUT"
fi

# Case 3: a parameter renamed in the registrar without regenerating
# the page — the drift gate's reason to exist.
D=$(build_fixture "$WORK/case3-stale")
python3 "$SUT" --root "$D" >/dev/null 2>&1
sed -i 's/"repo_url": {/"repo": {/' "$D/pkg/mcp/server/drift/register.go"
sed -i 's/Required: \[\]string{"repo_url"}/Required: []string{"repo"}/' "$D/pkg/mcp/server/drift/register.go"
set +e
OUT=$(python3 "$SUT" --root "$D" --check 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "stale" <<< "$OUT"; then
  pass "Case 3: renamed parameter — exit 1, stale reported"
else
  fail "Case 3: renamed parameter — exit 1, stale reported" "exit=$EXIT out=$OUT"
fi

# Case 4: the page is missing — exit 1, never a silent pass.
D=$(build_fixture "$WORK/case4-missing")
python3 "$SUT" --root "$D" >/dev/null 2>&1
rm "$D/docs/tool-schemas.md"
set +e
OUT=$(python3 "$SUT" --root "$D" --check 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] && grep -q "missing" <<< "$OUT"; then
  pass "Case 4: missing page — exit 1"
else
  fail "Case 4: missing page — exit 1" "exit=$EXIT out=$OUT"
fi

# Case 5: a required parameter the properties map does not carry is a
# usage error (exit 2) — the page must not render a required row for a
# parameter tools/list would not accept.
D=$(build_fixture "$WORK/case5-phantom-required")
sed -i 's/Required: \[\]string{"repo_url"}/Required: []string{"nonexistent"}/' "$D/pkg/mcp/server/drift/register.go"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "lists .nonexistent. as required" <<< "$OUT"; then
  pass "Case 5: required key absent from properties — exit 2 usage error"
else
  fail "Case 5: required key absent from properties — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

# Case 6: an unknown property helper is a usage error naming the
# helper, so a new helper must land with its PROPERTY_HELPERS entry.
D=$(build_fixture "$WORK/case6-unknown-helper")
sed -i 's/protocol.ClusterProperty()/protocol.NewHelper()/' "$D/pkg/mcp/tools/upgrades/register.go"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "unknown property helper NewHelper" <<< "$OUT"; then
  pass "Case 6: unknown property helper — exit 2 naming the helper"
else
  fail "Case 6: unknown property helper — exit 2 naming the helper" "exit=$EXIT out=$OUT"
fi

# Case 7: a missing registration source — exit 2, never a silently
# shrunk page.
D=$(build_fixture "$WORK/case7-missing-source")
rm "$D/pkg/deploy/mcp/helm/register.go"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "registration source not found" <<< "$OUT"; then
  pass "Case 7: missing registration source — exit 2 usage error"
else
  fail "Case 7: missing registration source — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

# Case 8: the real repository's registrars produce the committed
# docs/tool-schemas.md. The page-existence guard is deliberately absent
# (only the source tree is checked): a deleted page must fail the case,
# not silently skip it.
REPO_ROOT="${SCRIPT_DIR}/.."
if [ -d "${REPO_ROOT}/pkg/mcp/server" ]; then
  set +e
  OUT=$(python3 "$SUT" --root "$REPO_ROOT" --check 2>&1)
  EXIT=$?
  set -e
  if [ "$EXIT" -eq 0 ]; then
    pass "Case 8: live docs/tool-schemas.md is current"
  else
    fail "Case 8: live docs/tool-schemas.md is current" "exit=$EXIT out=$OUT"
  fi
fi

echo ""
echo "──────────────────────────────────────────"
echo "generate_tool_schemas.py: $TESTS_PASSED / $TESTS_RUN passed"
echo "──────────────────────────────────────────"

if [ "$TESTS_FAILED" -ne 0 ]; then
  exit 1
fi
