#!/bin/bash
# scripts/__tests__/gitops-clone-sweep-doc-drift.test.sh
#
# Drift test pinning the container-health runbook's orphaned-clone sweep
# step to the GitOps manifest reader's actual temp-directory contract
# (kubestellar-mcp runbook-vs-code class).
#
# The two facts the runbook's "Diagnosing Silent Failures" sweep step
# teaches are both load-bearing and both live in code this repository can
# change without touching the runbook:
#
#   1. the sweep handle. ManifestReader.ReadFromGit creates its clone
#      directory with os.MkdirTemp("", "kubestellar-deploy-*")
#      (pkg/gitops/manifest.go), so "find the temp root for
#      -name 'kubestellar-deploy-*'" is the recovery command. If the
#      prefix ever changes, the runbook's find commands stop matching
#      anything and read as "no orphans" - the silent false clean, the
#      same polarity the stuck-queued residue mode exists to avoid.
#   2. the ownership rule. Every call site removes its own clone via
#      `defer reader.Cleanup()` (pkg/deploy/mcp/gitops/gitops.go's two
#      handlers and pkg/mcp/server/drift/drift.go's detect_drift), and
#      Cleanup() logs through klog when a removal fails - that is what
#      makes "check the logs before sweeping while the process is live"
#      true advice. A call site that loses its defer, or a Cleanup()
#      that stops logging, changes the step's semantics (an orphan
#      accumulates while the process runs, which the step routes to the
#      wiring-regression branch).
#
# The step exists because the kill classes that skip a deferred cleanup -
# SIGKILL, OOM kill, a container stop past its grace period, a host crash
# - leave the clone behind with nothing to reclaim it: the server is
# otherwise stateless, but each killed gitops/detect_drift call leaves a
# full shallow git clone on disk (manifests that may contain Secrets),
# one per killed call, unbounded on a long-lived host. Prior to this
# suite no gate read the temp-directory contract at all: the drift suites
# pin runbook anchors, alert scopes and metric inventories, and the
# gitops package's own tests pin Cleanup()'s happy path (the removal and
# its idempotence) from the code side only - nothing tied the runbook's
# recovery command to the prefix that makes it work.
#
# Cases:
#   1. the runbook's Diagnosing Silent Failures section carries the sweep
#      step: the kubestellar-deploy-* find handle plus the removal form;
#   2. the step names the kill classes that orphan a clone (SIGKILL and
#      OOM at minimum), so a responder knows when to run it;
#   3. the step routes a leak-while-running to the Cleanup-wiring branch
#      (the klog failure line), not to the sweep;
#   4. manifest.go still mints the clone directory with the
#      kubestellar-deploy-* prefix the find handle names (the
#      both-directions pin: a prefix change must carry the runbook);
#   5. every production call site that constructs a ManifestReader for a
#      git clone still removes its clone through Cleanup (the defer
#      shape) - a handler that drops it turns every call into an orphan
#      and re-scopes this step;
#   6. Cleanup still surfaces a failed removal through klog (the log
#      line the step's wiring-regression branch tells a responder to
#      read);
#   7. red-first self-check: the handle pin fires on a mutated runbook
#      copy whose find commands name a wrong prefix, and the prefix pin
#      fires on a mutated manifest.go whose MkdirTemp prefix differs. A
#      pin that cannot fail is a vacuous pass (the #1562 lesson).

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
RUNBOOK="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
MANIFEST_GO="$ROOT/pkg/gitops/manifest.go"
GITOPS_GO="$ROOT/pkg/deploy/mcp/gitops/gitops.go"
DRIFT_GO="$ROOT/pkg/mcp/server/drift/drift.go"

