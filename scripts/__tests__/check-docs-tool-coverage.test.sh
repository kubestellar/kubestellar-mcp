#!/bin/bash
# scripts/__tests__/check-docs-tool-coverage.test.sh
#
# Behavior tests for scripts/check_docs_tool_coverage.py — the
# docs-coverage gate wired into `make docs-check` (dashboard-alert-lint.yml,
# kubestellar-mcp#1400 Option A). The guide lane found five live instances
# of documented tool/command inventories drifting from the registered MCP
# surface (README omitted 12 of the 38 ops tools; docs/index.md omitted 13
# deploy tools and 6 slash commands); #1403 repaired the docs, and this gate
# keeps them pinned so the drift cannot silently return.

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
SUT="${SCRIPT_DIR}/check_docs_tool_coverage.py"

if [ ! -f "$SUT" ]; then
  echo "check-docs-tool-coverage.test.sh: SUT not found at $SUT" >&2
  exit 2
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Build a miniature source-driven fixture mirroring the real tree's shape —
# every file layout the SUT hard-pins is present — so the tests exercise the
# exact paths CI runs:
#   pkg/mcp/server/tools_registry_validation_test.go  (ops test map)
#   pkg/mcp/server/{cluster,diagnostics,drift,policy,rbac,workloads}/register.go
#   pkg/mcp/tools/upgrades/register.go                (ops upgrades)
#   pkg/deploy/mcp/{helm,kustomize,...}               (deploy)
#   commands/*.md, README.md, docs/index.md
build_fixture() {
  local d="$1"
  local dom
  mkdir -p "$d/pkg/mcp/server/cluster" "$d/pkg/mcp/tools/upgrades" \
    "$d/commands" "$d/docs"
  for dom in app deploy gitops helm kubectl kustomize labels; do
    mkdir -p "$d/pkg/deploy/mcp/$dom"
  done
  # Every registrar must register at least one tool (the SUT treats an
  # empty registrar as a usage error), so each empty domain carries one
  # placeholder named <domain>_tool. They are listed in the test map and in
  # the doc tables below so the fixture lints clean.
  for dom in diagnostics policy rbac workloads; do
    mkdir -p "$d/pkg/mcp/server/$dom"
    printf 'package %s\n\nfunc Register() {\n\treg.Register(protocol.Tool{\n\t\tName: "%s_tool",\n\t\tDescription: "Placeholder",\n\t})\n}\n' \
      "$dom" "$dom" >"$d/pkg/mcp/server/$dom/register.go"
  done
  mkdir -p "$d/pkg/mcp/server/drift"
  printf 'package drift\n\nfunc Register() {\n\treg.Register(protocol.Tool{\n\t\tName: "detect_drift",\n\t\tDescription: "Drift",\n\t})\n}\n' \
    >"$d/pkg/mcp/server/drift/register.go"
  cat >"$d/pkg/mcp/server/tools_registry_validation_test.go" <<'GO'
package server

// expectedToolsByRegistry maps each registry file to its expected tool names.
var expectedToolsByRegistry = map[string][]string{
	"cluster":     {"list_clusters", "get_cluster_health"},
	"diagnostics": {"diagnostics_tool"},
	"drift":       {"detect_drift"},
	"policy":      {"policy_tool"},
	"rbac":        {"rbac_tool"},
	"workloads":   {"workloads_tool"},
}
GO
  cat >"$d/pkg/mcp/server/cluster/register.go" <<'GO'
package cluster

func Register() {
	reg.Register(protocol.Tool{
		Name:        "list_clusters",
		Description: "List clusters",
	})
	reg.Register(protocol.Tool{
		Name:        "get_cluster_health",
		Description: "Cluster health",
	})
}
GO
  cat >"$d/pkg/mcp/tools/upgrades/register.go" <<'GO'
package upgrades

func Tools() []ToolDef {
	return []ToolDef{
		{
			Schema: protocol.Tool{
				Name:        "detect_cluster_type",
				Description: "Detect distribution type",
			},
		},
	}
}
GO
  for dom in app deploy gitops kubectl labels; do
    printf 'package %s\n\nfunc Tools() []tooldef.ToolDef {\n\treturn []tooldef.ToolDef{\n\t\t{\n\t\t\tName:        "%s_tool",\n\t\t\tDescription: "Placeholder",\n\t\t},\n\t}\n}\n' \
      "$dom" "$dom" >"$d/pkg/deploy/mcp/$dom/register.go"
  done
  cat >"$d/pkg/deploy/mcp/helm/register.go" <<'GO'
package helm

func (s *Server) Tools() []tooldef.ToolDef {
	return []tooldef.ToolDef{
		{
			Name:        "helm_install",
			Description: "Install a chart",
		},
	}
}
GO
  cat >"$d/pkg/deploy/mcp/kustomize/kustomize.go" <<'GO'
package kustomize

func (d Deps) Tools() []tooldef.ToolDef {
	return []tooldef.ToolDef{
		{
			Name:        "kustomize_build",
			Description: "Build kustomize output",
		},
	}
}
GO
  for c in deploy label; do
    printf '# /%s\n' "$c" >"$d/commands/$c.md"
  done
  cat >"$d/README.md" <<'MD'
# README

| **Cluster** | `list_clusters`, `get_cluster_health` |
| **Drift** | `detect_drift` |
| **Domains** | `diagnostics_tool`, `policy_tool`, `rbac_tool`, `workloads_tool` |
| **Upgrades** | `detect_cluster_type` |
| **Helm** | `helm_install` |
| **Kustomize** | `kustomize_build` |
| **Other** | `app_tool`, `deploy_tool`, `gitops_tool`, `kubectl_tool`, `labels_tool` |

| Command | Description |
|---------|-------------|
| `/deploy` | Deploy an app |
| `/label` | Label a resource |
MD
  cp "$d/README.md" "$d/docs/index.md"
  echo "$d"
}

