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

# --- Check 5 sources: environment variables read by the binaries. ---------
# Non-test Go trees walked for os.Getenv/os.LookupEnv literals. Kept explicit
# so a top-level dir moving is visible here, matching the registrars above.
GO_SOURCE_DIRS = ["pkg", "cmd", "internal"]
# os.Getenv("NAME") / os.LookupEnv("NAME"), double-quoted literal.
GETENV_RE = re.compile(r'os\.(?:Getenv|LookupEnv)\(\s*"([A-Z][A-Z0-9_]*)"\s*\)')

# --- Check 6 sources: the two binaries' cobra subcommand trees. -----------
# A Use: literal's first word is the subcommand name (`Use: "health
# [cluster-name]"` registers `health`). Sites are explicit (never globbed)
# so a moved file is a usage error, not a silently shrunk tree — the same
# contract the registrars above carry. The roots (pkg/cmd/root.go,
# pkg/deploy/cmd/root.go) are validated to exist but not collected: their
# Use: literal names the binary itself.
#
# OPS_SUBCOMMAND_TREE maps each kubestellar-ops registration site to the
# invocation prefix its commands live under in the docs (`kubestellar-ops`
# for root-level commands, `kubestellar-ops clusters` for the clusters
# group's children); DEPLOY likewise. The prefix is what makes a nested
# command checkable: `clusters list` is documented as
# `kubestellar-ops clusters list`, so the gate must ask for that form, not
# for a nonexistent `kubestellar-ops list`.
OPS_ROOT = "pkg/cmd/root.go"
OPS_SUBCOMMAND_TREE = [
    ("kubestellar-ops", ["pkg/cmd/ai/query.go", "pkg/cmd/upgrade/watch.go",
                         "internal/version/versioncmd/cmd.go"]),
    # The clusters group's Use: literal (`clusters`) names the group itself;
    # its invocation form `kubestellar-ops clusters` is implied by the
    # children's `kubestellar-ops clusters list` lines, so the group file
    # contributes only the prefix and its children are what get checked.
    ("kubestellar-ops clusters", ["pkg/cmd/clusters/health.go",
                                  "pkg/cmd/clusters/list.go"]),
]
DEPLOY_ROOT = "pkg/deploy/cmd/root.go"
DEPLOY_SUBCOMMAND_TREE = [
    ("kubestellar-deploy", ["pkg/deploy/cmd/root.go",
                            "internal/version/versioncmd/cmd.go"]),
]
# Cobra injects these on every root that has subcommands; the docs list them
# as informational commands, so they are required like registered ones.
COBRA_INJECTED = ["completion", "help"]

# A Use: literal at a command registration site: Use:   "health
# [cluster-name]" (gofmt aligns the value, and the literal may continue with
# an argument placeholder; only the first word is the subcommand name).
USE_LIT_RE = re.compile(r'Use:\s*"([a-z][a-z0-9_-]*)[ "]')
# Root Use: literals (one per binary) are excluded from the collected trees:
# they name the binary itself, so matching one against `binary subcommand`
# would demand `kubestellar-deploy kubestellar-deploy`.
ROOT_USE_LITERALS = {"kubestellar-ops", "kubestellar-deploy"}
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


def env_var_names(root: str) -> list[str]:
    """Return env var names read via os.Getenv/os.LookupEnv in non-test Go.

    Walks GO_SOURCE_DIRS recursively, skipping *_test.go files: a test-only
    var (t.Setenv fixtures) is not part of the documented runtime surface.
    """
    names: set[str] = set()
    seen_dir = False
    for top in GO_SOURCE_DIRS:
        d = os.path.join(root, top)
        if not os.path.isdir(d):
            die(f"Go source dir not found: {top} (looked under {root})")
        seen_dir = True
        for dirpath, _dirnames, filenames in os.walk(d):
            for fn in filenames:
                if not fn.endswith(".go") or fn.endswith("_test.go"):
                    continue
                path = os.path.join(dirpath, fn)
                with open(path, "r", encoding="utf-8") as fh:
                    names.update(GETENV_RE.findall(fh.read()))
    if not seen_dir:
        die("no Go source dirs found")
    return sorted(names)


