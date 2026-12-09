#!/usr/bin/env python3
"""
scripts/generate_tool_schemas.py

Generate docs/tool-schemas.md - the published reference for every MCP
tool's input contract - straight from the Go registration sites
(kubestellar-mcp#1492, the "Publish tool schemas" half of the v1.0
stable-API roadmap line).

The two servers register their tools in two different Go shapes, and the
generator reads both without a Go toolchain, the same source-driven way
scripts/check_docs_tool_coverage.py reads tool *names*:

- the ops server (and its upgrades package) registers
  `protocol.Tool` values whose `InputSchema` is a typed
  `protocol.InputSchema` with a `map[string]protocol.Property`; and
- the deploy server registers `tooldef.ToolDef` values whose
  `InputSchema` is a `map[string]interface{}` literal tree.

What is extracted per tool: name, server, domain, description, and the
parameter table (name, type, required, enum values, array item type).
Properties rendered by shared helpers (`protocol.ClusterProperty()`,
`tooldef.DryRunProperty()`, ...) resolve from the PROPERTY_HELPERS table
below, a hand-maintained mirror of those helpers' definitions: the
generator never parses the helper bodies. The table stays honest because
the same literals are pinned by the Go tests next to the definitions
(`pkg/mcp/protocol/protocol_test.go`,
`pkg/deploy/mcp/tooldef/schema_test.go`) and a helper the table does not
know is a usage error (exit 2), so a helper change must update its Go
test, this table, and the regenerated page together - the page still
shows the same contract a live `tools/list` returns, without running a
server.

Sorting is stable everywhere (server, domain, then tool name; parameters
alphabetically) so the generated page diffs cleanly and the drift gate
below can compare it byte-for-byte.

Usage:
    scripts/generate_tool_schemas.py [--root DIR] [--output PATH] [--check]

Defaults:
    --root    .
    --output  docs/tool-schemas.md   (relative to --root)

Modes:
    default   write the generated page (creating or replacing it)
    --check   exit 1 if the on-disk page differs from the generated one,
              exit 0 otherwise; never writes. This is the drift gate
              wired into `make docs-check`.

Exit codes:
    0 — page written, or (with --check) page is current.
    1 — (with --check) the page is stale or missing.
    2 — usage error (missing registration source, unparsable schema).
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from typing import Optional

PROG = "generate_tool_schemas.py"

# Registration sources, relative to --root. The same explicit lists
# scripts/check_docs_tool_coverage.py carries (never globbed) so a
# registrar moving or renaming is a usage error (exit 2), not a silently
# shrunk reference - the exact rot this generator exists to prevent.
OPS_REGISTRARS = [
    ("cluster", "pkg/mcp/server/cluster/register.go"),
    ("diagnostics", "pkg/mcp/server/diagnostics/register.go"),
    ("drift", "pkg/mcp/server/drift/register.go"),
    ("policy", "pkg/mcp/server/policy/register.go"),
    ("rbac", "pkg/mcp/server/rbac/register.go"),
    ("workloads", "pkg/mcp/server/workloads/register.go"),
    ("upgrades", "pkg/mcp/tools/upgrades/register.go"),
]
DEPLOY_REGISTRARS = [
    ("app", "pkg/deploy/mcp/app/register.go"),
    ("deploy", "pkg/deploy/mcp/deploy/register.go"),
    ("gitops", "pkg/deploy/mcp/gitops/register.go"),
    ("helm", "pkg/deploy/mcp/helm/register.go"),
    ("kubectl", "pkg/deploy/mcp/kubectl/register.go"),
    ("labels", "pkg/deploy/mcp/labels/register.go"),
    ("kustomize", "pkg/deploy/mcp/kustomize/kustomize.go"),
]

OPS_SERVER = "kubestellar-ops"
DEPLOY_SERVER = "kubestellar-deploy"

# A tool-name literal at a registration site: Name: "get_roles",
NAME_LIT_RE = re.compile(r'Name:\s*"([a-z][a-z0-9_]*)"')
# The tool's own Description: "..." literal (escape sequences honored).
DESC_LIT_RE = re.compile(r'Description:\s*"((?:[^"\\]|\\.)*)"')
# A properties-map key: "repo":  /  "cluster":
PROP_KEY_RE = re.compile(r'"([a-z0-9_]+)":')
# Required: []string{"verb", "resource"}   /   "required": []string{"repo"}
REQUIRED_RE = re.compile(r'(?:Required:\s*|"required":\s*)\[\]string\{([^}]*)\}')
# Typed property fields.
PROP_TYPE_RE = re.compile(r'Type:\s*"(\w+)"')
PROP_DESC_RE = re.compile(r'Description:\s*"((?:[^"\\]|\\.)*)"')
PROP_ENUM_RE = re.compile(r'Enum:\s*\[\]string\{([^}]*)\}')
PROP_ITEMS_RE = re.compile(r'Items:\s*&protocol\.Items\{Type:\s*"(\w+)"\}')
# Map-literal property fields.
MAP_TYPE_RE = re.compile(r'"type":\s*"(\w+)"')
MAP_DESC_RE = re.compile(r'"description":\s*"((?:[^"\\]|\\.)*)"')
MAP_ENUM_RE = re.compile(r'"enum":\s*\[\]string\{([^}]*)\}')
MAP_ITEMS_RE = re.compile(
    r'"items":\s*map\[string\]interface\{\}\{"type":\s*"(\w+)"\}'
)
# A shared helper call used as a property value, with or without a
# description argument. The argument regex is quote-aware so a
# description containing parentheses (e.g. "(all namespaces if not
# specified)") cannot truncate the call.
HELPER_CALL_ARG_RE = re.compile(
    r'(?:tooldef|protocol)\.(\w+)\(\s*"((?:[^"\\]|\\.)*)"\s*\)'
)
HELPER_CALL_RE = re.compile(r'(?:tooldef|protocol)\.(\w+)\(\s*\)')
# The two properties-map declarations, typed and map-literal respectively.
TYPED_PROPS_RE = re.compile(r'Properties:\s*map\[string\]protocol\.Property\{')
MAP_PROPS_RE = re.compile(r'"properties":\s*map\[string\]interface\{\}\{')

MAP_TYPE_DECL = "map[string]interface{}"

# Shared property helpers. This table is a hand-maintained mirror of the
# definitions in:
#   pkg/mcp/protocol/protocol.go    (typed Property helpers, ops server)
#   pkg/deploy/mcp/tooldef/schema.go (map-literal helpers, deploy server)
# It is NOT parsed from those files: --check compares the table to the
# generated page, never to the Go source, so a Go-side helper change
# passes the gate until this table is updated in the same PR. The Go
# tests in those packages pin the same literals, which is what keeps an
# unmirrored Go-only edit from passing CI.
# name -> (json type, fixed description or None when the helper takes the
# description as its argument, array item type or None)
PROPERTY_HELPERS = {
    # pkg/mcp/protocol/protocol.go
    "ClusterProperty": ("string", "Cluster name (uses current context if not specified)", None),
    "PodNamespaceProperty": ("string", "Namespace of the pod", None),
    "PodNameProperty": ("string", "Name of the pod", None),
    # pkg/deploy/mcp/tooldef/schema.go
    "DryRunProperty": ("boolean", "Preview changes without applying", None),
    "ClustersProperty": ("array", None, "string"),
    "StringProperty": ("string", None, None),
    "RepoProperty": ("string", "Git repository URL", None),
    "PathProperty": ("string", "Path within repo to manifests", None),
    "BranchProperty": ("string", "Git branch (default: main)", None),
    "NamespaceProperty": ("string", None, None),
    "ResourceKindProperty": ("string", None, None),
    "ResourceNameProperty": ("string", "Resource name", None),
    "AppNameProperty": ("string", "App name", None),
}


def die(msg: str) -> None:
    """Print a usage error and exit 2 (matches the sibling checkers)."""
    sys.stderr.write(f"{PROG}: {msg}\n")
    sys.exit(2)


def read(rel: str, root: str) -> str:
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        die(f"registration source not found: {rel} (looked under {root})")
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def unescape(s: str) -> str:
    """Undo the Go string escapes that appear in descriptions."""
    return s.replace('\\"', '"').replace("\\n", " ").replace("\\\\", "\\")


def scan_block(s: str, open_idx: int) -> int:
    """Given s[open_idx] == '{', return the index just past its match."""
    depth = 0
    for j in range(open_idx, len(s)):
        if s[j] == "{":
            depth += 1
        elif s[j] == "}":
            depth -= 1
            if depth == 0:
                return j + 1
    return -1


def str_list(body: str) -> list[str]:
    """Parse a []string{...} interior into its literals."""
    return [x.strip().strip('"') for x in body.split(",") if x.strip()]


def parse_properties(body: str) -> list[dict]:
    """Parse a properties-map interior into per-parameter dicts.

    Handles both Go shapes entry by entry: a typed struct literal
    (``"mode": { Type: ..., Enum: ... }``), a map-literal
    (``"repo": map[string]interface{}{...}``), or a shared helper call
    (``"cluster": protocol.ClusterProperty()``). Returns the parameters
    sorted by name for a stable page.
    """
    props: list[dict] = []
    pos = 0
    while pos < len(body):
        km = PROP_KEY_RE.match(body, pos)
        if not km:
            pos += 1
            continue
        key = km.group(1)
        vpos = km.end()
        rest = body[vpos:]
        lstripped = rest.lstrip()
        lead = len(rest) - len(lstripped)
        if lstripped.startswith("{"):
            # Typed struct literal: {"Type": "string", ...}
            ob = vpos + lead
            cl = scan_block(body, ob)
            if cl == -1:
                die(f"unbalanced braces in property {key!r}")
            lit = body[ob + 1 : cl - 1]
            pos = cl
            t = PROP_TYPE_RE.search(lit)
            d = PROP_DESC_RE.search(lit)
            e = PROP_ENUM_RE.search(lit)
            i = PROP_ITEMS_RE.search(lit)
            props.append(
                {
                    "key": key,
                    "type": t.group(1) if t else "",
                    "desc": unescape(d.group(1)) if d else "",
                    "enum": str_list(e.group(1)) if e else [],
                    "items": i.group(1) if i else "",
                }
            )
        elif lstripped.startswith(MAP_TYPE_DECL + "{"):
            # Map literal: map[string]interface{}{...}
            ob = vpos + lead + len(MAP_TYPE_DECL)
            cl = scan_block(body, ob)
            if cl == -1:
                die(f"unbalanced braces in property {key!r}")
            lit = body[ob + 1 : cl - 1]
            pos = cl
            t = MAP_TYPE_RE.search(lit)
            d = MAP_DESC_RE.search(lit)
            e = MAP_ENUM_RE.search(lit)
            i = MAP_ITEMS_RE.search(lit)
            props.append(
                {
                    "key": key,
                    "type": t.group(1) if t else "",
                    "desc": unescape(d.group(1)) if d else "",
                    "enum": str_list(e.group(1)) if e else [],
                    "items": i.group(1) if i else "",
                }
            )
        elif lstripped.startswith(("tooldef.", "protocol.")):
            # Shared helper call: tooldef.DryRunProperty() or
            # tooldef.NamespaceProperty("...").
            argm = HELPER_CALL_ARG_RE.match(lstripped)
            if argm:
                helper, arg = argm.group(1), argm.group(2)
                consumed = argm.end()
            else:
                hm = HELPER_CALL_RE.match(lstripped)
                if not hm:
                    die(
                        f"unparsable helper call for property {key!r}: "
                        f"{lstripped[:60]!r}"
                    )
                helper, arg = hm.group(1), ""
                consumed = hm.end()
            pos = vpos + lead + consumed
            if helper not in PROPERTY_HELPERS:
                die(
                    f"unknown property helper {helper}() for {key!r}; add its "
                    "definition to PROPERTY_HELPERS in this script"
                )
            ptype, pdesc, pitems = PROPERTY_HELPERS[helper]
            if pdesc is None and arg:
                pdesc = unescape(arg)
            props.append(
                {
                    "key": key,
                    "type": ptype,
                    "desc": pdesc or "",
                    "enum": [],
                    "items": pitems or "",
                }
            )
        else:
            # Not a property entry (a continuation line); skip to EOL.
            nl = body.find("\n", vpos)
            pos = nl + 1 if nl != -1 else len(body)
    return sorted(props, key=lambda p: p["key"])


def parse_registrar(rel: str, root: str, server: str, domain: str) -> list[dict]:
    """Parse one registration file into tool dicts."""
    text = read(rel, root)
    tools: list[dict] = []
    for m in NAME_LIT_RE.finditer(text):
        nxt = NAME_LIT_RE.search(text, m.end())
        seg = text[m.start() : nxt.start() if nxt else len(text)]
        dm = DESC_LIT_RE.search(seg)
        props: list[dict] = []
        pm = TYPED_PROPS_RE.search(seg) or MAP_PROPS_RE.search(seg)
        if pm:
            ob = pm.end() - 1
            cl = scan_block(seg, ob)
            if cl == -1:
                die(f"unbalanced braces in the properties map of {m.group(1)!r} in {rel}")
            props = parse_properties(seg[pm.end() : cl - 1])
        rm = REQUIRED_RE.search(seg)
        required = str_list(rm.group(1)) if rm else []
        keys = {p["key"] for p in props}
        for r in required:
            if r not in keys:
                die(
                    f"tool {m.group(1)!r} in {rel} lists {r!r} as required "
                    "but the properties map has no such key"
                )
        tools.append(
            {
                "server": server,
                "domain": domain,
                "name": m.group(1),
                "description": unescape(dm.group(1)) if dm else "",
                "props": props,
                "required": sorted(required),
            }
        )
    if not tools:
        die(f"no `Name: \"...\"` tool literals found in {rel}")
    return tools


def render(tools: list[dict]) -> str:
    """Render the generated page. Deterministic: sorted, no timestamps."""
    lines: list[str] = []
    lines.append("# MCP Tool Schemas")
    lines.append("")
    lines.append(
        "Every MCP tool's input contract, generated from the Go registration"
    )
    lines.append(
        "sites by `scripts/generate_tool_schemas.py` (`make docs-check` fails if"
    )
    lines.append(
        "this page drifts from them). Do not edit by hand; re-run the generator."
    )
    lines.append("")
    lines.append(
        "The same schemas are what a live `tools/list` call returns; see"
    )
    lines.append(
        "`docs/ARCHITECTURE.md` for how the two servers register tools."
    )
    lines.append("")
    for server in (OPS_SERVER, DEPLOY_SERVER):
        server_tools = sorted(
            (t for t in tools if t["server"] == server),
            key=lambda t: (t["domain"], t["name"]),
        )
        if not server_tools:
            die(f"no tools parsed for server {server}")
        lines.append(f"## {server}")
        lines.append("")
        lines.append(f"{len(server_tools)} tools.")
        lines.append("")
        for t in server_tools:
            lines.append(f"### `{t['name']}`")
            lines.append("")
            lines.append(f"{t['description']}")
            lines.append("")
            if not t["props"]:
                lines.append("No parameters.")
                lines.append("")
                continue
            lines.append("| Parameter | Type | Required | Description |")
            lines.append("| --- | --- | --- | --- |")
            for p in t["props"]:
                ptype = p["type"]
                if p["items"]:
                    ptype = f"array of {p['items']}s"
                if p["enum"]:
                    ptype += " (" + ", ".join(f"`{v}`" for v in p["enum"]) + ")"
                req = "yes" if p["key"] in t["required"] else "no"
                desc = p["desc"]
                lines.append(f"| `{p['key']}` | {ptype} | {req} | {desc} |")
            lines.append("")
    lines.append("<!-- generated: scripts/generate_tool_schemas.py -->")
    lines.append("")
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", default=".")
    ap.add_argument("--output", default="docs/tool-schemas.md")
    ap.add_argument(
        "--check",
        action="store_true",
        help="verify the on-disk page matches the generated one; exit 1 if not",
    )
    args = ap.parse_args()

    root = args.root
    tools: list[dict] = []
    for domain, rel in OPS_REGISTRARS:
        tools.extend(parse_registrar(rel, root, OPS_SERVER, domain))
    for domain, rel in DEPLOY_REGISTRARS:
        tools.extend(parse_registrar(rel, root, DEPLOY_SERVER, domain))

    page = render(tools)
    out_path = os.path.join(root, args.output)

    if args.check:
        if not os.path.isfile(out_path):
            print(f"{PROG}: {args.output} is missing; run the generator to create it")
            return 1
        with open(out_path, "r", encoding="utf-8") as fh:
            current = fh.read()
        if current == page:
            print(f"{PROG}: {args.output} is current ({len(tools)} tools)")
            return 0
        print(
            f"{PROG}: {args.output} is stale; re-run "
            f"scripts/generate_tool_schemas.py and commit the result"
        )
        return 1

    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as fh:
        fh.write(page)
    print(f"{PROG}: wrote {args.output} ({len(tools)} tools)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
