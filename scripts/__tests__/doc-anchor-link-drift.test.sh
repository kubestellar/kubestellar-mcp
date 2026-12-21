#!/bin/bash
# scripts/__tests__/doc-anchor-link-drift.test.sh
#
# Drift test pinning every relative `](path.md#anchor)` link in the
# repository's runbooks and docs to the heading GitHub actually renders
# (the doc-link counterpart of check-runbook-anchors.py, which pins only
# the refs embedded in docs/alerts/*.yaml annotations).
#
# The founding instance (filed with this suite): the AI-provider triage
# step in runbooks/mcp-server-operations/container-health-metrics-and-
# telemetry.md linked `[SLO 5 exclusions](../../docs/slo.md#slo-5-ai-
# provider-query-availability)` while the heading `SLO 5 — AI Provider
# Query Availability` renders on GitHub as
# `#slo-5--ai-provider-query-availability`. GitHub's slugifier drops the
# em-dash and converts each of the two surrounding spaces to its own
# hyphen without collapsing the run, so the single-hyphen link 404s to
# the top of the page. No gate could catch it:
#   - check-runbook-anchors.py reads only docs/alerts/*.yaml annotations
#     (runbook-internal links are outside its domain), and its slugifier
#     collapsed hyphen runs, so even an alert-side link of this class
#     would have passed it;
#   - the doc-drift suites pin prose claims (metric inventories, alert
#     rows, liveness wirings), never link targets.
# A responder who clicked the link during an MCPServerHighAIQueryErrorRate
# firing landed at the page top with no error and no signal - the exact
# silent dead deep-link class the alert-anchor gate was built to close.
#
# Cases:
#   1. every relative .md#anchor link in runbooks/ and docs/ resolves to
#     a heading GitHub renders (GitHub-faithful slug: punctuation dropped,
#     EACH whitespace character to its own hyphen, no run collapsing) -
#     fails red on the founding instance;
#   2. the walk found a non-trivial link set (guards the extraction
#     against a docs restructure silently turning this suite into a
#     permanent pass);
#   3. the SLO 5 link in the AI-provider triage section carries the
#     double-hyphen anchor (the founding instance, pinned in place so a
#     future "cleanup" back to the collapsed form cannot ship green);
#   4. the em-dash headings keep existing in docs/slo.md (the SLO N —
#     heading set the double-hyphen anchors are generated from - if the
#     headings are ever rewritten, the links above must be rewritten in
#     the same PR, and this arm names that coupling).
#
# Pure filesystem reads: no network, no GitHub API calls, no Go
# toolchain. Auto-discovered by scripts/run_shell_tests.sh (build-test.yml
# runs it on every PR and the daily schedule); no workflow edit.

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

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

for d in runbooks docs; do
  if [ ! -d "$ROOT/$d" ]; then
    echo "doc-anchor-link-drift.test.sh: directory not found: $ROOT/$d" >&2
    exit 2
  fi
done

echo ""
echo "doc-anchor-link-drift (relative md anchor links vs GitHub-rendered headings)"
echo ""

# Case 1 (with case 2's structural guard riding the same walk's summary):
# walk every .md file under runbooks/ and docs/, strip fenced code blocks,
# extract every relative `](path.md#anchor)` link, resolve the target
# file's ATX headings, and require the anchor to equal a GitHub-faithful
# slug of one of them. Links to files that do not exist fail the same arm
# (a renamed doc with stale links is the louder form of the class).
# PyYAML is not needed; markdown link extraction is regex over
# fence-stripped text, the same reduction check-runbook-anchors.py
# performs on yaml strings.
walk_out=""
walk_rc=0
walk_out="$(python3 - "$ROOT" <<'PY'
import os
import re
import sys

root = sys.argv[1]

# GitHub's heading slugifier, the no-collapse form
# scripts/check-runbook-anchors.py now carries (verified against the blob
# page's user-content-* ids): lower-case, drop punctuation, EACH
# whitespace character to its own hyphen, never collapse a run. The
# founding instance turned on exactly this rule: "SLO 5 — AI ..." has an
# em-dash between two spaces, so GitHub renders slo-5--ai-...
def slugify(text):
    text = text.strip().lower()
    text = re.sub(r"[^\w\s-]", "", text, flags=re.UNICODE)
    return re.sub(r"\s", "-", text).strip("-")

def headings_of(path):
    out = set()
    in_fence = False
    with open(path, "r", encoding="utf-8") as fh:
        for line in fh:
            stripped = line.rstrip("\n")
            if stripped.lstrip().startswith("```"):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            m = re.match(r"^(#{1,6})\s+(.+?)\s*#*\s*$", stripped)
            if m:
                out.add(slugify(m.group(2)))
    return out

# The link regex mirrors the repo's REF_RE shape (anchor chars only), but
# matches markdown link syntax and accepts relative paths with ../ hops.
link_re = re.compile(r"\]\(([^)#\s]+\.md)#([A-Za-z0-9_-]+)\)")

