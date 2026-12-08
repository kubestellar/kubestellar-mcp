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
    "$d/commands" "$d/docs" "$d/cmd" \
    "$d/pkg/cmd/ai" "$d/pkg/cmd/upgrade" "$d/pkg/cmd/clusters" \
    "$d/pkg/deploy/cmd" "$d/internal/version/versioncmd"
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
  # Check 5 sources: env vars read by the binaries. One read in pkg/, one
  # in internal/ (and a test-only read that must be ignored).
  mkdir -p "$d/pkg/cmd" "$d/pkg/ai"
  printf 'package ai\n\nimport "os"\n\nfunc g() string { return os.Getenv("ANTHROPIC_API_KEY") }\n' \
    >"$d/pkg/ai/client.go"
  printf 'package x\n\nimport "os"\n\nfunc h() string { return os.Getenv("TEST_ONLY_VAR") }\n' \
    >"$d/pkg/ai/client_test.go"
  printf 'package v\n\nimport "os"\n\nfunc i() string { return os.Getenv("INTERNAL_VAR") }\n' \
    >"$d/internal/thing.go"
  # Check 6 sources: the two binaries' cobra trees. pkg/cmd/root.go carries
  # the ops root's own Use: literal (the binary name, which the gate skips)
  # plus a root-level env read, mirroring the real file's shape.
  cat >"$d/pkg/cmd/root.go" <<'GO'
package cmd

import "os"

// Use:   "kubestellar-ops",

func initConfig() {
	if kubeconfig == "" {
		kubeconfig = os.Getenv("KUBECONFIG")
	}
}
GO
  cat >"$d/pkg/cmd/ai/query.go" <<'GO'
package ai

// Use: "query <natural language query>",
GO
  cat >"$d/pkg/cmd/upgrade/watch.go" <<'GO'
package upgrade

// Use: "watch-upgrade",
GO
  cat >"$d/pkg/cmd/clusters/health.go" <<'GO'
package clusters

// Use:   "health [cluster-name]",
GO
  cat >"$d/pkg/cmd/clusters/list.go" <<'GO'
package clusters

// Use:   "list",
GO
  cat >"$d/pkg/deploy/cmd/root.go" <<'GO'
package cmd

// Use:   "kubestellar-deploy",
GO
  cat >"$d/internal/version/versioncmd/cmd.go" <<'GO'
package versioncmd

// Use:   "version",
GO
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

## CLI Usage

```bash
kubestellar-ops query "show me pods"
kubestellar-ops watch-upgrade
kubestellar-ops clusters health
kubestellar-ops clusters list
kubestellar-ops version
kubestellar-ops completion bash
kubestellar-ops help
kubestellar-deploy version
kubestellar-deploy completion bash
kubestellar-deploy help
```

## Environment Variables

| Variable | Description |
|----------|-------------|
| `KUBECONFIG` | Path to kubeconfig file |
| `ANTHROPIC_API_KEY` | Required for query |
| `INTERNAL_VAR` | Read by internal code |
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
  && grep -q "7 ops + 1 upgrade + 7 deploy tools, 2 command docs, 3 env vars, 7 ops + 3 deploy subcommands" <<< "$OUT" \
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

# Case 9 (#1448 check 5): a new env var read in code without a doc table
# row — exit 1, the miss is attributed to the right file. A backticked
# prose mention is deliberately NOT enough: the row is the requirement.
D=$(build_fixture "$WORK/case9-missing-env-row")
printf 'package ai\n\nimport "os"\n\nfunc k() string { return os.Getenv("NEW_RUNTIME_VAR") }\n' \
  >"$D/pkg/ai/extra.go"
# Prose mention only, in README — must still fail (a passing mention is
# not a table row).
sed -i 's/# README/# README\n\nSet `NEW_RUNTIME_VAR` in prose./' "$D/README.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
  && grep -q "MISSING ENV VAR README.md: \`NEW_RUNTIME_VAR\` (Environment Variables table)" <<< "$OUT" \
  && grep -q "MISSING ENV VAR docs/index.md: \`NEW_RUNTIME_VAR\`" <<< "$OUT" \
  && grep -q "2 missing entries" <<< "$OUT"; then
  pass "Case 9: env var missing table row — exit 1, prose mention not enough"
