#!/bin/bash
# scripts/check-go-format-ratchet.sh
#
# New-file-only gofmt ratchet (issue #1667, port of the accepted
# kubestellar/console#25922 ruling landed there as PR #25925):
# `gofmt -l pkg cmd internal` lists 12 of this repository's Go files
# as unformatted while the lint job passes green on main - the repo
# has no .golangci.yml, so golangci-lint's default gofmt linter
# reports only changed-line issues in the action's diff-only mode,
# and a blank-line-class violation (the most common gofmt fix)
# merges green. Nothing a PR can do adds a formatting failure, so
# the drift only grows (#424/#425 already had the class's incident
# once: quality-agent test files with broken tab indentation blocked
# the lint job on main, fixed by hand, no gate added).
#
# This check fails only on files the PR itself touched: a changed
# *.go file under pkg/, cmd/ or internal/ that gofmt would rewrite is
# an ::error annotation and a failed check, while the 12-file
# pre-existing backlog stays invisible to the gate (the
# ratchet-only-tightens rule the coverage and lint ratchets already
# carry). The backlog burns down opportunistically - one gofmt -w
# sweep per package in its own PR - and once it reaches zero this
# script still holds the line.
#
# Why changed-files-only rather than a whole-tree gofmt -l: the whole
# tree is red today (12 files), so a whole-tree gate would fail every
# PR until a single sweeping reformat lands, and that reformat's diff
# noise lands in whoever's PR rebases across it.
#
# Usage (from the build job, where the PR's base sha is available):
#   scripts/check-go-format-ratchet.sh <base-sha> <head-sha>
#
# Both arguments are required. Local by-hand form (any two commits):
#   scripts/check-go-format-ratchet.sh origin/main HEAD
#
# Requirements: bash 4+, git, gofmt on PATH (or GOFMT_BIN). Exit 0 on
# a clean window (no changed unformatted files), 1 when any changed
# file is unformatted, 2 on usage errors.

set -uo pipefail

GOFMT_BIN="${GOFMT_BIN:-gofmt}"

if [ "$#" -ne 2 ]; then
  echo "Usage: $0 <base-sha> <head-sha>" >&2
  echo "  base-sha: the merge base (github.event.pull_request.base.sha)" >&2
  echo "  head-sha: the PR head (GITHUB_SHA)" >&2
  exit 2
fi

BASE_SHA="$1"
HEAD_SHA="$2"

# A missing base sha (shallow checkout) must fail loudly, never read
# as a clean window - a dead query can never pass, the same polarity
# every ratchet in this repository carries.
if ! git cat-file -e "$BASE_SHA" 2>/dev/null; then
  echo "check-go-format-ratchet.sh: base sha $BASE_SHA not present in this clone (shallow checkout?); the ratchet cannot read the merge base" >&2
  exit 2
fi

# The ratchet's scope: the trees the repo's Go code lives in (the
# same roots .github/go-package-coverage-ratchet.txt scans). Files
# outside pkg/, cmd/ and internal/ (test/integration/ is
# build-tag-gated, scripts/ is tooling) are not part of the Go module
# surface the backlog was measured over.
SCOPE_RE='^(pkg|cmd|internal)/.*\.go$'

# The changed-file list: files that exist at HEAD (deleted files are
# skipped by the -f test below) and match the scope.
CHANGED="$(git diff --name-only "$BASE_SHA" "$HEAD_SHA" -- 2>/dev/null | grep -E "$SCOPE_RE" || true)"

FAILED=0
COUNT=0
for f in $CHANGED; do
  [ -f "$f" ] || continue
  COUNT=$((COUNT + 1))
  UNFORMATTED="$("$GOFMT_BIN" -l "$f")"
  if [ -n "$UNFORMATTED" ]; then
    FAILED=$((FAILED + 1))
    echo "::error file=$f::not gofmt-formatted (run: gofmt -w $f)"
  fi
done

echo "Go format ratchet: $COUNT changed Go file(s) in scope, $FAILED unformatted"
if [ "$FAILED" -gt 0 ]; then
  echo ""
  echo "The files above were changed by this PR and are not gofmt-formatted."
  echo "Run 'gofmt -w <file>' on each and push. Pre-existing unformatted"
  echo "files outside this PR's diff are the tracked backlog (issue #1667)"
  echo "and do not fail this check."
  exit 1
fi
exit 0