for f in "$RUNBOOK" "$MANIFEST_GO" "$GITOPS_GO" "$DRIFT_GO"; do
  if [ ! -f "$f" ]; then
    echo "gitops-clone-sweep-doc-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "gitops-clone-sweep-doc-drift (the orphaned-clone sweep step vs the manifest reader's temp-dir contract)"
echo ""

# The Diagnosing Silent Failures section only: from its heading to the
# next level-2 heading (the sweep step lives inside it, not in the
# metrics inventory or another section).
section="$(awk '/^## Diagnosing Silent Failures/{f=1; next} /^## /{f=0} f' "$RUNBOOK")"

if [ -z "$section" ]; then
  echo "gitops-clone-sweep-doc-drift.test.sh: Diagnosing Silent Failures section not found in $RUNBOOK" >&2
  exit 2
fi

# Case 1: the sweep step is present with the find handle and the removal
# form. The find command's -name argument is the handle; the removal is
# the -exec rm -rf arm, so the step teaches both halves (inspect, then
# remove) rather than only one.
step_ok=1
grep -qF -- "-name 'kubestellar-deploy-*'" <<< "$section" || step_ok=0
grep -qF -- '-exec rm -rf {} +' <<< "$section" || step_ok=0
if [ "$step_ok" -eq 1 ]; then
  pass "the silent-failures section carries the sweep step's find handle and removal form"
else
  fail "the orphaned-clone sweep step is missing or incomplete" \
    "the step's find handle (-name 'kubestellar-deploy-*') and removal (-exec rm -rf) must both stay; without them a killed gitops call's clone accumulates with no documented recovery"
fi

# Case 2: the step names the kill classes that skip the deferred cleanup.
# SIGKILL and OOM are the two the Dockerfile's HEALTHCHECK note and this
# step both care about; a step that only says "after a crash" does not
# tell a responder which exits orphan clones and which do not.
classes_ok=1
grep -qE 'SIGKILL' <<< "$section" || classes_ok=0
grep -qE 'OOM' <<< "$section" || classes_ok=0
if [ "$classes_ok" -eq 1 ]; then
  pass "the sweep step names the SIGKILL and OOM kill classes that orphan a clone"
else
  fail "the sweep step lost the kill-class enumeration" \
    "the graceful paths (SIGTERM, docker stop's grace window) run the deferred Cleanup; only the unkillable classes orphan the clone - name them or the step mis-scopes itself"
fi

# Case 3: the step routes a leak while the process is live to the
# wiring-regression branch, not to the sweep - the klog line Cleanup()
# emits when a removal fails is the discriminator it names.
if grep -q 'gitops manifest reader cleanup failed' <<< "$section"; then
  pass "the sweep step routes a live leak to the Cleanup-wiring branch (the klog line)"
else
  fail "the sweep step no longer discriminates a live leak from a kill orphan" \
    "directories accumulating while the process runs is a Cleanup-wiring regression, not the kill class; the klog failure line is the discriminator a responder reads"
fi

# Case 4: manifest.go still mints the clone directory with the prefix
# the find handle names. The both-directions pin: a prefix change must
# carry the runbook's find commands in the same PR, or the sweep reads
# as a silent no-orphans clean.
if grep -qF 'os.MkdirTemp("", "kubestellar-deploy-*")' "$MANIFEST_GO"; then
  pass "manifest.go still mints the clone directory as kubestellar-deploy-* (the find handle's prefix)"
else
  fail "the clone directory prefix changed" \
    "the runbook's find commands name kubestellar-deploy-*; if the MkdirTemp prefix changed deliberately, update the sweep step's find commands in the same PR"
fi

# Case 5: every production call site that clones still removes its clone
# through the deferred Cleanup. The three sites are pkg/deploy/mcp/gitops'
# two handlers (detect_drift and sync_manifests share the file) and the
# ops detect_drift handler; each must hold `defer reader.Cleanup()` so a
# returned call never orphans its clone by itself.
cleanup_sites=0
for f in "$GITOPS_GO" "$DRIFT_GO"; do
  n="$(grep -c 'defer reader.Cleanup()' "$f")"
  cleanup_sites=$((cleanup_sites + n))
done
if [ "$cleanup_sites" -ge 3 ]; then
  pass "every git-clone call site still removes its clone through defer reader.Cleanup() ($cleanup_sites sites)"
else
  fail "a git-clone call site lost its deferred Cleanup ($cleanup_sites of 3 sites hold it)" \
    "a handler that constructs a ManifestReader without defer reader.Cleanup() orphans its clone on every successful call, which re-scopes the sweep step from the kill class to the default path"
fi

# Case 6: Cleanup still surfaces a failed removal through klog - the
# log line case 3's branch tells a responder to read. If the ErrorS
# call is dropped, "check the logs" is dead advice and the wiring
# regression becomes invisible again (the #1204 class). The context
# read pipes grep -A3 into grep -q, which under pipefail is the
# SC2337/SIGPIPE race class the #1382/#1431 sweep established the
# here-string shape for: read the context through a command
# substitution into a here-string instead.
if grep -q 'klog.ErrorS' <<< "$(grep -A3 'func (r \*ManifestReader) Cleanup()' "$MANIFEST_GO")"; then
  pass "Cleanup() still logs a failed removal through klog.ErrorS"
else
  fail "Cleanup() no longer logs a failed removal" \
    "a silent removal failure is the #1204 class again; the sweep step's live-leak branch reads that log line, so the two must change together"
fi

# Case 7: red-first self-check. Both directions must be able to fail:
# (a) a runbook whose find commands name a wrong prefix trips case 1;
# (b) a manifest.go whose MkdirTemp prefix differs trips case 4.
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
# 7a: swap the prefix in a copy of the section and re-run case 1's read.
sed "s/kubestellar-deploy-\*/kubestellar-clone-\*/g" "$RUNBOOK" > "$SCRATCH/runbook-wrong-prefix.md"
mutated_section="$(awk '/^## Diagnosing Silent Failures/{f=1; next} /^## /{f=0} f' "$SCRATCH/runbook-wrong-prefix.md")"
if grep -qF -- "-name 'kubestellar-deploy-*'" <<< "$mutated_section"; then
  fail "the case-1 pin is vacuous on a wrong-prefix runbook" \
    "the find-handle pin still matches after the prefix is swapped; fix the pin in the same PR"
else
  pass "a wrong-prefix runbook copy trips the case-1 pin (red-first verified)"
fi
# 7b: swap the prefix in a copy of manifest.go and re-run case 4's read.
sed 's/os.MkdirTemp("", "kubestellar-deploy-\*")/os.MkdirTemp("", "kubestellar-clone-*")/' "$MANIFEST_GO" > "$SCRATCH/manifest-wrong-prefix.go"
if grep -qF 'os.MkdirTemp("", "kubestellar-deploy-*")' "$SCRATCH/manifest-wrong-prefix.go"; then
  fail "the case-4 pin is vacuous on a wrong-prefix manifest.go" \
    "the prefix pin still matches after the MkdirTemp prefix is swapped; fix the pin in the same PR"
else
  pass "a wrong-prefix manifest.go copy trips the case-4 pin (red-first verified)"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
