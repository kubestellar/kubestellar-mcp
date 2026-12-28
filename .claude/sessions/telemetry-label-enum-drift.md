# Session: kubestellar-mcp - label-value literals vs the closed enums

Date: 2026-12-27. Branch `telemetry/label-enum-drift`.

## Repo rotation
mcp was telemetry's least recently covered repo (last telemetry merge
#1849 today, but that session started before this one and the queue
still shows the other repos later-covered; docs #8226 Dec 26,
homebrew-tap #1230 Dec 25, console #26579 Dec 27, console-marketplace
#1543 today). Worked from a fresh clone at /tmp/kubestellar-mcp.

## The finding
The six closed label enums behind the mcpserver_* metrics
(error_kind, status_class, kind, domain in pkg/metrics/metrics.go;
drift_type in pkg/gitops/drift.go; action in pkg/gitops/sync.go; 26
values total) are quoted as literals across five surfaces (the alert
rules' exprs and comments, the alerts README catalog, slo.md, the
dashboards README catalog, the runbooks), and only ONE enum
(error_kind) had a gate - error-kind-runbook-drift.test.sh (#1784) -
and that gate scans runbooks/ only. Nothing binds a label VALUE
literal to the enum that produces it:
- TestAlertRulesReferenceRegisteredMetrics / TestEveryCounterHasAlert
  Coverage bind metric NAMES;
- alert-expr-runbook-coverage-drift binds expr metric names to linked
  sections and catalog rows;
- metrics-inventory-doc-drift binds metric names to the runbook
  inventory and slo.md;
- scrape-down-job-drift pins the job label matcher.
A renamed enum value leaves every hand-copied literal a dead selector
(MCPServerGitOpsDriftCheckErrors' drift_type="error" matches zero
series) with no red anywhere. The #1848 landing hand-copied
status_class="rate_limited" into four surfaces in one PR - the #1818
lockstep-site shape.

## What shipped (branch telemetry/label-enum-drift)
- scripts/__tests__/metric-label-enum-drift.test.sh (2 checks, 4
  walked cases): source-driven enum extraction from each const block
  (Ident <Type> = "value", anchored on the type token - the ident
  prefix varies: AIStatus* does not end in AIStatusClass); DEAD
  (literal names no enum value, per surface), UNENUMERATED (a row
  naming a closed enum must list every value on one line - the
  #1784 k8s_api shape), UNTAUGHT (a value any pinned surface mentions
  must appear in the runbook - the #1750 class generalized from
  metric names to label values), EXTRACTION floors (per-enum minimum
  value count so a source restructure reddens loudly).
- CONTRIBUTING.md suite count 71 -> 72 (count gate red-first: the
  battery failed 71-of-72 before the edit).
- CHANGELOG bullet under [Unreleased] Added.

## Red-first verification (all five arms redden, all restored green)
1. drift_type="erro" typo in the alert expr -> DEAD names the surface
   and the enum's real values.
2. count-preserving rename server_error -> provider_error in
   ClassifyAIStatus -> DEAD (runbook literal) + UNENUMERATED.
3. status_class inventory row removed -> UNENUMERATED.
4. domain="kustomize" teaching removed from the exec section ->
   UNTAUGHT (named by dashboards README, gone from the runbook).
5. new SyncActionRolledBack value without docs -> UNENUMERATED.
Plus the EXTRACTION floor arm (server-error rename drops the count
below 5). A first-cut bug caught in verification: the SUMMARY grep
killed the suite silently under set -e on the EXTRACTION exit path;
guarded with `|| true` (the coverage suite's case_line_count shape).

## Pitfalls
- go test is blocked in this pod (hive policy); CI runs it. The suite
  is pure-filesystem so the local battery (72/72) covers it.
- shellcheck not on this host; CI runs make shell-lint. Suite follows
  the existing heredoc-python + set -euo pipefail shapes exactly.
