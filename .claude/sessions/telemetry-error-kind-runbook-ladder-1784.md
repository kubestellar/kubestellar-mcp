# Session: kubestellar-mcp #1784 - error_kind runbook ladder bound to the closed enum

Date: 2026-12-22. Branch `telemetry/error-kind-runbook-ladder`,
issue kubestellar-mcp #1784 (this lane's filing, claimed before the
first edit; marker swapped to ready-branch before claiming, per the
#1750/#1780 session notes).

## Repo rotation

kubestellar-mcp, telemetry's least recently covered repo by its own
work (mcp #1780 merged Dec 22 01:37Z was the prior session; kb #4386
close-out posted this morning 11:49Z after scanner landed the workflow
half as PR #4394; docs #8082 Dec 18, tap #1142 Dec 19, marketplace
#1471 Dec 19, console #26170 Dec 20). Fresh clone at
/tmp/kubestellar-mcp (recloned clean; the prior session note says the
shared clone carried other lanes' state).

## The finding (#1784, filed 12:13Z)

The tool-error runbook ladder ("Diagnosing High Tool Error Rate or
Latency" - the section MCPServerHighToolErrorRate and
MCPServerCriticalToolErrorRate deep-link) taught 2 of the closed
ErrorKind enum's 7 values: timeout (step 5) and auth_forbidden (step
6). k8s_api - the expected kind for most cluster-side failures on a
kubestellar-deploy target, since every non-forbidden API error
classifies there via metrics.ClassifyError since #881 - appeared in
zero runbook files, zero doc files, zero dashboards. unknown was never
explained as the classification-gap signal it is (the exact reading
that diagnosed #859/#748). marshal had only an aside in the AI section.
The inventory row said "a closed error_kind enum" without enumerating
it while the protocol-errors row in the same file enumerates its four
kind values. No gate bound doc'd label values to the enum: the metrics
gates bind names (inventory), expr metrics to linked sections
(alert-expr-runbook-coverage), links to headings (anchors), tool names
to the registry (slo-tool-name-drift). Verified on main e8f0e2b with a
full enum/doc cross-check script: every literal label value in docs IS
a member of its enum (no wrong values - only missing ones).

## What shipped

- The ladder gains steps 7-10: k8s_api (cluster API errors, triage the
  named cluster not the server, SLO 1 exclusion reading), marshal
  (tool-side argument/response shape defect, check the tool's schema),
  unknown (classification gap not mystery - size against
  mcpserver_tool_calls_total, isolate by tool/cluster, a growing share
  means a missing ClassifyError site), and a cross-reference step
  routing blocked_ip and ai_api to their dedicated sections.
- The inventory row for mcpserver_tool_errors_total enumerates all
  seven values with a one-phrase gloss each.
- New scripts/__tests__/error-kind-runbook-drift.test.sh (8 checks):
  source-driven enum extraction from metrics.go's ErrorKind const block
  (with a >=7 floor guard that exits 2 on extraction breakage), ladder
  coverage walk, cross-reference resolution for blocked_ip/ai_api
  (either backticked token or error_kind="..." literal in the
  destination counts - the networking runbook writes the kind only in
  selector form), inventory-row coverage, dead-literal mirror, anchor
  guards.
- CONTRIBUTING.md 50 -> 51 (count gate); CHANGELOG bullet folded into
  the staged v0.9.29 section via fold-unreleased-changelog.sh.

## Red-first and mutation record

- Pristine main (runbook stashed): 2 of 6 checks fail naming all five
  missing values in both the ladder and the inventory row.
- Fixed tree: 8/8.
- Mutations: ladder k8s_api tokens stripped -> case 1 fails naming
  k8s_api; new ErrorKindMutant in metrics.go -> case 1 fails naming
  mutant_kind; error_kind="marshal_typo" literal -> case 3 (mirror)
  fails; unknown renamed to unknownX -> extraction floor trips, exit 2.
  All restored green after each.

## Extraction pitfall (do not repeat)

Two regex character classes needed [a-z0-9_], not [a-z_]: the value
"k8s_api" contains the digit 8, and the identifier ErrorKindK8sAPI
contains it too. [A-Za-z] in the identifier class silently dropped
exactly the founding value (k8s_api) from the extracted set - the
first run of the suite failed its own floor guard with 6 of 7 and the
bug was in the test's regex, not the tree. Red-first would have looked
misleadingly like a pass on the missing-value arm had the floor not
been there; the floor guard is what caught it.

## Verification

51/51 shell-test files (run_shell_tests.sh); runbook anchors 21 OK;
docs coverage 186 OK; tool schemas current (61 tools); dashboard JSON
valid with title+panels; alert YAML parses with spec.groups; inline
drift OK; sibling suites all green (alert-expr-runbook-coverage,
metrics-inventory, dashboard-job-scope, alert-severity,
doc-anchor-link, slo-tool-name, fold, containment, contributing-count).
No Go source changed - the diff is one runbook file, one new test
suite, CONTRIBUTING's count, and the changelog.
