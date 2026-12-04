#!/usr/bin/env python3
"""
scripts/check_docs_tool_coverage.py

Verify the documented MCP tool / slash-command inventories in README.md and
docs/index.md do not drift from the registered surface. Source-driven (Option
A of kubestellar-mcp#1400): tool names are read straight out of the Go
registration sites — never from a live server or a hand-maintained list — so
the code below only ever has to know *where* tools are registered, not what
they are. Mirrors scripts/check-runbook-anchors.py (the repo's established
checker pattern) and is wired into `make docs-check` so a renamed, added, or
removed tool fails CI pre-merge instead of shipping a stale Features table.

Checked, per doc file (README.md and docs/index.md):

1. Ops-server tools — the `expectedToolsByRegistry` map in
   pkg/mcp/server/tools_registry_validation_test.go (the same single source
   of truth the Go unit tests pin the registry against) plus the
   `pkg/mcp/server/*/register.go` domain registrars, cross-checked for
   equality so the test map cannot itself rot.
2. Upgrade tools — `Name:` literals in pkg/mcp/tools/upgrades/register.go.
3. Deploy-server tools — `Name:` literals in pkg/deploy/mcp/*/register.go and
   pkg/deploy/mcp/kustomize/kustomize.go.
4. Slash-command docs — every commands/<name>.md (except README.md and
   TEMPLATE.md) must have a `| /name |` row in the doc's slash-command table.

A tool name merely appearing in prose is enough for checks 1-3 (backticked
code spans are the docs' convention); a table row is required for check 4 so
the mapping stays a real entry and not a passing mention.

Usage:
    scripts/check_docs_tool_coverage.py [--root DIR] [--readme PATH] [--index PATH]

Defaults:
    --root    .
    --readme  README.md        (relative to --root)
    --index   docs/index.md    (relative to --root)

Exit codes:
    0 — every registered tool and documented command is covered.
    1 — at least one documented inventory is missing an entry.
    2 — usage error (missing files/dirs, unparsable registration source).
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from typing import Iterable

PROG = "check_docs_tool_coverage.py"

# Registration sources, relative to --root. Kept explicit (rather than
# globbed) so a registrar being moved or renamed is a usage error (exit 2),
# not a silently-shrunk tool list — the exact drift this gate exists to catch.
OPS_TEST_MAP = "pkg/mcp/server/tools_registry_validation_test.go"
OPS_REGISTRARS = [
    "pkg/mcp/server/cluster/register.go",
    "pkg/mcp/server/diagnostics/register.go",
    "pkg/mcp/server/drift/register.go",
    "pkg/mcp/server/policy/register.go",
    "pkg/mcp/server/rbac/register.go",
    "pkg/mcp/server/workloads/register.go",
]
UPGRADES_REGISTRAR = "pkg/mcp/tools/upgrades/register.go"
DEPLOY_REGISTRARS = [
    "pkg/deploy/mcp/app/register.go",
    "pkg/deploy/mcp/deploy/register.go",
    "pkg/deploy/mcp/gitops/register.go",
    "pkg/deploy/mcp/helm/register.go",
    "pkg/deploy/mcp/kubectl/register.go",
    "pkg/deploy/mcp/labels/register.go",
    "pkg/deploy/mcp/kustomize/kustomize.go",
]
COMMANDS_DIR = "commands"
COMMAND_EXCLUDES = {"README.md", "TEMPLATE.md"}

# A tool-name literal at a registration site: Name: "get_roles",
NAME_LIT_RE = re.compile(r'Name:\s*"([a-z][a-z0-9_]*)"')
# A quoted string inside the expectedToolsByRegistry map body: "get_roles",
STR_LIT_RE = re.compile(r'"([a-z][a-z0-9_]*)"')


def die(msg: str) -> None:
    """Print a usage error and exit 2 (matches the runbook checker)."""
    sys.stderr.write(f"{PROG}: {msg}\n")
    sys.exit(2)


def read(rel: str, root: str) -> str:
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        die(f"registration source not found: {rel} (looked under {root})")
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def tool_names_from_literals(rel: str, root: str) -> list[str]:
    """Return `Name: "<tool>"` literals from a Go registration file."""
    names = NAME_LIT_RE.findall(read(rel, root))
    if not names:
        die(f"no `Name: \"...\"` tool literals found in {rel}")
    return names


def ops_names_from_test_map(rel: str, root: str) -> list[str]:
    """Return the tool names listed in the expectedToolsByRegistry map."""
    body = read(rel, root)
    start = body.find("expectedToolsByRegistry")
    if start == -1:
        die(f"expectedToolsByRegistry map not found in {rel}")
    open_brace = body.find("{", start)
    if open_brace == -1:
        die(f"expectedToolsByRegistry map body not found in {rel}")
    depth = 0
    end = -1
    for i in range(open_brace, len(body)):
        if body[i] == "{":
            depth += 1
        elif body[i] == "}":
            depth -= 1
            if depth == 0:
                end = i
                break
    if end == -1:
        die(f"unbalanced braces in expectedToolsByRegistry in {rel}")
    names = STR_LIT_RE.findall(body[open_brace:end])
    # The map keys ("cluster", "rbac", ...) are domain names, not tools; the
    # Go test never registers them either. A tool name is always a value
    # listed under some domain; keys are exactly the entries followed by ':'.
    key_pos = set(m.start() for m in re.finditer(r'"([a-z0-9_]+)"\s*:', body[open_brace:end]))
    tools = []
    for m in STR_LIT_RE.finditer(body[open_brace:end]):
        if m.start() in key_pos:
            continue
        tools.append(m.group(1))
    if not tools:
        die(f"expectedToolsByRegistry in {rel} parsed to an empty tool list")
    return tools


def command_docs(root: str) -> list[str]:
    """Return slash-command names documented under commands/ (no extension)."""
    d = os.path.join(root, COMMANDS_DIR)
    if not os.path.isdir(d):
        die(f"commands dir not found: {d}")
    names = sorted(
        fn[:-3]
        for fn in os.listdir(d)
        if fn.endswith(".md") and fn not in COMMAND_EXCLUDES
    )
    if not names:
        die(f"no command docs found under {COMMANDS_DIR}/")
    return names


def check_doc(
    doc_rel: str,
    text: str,
    ops_tools: Iterable[str],
    upgrade_tools: Iterable[str],
    deploy_tools: Iterable[str],
    commands: Iterable[str],
) -> list[str]:
    """Return a list of MISSING findings for one doc file."""
    fails: list[str] = []
    groups = [
        ("ops server", sorted(ops_tools)),
        ("ops server (upgrades)", sorted(upgrade_tools)),
        ("deploy server", sorted(deploy_tools)),
    ]
    for label, names in groups:
        for name in names:
            # Backticked code span is the docs' convention for tool names.
            if f"`{name}`" not in text:
                fails.append(f"MISSING TOOL {doc_rel}: `{name}` ({label})")
    for cmd in sorted(commands):
        # A real table row, not a passing prose mention.
        if f"`/{cmd}`" not in text:
            fails.append(f"MISSING COMMAND {doc_rel}: `/{cmd}` (commands/{cmd}.md)")
    return fails


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", default=".")
    ap.add_argument("--readme", default="README.md")
    ap.add_argument("--index", default="docs/index.md")
    args = ap.parse_args()

    root = args.root
    # Read the registered surface from the Go sources.
    ops_from_test = ops_names_from_test_map(OPS_TEST_MAP, root)
    ops_from_registrars: list[str] = []
    for rel in OPS_REGISTRARS:
        ops_from_registrars.extend(tool_names_from_literals(rel, root))
    upgrade_tools = tool_names_from_literals(UPGRADES_REGISTRAR, root)
    deploy_tools: list[str] = []
    for rel in DEPLOY_REGISTRARS:
        deploy_tools.extend(tool_names_from_literals(rel, root))

    # The test map is the single source of truth the Go suite enforces; the
    # registrars are what actually registers tools. They must agree, else the
    # gate is pinning a stale list — that is a usage error (exit 2), not a
    # doc finding.
    if sorted(ops_from_test) != sorted(set(ops_from_registrars)):
        print(
            f"{PROG}: {OPS_TEST_MAP} and pkg/mcp/server/*/register.go disagree "
            f"on the ops tool set:\n"
            f"  only in test map:      {sorted(set(ops_from_test) - set(ops_from_registrars))}\n"
            f"  only in registrars:    {sorted(set(ops_from_registrars) - set(ops_from_test))}\n"
            "Update both together (the Go unit test and this gate share them)."
        )
        return 2

    commands = command_docs(root)
    print(
        f"{PROG}: registered surface = "
        f"{len(ops_from_test)} ops + {len(upgrade_tools)} upgrade "
        f"+ {len(deploy_tools)} deploy tools, {len(commands)} command docs"
    )

    docs = []
    for rel in (args.readme, args.index):
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            die(f"doc file not found: {rel} (looked under {root})")
        with open(path, "r", encoding="utf-8") as fh:
            docs.append((rel, fh.read()))

    total = 0
    fails: list[str] = []
    for rel, text in docs:
        n_checked = (
            len(ops_from_test) + len(upgrade_tools) + len(deploy_tools) + len(commands)
        )
        total += n_checked
        fails.extend(
            check_doc(rel, text, ops_from_test, upgrade_tools, deploy_tools, commands)
        )

    if fails:
        for f in fails:
            print(f)
        print(f"\n{PROG}: {len(fails)} missing entr{'y' if len(fails) == 1 else 'ies'}")
        return 1

    print(f"\n{PROG}: {total} documented entrie(s) OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
