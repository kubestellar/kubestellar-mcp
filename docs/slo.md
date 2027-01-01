# Service Level Objectives — kubestellar-mcp

This document defines Service Level Indicators (SLIs) and Service Level Objectives (SLOs) for the `kubestellar-ops` MCP server.

## Service Description

`kubestellar-ops` is a Model Context Protocol (MCP) server and kubectl plugin for multi-cluster Kubernetes diagnostics, RBAC analysis, drift detection, and policy enforcement. It communicates over stdio (JSON-RPC) and has no persistent state.

**Scope note — `kubestellar-deploy`:** `kubestellar-deploy` (`pkg/deploy/cmd/root.go`) is a second, separate MCP-server binary (app-centric multi-cluster deployment/GitOps) that imports the same `pkg/metrics` package as `kubestellar-ops` and records into the identical `mcpserver_tool_calls_total` / `mcpserver_tool_errors_total` / `mcpserver_tool_duration_seconds` series with no binary-distinguishing label. `kubestellar-deploy` now also exposes an `--metrics-addr` flag and a `/metrics` HTTP endpoint (`pkg/deploy/cmd/root.go`), mirroring `kubestellar-ops`. SLO 1 (Tool Response Availability) and its error-budget policy below apply equally to `kubestellar-deploy`, since the underlying metric and alert expressions cannot tell the two binaries apart on their own. SLO 2 (Cluster Discovery Latency) and SLO 4 (Cluster-Health Accuracy, a `kubestellar-ops`-only tool) are `kubestellar-ops`-specific and are not defined for `kubestellar-deploy`. SLO 3 (Process Liveness, text below still named after the `kubestellar-ops` process) now also applies to `kubestellar-deploy`, which gained the identical `SIGINT`/`SIGTERM` graceful-shutdown wiring — see the "Also applies to `kubestellar-deploy`" note under SLO 3 below. **An operator who enables `--metrics-addr` on both binaries and scrapes them into the same Prometheus without separating them by `job`/`instance` label (see "Alerting Guidance" below) will have the SLO 1 alerts blend both services' traffic and no longer reliably indicate which binary is degraded.**

