#!/usr/bin/env python3
"""scripts/check_contributing_count_drift.py

Gate: CONTRIBUTING.md's shell-suite file count must match the suite itself.

Implements the count-drift gate accepted in kubestellar/console#25685
(option A, ruling 2026-12-11) for this repository's instance of the
class (kubestellar-mcp#1754), porting the shape homebrew-tap landed as
scripts/check_contributing_count_drift.py (PR kubestellar/homebrew-tap
#970, the ruling's first adoption).

The class, this instance: CONTRIBUTING.md's "Shell tests" bullet states
the suite size by hand - "auto-discovers scripts/__tests__/*.test.sh
(41 files)" - and every correction is a hand edit that re-arms the same
drift one lands-a-suite-without-touching-the-doc PR away. Here the
sentence landed in c2fb69e (2026-12-18, PR #1734) while the tree held
40 files; PR #1746's integration-race suite made it 41-correct for a
few hours; PR #1751's alert-expr suite made it 42 with no doc touch,
and CI's own run log printed "42 / 42 files passed" for a day while
the doc said 41. The same mechanics produced the ruling's three paid
instances (console #25653, homebrew-tap #952, console #25685's
INVENTORY counts, each caught by hand days or months late).

Source-driven, the same shape the tap gate and this repository's
scripts/check_docs_tool_coverage.py use: the count is recomputed the
way the runner computes it (the exact discovery
`scripts/run_shell_tests.sh` performs - maxdepth-1 `*.test.sh` files
under scripts/__tests__, which is the same total its "N / M files
passed" summary line carries), never from a hand-maintained list, so a
PR that adds or removes a suite without touching CONTRIBUTING.md fails
in its own CI run instead of drifting until the next manual recount.

Both directions fail: a doc that overstates (a suite landed without
the doc) and a doc that understates (a hand correction ahead of the
suite). The rest of the sentence can be reworded freely - the anchor
pins only the integer inside the "(N files)" parenthetical.

Usage:
    scripts/check_contributing_count_drift.py [--root DIR]

Defaults:
    --root    .

Exit codes:
    0 — the documented count matches the suite.
    1 — a mismatch (named on stderr, with both numbers).
    2 — usage error: CONTRIBUTING.md or scripts/__tests__/ missing,
        or the claim line not found (a doc rewrite that moves the
        claim must update CLAIM_RE in the same PR).
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CONTRIBUTING = "CONTRIBUTING.md"
SUITES_DIR = Path("scripts") / "__tests__"

# The claim anchor. CONTRIBUTING.md's "Shell tests" bullet states the
# count inside a longer sentence; the anchor matches the sentence's
# stable prefix (auto-discovers scripts/__tests__/*.test.sh followed by
# a parenthesized "<N> files"), so the surrounding prose can be
# reworded without touching the gate, and a rewrite that drops the
# parenthetical count entirely is a deliberate claim change that must
# update this regex in the same PR (exit 2, not a silent pass).
CLAIM_RE = re.compile(
    r"auto-discovers\s+`?scripts/__tests__/\*\.test\.sh`?\s*"
    r"\(\s*(\d+)\s+files?\s*\)"
)


def _fail_hard(message: str) -> None:  # pragma: no cover - trivial exit
    sys.stderr.write(f"check_contributing_count_drift: {message}\n")
    raise SystemExit(2)


def suite_file_count(root: Path) -> int:
    """Count the suite files run_shell_tests.sh discovers.

    Same derivation the runner performs: ``*.test.sh`` files at depth 1
    under scripts/__tests__ (its find is ``-maxdepth 1 -type f
    -name '*.test.sh'``). The runner has no scaffolding exclusion (no
    shared test_lib.sh lives in this repository's __tests__ dir), so
    every match counts. A non-.test.sh file in the directory counts for
    nothing, exactly as in the runner.
    """
    suites_dir = root / SUITES_DIR
    if not suites_dir.is_dir():
        _fail_hard(f"{SUITES_DIR}/ not found under {root}")
    return sum(
        1
        for path in sorted(suites_dir.iterdir())
        if path.is_file() and path.name.endswith(".test.sh")
    )


def documented_count(contributing_text: str) -> int:
    """Extract the claimed count from CONTRIBUTING.md's text.

    A missing anchor is exit 2 (a rewrite that moves or drops the claim
    must update CLAIM_RE in the same PR, not silently pass the gate).
    """
    match = CLAIM_RE.search(contributing_text)
    if match is None:
        _fail_hard(
            "no 'auto-discovers scripts/__tests__/*.test.sh (N files)' "
            "claim found in CONTRIBUTING.md; if the Shell tests bullet "
            "was rewritten, update CLAIM_RE in "
            "scripts/check_contributing_count_drift.py in the same PR"
        )
    return int(match.group(1))


def mismatches(root: Path) -> str | None:
    """One finding line when the documented count differs from the suite."""
    contributing = root / CONTRIBUTING
    if not contributing.is_file():
        _fail_hard(f"{CONTRIBUTING} not found under {root}")
    doc = documented_count(contributing.read_text(encoding="utf-8"))
    derived = suite_file_count(root)
    if doc != derived:
        return (
            f"  - scripts/__tests__/*.test.sh: CONTRIBUTING.md says "
            f"{doc} files, the suite holds {derived}"
        )
    return None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Fail when CONTRIBUTING.md's shell-suite file count drifts "
            "from the suite itself (console#25685 class, kubestellar-mcp "
            "instance, issue #1754)."
        ),
    )
    parser.add_argument(
        "--root",
        default=str(REPO_ROOT),
        help="repository root to check (default: this checkout's root)",
    )
    args = parser.parse_args(argv if argv is not None else sys.argv[1:])
    finding = mismatches(Path(args.root))
    if finding is not None:
        sys.stderr.write(
            "contributing-count-drift: CONTRIBUTING.md's shell-suite "
            "count differs from the suite:\n" + finding + "\n"
        )
        sys.stderr.write(
            "\n"
            "  Update the count in CONTRIBUTING.md's Shell tests bullet\n"
            "  in the same PR that adds or removes a suite, or correct\n"
            "  it now (scripts/run_shell_tests.sh's summary line prints\n"
            "  the live total on every CI run). The derivation lives in\n"
            "  scripts/check_contributing_count_drift.py.\n"
        )
        return 1
    print(
        "contributing-count-drift: CONTRIBUTING.md's shell-suite count "
        "matches the suite"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
