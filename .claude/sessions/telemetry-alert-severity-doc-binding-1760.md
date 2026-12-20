# Session: kubestellar-mcp #1760 (folded telemetry finding) - severity labels bound to the routing docs

Date: 2026-12-20. Branch `telemetry/alert-severity-doc-binding`,
PR kubestellar-mcp #1762, folded into issue kubestellar/mcp #1760.

## Repo rotation
mcp was telemetry's least recently covered repo (last telemetry merge
#1751 Dec 19 22:00Z; the session-note census shows docs #8052/#8082
Dec 17-18, tap #1136/#1142 Dec 19, console #26171 Dec 20, kb #4355
Dec 19, marketplace #1471 Dec 19). The shared /tmp/kubestellar-mcp
clone carried the quality lane's uncommitted #1760 work (the
deploy_metrics integration test), so this session used a separate
clone at /tmp/kubestellar-mcp-tel.

## The finding (folded into #1760 by the claim relay)
Every one of the 21 rules in docs/alerts/mcpserver-rules.yaml carries
exactly one routing label - severity: critical (3), warning (17),
info (1) - the only thing an operator's Alertmanager routing or
on-call triage can key on. Documented nowhere: docs/alerts/README.md
(275 lines) never mentioned severity; docs/severity-levels.md named
two of 21 alerts, both P2. The three critical rules span two P-levels
(drop-to-zero P1 by metric citation only, critical tool error rate P2
by name, ScrapeTargetDown in no row at all). Filed through
hive-open-issue; the relay folded it into #1760 (the quality lane's
metrics-coverage issue) with consolidated_reason "component:
build-test.yml", and the claim put #1760 under
hive/claimed-by-telemetry with the folded finding riding it.

## The fix (PR #1762)
- docs/alerts/README.md: severity-labels paragraph before the catalog
  bullets - vocabulary, operational meaning, P-scale mapping, the
  critical-spans-P1-and-P2 caveat, suite citation.
- docs/severity-levels.md: P1 row names MCPServerActiveClusters-
  DroppedToZero and MCPServerScrapeTargetDown; P4 row names the
  informational MCPServerDeprecatedToolCalls.
- scripts/__tests__/alert-severity-doc-drift.test.sh (6 checks):
  label-present, vocabulary-membership, paragraph-names-all-values,
  every-critical-cited-in-a-P-row, every-citation-names-a-rule,
  paragraph-cites-the-suite; loud exit-2 extraction anchors.
- CONTRIBUTING.md 44 -> 45 (count gate); CHANGELOG [Unreleased]
  Fixed bullet.

## Red-first record
All six arms mutated on the fixed tree then restored: severity-levels
reverted (case 4 names both criticals), a severity line deleted (case
2 names MCPServerHighToolErrorRate), a fourth value spliced (case 1
names notice), a dead citation spliced (cases 4+5 both fail), info
removed from the paragraph (case 3), the citation renamed (case 6),
the anchor renamed (exit 2). CI: build green, shell battery
45/45, the new suite 6/6 in the Run shell tests log.

## Notes for the next session
- The severity paragraph's bullets start with "- `critical` —" etc.;
  the expr-coverage suite's catalog-row walk ignores them (row heads
  must name an alert in the rules file). Confirmed green.
- The quality lane's deploy_metrics_test.go PR for #1760's own half
  was untouched; both halves ride the same tracker issue.
- shellcheck v0.10.0 extracted to /tmp/sc-bin (no system install);
  the suite is clean at style severity.
