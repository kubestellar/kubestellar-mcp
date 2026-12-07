<!-- Part of the MCP Server Operations runbook (README.md is the index). -->

## Using the Metrics Endpoint

**Availability:** The `/metrics` endpoint is opt-in. It is only served when the operator passes `--metrics-addr <host:port>` at startup; by default no listener is started and no metrics are exposed (see `pkg/metrics`).

### Enabling for a diagnostic session

```bash
kubestellar-ops --mcp-server --metrics-addr 127.0.0.1:9090
curl -s http://127.0.0.1:9090/metrics | grep mcpserver_
```

**`kubestellar-deploy` now also supports this flag.**
`kubestellar-deploy` (`pkg/deploy/cmd/root.go`) imports the same
`pkg/metrics` package and records tool calls into the identical
`mcpserver_*` series as `kubestellar-ops`, and now registers its own
`--metrics-addr` flag and `/metrics` HTTP endpoint:

```bash
kubestellar-deploy --mcp-server --metrics-addr 127.0.0.1:9091
curl -s http://127.0.0.1:9091/metrics | grep mcpserver_
```

**Shared-registry caveat:** because both binaries emit the same metric
names with no binary-distinguishing label, running both with `--metrics-addr`
and scraping them into one Prometheus **requires** separating them by
`job`/`instance` label (or a relabel step) — otherwise the alert rules in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
and the SLOs in [`docs/slo.md`](../../docs/slo.md) would blend `kubestellar-ops`
diagnostic traffic with `kubestellar-deploy` GitOps/blue-green-deploy
traffic, masking a real outage in one binary with healthy volume from the
other. See the "Scope note" in `docs/slo.md` for which SLOs are shared and
which are `kubestellar-ops`-specific, and see
["Example scrape config separating the two binaries by `job`"](../../docs/alerts/README.md)
in `docs/alerts/README.md` for a copy-pasteable `scrape_configs` snippet.

### What to look for

