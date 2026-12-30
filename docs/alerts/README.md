# Alert Rules

This directory holds an importable Prometheus/PrometheusRule alert rule
file for `kubestellar-mcp`. Like `docs/dashboards/`, this is a static
artifact only — nothing in this repository applies the rule or ships data
anywhere. A maintainer who already runs Prometheus (or Prometheus Operator)
and has opted the MCP server into the metrics endpoint (`--metrics-addr`,
see `pkg/metrics`) can apply this as-is.

**Scope: `kubestellar-ops` and `kubestellar-deploy` share these metric
names and, as of `--metrics-addr` support on both binaries, can both
expose them.** `kubestellar-deploy` (`pkg/deploy/`) is a second
MCP-server binary that imports the same `pkg/metrics` package and
records into the same `mcpserver_*` series as `kubestellar-ops`, with no
binary-distinguishing label. `kubestellar-deploy` now also registers an
`--metrics-addr` flag and serves `/metrics` (see
`pkg/deploy/cmd/root.go`), so an operator who enables it on both
binaries **must** scrape them as separate Prometheus targets (distinct
`job`/`instance` labels, or a relabel step) before applying these rules
— otherwise every expression below would aggregate both services'
traffic together, and an alert firing couldn't tell you which binary is
actually degraded. See the "Scope note" in [`../slo.md`](../slo.md) for
which SLOs apply to which binary.

**Example scrape config separating the two binaries by `job`:** assuming
`kubestellar-ops --metrics-addr 127.0.0.1:9090` and
`kubestellar-deploy --metrics-addr 127.0.0.1:9091` on the same host (see
`--metrics-addr` defaults in `pkg/cmd/root.go` / `pkg/deploy/cmd/root.go`):

```yaml
scrape_configs:
  - job_name: kubestellar-ops
    static_configs:
      - targets: ["127.0.0.1:9090"]
  - job_name: kubestellar-deploy
    static_configs:
      - targets: ["127.0.0.1:9091"]
```

Every alert expression below is written as a bare `mcpserver_*` metric
selector with no `job` filter, so it still matches series from *either*
job once scraped this way. To scope an expression to one binary only
(e.g. to apply the `kubestellar-deploy`-only alerts below without relying
on readers to remember which binary they cover), add `job="kubestellar-deploy"`
(or `kubestellar-ops`) to the metric selector before importing the rule.

## `mcpserver-rules.yaml`

Alert rules aligned with the SLOs in [`../slo.md`](../slo.md):

**Severity labels.** Every rule carries exactly one routing label,
`severity: critical` / `severity: warning` / `severity: info`, and that
label is the only thing an operator's Alertmanager routing or on-call
triage view can key on, so its vocabulary and meaning are stated here
(the catalog a responder reads first):

- `critical` — the condition pages: begin mitigation on the incident
  response cycle. It spans two rows of the P1-P4 incident scale in
  [`../severity-levels.md`](../severity-levels.md): a P1 (immediate
  mitigation; `MCPServerActiveClustersDroppedToZero`,
  `MCPServerScrapeTargetDown`) and a P2 (same-cycle mitigation;
  `MCPServerCriticalToolErrorRate`). The label alone does not pick the
  P-level — the linked runbook section and `severity-levels.md` do.
- `warning` — the condition warrants same-day triage on a normal PR
  cadence (P2/P3 per `severity-levels.md`): an SLO error-budget breach
  or a companion latency signal.
- `info` — the condition is recorded for a data-driven decision, never
  an outage (`MCPServerDeprecatedToolCalls`, a migration signal for the
  v1.0 deprecation cycle): a P4-class non-incident per
  `severity-levels.md`; route it to a backlog view, not a pager.

`scripts/__tests__/alert-severity-doc-drift.test.sh` fails CI if this
paragraph's vocabulary, the `severity-levels.md` P-row citations, or the
rule file's severity labels drift apart.

- `MCPServerHighToolErrorRate` / `MCPServerCriticalToolErrorRate` — tool
  error rate (`mcpserver_tool_errors_total` over
  `mcpserver_tool_calls_total`; the denominator is the call volume the
  ratio needs before a small error count over stalled traffic can be told
  from a large one over healthy traffic) versus the SLO 1 error budget.