def subcommand_invocations(tree: list[tuple[str, list[str]]], root: str) -> list[str]:
    """Return full `binary [group] sub` invocation forms from Use: literals.

    Each site must yield at least one literal, else the gate would be
    pinning a tree it can no longer read (exit 2, matching the registrars).
    Root Use: literals (the binary's own name) are skipped: a group file
    like pkg/cmd/clusters/clusters.go contributes `clusters` under the
    `kubestellar-ops clusters` prefix, and the root literals would demand
    `kubestellar-deploy kubestellar-deploy`.
    """
    invocations: list[str] = []
    for prefix, sites in tree:
        for rel in sites:
            found = USE_LIT_RE.findall(read(rel, root))
            if not found:
                die(f'no `Use: "..."` literals found in {rel}')
            for name in found:
                if name in ROOT_USE_LITERALS:
                    continue
                invocations.append(f"{prefix} {name}")
    return invocations


def check_doc(
    doc_rel: str,
    text: str,
    ops_tools: Iterable[str],
    upgrade_tools: Iterable[str],
    deploy_tools: Iterable[str],
    commands: Iterable[str],
    env_vars: Iterable[str],
    ops_subcommands: Iterable[str],
    deploy_subcommands: Iterable[str],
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
    for var in sorted(env_vars):
        # Check 5: a table row in the Environment Variables section, not a
        # passing prose/backtick mention — the same row-level convention as
        # check 4, so a reader can find every variable in one place.
        if not re.search(rf"^\|\s*`{var}`\s*\|", text, re.MULTILINE):
            fails.append(f"MISSING ENV VAR {doc_rel}: `{var}` (Environment Variables table)")
    for invocation in sorted(set(ops_subcommands) | set(deploy_subcommands)):
        # Check 6: the full `binary [group] sub` invocation form inside the
        # doc's CLI Usage section, so a reader sees it is invocable.
        if invocation not in text:
            fails.append(f"MISSING SUBCOMMAND {doc_rel}: `{invocation}` (CLI Usage)")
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
    env_vars = env_var_names(root)
    # Check 6: each binary's subcommand tree = the Use: literals at its
    # registration sites plus cobra's injected informational commands. The
    # root's own Use: literal names the binary itself, not a subcommand, so
    # the roots are validated to exist (via read()) but not collected.
    read(OPS_ROOT, root)
    read(DEPLOY_ROOT, root)
    ops_subcommands = sorted(
        set(subcommand_invocations(OPS_SUBCOMMAND_TREE, root))
        | {f"kubestellar-ops {c}" for c in COBRA_INJECTED}
    )
    deploy_subcommands = sorted(
        set(subcommand_invocations(DEPLOY_SUBCOMMAND_TREE, root))
        | {f"kubestellar-deploy {c}" for c in COBRA_INJECTED}
    )
    print(
        f"{PROG}: registered surface = "
        f"{len(ops_from_test)} ops + {len(upgrade_tools)} upgrade "
        f"+ {len(deploy_tools)} deploy tools, {len(commands)} command docs, "
        f"{len(env_vars)} env vars, {len(ops_subcommands)} ops + "
        f"{len(deploy_subcommands)} deploy subcommands"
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
            len(ops_from_test)
            + len(upgrade_tools)
            + len(deploy_tools)
            + len(commands)
            + len(env_vars)
            + len(ops_subcommands)
            + len(deploy_subcommands)
        )
        total += n_checked
        fails.extend(
            check_doc(
                rel,
                text,
                ops_from_test,
                upgrade_tools,
                deploy_tools,
                commands,
                env_vars,
                ops_subcommands,
                deploy_subcommands,
            )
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