**`mcpserver_active_clusters` is published by both binaries' discovery operations (kubestellar-mcp#1721):** this gauge carries the reachable-cluster count from the most recent cluster discovery. `kubestellar-deploy` sets it from `multicluster.Executor`'s entry points (`pkg/multicluster/executor.go`) — the all-clusters fan-out (`executeAll`), the explicit-cluster fan-out (`ExecuteOnSelected`), and the single-cluster leg (`executeSingle`) all publish the discovered count, so explicit-cluster-only sessions keep it current (issue #1422). `kubestellar-ops` sets it from `pkg/cluster.Discoverer.DiscoverClusters` (kubestellar-mcp#1721), which runs at server startup (`registerDiscoveredClusters`) and on every cluster-labeled tool call, `list_clusters`, and `get_cluster_health` — until #1721 that binary never published the gauge and this note scoped it away as deploy-only (the #1090 stopgap #1721 retired). A discovery that finds nothing publishes 0 (never a stale value) on both binaries; a failed discovery publishes nothing to the gauge, leaving the last value in place — the failure itself is counted by `mcpserver_discovery_failures_total` (kubestellar-mcp#1736), so the permanent case is tellable from the transient one (`MCPServerDiscoveryFailures`). `MCPServerActiveClustersDroppedToZero` (`docs/alerts/mcpserver-rules.yaml`) therefore applies to a `kubestellar-ops` target too: it reads 0 and fires after a startup whose discovery found no contexts or after the kubeconfig loses every context, not from an unwired gauge.

## SLIs and SLOs

### SLO 1 — Tool Response Availability

**SLI:** Proportion of valid MCP tool-call requests that return a non-error response within the timeout window.

**Measurement:** Track at the MCP client layer. A request is "successful" if it receives a `result` (not `error`) response within 30 seconds.

**Objective:**

| Window | Target |
|--------|--------|
| 30-day rolling | ≥ 95% of tool-call requests succeed |
| 7-day rolling | ≥ 90% of tool-call requests succeed |

**Exclusions:** Requests that fail because the target cluster API server is itself unavailable are excluded from the error budget (those failures are attributed to the cluster, not this service).

---

### SLO 2 — Cluster Discovery Latency

**SLI:** Time from `initialize` request receipt to first successful `tools/list` response.

**Measurement:** Measured at the MCP client. Timed from connection establishment to first tool list response.

**Objective:**

| Percentile | Target |
|-----------|--------|
| p50 | ≤ 500 ms |
| p95 | ≤ 2 s |
| p99 | ≤ 5 s |

---

### SLO 3 — Process Liveness

**SLI:** The `kubestellar-ops` process exits cleanly (exit code 0) on `SIGTERM` within 5 seconds.

**Measurement:** Verified in CI via `make test` and integration test suites. Two properties are pinned by the rpcloop suite since kubestellar-mcp#1918: `TestLoopRunReturnsOnCancelWhileReadBlocked` requires the loop to return within the 5-second bound when the context is canceled while the read is blocked on an idle stdin (the window the inter-iteration context check could not see), and `TestLoopRunCleanEOFDuringCancellableRead` requires the clean-EOF exit to stay fast. The log-severity half is pinned by `TestLoopRunCancelWhileReadBlockedLogsNoError` (kubestellar-mcp#1922): a cancellation observed through the cancellable-read seam is the clean shutdown, so it must not emit the ERROR-severity scan-error line (which would make every cleanly-stopped container match the runbook's `panic\|fatal\|error` log grep); the shutdown cause stays recorded at klog `V(2)`. The exit-code half (cancellation exits 0, not 1) is enforced at the command layer: `pkg/cmd/root.go` and `pkg/deploy/cmd/root.go` treat `context.Canceled` from the server loop as the clean signal-initiated shutdown and log it as such.

**Objective:** 100% of graceful shutdown signals result in clean process exit within 5 seconds.

**Also applies to `kubestellar-deploy`:** `pkg/deploy/cmd/root.go` now wires the identical `signal.Notify(syscall.SIGINT, syscall.SIGTERM)` → context-cancellation pattern as `kubestellar-ops` (`pkg/cmd/root.go`), so `kubestellar-deploy` exits cleanly and runs its deferred metrics-server shutdown on the same signals. This SLO's SLI/objective apply to both binaries. Both binaries share `pkg/mcp/rpcloop`'s cancellable-read seam, so a shutdown signal reaches a blocked read on either server.

---

### SLO 4 — Tool-Call Accuracy (Cluster Health)

**SLI:** Proportion of `get_cluster_health` tool calls that correctly reflect the actual cluster state (healthy ↔ unhealthy) within one reconciliation cycle.

**Measurement:** Validated by integration tests comparing tool output to direct `kubectl get nodes` responses.

**Objective:** ≥ 99% accuracy in test environments; correctness is the primary reliability concern for diagnostic tools.

---

### SLO 5 — AI Provider Query Availability

**SLI:** Proportion of AI provider query invocations (`mcpserver_ai_query_total`, recorded by `pkg/ai/claude/client.go` via `metrics.RecordAIQuery`) that complete without error.

**Measurement:** `sum(rate(mcpserver_ai_query_total{status="error"}[<window>])) / sum(rate(mcpserver_ai_query_total[<window>]))`, opt-in via `--metrics-addr` per [`docs/slo.md`](#alerting-guidance) below. Only emitted when the AI provider path is exercised; excluded from the SLO when the feature is not enabled. **Unmeasurable on a standard `--metrics-addr` target (kubestellar-mcp#1881):** the series' only producer is the one-shot `kubestellar-ops query "..."` CLI (`pkg/cmd/ai/query.go`), which never starts the metrics listener, and no MCP tool on either binary constructs the AI client — so on an MCP-server target configured per this document's Alerting Guidance the `mcpserver_ai_query_*` series never exist and the `MCPServerHighAIQueryErrorRate`/`MCPServerAIQueryRateLimited`/`MCPServerHighAIQueryLatencyP95` alerts cannot fire. Closing that gap (or rescoping this SLO) is a maintainer decision tracked on the issue.

**Objective:**

| Window | Target |
|--------|--------|
| 30-day rolling | ≥ 95% of AI provider query invocations succeed |
| 7-day rolling | ≥ 90% of AI provider query invocations succeed |

These targets mirror SLO 1 and are the basis for the existing `MCPServerHighAIQueryErrorRate` alert in [`docs/alerts/mcpserver-rules.yaml`](alerts/mcpserver-rules.yaml) (5% over 1h).

**Exclusions:** Same as SLO 1 — failures attributable to the underlying cluster/API server, not the AI provider integration itself, are excluded.

---

### SLO 6 — GitOps Sync Reliability

**`kubestellar-deploy`-only** (`kubestellar-ops` does not call the GitOps `Syncer`; see "Scope note" above).

**SLI:** Proportion of GitOps sync resource operations (`mcpserver_gitops_sync_total`, recorded by `pkg/gitops/sync.go` via `metrics.RecordGitOpsSync`, and — since kubestellar-mcp#1548 — also by `pkg/deploy/mcp/gitops`' whole-cluster failure arms: the `GetConfig`/`NewManifestSyncer`/`Syncer.Sync`-error paths of the fan-out, which never reach the `Syncer`) that do not result in `action="failed"`.

**Measurement:** `1 - sum(rate(mcpserver_gitops_sync_total{action="failed"}[<window>])) / sum(rate(mcpserver_gitops_sync_total[<window>]))`, opt-in via `--metrics-addr` per [Alerting Guidance](#alerting-guidance) below.

**Objective:**

| Window | Target |
|--------|--------|
| 30-day rolling | ≥ 95% of GitOps sync resource operations succeed |
| 7-day rolling | ≥ 90% of GitOps sync resource operations succeed |

These targets mirror SLO 1/SLO 5 and are the basis for the existing `MCPServerHighGitOpsSyncFailureRate` alert in [`docs/alerts/mcpserver-rules.yaml`](alerts/mcpserver-rules.yaml) (5% over 1h). `MCPServerHighGitOpsSyncLatencyP95` (`mcpserver_gitops_sync_duration_seconds`, 10s threshold) is a companion operational signal for this SLO but is not itself a formal latency objective — a sync can stall against a slow cluster API server and still eventually succeed, which the failure-rate SLI above would miss.

**Exclusions:** Failures attributable to the target cluster API server itself being unavailable, not the GitOps sync path, are excluded (same as SLO 1).

---

### SLO 7 — Multi-Cluster Fan-Out Reliability

**`kubestellar-deploy`-only** (`kubestellar-ops` never constructs a `multicluster.Executor`; see "Scope note" above).

**SLI:** Proportion of per-cluster multi-cluster fan-out operations (`mcpserver_multicluster_operation_total`, recorded by `pkg/multicluster/executor.go` via `metrics.RecordMulticlusterOperation`, and since kubestellar-mcp#1577 also by the Executor-backed mutation tools' result loops via `multicluster.RecordInBandMutationFailure` — `kubectl_apply`/`delete_resource`, `add_labels`/`remove_labels`, and `deploy_app` report a per-cluster `"failed"` result entry with a nil error, which the Executor's own nil-error recording otherwise counts as `status="success"`) that do not result in `status="error"`.

**Measurement:** `1 - sum(rate(mcpserver_multicluster_operation_total{status="error"}[<window>])) / sum(rate(mcpserver_multicluster_operation_total[<window>]))`, opt-in via `--metrics-addr` per [Alerting Guidance](#alerting-guidance) below.

**Objective:**

| Window | Target |
|--------|--------|
| 30-day rolling | ≥ 95% of per-cluster fan-out operations succeed |
| 7-day rolling | ≥ 90% of per-cluster fan-out operations succeed |

These targets mirror SLO 1/SLO 5/SLO 6 and are the basis for the existing `MCPServerHighMulticlusterOperationFailureRate` alert in [`docs/alerts/mcpserver-rules.yaml`](alerts/mcpserver-rules.yaml) (5% over 1h). `MCPServerHighMulticlusterOperationLatencyP95` (10s threshold) is a companion operational signal, not itself a formal latency objective, for the same reason given under SLO 6.

**Exclusions:** Failures attributable to the target cluster API server itself being unavailable, not the fan-out orchestration path, are excluded (same as SLO 1). `mcpserver_active_clusters == 0` (`MCPServerActiveClustersDroppedToZero`) signals a distinct connectivity-loss condition, not this SLI, and is not included in this objective.

**Companion signal, not a formal SLO:** `mcpserver_exec_fanout_total` /
`mcpserver_exec_fanout_duration_seconds` (recorded by
`pkg/deploy/mcp/helm`'s `aggregateHelmResults` and
`pkg/deploy/mcp/kustomize`'s `handleKustomizeOperation`) count the per-cluster
outcomes of the exec-based fan-out tools — `helm_install` /
`helm_uninstall` / `helm_rollback` and `kustomize_apply` /
`kustomize_delete` — which do not run through `multicluster.Executor` and
therefore never appear in `mcpserver_multicluster_operation_total`. These
tools report per-cluster failures inside successful tool responses, so they
are invisible to SLO 1's error-rate SLI by construction (a fully-failing
fan-out still records a `status="success"` tool call); the
`MCPServerHighExecFanoutFailureRate` / `MCPServerHighExecFanoutLatencyP95`
alerts in [`docs/alerts/mcpserver-rules.yaml`](alerts/mcpserver-rules.yaml)
are built on them. Like `mcpserver_gitops_drift_total`, they back an alert
rule with no formal SLO number in this document: whether the
in-band-failure rate they expose should become its own SLO (folded into SLO
1's per-cluster exclusion semantics or standing alone) is a maintainer
decision, not something to smuggle in via a metrics PR. `kubestellar-deploy`-only.

---

## Error Budget Policy

| SLO | 30-day budget (5% = 36 hours) |
|-----|-------------------------------|
| Tool Response Availability | 36 hours of degraded availability per 30 days |
| Cluster Discovery Latency (p95) | Up to 5% of requests may exceed 2 s |
| AI Provider Query Availability | 36 hours of degraded availability per 30 days |
| GitOps Sync Reliability (`kubestellar-deploy`) | 36 hours of degraded reliability per 30 days |
| Multi-Cluster Fan-Out Reliability (`kubestellar-deploy`) | 36 hours of degraded reliability per 30 days |

When the error budget for SLO 1 drops below 50%, the team should:
1. Halt non-critical feature work.
2. Prioritize reliability improvements.
3. Conduct a postmortem if the budget is fully consumed.

---

## Alerting Guidance

By default the MCP server has no HTTP interface and no Prometheus metrics endpoint (it is a stdio tool, not a daemon). SLO compliance is assessed via:

- **MCP client-side instrumentation:** Claude Code and other MCP clients can record tool-call latency and error rates.
- **CI integration tests:** `build-test.yml` runs `go test -race ./...` (covering cluster discovery and tool accuracy paths) on every push and pull request to `main`, and additionally on a daily `schedule:` (`0 6 * * *` UTC) plus `workflow_dispatch`, so SLO 2/SLO 4 behavior is re-validated against environmental drift (e.g., Kubernetes API or dependency behavior changes) even during windows with no commits.
- **Container exit code monitoring:** If run in Docker or a process supervisor, monitor for non-zero exit codes.
- **Prometheus metrics (opt-in):** when an operator starts the server with `--metrics-addr`, `pkg/metrics` exposes `mcpserver_tool_calls_total`, `mcpserver_tool_errors_total`, `mcpserver_tool_duration_seconds`, `mcpserver_discovery_latency_seconds`, `mcpserver_active_clusters`, `mcpserver_ai_query_total`, `mcpserver_ai_query_duration_seconds`, `mcpserver_ai_query_errors_total`, `mcpserver_ai_query_error_status_total`, `mcpserver_gitops_sync_total`, `mcpserver_gitops_sync_duration_seconds`, `mcpserver_gitops_drift_total`, `mcpserver_gitops_drift_duration_seconds`, `mcpserver_multicluster_operation_total`, `mcpserver_multicluster_operation_duration_seconds`, `mcpserver_exec_fanout_total`, `mcpserver_exec_fanout_duration_seconds`, `mcpserver_protocol_errors_total`, `mcpserver_response_write_failures_total`, `mcpserver_deprecated_tool_calls_total`, `mcpserver_discovery_failures_total`, and `mcpserver_build_info` on `/metrics` (plus a `/healthz` liveness handler). `mcpserver_protocol_errors_total` counts JSON-RPC requests rejected before tool dispatch (`parse_error`/`unknown_method`/`invalid_params`/`unknown_tool` kinds, recorded by `pkg/mcp/rpcloop` and both servers' `handleToolsCall`; `unknown_tool` also covers a decoded `tools/call` naming no registered tool, recorded in `rpcloop.InstrumentToolCall`); those requests never reach `mcpserver_tool_calls_total`, so it is the only metrics-visible signal of a client that is connected but cannot make a single valid request - the `MCPServerProtocolErrors` alert is built on it. Well-formed JSON-RPC notifications (id-less methods under the `notifications/` namespace, e.g. `notifications/cancelled` on a user interrupt) never reach this counter: the shared method table ignores notifications it does not implement (kubestellar-mcp#1804), so the alert's numerator carries only request-shaped defects. `mcpserver_response_write_failures_total` counts JSON-RPC responses that could not be written to the stdio transport (a closed pipe after the client exited, or EPIPE), counted by `rpcloop.SendResponse` itself, the single shared write point in both binaries, and reachable only because both binaries register SIGPIPE notification while the MCP server runs (on fd 1 the Go runtime would otherwise turn an EPIPE write into a SIGPIPE whose default disposition kills the process before the counter's increment site runs); a broken transport leaves every `mcpserver_tool_*` series reporting success while each response is lost, so it is the only metrics-visible signal of a server whose client is gone - the `MCPServerResponseWriteFailures` alert is built on it. `mcpserver_deprecated_tool_calls_total` counts tool invocations dispatched through a deprecated tool-name alias rather than the tool's current name, by tool (the alias's old name, which is what a migration effort needs to count; recorded by both servers' dispatch legs when a `tools/call` name resolves through a registered alias, per the v1.0 deprecation cycle in `docs/ARCHITECTURE.md`); it is an informational migration signal, not an outage - a call through an alias still succeeds until its removal version - and the `MCPServerDeprecatedToolCalls` alert is built on it so an alias's sunset stays data-driven. `mcpserver_build_info` is the constant-1 gauge carrying the build identity (`version`, `commit`, `builddate` labels from `internal/version`, the same ldflags values `--version` and the MCP `initialize` handshake report), recorded once by each binary's startup path when `--metrics-addr` is set - without it an operator scraping `/metrics` could not tell which build a target runs, and a mixed fleet (a nightly, a stable, a locally built `dev`) scraped into indistinguishable series. `mcpserver_tool_errors_total`'s `error_kind` label is classified on both binaries: `kubestellar-deploy` since kubestellar-mcp#881 (`metrics.ClassifyError` at its dispatch site) and `kubestellar-ops` since kubestellar-mcp#1609 (the handler-reported kind from the widened `ToolHandler` return - `metrics.ClassifyError` at each handler's typed failure points, the hand-set `auth_forbidden` on the RBAC tools' authorization-rejection arms, and the dispatch site's context signal as the `timeout` fallback - previously every non-timeout failure on that binary recorded `unknown`, leaving the #1570 runbook ladder's `auth_forbidden` branch and the `MCPServerBlockedIPAttempts` alert without a producer). See [`docs/dashboards/`](dashboards/README.md) for an importable Grafana dashboard and [`docs/alerts/`](alerts/README.md) for `PrometheusRule` alert rules aligned with SLO 1/2/5/6/7 above (`mcpserver_gitops_drift_total`'s informational missing/modified counts have no threshold alert by design, but its `drift_type="error"` value — a check that could not be completed, not drift — and its duration/latency companion each back an alert rule with no formal SLO in this document; see `docs/alerts/README.md`). Neither is applied automatically; both require an operator-configured Prometheus, and none of this is enabled unless `--metrics-addr` is set.
- **`kubestellar-deploy` also exposes a metrics endpoint:** `kubestellar-deploy` records into the same in-process `pkg/metrics` registry as `kubestellar-ops` (see "Scope note" above) and now exposes its own `--metrics-addr` flag and `/metrics` HTTP endpoint (`pkg/deploy/cmd/root.go`). An operator who enables it on both binaries **must** scrape them as distinct Prometheus targets — e.g. separate `job`/`instance` labels or a relabel rule — before applying the alert rules in `docs/alerts/`, to avoid blending `kubestellar-ops` diagnostic traffic with `kubestellar-deploy` GitOps/blue-green-deploy traffic in every SLO 1 alert expression and masking a real outage in one binary with healthy volume from the other. See [`docs/alerts/README.md`](alerts/README.md) for a copy-pasteable `scrape_configs` example that separates the two binaries by `job`.

**Note on `mcpserver_tool_duration_seconds` vs. SLO 2:** this metric (and the `MCPServerHighToolLatencyP95` alert built on it) measures end-to-end latency across *all* tool calls. It is a general latency proxy, not a direct measurement of SLO 2's SLI. A dedicated metric, `mcpserver_discovery_latency_seconds`, now directly measures SLO 2's SLI (time from `initialize` request receipt to the first `tools/list` response) — recorded once per connection by `pkg/mcp/rpcloop.DiscoveryTimer`, shared by both `kubestellar-ops` and `kubestellar-deploy`. The `MCPServerHighDiscoveryLatencyP95` alert in [`docs/alerts/mcpserver-rules.yaml`](alerts/mcpserver-rules.yaml) is built directly on this metric, so a firing alert is now direct evidence of an SLO 2 breach; `MCPServerHighToolLatencyP95` remains as a general tool-latency signal, not an SLO 2 proxy.

---

## Review Cadence

SLOs are reviewed quarterly or after any P1/P2 incident (see [`docs/severity-levels.md`](severity-levels.md) for the severity scale). Changes require approval from a project maintainer.