- `MCPServerHighToolLatencyP95` — p95 tool latency
  (`mcpserver_tool_duration_seconds`, the histogram over every tool call)
  using SLO 2's p95 target as a reference threshold; it is a general latency
  proxy, not a direct measurement of SLO 2's discovery-latency SLI.
- `MCPServerHighDiscoveryLatencyP95` — p95 discovery-handshake latency
  (`mcpserver_discovery_latency_seconds`, recorded once per connection by
  `pkg/mcp/rpcloop.DiscoveryTimer` from `initialize` receipt to the first
  `tools/list` response) versus SLO 2's p95 target — this is a direct
  measurement of SLO 2's SLI, unlike `MCPServerHighToolLatencyP95` above.
- `MCPServerHighAIQueryErrorRate` — AI provider query error rate
  (`mcpserver_ai_query_errors_total` over `mcpserver_ai_query_total`)
  versus the SLO 5 error budget.
- `MCPServerAIQueryRateLimited` — at least one AI provider query was
  rejected with HTTP 429 in the last 15m
  (`increase(mcpserver_ai_query_error_status_total{status_class="rate_limited"}[15m]) > 0`).
- **`MCPServerHighAIQueryErrorRate`, `MCPServerAIQueryRateLimited` and
  `MCPServerHighAIQueryLatencyP95` cannot fire on a target scraped per
  the `scrape_configs` example above (kubestellar-mcp#1881):** the
  `mcpserver_ai_query_*` series they read are recorded only by the
  one-shot `kubestellar-ops query "..."` CLI (`pkg/cmd/ai/query.go` is
  the sole constructor of the provider client), which never starts the
  metrics listener, and no MCP tool on either binary runs an AI provider
  query. On an MCP-server target with `--metrics-addr` the series never
  exist; these three rules describe the query CLI's provider traffic
  only until that gap is closed.
  Count-based, not a ratio: the failure mode is "the provider is throttling
  this client at all", and it is the one rejection class whose remediation
  (back off, reduce request volume) is the client's own to apply — so a
  burst of 429s on a low-volume target pages here well before it clears
  the 5% error-rate budget above. `mcpserver_ai_query_error_status_total`
  subdivides the error-rate alert's `error_kind="ai_api"` population by a
  closed `status_class` enum mapped from the HTTP status code
  (`rate_limited` for 429, `auth` for 401/403, `client_error` for other
  4xx, `server_error` for 5xx, `other` for anything unmapped; recorded by
  `pkg/ai/claude/client.go`'s non-2xx arm via
  `metrics.RecordAIQueryErrorStatus`), so read the other classes on the
  same counter when triaging: an `auth` concentration needs a credential
  fix, a `server_error` concentration points at the provider, while
  `rate_limited` is this alert's class. Transport and decode failures have
  no HTTP response and stay classified by `error_kind` alone.
- `MCPServerHighAIQueryLatencyP95` — p95 AI provider query latency
  (`mcpserver_ai_query_duration_seconds`) versus a general operational
  threshold (2s); a companion signal for SLO 5 in
  [`../slo.md`](../slo.md), not itself a formal latency objective —
  SLO 5 defines availability targets only (no percentile objective
  exists for AI provider queries), unlike
  `MCPServerHighAIQueryErrorRate` above, which fires on that budget.
- `MCPServerHighGitOpsSyncFailureRate` — GitOps sync resource failure rate
  (`mcpserver_gitops_sync_total{action="failed"}`) versus the SLO 6 error
  budget in [`../slo.md`](../slo.md) (`kubestellar-deploy`-only —
  `kubestellar-ops` does not call the GitOps `Syncer`).
  **No threshold-based alert exists for `mcpserver_gitops_drift_total`'s
  informational counts:** drift detection reports informational drift
  counts (`missing`/`modified`), not pass/fail outcomes like sync. Since
  kubestellar-mcp#1490, resource-check failures encountered while
  detecting drift (API errors, RBAC denials) are recorded as their own
  `drift_type="error"` value — unknown state, not drift — and covered by
  `MCPServerGitOpsDriftCheckErrors` below; see `pkg/gitops/drift.go`'s
  `DetectDrift` error arm. For genuine check failures use that alert
  (and its runbook section), not the informational counts.
- `MCPServerHighGitOpsSyncLatencyP95` — p95 GitOps sync operation latency
  (`mcpserver_gitops_sync_duration_seconds`) versus a general operational
  threshold (10s); a companion signal for SLO 6 in
  [`../slo.md`](../slo.md), not itself a formal latency objective
  (`kubestellar-deploy`-only, same scope as
  `MCPServerHighGitOpsSyncFailureRate` above). A sync can stall against a
  slow/degraded cluster API server and still eventually succeed, which
  the failure-rate alert would miss, so this gives an independent
  latency signal mirroring `MCPServerHighToolLatencyP95` /
  `MCPServerHighAIQueryLatencyP95`'s pattern.
- `MCPServerHighGitOpsDriftLatencyP95` — p95 GitOps drift-detection
  operation latency (`mcpserver_gitops_drift_duration_seconds`) versus a
  general operational threshold (10s); not tied to a formal SLO in
  [`../slo.md`](../slo.md) (both binaries: `kubestellar-ops`' `detect_drift`
  and `kubestellar-deploy`'s gitops paths both run the detector, unlike
  the sync pair; see kubestellar-mcp#1702). Unlike
  `mcpserver_gitops_drift_total`'s informational counts (see the note on
  `MCPServerHighGitOpsSyncFailureRate` above), duration reflects actual
  operation health rather than drift's informational missing/modified
  counts, so a latency threshold still fits here.
- `MCPServerGitOpsDriftCheckErrors` — at least one GitOps drift check
  could not be completed in the last 15m
  (`increase(mcpserver_gitops_drift_total{drift_type="error"}[15m]) > 0`;
  both binaries: `kubestellar-ops`' `detect_drift` and
  `kubestellar-deploy`'s gitops paths both record this series, unlike
  the sync pair; see kubestellar-mcp#1702). Count-based like
  `MCPServerBlockedIPAttempts`/`MCPServerProtocolErrors`, not a rate over
  drift volume. A `drift_type="error"` value is **not drift**: it marks a
  resource whose check failed (API error, RBAC denial, mapper failure) or
  a whole-cluster detector failure, i.e. an unknown state — before
  kubestellar-mcp#1490 these were folded into `drift_type="missing"`,
  which an operator could not distinguish from genuinely absent
  resources. Do not reconcile `error` results by re-applying resources;
  follow [Diagnosing GitOps Drift Check
  Failures](../../runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md#diagnosing-gitops-drift-check-failures).
- `MCPServerHighMulticlusterOperationFailureRate` — per-cluster
  multi-cluster fan-out operation failure rate
  (`mcpserver_multicluster_operation_total{status="error"}`) versus the
  SLO 7 error budget in [`../slo.md`](../slo.md) (`kubestellar-deploy`-only
  — `kubestellar-ops` never constructs a `multicluster.Executor`, same
  scoping caveat as `MCPServerActiveClustersDroppedToZero` below).
- `MCPServerHighMulticlusterOperationLatencyP95` — p95 per-cluster
  multi-cluster fan-out operation latency
  (`mcpserver_multicluster_operation_duration_seconds`) versus a general
  operational threshold (10s); a companion signal for SLO 7 in
  [`../slo.md`](../slo.md), not itself a formal latency objective
  (`kubestellar-deploy`-only, same scope as
  `MCPServerHighMulticlusterOperationFailureRate`). A single slow/degraded
  cluster in a fan-out call can stall and still eventually record
  `status="success"`, which the failure-rate alert would miss, so this
  mirrors `MCPServerHighGitOpsSyncLatencyP95`'s pattern.
- `MCPServerActiveClustersDroppedToZero` — reachable-cluster count drop,
  cross-referenced with the connectivity-loss runbook section.
  `mcpserver_active_clusters` is published by both binaries' discovery
  operations (kubestellar-mcp#1721): `kubestellar-deploy`'s
  `multicluster.Executor` entry points (`pkg/multicluster/executor.go` —
  the all-clusters fan-out `executeAll`, the explicit-cluster fan-out
  `ExecuteOnSelected`, and the single-cluster leg `executeSingle`, issue
  #1422) and `kubestellar-ops`'s
  `pkg/cluster.Discoverer.DiscoverClusters` (run at startup and on every
  cluster-labeled tool call, `list_clusters`, and `get_cluster_health`).
  Both publish the discovered count, so explicit-cluster-only sessions
  keep it current, and a discovery that finds nothing publishes 0 (never
  a stale value). Until #1721 the ops binary never published the gauge
  and this alert's docs scoped it away as `kubestellar-deploy`-only (the
  #1090 stopgap); a failed discovery still publishes nothing to the
  gauge, leaving the last value in place (the failure itself is
  counted by `mcpserver_discovery_failures_total`), so a transient
  kubeconfig error does not page.
- `MCPServerBlockedIPAttempts` — at least one tool call was rejected by the
  netguard SSRF guard in the last 15m
  (`mcpserver_tool_errors_total{error_kind="blocked_ip"}`). This is a
  security signal rather than a reliability one, so it fires on any
  non-zero count instead of a ratio threshold — a few blocked attempts can
  otherwise be invisible to `MCPServerHighToolErrorRate`'s 5%/10% ratio
  when overall call volume is high. Both binaries can produce it since
  kubestellar-mcp#1609: `kubestellar-deploy`'s helm/GitOps tools and
  `kubestellar-ops`' `detect_drift` (which clones a client-supplied repo
  URL through the same `netguard` validation); before that change the ops
  binary's blocked rejections recorded `error_kind="unknown"` and this
  alert could not fire on its scrape target.
- `MCPServerProtocolErrors` - at least one JSON-RPC protocol error was
  replied in the last 15m
  (`mcpserver_protocol_errors_total{kind}`, kinds `parse_error` /
  `unknown_method` / `invalid_params` / `unknown_tool`, recorded by
  `pkg/mcp/rpcloop` and both servers' `handleToolsCall`). Like
  `MCPServerBlockedIPAttempts` it fires on any non-zero count, but for a
  different reason: these requests never reach tool dispatch, so they are
  absent from `mcpserver_tool_calls_total` entirely and a ratio over
  tool-call volume is undefined - a client sending only protocol errors
  looks identical to an idle server in every other `mcpserver_*` series
  while the process and its `/metrics` endpoint stay healthy. The
  `unknown_tool` kind additionally catches a decoded `tools/call` naming
  no registered tool (client/registry version skew, or an LLM-driven
  client hallucinating a tool name), which is similarly invisible to the
  tool-call counters. Well-formed JSON-RPC notifications (id-less
  methods under the `notifications/` namespace, e.g.
  `notifications/cancelled` on a user interrupt) never reach this
  counter - the method table ignores notifications it does not implement
  (kubestellar-mcp#1804) - so a firing here names a request-shaped
  defect, not spec-conformant cancellation traffic.
- `MCPServerResponseWriteFailures` - at least one JSON-RPC response
  failed to write to the stdio transport in the last 15m
  (`mcpserver_response_write_failures_total`, counted by
  `rpcloop.SendResponse` itself, the single shared write point in both
  binaries). Like `MCPServerProtocolErrors` it fires on any non-zero
  count, but for the
  mirror-image reason: these requests *did* reach tool dispatch and
  completed successfully, so `mcpserver_tool_calls_total` keeps
  recording `status="success"` while every response is lost - a server
  whose stdio client exited (closed pipe / EPIPE, often under a
  supervisor that only restarts on process exit) looks perfectly healthy
  in every other `mcpserver_*` series. Reachable because both binaries
  register SIGPIPE notification while the MCP server runs and drain it on
  a dedicated goroutine: without that registration, an EPIPE write to fd 1
  kills the process before the counter increments, so the incident would
  surface as exit 141 under a supervisor rather than as this alert. The failure mode is "the client
  is gone", not "N% of calls failed", so a ratio threshold would be the
  wrong shape; see `runbooks/mcp-server-operations/README.md` for triage
  (issue #1425).
- `MCPServerDiscoveryFailures` — at least one cluster-discovery run
  failed in the last 15m (`mcpserver_discovery_failures_total`,
  counted once per failed run by the discovery choke points
  themselves: `pkg/cluster.Discoverer.DiscoverClusters`'s error arms
  on `kubestellar-ops`, the shared `pkg/multicluster.ClientManager`
  choke point's error arm on `kubestellar-deploy` — that arm is
  intentionally unreachable today, the counter wired before the first
  real failure mode lands there, kubestellar-mcp#1736). The
  counterpart signal to the active-clusters gauge's silent-by-design
  failure rule: a failed discovery publishes nothing to the gauge so a
  transient kubeconfig error does not page, which left the permanent
  case (an unreadable kubeconfig after a startup discovery that
  succeeded) indistinguishable from a transient one in every other
  `mcpserver_*` series. Count-based like
  `MCPServerProtocolErrors`/`MCPServerResponseWriteFailures`: the
  failure mode is "discovery is failing at all", not "N% of volume".
  Read one blip as a transient kubeconfig error the gauge deliberately
  rode out; a sustained non-zero rate is the permanent failure the P1
  gauge alert cannot see.
- `MCPServerDeprecatedToolCalls` - at least one tool call in the last
  24h was dispatched through a deprecated tool-name alias
  (`mcpserver_deprecated_tool_calls_total{tool}`, recorded by both
  servers' dispatch legs when a `tools/call` name resolves through a
  registered alias rather than a current tool name). Informational by
  design: the call succeeds through the alias (the v1.0 deprecation
  cycle, kubestellar-mcp#1469), so no SLO is breached - the alert exists
  so an alias's sunset stays data-driven, showing which old names still
  have un-migrated clients before the removal version arrives. Each
  dispatch also emits a `deprecated tool alias called` structured log
  line carrying the tool, replacement, and removal version for
  correlating the offending clients.
- `MCPServerHighExecFanoutFailureRate` — per-cluster failure rate of the
  exec-based fan-out tools (`mcpserver_exec_fanout_total{status="error"}`,
  recorded by `pkg/deploy/mcp/helm`'s `aggregateHelmResults` and
  `pkg/deploy/mcp/kustomize`'s `handleKustomizeOperation` result loop)
  versus the 5% threshold mirroring the SLO 7 fan-out budget
  (`kubestellar-deploy`-only — `kubestellar-ops` does not register these
  tools). These tools report per-cluster failures inside successful tool
  responses, so `MCPServerHighToolErrorRate` cannot see them: a
  `helm_install` against 10 clusters where 9 fail still records
  `mcpserver_tool_calls_total{tool="helm_install",status="success"}` for
  the overall call.
- `MCPServerHighExecFanoutLatencyP95` — p95 per-cluster exec fan-out
  latency (`mcpserver_exec_fanout_duration_seconds`, one observation per
  helm/kubectl subprocess) versus a general operational threshold (10s); a
  companion signal to `MCPServerHighExecFanoutFailureRate`, not itself a
  formal latency objective (`kubestellar-deploy`-only, same scope as
  `MCPServerHighExecFanoutFailureRate`). A slow cluster in a fan-out can
  stall and still eventually record `status="success"`, which the
  failure-rate alert would miss, so this mirrors
  `MCPServerHighGitOpsSyncLatencyP95` /
  `MCPServerHighMulticlusterOperationLatencyP95`'s pattern.
- `MCPServerScrapeTargetDown` — the `/metrics` scrape target itself is
  unreachable (standard Prometheus `up` metric), independent of the
  `mcpserver_*` series the other rules depend on. The rule's job matcher
  (`up{job=~"kubestellar-(ops|deploy)"}`) pins exactly the two `job_name`
  values of the `scrape_configs` example above, so it applies as-is to a
  Prometheus configured per this README and stays silent for unrelated
  jobs in the same instance; if your scrape config names the binaries
  differently, edit the matcher to match.

## Applying

With Prometheus Operator:

```bash
kubectl apply -f docs/alerts/mcpserver-rules.yaml
```

With plain Prometheus, add the `spec.groups` content to a file referenced
by your `rule_files` configuration (the `apiVersion`/`kind`/`metadata`
wrapper is Prometheus-Operator-specific and can be stripped).

## Validating changes

`make alert-lint` checks that the file is syntactically valid YAML and
contains the expected `spec.groups` rule structure. It does not require a
running Prometheus instance.
