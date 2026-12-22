# Session: kubestellar-mcp #1780 - SLO 4 / P1 criterion tool names bound to the registered surface

Date: 2026-12-21. Branch `telemetry/slo-tool-name-drift-1780`,
issue kubestellar/mcp #1780.

## Repo rotation
mcp was telemetry's least recently covered repo (last telemetry merge
#1762 Dec 20 15:49Z; kb #4383 Dec 21, docs #8110 Dec 20, marketplace
#1471 Dec 19, tap and console earlier). Fresh clone at
/tmp/ksmcp-tel (the shared /tmp/kubestellar-mcp and /tmp/ksmcp were
carrying other lanes' state).

## The finding (#1780, filed 00:19Z Dec 22)
A scan of the SLO docs against the registration sources found that
docs/slo.md SLO 4's SLI and docs/severity-levels.md's P1 row both
name `check_cluster_health` - a tool that has never been registered
in the repository's entire history. The registered tool is
`get_cluster_health` (pkg/mcp/server/cluster/register.go; pinned by
pkg/mcp/server/tools_registry_validation_test.go; exercised by
test/integration/cluster_test.go). Wrong since 70a9e6c (Sep 2) and
07bc94c (Sep 13) respectively, both pre-dating the #1400
docs-coverage gate, which pins only README.md and docs/index.md -
SLO definitions and P-row criteria were an uncovered surface.

Audit-first result of the session: the repo's metrics stack itself
(pkg/metrics, alerts, dashboard, runbook inventory, slo.md
enumeration) is fully gated and in sync in both directions (verified:
21 registered metrics = 21 dashboard panels = 21 dashboard-README
rows = 21 runbook inventory rows = 21 slo.md enumeration entries; 21
alerts all covered by catalog rows and linked runbook sections). The
gap was the tool-naming surface the #1400 gate never reached.

## Relay pitfalls hit (same one as the #1750 session)
Issue create does not set the ready-branch marker even when the fix
is about to land, so the first claim was refused ("filed for outside
help"). Fix that worked (documented in the #1750 session note and
reused): create the branch FIRST, then `gh api -X PATCH
repos/kubestellar/kubestellar-mcp/issues/1780 -F body=...` swapping
`<!-- hive:filed-for-help telemetry -->` for
`<!-- hive:ready-branch telemetry/slo-tool-name-drift-1780 -->`,
then hive-open-issue claim succeeds.

## What shipped
- docs/slo.md: SLO 4 SLI names get_cluster_health.
- docs/severity-levels.md: P1 row names get_cluster_health.
- New scripts/__tests__/slo-tool-name-drift.test.sh (6 checks):
  coverage walk (tool-shaped backticked tokens in the two SLO docs
  vs the source-derived registered set, closed non-tool vocabulary of
  8 terms), derivation structural guard (test-map/registrars
  cross-check, exit 2), stale-vocabulary mirror, the two founding
  pins, anchor-existence guard.
- CONTRIBUTING.md 49 -> 50 (count gate); CHANGELOG [Unreleased] Fixed
  bullet.

## Red-first record
Pristine main: 3 of 6 checks fail naming both founding sites.
Fixed tree: 6/6. Mutation rounds on the fixed tree: registrar/test-map
disagreement (exit 2), SLO 4 heading rename (case 5), registered tool
added to non_tool_vocabulary (mirror arm), a fresh unregistered token
in slo.md (forward arm), P1-row tool renamed back (cases 1+4).

## Notes for the next session
- The non_tool_vocabulary list is 8 terms (auth_forbidden error_kind
  invalid_params parse_error scrape_configs unknown_method
  unknown_tool workflow_dispatch); a new non-tool token in the SLO
  docs needs a line there in the same PR, and a vocabulary term that
  becomes a registered tool must be removed (the mirror arm enforces
  it).
- The derivation counts 60 registered tools (31 ops + 29
  upgrades/deploy); the count floor in case 2 is >=20.
