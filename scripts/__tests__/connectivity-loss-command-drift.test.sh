#!/bin/bash
# scripts/__tests__/connectivity-loss-command-drift.test.sh
#
# Drift test pinning the Multi-Cluster Connectivity Loss section's
# per-cluster diagnosis command to the flag set the `clusters health`
# command actually reads (kubestellar-mcp runbook-vs-code class).
#
# The runbook's Diagnosis block told a responder to check one cluster with
#   kubestellar-ops clusters health --context <context-name>
# while pkg/cmd/clusters/health.go parses that flag (cli-runtime registers
# --context as a persistent flag through genericclioptions.ConfigFlags) but
# never reads it: run() consults only --all-clusters, the positional
# cluster name, and the current context. A responder following the runbook
# during a connectivity incident would get the CURRENT context's health
# reported under the named cluster's line of investigation - a silent
# misdiagnosis in the exact window the section exists for. The command's
# own Long examples and pkg/cmd/upgrade/watch.go (which does read
# configFlags.Context, through cluster.NewClientConfig's context override)
# are the in-tree counter-examples that show the flag set is not uniform.
#
# No existing gate covers this class: check_docs_tool_coverage.py pins the
# `kubestellar-ops clusters health` invocation FORM (from the Use: literal)
# but no flag it carries; make alert-lint and check-runbook-anchors.py
# check anchors only. This suite closes that gap from the shell-test battery
# build-test.yml already runs (scripts/run_shell_tests.sh).
#
# Cases:
#   1. the runbook's Diagnosis block carries the positional-argument form
#      and not the `--context` form (the misdiagnosis direction);
#   2. health.go still reads no Context override (if a future change makes
#      run() honor configFlags.Context, this arm reddens so the runbook can
#      reintroduce the flag form in the same PR);
#   3. the runbook block still names the positional semantics (cluster name
#      == kubeconfig context name), so the corrected form cannot silently
#      lose its explanation;
#   4. health.go keeps a `--all-clusters` flag registration (the other
#      diagnosis line's flag, so the two lines cannot drift apart);
#   5. the watch-upgrade command (the in-tree flag reader this suite cites)
#      still reads configFlags.Context, so the citation stays true.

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/README.md"
HEALTH_GO="$ROOT/pkg/cmd/clusters/health.go"
WATCH_GO="$ROOT/pkg/cmd/upgrade/watch.go"

if [ ! -f "$RUNBOOK" ]; then
  echo "connectivity-loss-command-drift.test.sh: runbook not found at $RUNBOOK" >&2
  exit 2
fi
if [ ! -f "$HEALTH_GO" ]; then
  echo "connectivity-loss-command-drift.test.sh: health command not found at $HEALTH_GO" >&2
  exit 2
fi
if [ ! -f "$WATCH_GO" ]; then
  echo "connectivity-loss-command-drift.test.sh: watch command not found at $WATCH_GO" >&2
  exit 2
fi

echo ""
echo "connectivity-loss-command-drift (runbook per-cluster diagnosis vs the health command's flag readers)"
echo ""

# The Multi-Cluster Connectivity Loss Diagnosis block only: the section
# starts at its heading and ends at the next same-or-higher heading.
section="$(sed -n '/^## Multi-Cluster Connectivity Loss$/,/^## /{/^## Multi-Cluster Connectivity Loss$/!{/^## /q};p}' "$RUNBOOK")"

if [ -z "$section" ]; then
  echo "connectivity-loss-command-drift.test.sh: Multi-Cluster Connectivity Loss section not found in $RUNBOOK" >&2
  exit 2
fi

# Case 1: the block carries the positional form and not the --context form.
if grep -Fq 'kubestellar-ops clusters health <cluster-name>' <<< "$section" \
  && ! grep -Fq 'clusters health --context' <<< "$section"; then
  pass "the diagnosis block names one cluster through the positional argument, not --context"
else
  fail "the diagnosis block's per-cluster line is not the positional form" \
    "health.go's run() never reads configFlags.Context, so a --context form reports the CURRENT context's health under the named cluster's investigation; use the positional cluster name (this suite pins the coupling)"
fi

# Case 2: health.go still reads no Context override. The command holds the
# ConfigFlags struct (for --kubeconfig) but must not dereference .Context;
# if it starts to, the runbook can reintroduce the flag form in the same PR.
if grep -q 'configFlags.Context' "$HEALTH_GO"; then
  fail "health.go now reads configFlags.Context" \
    "the command honors the context override; reintroduce the --context form in the runbook and retire this pin in the same PR"
else
  pass "health.go still reads no Context override (the runbook's positional form is the honored one)"
fi

# Case 3: the corrected line still explains the positional semantics, so a
# reader knows what string to pass (the cluster name is the kubeconfig
# context name - what `clusters list` prints).
if grep -Fq 'the kubeconfig context name' <<< "$section"; then
  pass "the diagnosis block still names the positional argument's semantics"
else
  fail "the diagnosis block lost the positional-argument explanation" \
    "a responder needs to know the argument is the context name 'clusters list' prints, not an arbitrary label"
fi

# Case 4: the --all-clusters flag registration is still the other line's
# shape (the block's two lines cannot drift apart from the command).
if grep -q 'BoolVar(&o.allClusters, "all-clusters"' "$HEALTH_GO"; then
  pass "health.go still registers --all-clusters (the block's other line)"
else
  fail "health.go no longer registers --all-clusters the way this block teaches" \
    "the diagnosis block's --all-clusters line and the command's flag set drifted; update both in the same PR"
fi

# Case 5: the in-tree counter-example this suite's contract cites (the
# command that DOES read configFlags.Context) still does, so the runbook's
# explanation of why health differs stays truthful.
if grep -q 'contextName = \*configFlags.Context' "$WATCH_GO"; then
  pass "watch-upgrade still reads configFlags.Context (the cited in-tree reader)"
else
  fail "watch-upgrade no longer reads configFlags.Context" \
    "the flag-reader contrast this suite's contract names changed; re-derive the runbook wording from the current flag readers"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