echo ""
echo "check_docs_tool_coverage.py"
echo ""

# Case 1: every registered tool and documented command is covered — exit 0.
D=$(build_fixture "$WORK/case1-all-covered")
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] \
  && grep -q "7 ops + 1 upgrade + 7 deploy tools, 2 command docs" <<< "$OUT" \
  && grep -q "documented entrie(s) OK" <<< "$OUT"; then
  pass "Case 1: full coverage — exit 0 with an OK summary"
else
  fail "Case 1: full coverage — exit 0 with an OK summary" "exit=$EXIT out=$OUT"
fi

# Case 2: a registered tool is missing from one doc but present in the
# other — exit 1, the miss is attributed to the right file.
D=$(build_fixture "$WORK/case2-missing-tool")
sed -i 's/`get_cluster_health`//g' "$D/docs/index.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
  && grep -q "MISSING TOOL docs/index.md: \`get_cluster_health\`" <<< "$OUT" \
  && ! grep -q "MISSING TOOL README.md" <<< "$OUT" \
  && grep -q "1 missing entry" <<< "$OUT"; then
  pass "Case 2: tool missing from one doc only — exit 1, file attributed"
else
  fail "Case 2: tool missing from one doc only — exit 1, file attributed" "exit=$EXIT out=$OUT"
fi

# Case 3: a commands/<name>.md exists but the slash-command table lost its
# row (the /label omission from #1400 instance 2).
D=$(build_fixture "$WORK/case3-missing-command")
sed -i 's#| `/label` | Label a resource |##g' "$D/README.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
  && grep -q "MISSING COMMAND README.md: \`/label\` (commands/label.md)" <<< "$OUT"; then
  pass "Case 3: undocumented command doc — exit 1 and reported"
else
  fail "Case 3: undocumented command doc — exit 1 and reported" "exit=$EXIT out=$OUT"
fi

# Case 4: a tool registered in Go but absent from BOTH docs (the #1403
# instance-1 shape: 12 tools missing from the README Features table).
D=$(build_fixture "$WORK/case4-missing-everywhere")
sed -i 's/`helm_install`//g; s/`detect_cluster_type`//g' "$D/README.md" "$D/docs/index.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
  && grep -q "MISSING TOOL README.md: \`helm_install\` (deploy server)" <<< "$OUT" \
  && grep -q "MISSING TOOL docs/index.md: \`detect_cluster_type\` (ops server (upgrades))" <<< "$OUT" \
  && grep -q "4 missing entries" <<< "$OUT"; then
  pass "Case 4: tools missing from both docs — exit 1, server family named"
else
  fail "Case 4: tools missing from both docs — exit 1, server family named" "exit=$EXIT out=$OUT"
fi

# Case 5: the ops test map and the ops registrars disagree — the gate would
# be pinning a stale list, which is a usage error (exit 2), not a doc finding.
D=$(build_fixture "$WORK/case5-stale-test-map")
sed -i 's/"list_clusters", //' "$D/pkg/mcp/server/tools_registry_validation_test.go"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] \
  && grep -q "disagree" <<< "$OUT" \
  && grep -q "only in registrars:    \['list_clusters'\]" <<< "$OUT"; then
  pass "Case 5: test map vs registrars drift — exit 2 usage error"
else
  fail "Case 5: test map vs registrars drift — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

# Case 6: missing registration source — exit 2, never a silent pass.
D=$(build_fixture "$WORK/case6-missing-source")
rm "$D/pkg/mcp/tools/upgrades/register.go"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "registration source not found" <<< "$OUT"; then
  pass "Case 6: missing registration source — exit 2 usage error"
else
  fail "Case 6: missing registration source — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

# Case 7: missing doc file — exit 2, never a silent pass.
D=$(build_fixture "$WORK/case7-missing-doc")
rm "$D/docs/index.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "doc file not found" <<< "$OUT"; then
  pass "Case 7: missing doc file — exit 2 usage error"
else
  fail "Case 7: missing doc file — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

# Case 8: the real repository docs still pass, so this change does not ship
# a red build against main. Skipped when run out-of-tree.
REPO_ROOT="${SCRIPT_DIR}/../.."
if [ -f "${REPO_ROOT}/README.md" ] && [ -d "${REPO_ROOT}/pkg/mcp/server" ]; then
  set +e
  OUT=$(python3 "$SUT" --root "$REPO_ROOT" 2>&1)
  EXIT=$?
  set -e
  if [ "$EXIT" -eq 0 ] && grep -q "documented entrie(s) OK" <<< "$OUT"; then
    pass "Case 8: live README.md + docs/index.md match the registered surface"
  else
    fail "Case 8: live README.md + docs/index.md match the registered surface" "exit=$EXIT out=$OUT"
  fi
fi

echo ""
echo "──────────────────────────────────────────"
echo "check_docs_tool_coverage.py: $TESTS_PASSED / $TESTS_RUN passed"
echo "──────────────────────────────────────────"

if [ "$TESTS_FAILED" -ne 0 ]; then
  exit 1
fi
