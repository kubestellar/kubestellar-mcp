# Session: kubestellar-mcp #1788 - alert SLO citations vs defined objectives

Date: 2026-12-22. Branch `telemetry/slo-claim-drift-1788`,
issue kubestellar-mcp #1788.

## Repo rotation
mcp was telemetry's least recently covered repo (last telemetry merge
#1785 Dec 22; every other repo had later telemetry session notes).
Fresh clone at /tmp/kubestellar-mcp.

## The finding (#1788, filed 19:57Z)
`MCPServerHighAIQueryLatencyP95` was documented as firing against SLO
objectives SLO 5 does not define: docs/alerts/README.md's row said
"versus SLO 5 targets" and the rule's own description said "Compare
against SLO 5 in ../slo.md", but SLO 5 (AI Provider Query Availability)
defines availability targets only - no percentile table, no latency
objective (the only SLO with one is SLO 2). Wrong since PR #1682
(4965aab, 2026-12-16); survived #1752's row rewrite verbatim
(7af2235). Verified by a dimensions cross-check: every latency alert
(histogram_quantile in expr) x every SLO citation x each SLO's own
Objective table classification - exactly one mismatch; all four other
latency alerts over availability-only SLOs already carry the
companion-signal disclaimer.

Why no gate caught it: the six alert-side gates bind metric names,
anchors, severity labels, tool names - never the DIMENSION of an SLO
citation (latency vs availability) to the dimension of the alert
citing it.

## What shipped (branch telemetry/slo-claim-drift-1788)
- README row + yaml description rewritten to the companion-signal
  framing (threshold 2s mirrors MCPServerHighToolLatencyP95's; SLO 5
  defines availability targets only), metric names kept for the #1752
  gate.
- New scripts/__tests__/alert-slo-claim-drift.test.sh (2 checks):
  source-driven walk (PyYAML rules parse; README row blocking
  identical to the #1752 gate's; SLO dimension classification from
  each SLO's own Objective table - Percentile header => latency,
  Window header => availability). Arms: latency-claim without
  disclaimer, availability-claim (error budget against a latency-only
  SLO), dead-SLO-number, loud-extraction summary. Red-first on main
  (both sites named); every arm mutation-verified (stripped sync
  disclaimer reddens a third check naming that row; SLO 8 citation
  reddens dead-slo; SLO 1->2 error-budget swap reddens availability).
- CONTRIBUTING.md suite count 51 -> 52 (count-drift gate green).
- CHANGELOG entry folded under staged v0.9.29 via
  fold-unreleased-changelog.sh (preflight: v0.9.29 release-ready).

## Relay pitfall hit (again, cost one round)
Issue was created WITHOUT --ready-branch while the fix was not yet
pushed, so the claim was refused ("filed for outside help ... leave it
to them"). Same class as the #1750 session's pitfall 1. Remedy that
worked then: push the branch first, PATCH the issue body swapping
`<!-- hive:filed-for-help telemetry -->` for
`<!-- hive:ready-branch telemetry/slo-claim-drift-1788 -->`, then
claim. Do NOT close as not_planned (pitfall 2: dedupe refuses any
re-file for 30 days).

## Verification
Red-first: pristine main fails naming both founding sites. Fixed
tree: new suite 2/2; alert-expr-runbook-coverage 4/4; severity 6/6;
metrics-inventory 4/4 (runbook + slo.md); doc-anchor-link 4/4;
slo-tool-name 6/6; scrape-down-job 4/4; check-runbook-anchors 6/6 +
21 refs OK; check_docs_tool_coverage 186 OK; contributing-count OK;
fold + containment + release-changelog suites green; v0.9.29
release-ready. shellcheck not runnable locally (binary absent on this
host); CI runs it.
