#!/usr/bin/env python3
"""scripts/check_gvr_triplets.py

Gate: a hand-built schema.GroupVersionResource literal's
(group, version, resource) triple may appear at exactly one non-test
site under pkg/, cmd/ and internal/.

Implements the per-identifier repetition gate accepted as
kubestellar-mcp#1836 option A (2026-12-28, the architect lane's gate
proposal). The class: a constant, small struct literal, or short
idiom pasted by hand at N call sites. Each copy is 4-10 lines - under
.jscpd.json's minLines: 10 / minTokens: 50 - so the duplication gate
(threshold 4.5%, path pkg cmd internal) never fires while the copies
drift, and every fix so far was a hand consolidation landed only
after a human or agent happened to notice the drift (#1001, #1302,
#1635 in this repository; the founding live instance: the Gatekeeper
GVR literals pasted at nine sites across pkg/mcp/server/policy,
beside API-version string constants that exist precisely because the
same strings drifted once before, #1027).

jscpd measures clone PAIRS against its per-clone floor. A literal
pasted 9 times at 5 lines each is 45 duplicated lines that score
zero, because no single pair reaches the floor: the gate is blind
exactly where the copy count is highest and each copy is smallest.
Lowering jscpd's minLines instead would drown the repo in
false-positive pairs (the 48 current clones already include
stylistic boilerplate like error-wrapping prologues), which is why
this per-triple count is the better gate.

The check is text-based over the Go sources (stdlib only, no Go
toolchain, no parsing beyond a brace-matching literal extractor that
handles both the multi-line block form and the single-line
`GroupVersionResource{Group: "a", Version: "b", Resource: "c"}` form):
it walks non-test *.go under the three roots, extracts every literal
whose fields are all string constants, groups them by triple, and
fails naming every triple built at more than one site and the one
constant it should collapse into (or, for a genuinely new GVR, the
file where the single existing copy lives, so the second paste lands
next to it or beside a shared constant).

Field values that are not plain string literals (variables, function
calls, the dynamic RESTMapper shapes in pkg/gitops) are ignored: only
a fully-literal triple can be a hand-copied constant, and the
dynamic shapes are per-call by construction.

Both directions are loud: a second hand-built copy of a triple that
already exists fails the PR that adds it, and (via --strict over the
whole tree) the landing state itself is enforced, so the nine-site
founding instance cannot regrow after its consolidation.

Usage:
    scripts/check_gvr_triplets.py [--root DIR] [--strict] [--quiet]

    --root DIR   repository root (default: the script's parent's parent)
    --strict     fail on any duplicate triple across the whole tree
                 (the CI mode); without it, print findings and exit 0
    --quiet      suppress the summary line (exit code still applies)

Exit codes:
    0  no duplicate triples (or print mode)
    1  duplicate triples found
    2  usage error (missing root)
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from collections import defaultdict

# The literal's type name, matched wherever it appears in a composite
# literal: `schema.GroupVersionResource{` (the common qualified form)
# or a bare `GroupVersionResource{`. A function SIGNATURE return type
# followed by the body's opening brace (`func f() GroupVersionResource {`)
# has the same spelling, so matches preceded by `)` (the parameter
# list's closer, ignoring whitespace) are filtered in extract_triplets:
# a composite literal never directly follows a `)`.
GVR_START_RE = re.compile(
    r"(?:schema\.)?GroupVersionResource\s*\{"
)

# One field assignment inside the literal: `Group: "x"` (any order,
# any spacing). The value must be a double-quoted string literal for
# the site to count as a hand-copied constant.
FIELD_RE = re.compile(
    r"\b(Group|Version|Resource)\s*:\s*\"((?:[^\"\\]|\\.)*)\""
)

TEST_FILE_RE = re.compile(r"_test\.go$")

# Roots the duplication gate's own scope uses (.jscpd.json path).
SCOPED_ROOTS = ("pkg", "cmd", "internal")


def find_literal_end(source: str, start: int) -> int:
    """Index just past the `}` closing the literal at `start`.

    Braces may nest (composite literals inside field values) and
    double-quoted strings may contain braces; both are tracked so a
    `}` inside either does not terminate the literal. Depth starts at
    1 because the literal's own opening `{` is already consumed by
    the caller's match.
    """
    brace_depth = 1
    quote = None
    i = start
    while i < len(source):
        ch = source[i]
        if quote:
            if ch == "\\":
                i += 2
                continue
            if ch == quote:
                quote = None
            i += 1
            continue
        if ch == '"':
            quote = ch
        elif ch == "{":
            brace_depth += 1
        elif ch == "}":
            brace_depth -= 1
            if brace_depth == 0:
                return i + 1
        i += 1
    return -1


def extract_triplets(source: str):
    """Yield (line, triple, fields_seen) for every fully-literal GVR block.

    A block with a non-string field value (a variable, a call) yields
    nothing: only an all-literal triple is a hand-copied constant.
    Duplicate field names inside one block (never valid Go for this
    type) also yield nothing.
    """
    for m in GVR_START_RE.finditer(source):
        # A signature return type (`func f() schema.GroupVersionResource {`)
        # matches the same spelling as a composite literal; the `)` of
        # its parameter list immediately precedes it. A composite
        # literal never directly follows `)`.
        before = source[: m.start()].rstrip()
        if before.endswith(")"):
            continue
        end = find_literal_end(source, m.end())
        if end == -1:
            continue
        body = source[m.end():end - 1]
        fields = dict(FIELD_RE.findall(body))
        if len(fields) != 3:
            continue
        triple = (fields["Group"], fields["Version"], fields["Resource"])
        line = source.count("\n", 0, m.start()) + 1
        yield line, triple, set(FIELD_RE.findall(body))


def collect_sites(root: str):
    """Walk the scoped roots; return {triple: [(relpath, line), ...]}."""
    sites = defaultdict(list)
    for top in SCOPED_ROOTS:
        top_path = os.path.join(root, top)
        if not os.path.isdir(top_path):
            continue
        for dirpath, _dirnames, filenames in os.walk(top_path):
            for name in sorted(filenames):
                if not name.endswith(".go") or TEST_FILE_RE.search(name):
                    continue
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, root)
                with open(full, "r", encoding="utf-8") as fh:
                    source = fh.read()
                for line, triple, _fields in extract_triplets(source):
                    sites[triple].append((rel, line))
    return sites


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Fail when a hand-built GroupVersionResource triple "
        "is pasted at more than one non-test site (kubestellar-mcp#1836).",
    )
    parser.add_argument("--root", default=None)
    parser.add_argument("--strict", action="store_true",
                        help="fail on duplicate triples (CI mode)")
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args(argv)

    root = args.root or os.path.normpath(
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    )
    if not os.path.isdir(root):
        print(f"check_gvr_triplets: root not found: {root}", file=sys.stderr)
        return 2

    sites = collect_sites(root)
    duplicates = {
        triple: found for triple, found in sites.items() if len(found) > 1
    }

    if duplicates:
        print(
            "check_gvr_triplets: hand-built GroupVersionResource triples "
            "pasted at more than one non-test site (kubestellar-mcp#1836; "
            "each copy is under jscpd's per-clone floor, so the "
            "duplication gate cannot see them):"
        )
        for (group, version, resource), found in sorted(duplicates.items()):
            where = ", ".join(f"{rel}:{line}" for rel, line in sorted(found))
            print(
                f"  ({group}, {version}, {resource}) built by hand at "
                f"{len(found)} sites: {where}"
            )
            print(
                "    collapse them into one package-level constant (see "
                "pkg/mcp/server/policy/gatekeeper.go's "
                "constraintTemplateGVR/constraintGVR for the shape), or "
                "if the second site is new, reuse the existing constant"
            )
        return 1 if args.strict else 0

    if not args.quiet:
        total = sum(len(found) for found in sites.values())
        print(
            f"check_gvr_triplets: {total} literal GVR(s), "
            f"{len(sites)} distinct triple(s), no duplicates "
            "(ratchet holds)"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
