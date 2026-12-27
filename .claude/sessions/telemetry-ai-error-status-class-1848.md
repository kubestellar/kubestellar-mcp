# Session: kubestellar-mcp #1848 - AI provider rejections by status class

Date: 2026-12-27. Branch `telemetry/ai-error-status-class`,
issue kubestellar-mcp #1848, PR kubestellar-mcp #1849.

## Repo rotation
mcp was telemetry's least recently covered repo (last telemetry merge
#1805 Dec 23 for the notification arm; #1829 Dec 26 was a fix that
overlapped telemetry's domain but the lane's own notes ended at
#1788's session). Fresh clone at /tmp/kubestellar-mcp.

## The finding (#1848)
`mcpserver_ai_query_errors_total{provider,error_kind}` classifies every
non-2xx AI provider response as the single value `error_kind="ai_api"`.
The HTTP status code exists only in the error message text
(`fmt.Errorf("API error (status %d): ...")` at pkg/ai/claude's non-2xx
arm); the `ErrAIAPIResponse` sentinel the recording defer classifies on
carries no code. The runbook section MCPServerHighAIQueryErrorRate
links to already teaches three triage readings (rate limit: back off;
auth failure: rotate the credential; 5xx: read the provider's status
page) with no series to branch on. Same one-label-collapses-many-
failures shape as auth_forbidden vs k8s_api (#1570) and
drift_type="error" vs "missing" (#1490).

## What shipped (branch telemetry/ai-error-status-class)
- `mcpserver_ai_query_error_status_total{provider,status_class}`: closed
  enum rate_limited (429) / auth (401/403) / client_error (other 4xx) /
  server_error (5xx) / other (unmapped), via new
  `metrics.ClassifyAIStatus` (numeric code in, enum out - never raw
  code/body/error text) and `metrics.RecordAIQueryErrorStatus` (rejects
  a 0 status, mirroring RecordProtocolError; transport failures stay on
  error_kind alone).
- Recording call at pkg/ai/claude's non-2xx arm - the one place the
  code exists on the error path.
- New `MCPServerAIQueryRateLimited` alert (count-based, any non-zero
  rate_limited in 15m): the one rejection class whose remediation is
  the client's own, so a 429 burst pages before it clears the 5%
  error-rate budget.
- Every pinned surface in the same PR, as the gates require: alert
  rule (TestEveryCounterHasAlertCoverage), runbook inventory row +
  new per-class triage step 3 (metrics-inventory-doc-drift,
  alert-expr-runbook-coverage-drift), slo.md enumeration, dashboard
  panel 23 (TestEveryMetricHasDashboardPanel; job-scoped and
  ${datasource}-bound per the two dashboard drift suites), both READMEs'
  rows, CHANGELOG [Unreleased] Added entry.
- Red-first tests both layers: ClassifyAIStatus table (14 cases incl.
  boundary 499/500 and the 0 arm), recording-boundary reject arm with
  a distinct provider name (the registry is process-global - an
  assertion that the claude series stayed empty would race the other
  AI tests), and pkg/ai/claude delta-style httptest cases (429/401/500
  each moving only its mapped class) plus a transport-failure case
  asserting no class moves.
- CONTRIBUTING.md suite count 70 -> 71: pre-existing debt on pristine
  main (the #1838 follow-up), carried in the same edit per the
  repo's own convention (ced08f1).

## Filing-sequence note (for the next session)
Issue #1848 was created WITHOUT --ready-branch while the fix was
already pushed, so it carries the filed-for-help marker; the claim and
PR relays then refused ("filed for outside help... leave it to them").
Re-filing after closing #1848 deduped back onto the closed issue
(already_existed: true) even with --no-consolidate. Resolution: the PR
(#1849) was still admitted and closes #1848 by number, and #1848 is
parked on the PR (blocked label) so the linkage is recorded. LESSON:
pass --ready-branch at issue-create time whenever the branch is
already pushed - the marker cannot be added retroactively and the
dedupe will not create a replacement for the same title.

## Local verification
Full shell battery 71/71; check-runbook-anchors 22/22; dashboard-lint
and alert-lint manual equivalents; check_docs_tool_coverage 186/186;
generate_tool_schemas --check current; file-size ratchet within
ceiling; G204 ledger, fuzz matrix, ratchet completeness green;
changelog containment 10/10; release changelog 24/24. CI on PR #1849:
build, lint, integration, docker-build, CodeQL, duplication-check all
SUCCESS (tide pending = merge queue, expected pre-review).