else
  fail "Case 9: env var missing table row — exit 1, prose mention not enough" "exit=$EXIT out=$OUT"
fi

# Case 10 (#1448 check 5): a test-only os.Getenv read is not part of the
# documented runtime surface — the fixture's client_test.go reads
# TEST_ONLY_VAR and neither doc lists it; the gate must stay green.
D=$(build_fixture "$WORK/case10-test-only-env")
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ] && ! grep -q "TEST_ONLY_VAR" <<< "$OUT"; then
  pass "Case 10: test-only os.Getenv ignored — no finding"
else
  fail "Case 10: test-only os.Getenv ignored — no finding" "exit=$EXIT out=$OUT"
fi

# Case 11 (#1448 check 5): a moved Go source dir is a usage error (exit 2),
# never a silently-shrunk env list — the same contract as the registrars.
D=$(build_fixture "$WORK/case11-missing-go-dir")
rm -rf "$D/cmd"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "Go source dir not found: cmd" <<< "$OUT"; then
  pass "Case 11: missing Go source dir — exit 2 usage error"
else
  fail "Case 11: missing Go source dir — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

# Case 12 (#1448 check 6): a registered subcommand missing from one doc's
# CLI Usage listing — exit 1, full invocation form named.
D=$(build_fixture "$WORK/case12-missing-subcommand")
sed -i 's/^kubestellar-ops watch-upgrade$//' "$D/docs/index.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
  && grep -q "MISSING SUBCOMMAND docs/index.md: \`kubestellar-ops watch-upgrade\` (CLI Usage)" <<< "$OUT" \
  && ! grep -q "MISSING SUBCOMMAND README.md" <<< "$OUT" \
  && grep -q "1 missing entry" <<< "$OUT"; then
  pass "Case 12: subcommand missing from one doc — exit 1, invocation form named"
else
  fail "Case 12: subcommand missing from one doc — exit 1, invocation form named" "exit=$EXIT out=$OUT"
fi

# Case 13 (#1448 check 6): cobra's injected informational commands
# (completion, help) are required like registered ones — the #1482 repair
# found both docs missing them.
D=$(build_fixture "$WORK/case13-missing-injected")
sed -i '/^kubestellar-ops completion bash$/d; /^kubestellar-ops help$/d; /^kubestellar-deploy help$/d' \
  "$D/README.md" "$D/docs/index.md"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 1 ] \
  && grep -q "MISSING SUBCOMMAND README.md: \`kubestellar-ops completion\` (CLI Usage)" <<< "$OUT" \
  && grep -q "MISSING SUBCOMMAND README.md: \`kubestellar-deploy help\` (CLI Usage)" <<< "$OUT" \
  && grep -q "6 missing entries" <<< "$OUT"; then
  pass "Case 13: cobra-injected commands required — exit 1 for all three"
else
  fail "Case 13: cobra-injected commands required — exit 1 for all three" "exit=$EXIT out=$OUT"
fi

# Case 14 (#1448 check 6): a moved subcommand registration site is a usage
# error (exit 2), never a silently-shrunk CLI tree.
D=$(build_fixture "$WORK/case14-missing-sub-site")
rm "$D/pkg/cmd/upgrade/watch.go"
set +e
OUT=$(python3 "$SUT" --root "$D" 2>&1)
EXIT=$?
set -e
if [ "$EXIT" -eq 2 ] && grep -q "registration source not found: pkg/cmd/upgrade/watch.go" <<< "$OUT"; then
  pass "Case 14: missing subcommand site — exit 2 usage error"
else
  fail "Case 14: missing subcommand site — exit 2 usage error" "exit=$EXIT out=$OUT"
fi

echo ""
echo "──────────────────────────────────────────"
echo "check_docs_tool_coverage.py: $TESTS_PASSED / $TESTS_RUN passed"
echo "──────────────────────────────────────────"

if [ "$TESTS_FAILED" -ne 0 ]; then
  exit 1
fi