- `mcpserver_tool_calls_total{tool,cluster,status}` — call volume and success/error split per tool and cluster.
- `mcpserver_tool_errors_total{tool,cluster,error_kind}` — error volume by tool, cluster, and a closed `error_kind` enum.
- `mcpserver_tool_duration_seconds{tool,cluster}` — latency histogram; compare against [SLO 1/2](../../docs/slo.md) targets.
- `mcpserver_discovery_latency_seconds` — the [SLO 2](../../docs/slo.md) SLI measured directly: time from `initialize` request receipt to the first `tools/list` response, recorded once per connection by `pkg/mcp/rpcloop.DiscoveryTimer` (unlike `mcpserver_tool_duration_seconds` above, which aggregates every tool call and only approximates SLO 2); watch alongside `MCPServerHighDiscoveryLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High Tool Error Rate or Latency](#diagnosing-high-tool-error-rate-or-latency) when it fires.
- `mcpserver_active_clusters` — reachable cluster count from the most recent discovery; a sudden drop indicates connectivity loss (see [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>)). **`kubestellar-deploy`-only:** this gauge is set by `multicluster.Executor`'s entry points (`pkg/multicluster/executor.go`) from the result of cluster discovery — the all-clusters fan-out (`executeAll`), the explicit-cluster fan-out (`ExecuteOnSelected`), and the single-cluster leg (`executeSingle`) all publish the discovered count, so explicit-cluster-only sessions keep it current (issue #1422). Only `kubestellar-deploy` constructs an Executor. `kubestellar-ops` never calls `metrics.SetActiveClusters`, so on a `kubestellar-ops` target it never leaves 0 — do not use it or `MCPServerActiveClustersDroppedToZero` to monitor a `kubestellar-ops` deployment (see [`docs/slo.md`](../../docs/slo.md)).
- `mcpserver_ai_query_total{provider,status}` / `mcpserver_ai_query_duration_seconds{provider}` — AI provider query volume, outcome, and latency (see `pkg/ai/claude/client.go`); watch alongside `MCPServerHighAIQueryErrorRate` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml).
- `mcpserver_ai_query_errors_total{provider,error_kind}` — AI provider query error volume, classified by the same closed `error_kind` enum as `mcpserver_tool_errors_total`, plus an AI-specific `ai_api` kind for non-2xx provider responses (see `pkg/ai/claude/client.go`); use to tell a local/timeout failure apart from a provider-side rejection before escalating.
- `mcpserver_gitops_sync_total{cluster,action}` / `mcpserver_gitops_sync_duration_seconds{cluster}` — GitOps sync resource outcomes (`created`/`updated`/`unchanged`/`failed`/`skipped`) and latency per cluster (see `pkg/gitops/sync.go`); watch alongside `MCPServerHighGitOpsSyncFailureRate` and `MCPServerHighGitOpsSyncLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency) if the latter fires.
- `mcpserver_multicluster_operation_total{cluster,status}` / `mcpserver_multicluster_operation_duration_seconds{cluster}` — per-cluster outcomes and latency of multi-cluster fan-out operations (`pkg/multicluster.Executor`'s `executeAcrossClusters`); `kubestellar-deploy`-only (only it constructs an Executor), and a fan-out call's overall `mcpserver_tool_calls_total` entry records `cluster="none"`, so this is the only place per-cluster success/failure is observable for those calls. A slow cluster can still record `status="success"`, so the duration histogram surfaces what the outcome counter cannot. Watch alongside `MCPServerHighMulticlusterOperationFailureRate` and `MCPServerHighMulticlusterOperationLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency](#diagnosing-high-gitops-sync-failure-rate-or-multi-cluster-fan-out-failureslatency) when either fires.
- `mcpserver_gitops_drift_total{cluster,drift_type}` / `mcpserver_gitops_drift_duration_seconds{cluster}` — detected drift count (`missing`/`modified`) and detection latency per cluster (see `pkg/gitops/drift.go`). **Caveat:** unlike `mcpserver_gitops_sync_total`, there is no count/rate `MCPServer*` alert for `mcpserver_gitops_drift_total` itself (though `MCPServerHighGitOpsDriftLatencyP95` does cover its latency — see [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency)), and resource-check errors during drift detection (API errors, RBAC denials in `checkResource`) are recorded as `drift_type="missing"` with no distinct label — do not treat a `missing` count spike as confirmed drift without also checking for `gitops drift check failed` log lines (see [`docs/alerts/README.md`](../../docs/alerts/README.md)).
- `mcpserver_protocol_errors_total{kind}` - JSON-RPC requests rejected before tool dispatch, by closed kind (`parse_error` for `-32700`, `unknown_method` for `-32601`, `invalid_params` for `-32602`, `unknown_tool` for a decoded `tools/call` naming no registered tool; recorded by `pkg/mcp/rpcloop` and both servers' `handleToolsCall`). These never appear in `mcpserver_tool_calls_total`, so a non-zero count here with zero tool-call traffic means a client is connected but cannot make a single valid request - see [Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)](#diagnosing-protocol-errors-parse-unknown-method-invalid-params) when `MCPServerProtocolErrors` fires.
- `mcpserver_response_write_failures_total` — JSON-RPC responses that failed to write to the stdio transport, counted by `rpcloop.SendResponse` itself (the single shared write point in both binaries). The only metrics-visible signal of a broken transport: the server keeps dispatching, so every `mcpserver_tool_calls_total` series keeps recording `status="success"` while each response is lost, and every ratio-based SLO 1 alert stays silent by construction. A single series per process, no labels (the transport is stdio-only and per-server). See [Diagnosing Response Write Failures](#diagnosing-response-write-failures) when `MCPServerResponseWriteFailures` fires.

- `mcpserver_exec_fanout_total{domain,cluster,status}` / `mcpserver_exec_fanout_duration_seconds{domain,cluster}` — per-cluster outcomes and latency of the exec-based fan-out tools (`helm_install`/`helm_uninstall`/`helm_rollback`, `kustomize_apply`/`kustomize_delete`; `kubestellar-deploy`-only, see `pkg/deploy/mcp/helm` and `pkg/deploy/mcp/kustomize`). These tools report per-cluster failures inside successful tool responses, so a failing cluster never appears in `mcpserver_tool_calls_total{status="error"}` — watch alongside `MCPServerHighExecFanoutFailureRate` and `MCPServerHighExecFanoutLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High Exec Fan-Out Failure Rate or Latency](#diagnosing-high-exec-fan-out-failure-rate-or-latency) when either fires.

### Dashboard

A ready-to-import Grafana dashboard for these metrics is at
[`docs/dashboards/mcpserver-overview.json`](../../docs/dashboards/mcpserver-overview.json)
(see [`docs/dashboards/README.md`](../../docs/dashboards/README.md)). It requires a
Prometheus instance already scraping this server's `/metrics` endpoint — no
scrape config or backend is bundled with this repository.

---

## Diagnosing High Exec Fan-Out Failure Rate or Latency

**Symptom:** The `MCPServerHighExecFanoutFailureRate` or
`MCPServerHighExecFanoutLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. Both are `kubestellar-deploy`-only — `kubestellar-ops` does not
register the helm/kustomize tools that record these series.

Unlike every other failure signal in this runbook, these failures are
**invisible to the tool-call error rate**: the exec-based fan-out tools
(`helm_install`/`helm_uninstall`/`helm_rollback`,
`kustomize_apply`/`kustomize_delete`) report each cluster's outcome inside
a successful tool response, so `MCPServerHighToolErrorRate` stays silent
even when every cluster in a fan-out fails. `mcpserver_exec_fanout_total`
is the only per-cluster record of those outcomes.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected domain and cluster:
   ```bash
   curl -s http://127.0.0.1:9091/metrics | grep 'mcpserver_exec_fanout'
   ```
   Compare `mcpserver_exec_fanout_total{domain,cluster,status}` across
   clusters — a spike concentrated on one `cluster` label usually points to
   that cluster's API server or the helm/kubectl binary's view of it, not
   the MCP server itself. `domain="helm"` isolates the helm release
   operations; `domain="kustomize"` the kustomize apply/delete pair.

3. For `MCPServerHighExecFanoutFailureRate`: the failed cluster's stderr is
   in the tool response the MCP client received (the `results` array's
   `message` field), not in any metric — the label set is bounded and never
   carries raw error text. Re-run the operation against the isolated
   cluster with `dry_run: true` to confirm the failure reproduces, or read
   the client-side tool result for the exact helm/kubectl error.

4. For `MCPServerHighExecFanoutLatencyP95`: a slow cluster can stall and
   still eventually record `status="success"`, so this can fire
   independently of the failure-rate alert — treat it as an early-warning
   signal, not just a precursor to failures. Check
   `mcpserver_exec_fanout_duration_seconds{domain,cluster}` for which
   cluster is dragging the p95 up.

5. A `helm list` / `helm status` failure (release discovery) is
   intentionally not counted here: `helmList` returns `nil` and
   `helmReleaseExists` returns `false` on any per-cluster failure, with no
   `mcpserver_exec_fanout_total` increment (only the duration histogram
   observes it). If every fan-out target seems missing, check for a
   kubeconfig or connectivity problem per [Multi-Cluster Connectivity
   Loss](<operations.md#multi-cluster-connectivity-loss>) before assuming the releases
   are gone.

6. If the affected cluster is unreachable or degraded, follow
   [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>).

7. If failures/latency span multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade and whether the `helm` /
   `kubectl` binaries on the server's PATH changed (an exec-based fan-out
   failure across all clusters is more likely a broken binary than a
   broken cluster), then follow [Diagnosing Silent
   Failures](<operations.md#diagnosing-silent-failures>) for panic/log inspection.

---

## Diagnosing a Scrape Target Outage

**Symptom:** The `MCPServerScrapeTargetDown` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) has
fired.

This is distinct from every other alert in that file: it fires on the
standard Prometheus `up` metric for the scrape target itself, not on any
`mcpserver_*` series. Once the `/metrics` endpoint is unreachable, the
`mcpserver_*` series it would normally emit go stale and drop out of
instant-vector queries, so the ratio/gauge-based alerts above cannot fire —
this is the only alert that still pages when the process is fully down or
unreachable.

The alert's job matcher (`up{job=~"kubestellar-(ops|deploy)"}`) pins the
two `job_name` values of the `scrape_configs` example in
[`docs/alerts/README.md`](../../docs/alerts/README.md). If the alert fired
while the server was demonstrably up, or never fires during a confirmed
outage, check first that the Prometheus scrape config actually names the
jobs `kubestellar-ops` / `kubestellar-deploy`; a differently named job
leaves the matcher selecting zero series, which looks exactly like
silence. A quick `up` query in Prometheus shows the job labels the
scrape config produced.

### Steps

1. Confirm the process/container state first, since this alert means the
   scrape itself is failing, not that error rates are elevated:
   ```bash
   docker inspect <container_id> --format '{{.State.Status}}'
   docker inspect <container_id> --format '{{.State.ExitCode}}'
   ```
   See [Container Health Verification](<operations.md#container-health-verification>) for
   the full sequence.

2. If the container is running, check that `--metrics-addr` is still the
   flag the process was started with, and that the listener is reachable
   from the Prometheus scrape target (network policy, port mapping,
   firewall):
   ```bash
   docker exec <container_id> curl -s http://127.0.0.1:<port>/metrics | head
   ```

3. Check container logs for a panic or fatal error around the time the
   scrape started failing (see [Diagnosing Silent
   Failures](<operations.md#diagnosing-silent-failures>)).

4. If the process is gone or hung, restart it — the MCP server is
   stateless between requests, so restarts are safe (see [Starting and
   Stopping](<operations.md#starting-and-stopping>)).

5. Once the endpoint is reachable again, confirm the alert clears and check
   whether any of the ratio/gauge alerts above (`MCPServerHighToolErrorRate`,
   `MCPServerActiveClustersDroppedToZero`, etc.) also fire once fresh data
   arrives — the outage window may have hidden a real error-rate or
   connectivity regression.

---

## Diagnosing High Tool Error Rate or Latency

**Symptom:** The `MCPServerHighToolErrorRate` or `MCPServerHighToolLatencyP95`
alert in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired (see [SLO 1/2](../../docs/slo.md)).

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected tool and cluster:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_tool_errors_total\|mcpserver_tool_duration_seconds\|mcpserver_discovery_latency_seconds'
   ```
   Compare `mcpserver_tool_errors_total{tool,cluster,error_kind}` and
   `mcpserver_tool_duration_seconds{tool,cluster}` across tools/clusters —
   a spike concentrated on one `cluster` label usually points to that
   cluster's API server rather than the MCP server itself. If the firing
   alert is `MCPServerHighDiscoveryLatencyP95`, the metric it measures is
   `mcpserver_discovery_latency_seconds` — the direct SLO 2 SLI (per-
   connection `initialize`-to-first-`tools/list` time), not a subset of
   the per-tool histogram above; see the runbook's [Using the Metrics
   Endpoint](#using-the-metrics-endpoint) inventory for its panel and
   [Cluster Discovery Failures](<operations.md#cluster-discovery-failures>) for the
   handshake-side triage path.

3. If errors/latency are concentrated on one cluster:
   ```bash
   kubectl --context <context-name> get --raw='/readyz?verbose'
   ```
   A slow or degraded cluster API server is excluded from the SLO 1 error
   budget (see [SLO 1 exclusions](../../docs/slo.md#slis-and-slos)), but still
   merits following up with that cluster's owner.

4. If errors/latency span multiple clusters and tools: check for a recent
   `kubestellar-ops` binary/image upgrade, and follow
   [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>) for panic/log
   inspection.

5. If `error_kind` shows a concentration of `timeout`: confirm the target
   cluster is reachable at all per
   [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>).

---

## Diagnosing High AI Provider Query Error Rate or Latency

**Symptom:** The `MCPServerHighAIQueryErrorRate` or
`MCPServerHighAIQueryLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired (see [SLO 5](../../docs/slo.md)). Note that these two alerts are
independent signals: a degraded AI provider endpoint can return slow
*successful* responses (latency alert only, no error-rate signal) or fail
outright (error-rate alert), so check both.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected provider:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_ai_query_total\|mcpserver_ai_query_duration_seconds\|mcpserver_ai_query_errors_total'
   ```
   Compare `mcpserver_ai_query_total{provider,status}` and
   `mcpserver_ai_query_duration_seconds{provider}` across providers — a
   spike concentrated on one `provider` label points to that provider's
   endpoint rather than the MCP server itself. Check
   `mcpserver_ai_query_errors_total{provider,error_kind}` to tell a
   provider-side rejection (`error_kind="ai_api"`, e.g. rate limiting or
   auth failure) apart from a local `timeout` or `marshal` failure before
   escalating to the provider's status page.

3. If latency is elevated but errors are not (latency alert only): treat
   this as a possible upstream AI provider degradation. Check the
   provider's own status page/dashboard before assuming a local issue.

4. If errors are elevated: check `pkg/ai/claude/client.go` request
   handling and recent provider API changes (auth, rate limiting, schema).
   Cross-reference with [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>)
   for panic/log inspection if errors span all providers.

5. Per [SLO 5 exclusions](../../docs/slo.md#slo-5-ai-provider-query-availability),
   failures attributable to the underlying cluster/API server rather than
   the AI provider integration itself are excluded from this SLO, but still
   merit follow-up via [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>)
   if relevant.

---

## Diagnosing High GitOps Sync or Drift-Detection Latency

**Symptom:** The `MCPServerHighGitOpsSyncLatencyP95` or
`MCPServerHighGitOpsDriftLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. Both are `kubestellar-deploy`-only — `kubestellar-ops` never
calls the GitOps `Syncer` or drift detector.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected cluster:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_gitops_sync_duration_seconds\|mcpserver_gitops_drift_duration_seconds'
   ```
   Compare `mcpserver_gitops_sync_duration_seconds{cluster}` and
   `mcpserver_gitops_drift_duration_seconds{cluster}` across clusters — a
   spike concentrated on one `cluster` label usually points to that
   cluster's API server rather than the MCP server itself.

3. If latency is concentrated on one cluster: check that cluster's API
   server responsiveness directly (`kubectl --context <context-name> get
   --raw='/readyz?verbose'`) and follow
   [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>) if
   it is unreachable or degraded.

4. For sync latency specifically: a stalled sync can still eventually
   succeed, so `MCPServerHighGitOpsSyncFailureRate` may not have fired —
   treat this alert as an independent early-warning signal, not just a
   precursor to failures.

5. For drift-detection latency: cross-reference `gitops drift check
   failed` log lines (see
   [`docs/alerts/README.md`](../../docs/alerts/README.md)'s note on
   `mcpserver_gitops_drift_total`) — a slow drift check against a
   degraded cluster can also surface as elevated `missing` counts from
   `checkResource` errors, not just elevated latency.

6. If latency spans multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade, and follow
   [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>) for
   panic/log inspection.

---

## Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency

**Symptom:** The `MCPServerHighGitOpsSyncFailureRate`,
`MCPServerHighMulticlusterOperationFailureRate`, or
`MCPServerHighMulticlusterOperationLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. All three are `kubestellar-deploy`-only — `kubestellar-ops`
never calls the GitOps `Syncer` or constructs a `multicluster.Executor`.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected cluster:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_gitops_sync_total\|mcpserver_multicluster_operation_total\|mcpserver_multicluster_operation_duration_seconds'
   ```
   Compare `mcpserver_gitops_sync_total{cluster,action="failed"}` and
   `mcpserver_multicluster_operation_total{cluster,status="error"}` across
   clusters — a spike concentrated on one `cluster` label usually points
   to that cluster's API server rather than the MCP server itself.

3. For `MCPServerHighGitOpsSyncFailureRate`: a failed sync still records
   per-resource outcomes, so check which resources failed via
   `kubectl --context <context-name> get events` on the target cluster
   before assuming the MCP server itself is at fault.

4. For `MCPServerHighMulticlusterOperationFailureRate`: this reflects a
   per-cluster failure within a fan-out call — other clusters in the same
   call can still succeed. Treat a failure concentrated on one `cluster`
   label as that cluster's problem, not a systemic one.

5. For `MCPServerHighMulticlusterOperationLatencyP95`: a slow/degraded
   cluster in a fan-out call can stall and still eventually record
   `status="success"`, so this can fire independently of
   `MCPServerHighMulticlusterOperationFailureRate` — treat it as an
   early-warning signal, not just a precursor to failures.

6. If the affected cluster is unreachable or degraded, follow
   [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>).

7. If failures/latency span multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade, and follow
   [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>) for
   panic/log inspection.

---

## Diagnosing Blocked-IP (SSRF Guard) Attempts

**Symptom:** The `MCPServerBlockedIPAttempts` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. At least one tool call was rejected by
`pkg/security/netguard` because a Helm chart/repo or GitOps repo URL
resolved to a private/internal address.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected tool and cluster:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_tool_errors_total{.*error_kind="blocked_ip"'
   ```
   `mcpserver_tool_errors_total{tool,cluster,error_kind="blocked_ip"}`
   identifies which tool (and, if scoped, cluster) triggered the guard.

3. Find the specific rejected URL in the structured tool-call-failed log
   line (see [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>) for
   how to capture logs): `klog.ErrorS(nil, "tool call failed", "tool",
   ...)` does not include the URL itself (the metric label set is bounded
   and never carries raw URLs), so check the originating request's
   arguments or, for GitOps/Helm deploy tools, the deployment manifest
   that supplied the chart/repo reference.

4. Determine intent:
   - **Misconfiguration** — an internal Git/Helm mirror or registry was
     referenced by its private address. Either route it through an
     allowed public endpoint or have an operator explicitly accept the
     risk out-of-band; the guard in `pkg/security/netguard` has no
     allowlist override.
   - **Possible probing** — the resolved URL has no plausible operator
     origin (e.g. link-local or cloud metadata addresses such as
     `169.254.169.254`). Treat as a potential SSRF attempt: check which
     MCP client/credential issued the request and whether other blocked
     attempts cluster around the same caller.

5. This alert fires on any non-zero count in a 15m window (not a ratio),
   so a single occurrence does not necessarily indicate an ongoing
   problem — confirm via step 2 whether attempts are repeating before
   escalating.

---

## Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)

**Symptom:** The `MCPServerProtocolErrors` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. At least one JSON-RPC request was replied to with a protocol
error (`-32700` parse, `-32601` unknown method, `-32602` invalid
params, or an "Unknown tool" registry-miss reply) before any tool
handler ran.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Identify which kind is firing:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep mcpserver_protocol_errors_total
   ```
   `mcpserver_protocol_errors_total{kind}` reports counts per closed kind:
   - `parse_error` - the request line was not valid JSON at all.
   - `unknown_method` - the JSON decoded, but the method matched no known
     MCP method.
   - `invalid_params` - a `tools/call` whose `params` did not decode into
     the expected shape.
   - `unknown_tool` - a decoded `tools/call` whose `name` matched no
     registered tool.

3. Interpret each kind:
   - **`parse_error`** - usually a misbehaving or hand-rolled client, or
     something other than an MCP client writing to the server's stdin
     (e.g. a health check, a human, or a load balancer probe). The
     structured `mcp request parse error` log line (verbosity 2, see
     [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>)) records
     the `encoding/json` error message, which never embeds the raw line,
     so it is safe to log and read.
   - **`unknown_method`** - typically a protocol-version or
     client-library mismatch: the client is calling a method this server
     does not implement (renamed, removed, or added in a newer spec
     revision). The `-32601` reply the client received names the method,
     so the client-side error log identifies the exact method string.
     This kind can also indicate a probing attempt against the stdio
     transport.
   - **`invalid_params`** - the client is well-formed but sends a
     `tools/call` whose `params` do not match the expected schema (e.g.
     after a tool's argument schema changed). The failing tool name is
     not recorded in this metric (the label set is closed to the error
     kind), so correlate with the client's request log.
   - **`unknown_tool`** - the client is well-formed and reaching
     `tools/call`, but names a tool this server does not register:
     client/registry version skew (a client built against an older or
     newer tool set), a tool removed or renamed in this server, or an
     LLM-driven client hallucinating a tool name. The reply the client
     received names the requested tool (`Unknown tool: <name>` - note
     `kubestellar-ops` replies with code `-32602` while
     `kubestellar-deploy` replies with `-32601`), so the client-side
     error log identifies the exact tool string; cross-reference it
     against `tools/list` on this server to see what is actually
     registered. The tool name is not recorded in this metric (the label
     set is closed to the error kind).

4. Why this is a separate alert from `MCPServerHighToolErrorRate`: these
   requests never reach tool dispatch, so they are absent from
   `mcpserver_tool_calls_total` entirely - a client stuck sending only
   protocol errors produces **zero** tool-call series and every
   error-rate ratio over tool-call volume is undefined/silent while the
   process and its `/metrics` endpoint stay healthy (which also means
   `MCPServerScrapeTargetDown` does not fire). Treat this alert as the
   "client is talking to us but cannot make a single valid request"
   signal.

5. This alert fires on any non-zero count in a 15m window (not a ratio),
   so a single occurrence does not necessarily indicate an ongoing
   problem - confirm via step 2 whether the count keeps rising before
   escalating.

---

## Diagnosing Response Write Failures

**Symptom:** The `MCPServerResponseWriteFailures` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. At least one JSON-RPC response could not be written to the
stdio transport: a closed pipe after the MCP client exited, or EPIPE
from a crashed client. (The same incident on a build that predates the
SIGPIPE registration surfaces instead as exit code 141 / signal 13 under
a process supervisor - see step 5.)

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Confirm the counter and its trend:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep mcpserver_response_write_failures_total
   ```
   A count that keeps rising while the process serves requests means
   every response is being lost. The counter is reachable because both
   binaries register SIGPIPE notification while the MCP server runs: on
   fd 1 an EPIPE write would otherwise be turned into a SIGPIPE the Go
   runtime handles by killing the process, before the counter's
   increment site ever runs - so without that registration the observable
   shape of a dead client is a process that exits 141 (signal 13) with
   the counter still at zero, which no `mcpserver_*` metric sees because
   the process is gone. With the registration, the write returns
   `write /dev/stdout: broken pipe` to the loop, each lost response is
   counted, and the loop keeps running until stdin reaches EOF (the
   client closing its write side) or a read error ends `Run` - the
   counter usually stops rising around then, not because writes started
   succeeding.

3. Check whether the MCP client process that spawned this server is
   still alive. The stdio transport has the server and the client as the
   two pipe endpoints; a write failure on this side almost always means
   the other endpoint went away:
   ```bash
   # server side: who is holding stdin/stdout open?
   ps -o pid,ppid,stat,cmd -p $(pidof kubestellar-ops)
   # is the parent (the client that spawned us) still running?
   ps -p $(ps -o ppid= -p $(pidof kubestellar-ops))
   ```
   A parent that has exited while the server is held up by a supervisor
   that only restarts on process exit is the canonical shape of this
   alert: the server looks perfectly healthy in every `mcpserver_tool_*`
   series (it is still reading and dispatching requests successfully
   from its own point of view) while serving zero clients.

4. Why this is a separate alert from every other rule in the file: a
   broken transport is the one failure mode in which
   `mcpserver_tool_calls_total` keeps recording `status="success"` -
   the tool handler ran and returned; only the response write failed -
   so every ratio-based SLO 1 alert stays silent by construction (the
   numerator never moves). `MCPServerScrapeTargetDown` cannot see it
   either: it watches the `/metrics` HTTP listener, not the stdio
   transport. Treat this alert as the "the client is gone" signal.

5. Recovery depends on how the server is being run:
   - **Directly by an MCP client (the documented mode):** the client
     exiting normally also closes the pipe; if the server keeps running
     afterward, the wrapper that spawned it did not tie its lifetime to
     the client's. Fix the wrapper (tie the server's lifetime to the
     client process) rather than the server.
   - **Under a process supervisor:** stop or restart the server; it
     cannot serve any client on a broken pipe, and its state is
     stateless between requests (see [Diagnosing Silent
     Failures](<operations.md#diagnosing-silent-failures>)), so a restart is safe.
     If the supervisor instead records the server exiting with code 141
     (or `SIGPIPE`/signal 13) in a restart loop, the process predates
     the SIGPIPE registration (both binaries register it only while the
     MCP server runs): upgrade to a build that registers it, and treat
     those restart-loop exits as the same dead-client incident this
     section triages - the counter was simply not reachable yet.

6. This alert fires on any non-zero count in a 15m window (not a ratio),
   mirroring `MCPServerProtocolErrors`: the failure mode is "the client
   is gone", not "N% of calls failed", so a ratio over tool-call volume
   would be the wrong shape (and would stay silent at low traffic).

---

