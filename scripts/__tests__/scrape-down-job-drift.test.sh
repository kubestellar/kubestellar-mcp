#!/bin/bash
# scripts/__tests__/scrape-down-job-drift.test.sh
#
# Drift test pinning MCPServerScrapeTargetDown's `up{job=...}` selector to
# the job_name values of the scrape_configs example in docs/alerts/README.md
# (kubestellar-mcp#1420).
#
# The alert is the only rule in docs/alerts/mcpserver-rules.yaml that can
# page when the server is fully down: every other rule needs live
# mcpserver_* series, which go stale and drop out of instant-vector queries
# once the scrape target is unreachable. A job selector that names a job no
# documented scrape config ever creates makes that rule select zero series
# and never fire, exactly the silent-outage failure #793 was filed to close,
# reintroduced by a job-name mismatch (#848 shipped `up{job="kubestellar-mcp"}`
# in September, #1272's README example shipped kubestellar-ops/kubestellar-deploy
# job names in October, and no gate caught it).
#
# `make alert-lint` only checks YAML syntax, spec.groups presence, and runbook
# anchors; the Go-side cross-checks (TestAlertRulesReferenceRegisteredMetrics,
# TestEveryCounterHasAlertCoverage) only cover mcpserver_* metric names, so the
# `up` selector is invisible to every existing gate. This test closes that
# gap from the shell-test suite build-test.yml already runs
# (scripts/run_shell_tests.sh). It fails when either side drifts, so a future
# edit to the alert selector or the README's example must keep them agreeing.
#
# Cases:
#   1. the README example still declares exactly the pinned set of job_name
#      values (adding a third binary/job to the example widens what the alert
#      must match);
#   2. the alert expr still matches every README job_name value (the
#      never-fires direction);
#   3. the alert expr's job matcher is anchored to kubestellar- and matches
#      both, so it cannot silently widen to unrelated jobs or silently narrow
#      to one binary (the fires-on-everything / fires-on-nothing directions);
#   4. the rule's comment block still names the README as the source of the
#      pinned names, so the next editor reads the coupling before changing
#      either file.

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
RULES="$ROOT/docs/alerts/mcpserver-rules.yaml"
README="$ROOT/docs/alerts/README.md"

if [ ! -f "$RULES" ]; then
  echo "scrape-down-job-drift.test.sh: rules file not found at $RULES" >&2
  exit 2
fi
if [ ! -f "$README" ]; then
  echo "scrape-down-job-drift.test.sh: README not found at $README" >&2
  exit 2
fi

echo ""
echo "scrape-down-job-drift (alert up-selector vs README scrape config)"
echo ""

# The alert expr line. `-A 3` tolerates the label-value indentation without
# matching the rule's comment lines (a comment mentioning the expr would
# otherwise satisfy a plain file-wide grep).
expr_line="$(grep -A 3 'alert: MCPServerScrapeTargetDown' "$RULES" | grep -E 'expr:.*up\{' | head -1)"

if [ -z "$expr_line" ]; then
  echo "scrape-down-job-drift.test.sh: MCPServerScrapeTargetDown has no up{...} expr line" >&2
  exit 2
fi

# Case 1: the README's scrape_configs example still declares exactly the
# pinned job_name set. The example is fenced under the
# "Example scrape config separating the two binaries by `job`" heading; the
# job_name lines are its whole decision surface.
readme_job_names="$(sed -n '/```yaml/,/```/p' "$README" | grep -oE 'job_name:[[:space:]]*[A-Za-z0-9_-]+' | awk '{print $2}' | sort -u)"
expected_job_names="$(printf 'kubestellar-deploy\nkubestellar-ops\n')"

if [ "$readme_job_names" = "$expected_job_names" ]; then
  pass "README scrape_configs example still declares exactly kubestellar-deploy and kubestellar-ops"
else
  fail "README scrape_configs example's job_name set changed" \
    "the alert's up{job=...} selector must match the new set in the same PR (this test pins the coupling)"
fi

# Case 2: every job_name the README declares is matched by the alert's job
# selector. Extract the job matcher from the expr and test each name against
# it with grep -E, which shares the regex family Prometheus uses for label
# matchers (alternation, anchors via the surrounding pattern). An unmatched
# name means a scrape target that can go down without the alert firing.
job_matcher="$(printf '%s' "$expr_line" | sed -E 's/.*job=~"([^"]*)".*/\1/')"
if [ -z "$job_matcher" ]; then
  echo "scrape-down-job-drift.test.sh: could not extract job=~\"...\" matcher from: $expr_line" >&2
  exit 2
fi
unmatched=""
# Word-splitting is the point: one job name per iteration, and the names are
# restricted to [A-Za-z0-9_-] by the extraction regex above, so no glob or
# whitespace hazard exists.
# shellcheck disable=SC2086
for name in $readme_job_names; do
  if ! printf '%s\n' "$name" | grep -qE "^($job_matcher)\$"; then
    unmatched="$unmatched $name"
  fi
done
if [ -z "$unmatched" ]; then
  pass "alert job matcher matches every README job_name (nothing can go down silently)"
else
  fail "README job_name(s) not matched by the alert's selector:$unmatched" \
    "a scrape target the README documents can go down without MCPServerScrapeTargetDown firing; fix the selector or the example together"
fi

# Case 3: the job matcher stays anchored to kubestellar- and keeps both
# branches, so it neither widens to unrelated jobs in a shared Prometheus nor
# narrows to a single binary.
if printf '%s' "$expr_line" | grep -qE 'job=~"kubestellar-\(ops\|deploy\)"'; then
  pass "job matcher stays the anchored two-branch regex kubestellar-(ops|deploy)"
else
  fail "job matcher is no longer the anchored two-branch regex" \
    "either it now matches unrelated jobs (widened) or covers only one binary (narrowed); if the change is intentional, update this pin and the README example in the same PR"
fi

# Case 4: the rule's comment block still names the README example as the
# source of the pinned job names and this test as the drift gate, so a reader
# editing either file finds the coupling before breaking it.
comment_ok=1
grep -A 30 '# Scrape-target-down detector' "$RULES" | head -20 | grep -q 'scrape_configs example in docs/alerts/README.md' || comment_ok=0
grep -A 30 '# Scrape-target-down detector' "$RULES" | head -20 | grep -q 'scrape-down-job-drift.test.sh' || comment_ok=0
if [ "$comment_ok" -eq 1 ]; then
  pass "rule comment still cites the README example and this drift test"
else
  fail "rule comment no longer cites the README example or the drift test" \
    "the citation is what tells the next editor the selector and the README job_name list are pinned together"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