fence_re = re.compile(r"```.*?```", re.S)

links_seen = 0
failures = 0
for base in ("runbooks", "docs"):
    for dirpath, _dirnames, filenames in os.walk(os.path.join(root, base)):
        for fname in filenames:
            if not fname.endswith(".md"):
                continue
            src = os.path.join(dirpath, fname)
            with open(src, "r", encoding="utf-8") as fh:
                text = fh.read()
            text = fence_re.sub("", text)
            for m in link_re.finditer(text):
                rel, anchor = m.group(1), m.group(2)
                if rel.startswith(("http://", "https://")):
                    continue
                links_seen += 1
                target = os.path.normpath(os.path.join(os.path.dirname(src), rel))
                if not os.path.isfile(target):
                    print(f"MISSING FILE: {os.path.relpath(src, root)} -> {rel}#{anchor}")
                    failures += 1
                    continue
                if anchor not in headings_of(target):
                    print(f"MISSING ANCHOR: {os.path.relpath(src, root)} -> {rel}#{anchor}")
                    failures += 1

if links_seen == 0:
    print("NO LINKS FOUND: the extraction is likely broken")
    failures += 1

print(f"SUMMARY: links={links_seen} failures={failures}")
sys.exit(0 if failures == 0 else 1)
PY
)" || walk_rc=$?

case_line_count="$(printf '%s\n' "$walk_out" | { grep -c 'MISSING FILE:\|MISSING ANCHOR:\|NO LINKS FOUND:' || true; })"
if [ "$walk_rc" -eq 0 ] && [ "$case_line_count" -eq 0 ]; then
  pass "every relative .md#anchor link in runbooks/ and docs/ resolves to a rendered heading"
elif [ "$walk_rc" -eq 0 ]; then
  fail "the walk reported failures but exited 0" \
    "the python walk's exit code and failure output disagree; fix the walk in the same PR"
else
  printf '%s\n' "$walk_out" | grep 'MISSING FILE:\|MISSING ANCHOR:\|NO LINKS FOUND:' | sed 's/^/    /'
  fail "relative .md#anchor links that GitHub does not resolve" \
    "each named link lands at the top of its target page instead of the heading; use the anchor GitHub renders (an em-dash heading like 'SLO 5 — X' renders as '#slo-5--x', one hyphen per surrounding space, no collapse)"
fi

# Case 2's structural half rides the walk's SUMMARY line.
summary_line="$(printf '%s\n' "$walk_out" | grep '^SUMMARY:')"
if [ -n "$summary_line" ]; then
  pass "extraction found the link set and walked it ($summary_line)"
else
  fail "the walk produced no summary line" \
    "the python walk is likely broken; fix it in the same PR (a silent pass here is the permanent-pass failure mode the header warns about)"
fi

# Case 3: the founding instance, pinned in place. The AI-provider triage
# section's SLO 5 exclusions link must carry the double-hyphen anchor the
# heading renders with; a "cleanup" back to the collapsed form (which
# every collapsed slugifier admits) ships a dead link with no other gate
# reddening.
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
if [ ! -f "$RUNBOOK" ]; then
  echo "doc-anchor-link-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if grep -q 'docs/slo\.md#slo-5--ai-provider-query-availability' "$RUNBOOK" \
  && ! grep -q 'docs/slo\.md#slo-5-ai-provider-query-availability' "$RUNBOOK"; then
  pass "the SLO 5 exclusions link carries the double-hyphen anchor GitHub renders"
else
  fail "the SLO 5 exclusions link does not carry the rendered anchor" \
    "the heading 'SLO 5 — AI Provider Query Availability' renders as #slo-5--ai-provider-query-availability (em-dash dropped, one hyphen per space); the single-hyphen form 404s to the page top"
fi

# Case 4: the em-dash heading set the double-hyphen anchors are generated
# from. If docs/slo.md's SLO N headings are ever rewritten (em-dashes
# removed), every #slo-N-- anchor in the tree goes dead in the same edit;
# this arm names the coupling so the rewriter carries the links.
SLO_MD="$ROOT/docs/slo.md"
if [ ! -f "$SLO_MD" ]; then
  echo "doc-anchor-link-drift.test.sh: docs/slo.md not found at $SLO_MD" >&2
  exit 2
fi
emdash_heading_count="$(grep -cE '^#{1,6} SLO [0-9] — ' "$SLO_MD" || true)"
if [ -z "$emdash_heading_count" ]; then emdash_heading_count=0; fi
if [ "$emdash_heading_count" -ge 5 ]; then
  pass "docs/slo.md keeps its em-dash SLO headings (the set the double-hyphen anchors are generated from; $emdash_heading_count found)"
else
  fail "docs/slo.md's em-dash SLO heading set shrank ($emdash_heading_count found, expected >= 5)" \
    "the #slo-N--... anchors elsewhere in the tree are generated from these headings; if the headings were deliberately rewritten, update every link to them in the same PR and this pin"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
