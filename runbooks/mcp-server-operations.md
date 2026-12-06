# MCP Server Operations Runbook

**Service:** `kubestellar-ops --mcp-server` (kubestellar-mcp)  
**Transport:** stdio (stdin/stdout JSON-RPC)  
**Container image:** `ghcr.io/kubestellar/kubestellar-mcp`

---

## Table of Contents

1. [Overview](#overview)
2. [Starting and Stopping](#starting-and-stopping)
3. [Cluster Discovery Failures](#cluster-discovery-failures)
4. [Credential Rotation](#credential-rotation)
5. [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss)
6. [Container Health Verification](#container-health-verification)
7. [Diagnosing Silent Failures](#diagnosing-silent-failures)
8. [Using the Metrics Endpoint](#using-the-metrics-endpoint)
9. [Diagnosing a Scrape Target Outage](#diagnosing-a-scrape-target-outage)
10. [Diagnosing High Tool Error Rate or Latency](#diagnosing-high-tool-error-rate-or-latency)
11. [Diagnosing High AI Provider Query Error Rate or Latency](#diagnosing-high-ai-provider-query-error-rate-or-latency)
12. [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency)
13. [Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency](#diagnosing-high-gitops-sync-failure-rate-or-multi-cluster-fan-out-failureslatency)
14. [Diagnosing Blocked-IP (SSRF Guard) Attempts](#diagnosing-blocked-ip-ssrf-guard-attempts)
15. [Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)](#diagnosing-protocol-errors-parse-unknown-method-invalid-params)
16. [Diagnosing Response Write Failures](#diagnosing-response-write-failures)
17. [Detecting a Failed Scheduled Workflow (Security Scans, Stale Triage, Release, Build/Test)](#detecting-a-failed-scheduled-workflow-security-scans-stale-triage-release-buildtest)
18. [Detecting a Broken PR-Gating Check (pull_request_target startup_failure)](#detecting-a-broken-pr-gating-check-pull_request_target-startup_failure), including [correlated startup_failure bursts across all pull_request_target workflows](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
19. [Escalation](#escalation)
20. [Release Rollback](release-rollback.md) (separate runbook, for a bad automated nightly/weekly release)

---

## Overview

`kubestellar-ops` runs as a Model Context Protocol (MCP) server over stdio. It receives JSON-RPC requests on stdin and writes responses to stdout. It discovers Kubernetes clusters from the kubeconfig file or environment, and routes diagnostic, RBAC, drift, policy, and workload queries to the appropriate cluster API servers.

**Key binaries:**
- `kubestellar-ops` — MCP server and CLI diagnostics tool
- `kubestellar-deploy` — GitOps deployment tool

**Kubeconfig location:** `$KUBECONFIG` or `~/.kube/config` (default)

---

## Starting and Stopping

### Start (Docker)

```bash
docker run --rm -i \
  -v "$HOME/.kube:/home/nonroot/.kube:ro" \
  ghcr.io/kubestellar/kubestellar-mcp:latest
```

### Start (binary)

```bash
kubestellar-ops --mcp-server
```

### Start with explicit kubeconfig

```bash
kubestellar-ops --mcp-server --kubeconfig /path/to/kubeconfig
```

### Stop

Send `SIGTERM` or `SIGINT` to the process. The server performs a graceful shutdown:

```bash
kill -TERM <pid>
```

In Docker:

```bash
docker stop <container_id>
```

---

## Cluster Discovery Failures

**Symptom:** MCP tools return "no clusters found" or "failed to discover clusters".

### Diagnosis steps

1. Verify the kubeconfig is mounted/accessible:
   ```bash
   kubestellar-ops clusters list
   ```

2. Check for expired credentials:
   ```bash
   kubectl --context <context-name> get nodes
   ```
   If this returns an auth error, credentials need rotation (see [Credential Rotation](#credential-rotation)).

3. Check cluster reachability:
   ```bash
   kubestellar-ops clusters health --all-clusters
   ```

4. Inspect the kubeconfig for correct context names:
   ```bash
   kubectl config get-contexts
   ```

5. Check process logs for a dangling-context warning. A context is silently
   excluded from discovery (not an error, no metric) when its referenced
   `Cluster` entry is missing from the kubeconfig — both `kubestellar-ops`
   (`pkg/cluster/discovery.go`) and `kubestellar-deploy`
   (`pkg/multicluster/client.go`) log this identically via `klog`:
   ```
   skipping context "<context-name>": referenced cluster "<cluster-name>" not found in kubeconfig
   ```
   If this appears for a context you expect to see in tool results, the
   kubeconfig's `clusters:` section is missing or misnames the entry that
   `contexts:` points to — fix the kubeconfig rather than treating it as a
   cluster-reachability issue.

### Recovery

- If credentials are expired: follow [Credential Rotation](#credential-rotation).
- If a cluster API server is unreachable: coordinate with the cluster owner; the MCP server will continue serving other clusters.
- If kubeconfig is malformed: replace with a valid kubeconfig and restart the server.
- If a dangling-context warning appears: correct the kubeconfig's `clusters:`/`contexts:` mismatch and restart the server; no partial-outage handling applies since the context was never usable.

---

## Credential Rotation

**When:** Kubeconfig credentials expire or are revoked.

### Steps

1. Obtain new credentials from your cluster provider or identity system.

2. Update the kubeconfig:
   ```bash
   # Example: renew a kubeadm token
   kubeadm token create --print-join-command

   # Example: refresh a cloud provider credential
   aws eks update-kubeconfig --name <cluster-name> --region <region>
   gcloud container clusters get-credentials <cluster-name> --region <region>
   az aks get-credentials --resource-group <rg> --name <cluster-name>
   ```

3. Verify the new credentials:
   ```bash
   kubectl --context <context-name> get nodes
   ```

4. Restart the MCP server to pick up the updated kubeconfig:
   ```bash
   # Docker
   docker stop <container_id>
   docker run --rm -i -v "$HOME/.kube:/home/nonroot/.kube:ro" ghcr.io/kubestellar/kubestellar-mcp:latest

   # Binary
   kill -TERM <pid>
   kubestellar-ops --mcp-server &
   ```

---

## Multi-Cluster Connectivity Loss

**Symptom:** Some clusters are unreachable; MCP tools return errors for specific clusters.

> **Note:** `mcpserver_active_clusters` / `MCPServerActiveClustersDroppedToZero` only reflects `kubestellar-deploy`'s reachable-cluster count (see [`docs/slo.md`](../docs/slo.md) and [`docs/alerts/README.md`](../docs/alerts/README.md)). For `kubestellar-ops`, use the CLI checks below instead — the metric is never populated for that binary.

### Diagnosis

```bash
# Check health of all clusters
kubestellar-ops clusters health --all-clusters

# Check a specific cluster
kubestellar-ops clusters health --context <context-name>
```

### Recovery options

| Scenario | Action |
|----------|--------|
| Single cluster API server down | Wait for recovery; MCP continues serving other clusters |
| Network partition | Restore network path between MCP host and cluster API server |
| Credentials expired for one cluster | Rotate that cluster's credentials (see above) |
| Kubeconfig context removed | Re-add context to kubeconfig and restart server |

The MCP server is designed to continue serving requests for healthy clusters when some clusters are unavailable. Errors are scoped per-cluster in tool responses.

---

## Container Health Verification

The container runs as a non-root user (`nonroot:65532`). The MCP server uses stdio transport by default, with no HTTP endpoint to probe unless an operator has explicitly started it with `--metrics-addr` (see `docs/slo.md`). Use the following to verify the container is alive and responsive:

### Check the process is running

```bash
docker inspect <container_id> --format '{{.State.Status}}'
# Expected: running

docker exec <container_id> ps aux | grep kubestellar-ops
```

### Check the exit code after unexpected termination

```bash
docker inspect <container_id> --format '{{.State.ExitCode}}'
```

### Verify stdin/stdout connectivity

If integrating with an MCP client (e.g., Claude Code), check that the client reports the server as connected. A connected server responds to `initialize` requests within 5 seconds under normal load.

### Optional HTTP liveness check (when `--metrics-addr` is set)

If the server was started with `--metrics-addr`, it also serves a lightweight `/healthz` liveness endpoint alongside `/metrics`:

```bash
curl -sf http://<metrics-addr>/healthz
# Expected: HTTP 200, body "ok"
```

`/healthz` only confirms the HTTP listener/process is alive (no clusters or downstream dependencies are checked) — it is not a substitute for the tool-level diagnostics above. When `--metrics-addr` is not set, this endpoint does not exist and the process/exit-code checks above are the only options.

---

## Diagnosing Silent Failures

**Symptom:** Server process is running but tools return no output or unexpected errors.

### Steps

1. Check for panics in container logs:
   ```bash
   docker logs <container_id> 2>&1 | grep -i "panic\|fatal\|error"
   ```

2. Run a direct diagnostic query (binary mode):
   ```bash
   kubestellar-ops clusters list
   kubestellar-ops clusters health --all-clusters
   ```

3. Check Go runtime environment:
   ```bash
   # Ensure GOMAXPROCS is not set to 0
   docker exec <container_id> env | grep GOMAXPROCS
   ```

4. Check kubeconfig permissions inside the container:
   ```bash
   docker exec <container_id> ls -la /home/nonroot/.kube/config
   ```

5. If the server hangs on requests: restart it. The MCP server is stateless between requests; restarts are safe.

6. If `--metrics-addr` was set for this run, check `mcpserver_tool_errors_total` and `mcpserver_tool_calls_total` (see [Using the Metrics Endpoint](#using-the-metrics-endpoint) below) to see whether failures are concentrated on a specific tool, cluster, or `error_kind` before digging into logs further.

7. Each `"tool call succeeded"`/`"tool call failed"` structured log line from `InstrumentToolCall` (`pkg/mcp/rpcloop/instrument.go`) carries `trace_id`/`span_id` fields alongside `tool`, `cluster`, and `duration`. If an operator has wired a real `TracerProvider` (this package uses OpenTelemetry's default no-op provider otherwise, in which case both IDs log as the fixed all-zero hex string and carry no correlation value), use these IDs to pivot from a failing log line to its matching exported span/trace for request-scoped context before falling back to the tool/cluster/error_kind breakdown in step 6.

---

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
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
and the SLOs in [`docs/slo.md`](../docs/slo.md) would blend `kubestellar-ops`
diagnostic traffic with `kubestellar-deploy` GitOps/blue-green-deploy
traffic, masking a real outage in one binary with healthy volume from the
other. See the "Scope note" in `docs/slo.md` for which SLOs are shared and
which are `kubestellar-ops`-specific, and see
["Example scrape config separating the two binaries by `job`"](../docs/alerts/README.md)
in `docs/alerts/README.md` for a copy-pasteable `scrape_configs` snippet.

### What to look for

- `mcpserver_tool_calls_total{tool,cluster,status}` — call volume and success/error split per tool and cluster.
- `mcpserver_tool_errors_total{tool,cluster,error_kind}` — error volume by tool, cluster, and a closed `error_kind` enum.
- `mcpserver_tool_duration_seconds{tool,cluster}` — latency histogram; compare against [SLO 1/2](../docs/slo.md) targets.
- `mcpserver_discovery_latency_seconds` — the [SLO 2](../docs/slo.md) SLI measured directly: time from `initialize` request receipt to the first `tools/list` response, recorded once per connection by `pkg/mcp/rpcloop.DiscoveryTimer` (unlike `mcpserver_tool_duration_seconds` above, which aggregates every tool call and only approximates SLO 2); watch alongside `MCPServerHighDiscoveryLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High Tool Error Rate or Latency](#diagnosing-high-tool-error-rate-or-latency) when it fires.
- `mcpserver_active_clusters` — reachable cluster count from the most recent discovery; a sudden drop indicates connectivity loss (see [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss)). **`kubestellar-deploy`-only:** this gauge is set by `multicluster.Executor`'s entry points (`pkg/multicluster/executor.go`) from the result of cluster discovery — the all-clusters fan-out (`executeAll`), the explicit-cluster fan-out (`ExecuteOnSelected`), and the single-cluster leg (`executeSingle`) all publish the discovered count, so explicit-cluster-only sessions keep it current (issue #1422). Only `kubestellar-deploy` constructs an Executor. `kubestellar-ops` never calls `metrics.SetActiveClusters`, so on a `kubestellar-ops` target it never leaves 0 — do not use it or `MCPServerActiveClustersDroppedToZero` to monitor a `kubestellar-ops` deployment (see [`docs/slo.md`](../docs/slo.md)).
- `mcpserver_ai_query_total{provider,status}` / `mcpserver_ai_query_duration_seconds{provider}` — AI provider query volume, outcome, and latency (see `pkg/ai/claude/client.go`); watch alongside `MCPServerHighAIQueryErrorRate` in [`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml).
- `mcpserver_ai_query_errors_total{provider,error_kind}` — AI provider query error volume, classified by the same closed `error_kind` enum as `mcpserver_tool_errors_total`, plus an AI-specific `ai_api` kind for non-2xx provider responses (see `pkg/ai/claude/client.go`); use to tell a local/timeout failure apart from a provider-side rejection before escalating.
- `mcpserver_gitops_sync_total{cluster,action}` / `mcpserver_gitops_sync_duration_seconds{cluster}` — GitOps sync resource outcomes (`created`/`updated`/`unchanged`/`failed`/`skipped`) and latency per cluster (see `pkg/gitops/sync.go`); watch alongside `MCPServerHighGitOpsSyncFailureRate` and `MCPServerHighGitOpsSyncLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency) if the latter fires.
- `mcpserver_multicluster_operation_total{cluster,status}` / `mcpserver_multicluster_operation_duration_seconds{cluster}` — per-cluster outcomes and latency of multi-cluster fan-out operations (`pkg/multicluster.Executor`'s `executeAcrossClusters`); `kubestellar-deploy`-only (only it constructs an Executor), and a fan-out call's overall `mcpserver_tool_calls_total` entry records `cluster="none"`, so this is the only place per-cluster success/failure is observable for those calls. A slow cluster can still record `status="success"`, so the duration histogram surfaces what the outcome counter cannot. Watch alongside `MCPServerHighMulticlusterOperationFailureRate` and `MCPServerHighMulticlusterOperationLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency](#diagnosing-high-gitops-sync-failure-rate-or-multi-cluster-fan-out-failureslatency) when either fires.
- `mcpserver_gitops_drift_total{cluster,drift_type}` / `mcpserver_gitops_drift_duration_seconds{cluster}` — detected drift count (`missing`/`modified`) and detection latency per cluster (see `pkg/gitops/drift.go`). **Caveat:** unlike `mcpserver_gitops_sync_total`, there is no count/rate `MCPServer*` alert for `mcpserver_gitops_drift_total` itself (though `MCPServerHighGitOpsDriftLatencyP95` does cover its latency — see [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency)), and resource-check errors during drift detection (API errors, RBAC denials in `checkResource`) are recorded as `drift_type="missing"` with no distinct label — do not treat a `missing` count spike as confirmed drift without also checking for `gitops drift check failed` log lines (see [`docs/alerts/README.md`](../docs/alerts/README.md)).
- `mcpserver_protocol_errors_total{kind}` - JSON-RPC requests rejected before tool dispatch, by closed kind (`parse_error` for `-32700`, `unknown_method` for `-32601`, `invalid_params` for `-32602`, `unknown_tool` for a decoded `tools/call` naming no registered tool; recorded by `pkg/mcp/rpcloop` and both servers' `handleToolsCall`). These never appear in `mcpserver_tool_calls_total`, so a non-zero count here with zero tool-call traffic means a client is connected but cannot make a single valid request - see [Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)](#diagnosing-protocol-errors-parse-unknown-method-invalid-params) when `MCPServerProtocolErrors` fires.
- `mcpserver_response_write_failures_total` — JSON-RPC responses that failed to write to the stdio transport, counted by `rpcloop.SendResponse` itself (the single shared write point in both binaries). The only metrics-visible signal of a broken transport: the server keeps dispatching, so every `mcpserver_tool_calls_total` series keeps recording `status="success"` while each response is lost, and every ratio-based SLO 1 alert stays silent by construction. A single series per process, no labels (the transport is stdio-only and per-server). See [Diagnosing Response Write Failures](#diagnosing-response-write-failures) when `MCPServerResponseWriteFailures` fires.

- `mcpserver_exec_fanout_total{domain,cluster,status}` / `mcpserver_exec_fanout_duration_seconds{domain,cluster}` — per-cluster outcomes and latency of the exec-based fan-out tools (`helm_install`/`helm_uninstall`/`helm_rollback`, `kustomize_apply`/`kustomize_delete`; `kubestellar-deploy`-only, see `pkg/deploy/mcp/helm` and `pkg/deploy/mcp/kustomize`). These tools report per-cluster failures inside successful tool responses, so a failing cluster never appears in `mcpserver_tool_calls_total{status="error"}` — watch alongside `MCPServerHighExecFanoutFailureRate` and `MCPServerHighExecFanoutLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High Exec Fan-Out Failure Rate or Latency](#diagnosing-high-exec-fan-out-failure-rate-or-latency) when either fires.

### Dashboard

A ready-to-import Grafana dashboard for these metrics is at
[`docs/dashboards/mcpserver-overview.json`](../docs/dashboards/mcpserver-overview.json)
(see [`docs/dashboards/README.md`](../docs/dashboards/README.md)). It requires a
Prometheus instance already scraping this server's `/metrics` endpoint — no
scrape config or backend is bundled with this repository.

---

## Diagnosing High Exec Fan-Out Failure Rate or Latency

**Symptom:** The `MCPServerHighExecFanoutFailureRate` or
`MCPServerHighExecFanoutLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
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
   Loss](#multi-cluster-connectivity-loss) before assuming the releases
   are gone.

6. If the affected cluster is unreachable or degraded, follow
   [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss).

7. If failures/latency span multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade and whether the `helm` /
   `kubectl` binaries on the server's PATH changed (an exec-based fan-out
   failure across all clusters is more likely a broken binary than a
   broken cluster), then follow [Diagnosing Silent
   Failures](#diagnosing-silent-failures) for panic/log inspection.

---

## Diagnosing a Scrape Target Outage

**Symptom:** The `MCPServerScrapeTargetDown` alert in
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml) has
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
[`docs/alerts/README.md`](../docs/alerts/README.md). If the alert fired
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
   See [Container Health Verification](#container-health-verification) for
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
   Failures](#diagnosing-silent-failures)).

4. If the process is gone or hung, restart it — the MCP server is
   stateless between requests, so restarts are safe (see [Starting and
   Stopping](#starting-and-stopping)).

5. Once the endpoint is reachable again, confirm the alert clears and check
   whether any of the ratio/gauge alerts above (`MCPServerHighToolErrorRate`,
   `MCPServerActiveClustersDroppedToZero`, etc.) also fire once fresh data
   arrives — the outage window may have hidden a real error-rate or
   connectivity regression.

---

## Diagnosing High Tool Error Rate or Latency

**Symptom:** The `MCPServerHighToolErrorRate` or `MCPServerHighToolLatencyP95`
alert in [`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
has fired (see [SLO 1/2](../docs/slo.md)).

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
   [Cluster Discovery Failures](#cluster-discovery-failures) for the
   handshake-side triage path.

3. If errors/latency are concentrated on one cluster:
   ```bash
   kubectl --context <context-name> get --raw='/readyz?verbose'
   ```
   A slow or degraded cluster API server is excluded from the SLO 1 error
   budget (see [SLO 1 exclusions](../docs/slo.md#slis-and-slos)), but still
   merits following up with that cluster's owner.

4. If errors/latency span multiple clusters and tools: check for a recent
   `kubestellar-ops` binary/image upgrade, and follow
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for panic/log
   inspection.

5. If `error_kind` shows a concentration of `timeout`: confirm the target
   cluster is reachable at all per
   [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss).

---

## Diagnosing High AI Provider Query Error Rate or Latency

**Symptom:** The `MCPServerHighAIQueryErrorRate` or
`MCPServerHighAIQueryLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
has fired (see [SLO 5](../docs/slo.md)). Note that these two alerts are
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
   Cross-reference with [Diagnosing Silent Failures](#diagnosing-silent-failures)
   for panic/log inspection if errors span all providers.

5. Per [SLO 5 exclusions](../docs/slo.md#slo-5--ai-provider-query-availability),
   failures attributable to the underlying cluster/API server rather than
   the AI provider integration itself are excluded from this SLO, but still
   merit follow-up via [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss)
   if relevant.

---

## Diagnosing High GitOps Sync or Drift-Detection Latency

**Symptom:** The `MCPServerHighGitOpsSyncLatencyP95` or
`MCPServerHighGitOpsDriftLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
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
   [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss) if
   it is unreachable or degraded.

4. For sync latency specifically: a stalled sync can still eventually
   succeed, so `MCPServerHighGitOpsSyncFailureRate` may not have fired —
   treat this alert as an independent early-warning signal, not just a
   precursor to failures.

5. For drift-detection latency: cross-reference `gitops drift check
   failed` log lines (see
   [`docs/alerts/README.md`](../docs/alerts/README.md)'s note on
   `mcpserver_gitops_drift_total`) — a slow drift check against a
   degraded cluster can also surface as elevated `missing` counts from
   `checkResource` errors, not just elevated latency.

6. If latency spans multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade, and follow
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for
   panic/log inspection.

---

## Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency

**Symptom:** The `MCPServerHighGitOpsSyncFailureRate`,
`MCPServerHighMulticlusterOperationFailureRate`, or
`MCPServerHighMulticlusterOperationLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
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
   [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss).

7. If failures/latency span multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade, and follow
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for
   panic/log inspection.

---

## Diagnosing Blocked-IP (SSRF Guard) Attempts

**Symptom:** The `MCPServerBlockedIPAttempts` alert in
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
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
   line (see [Diagnosing Silent Failures](#diagnosing-silent-failures) for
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
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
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
     [Diagnosing Silent Failures](#diagnosing-silent-failures)) records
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
[`docs/alerts/mcpserver-rules.yaml`](../docs/alerts/mcpserver-rules.yaml)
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
     Failures](#diagnosing-silent-failures)), so a restart is safe.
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

## Detecting a Failed Scheduled Workflow (Security Scans, Stale Triage, Release, Build/Test)

**Symptom:** No symptom is surfaced automatically — this is the problem. `codeql.yml`
(weekly, Monday 04:00 UTC), `scorecard.yml` (weekly, Monday 06:00 UTC),
`stale.yml` (daily, midnight UTC), `release.yml` (nightly 05:00 UTC and
weekly Sunday 05:00 UTC), `build-test.yml` (daily, 06:00 UTC), and
`fuzz.yml` (weekly, Sunday 07:00 UTC) all run unattended on a cron schedule
in addition to their other triggers. A seventh scheduled workflow,
`actionlint.yml` (weekly, Monday 12:00 UTC), is **not auto-alerted**: it has
no `notify` job and is not in `alert-canary.yml`'s watched set, so a failed
or stopped weekly run is visible only as a red X in the Actions tab (see
safeguard 10 below; the replacement text is carried by the folded
[operations] finding in kubestellar-mcp#1432, which supersedes the
actionlint half of the keyword-closed kubestellar-mcp#1425). An eighth,
`alert-canary.yml`
itself (daily, 08:00 UTC), is likewise **not auto-alerted**: it is the
watcher, and watching the watcher is explicitly out of scope (#1432, "Not
in scope"); its manual backstop is safeguard 2's run check plus the
spot-check in item 8. A ninth, `startup-failure-patrol.yml` (daily, 08:13
UTC), is **not auto-alerted** in the notify-job sense (it has no `notify`
job), but it is self-signaling: it is itself a detector (the
`pull_request_target` `startup_failure` burst patrol, incident-class
section below), it files or comments on its own tracking issue when it
finds a burst, and it exits non-zero on a dead query so a broken patrol
run shows red in the Actions tab rather than reporting a false
all-clear. For the six auto-alerted
workflows,
`release.yml`'s `notify` job (as of
[#865](https://github.com/kubestellar/kubestellar-mcp/issues/865)) and
`build-test.yml`'s `notify` job (as of
[#1216](https://github.com/kubestellar/kubestellar-mcp/pull/1216), closing
[#1214](https://github.com/kubestellar/kubestellar-mcp/issues/1214)) now
have an `if: failure()`-equivalent step that opens an alert-labeled issue
on a failed *scheduled* run; `codeql.yml`, `scorecard.yml`, and `stale.yml`
now have `notify` jobs too
([#1262](https://github.com/kubestellar/kubestellar-mcp/issues/1262), superseding
#730/#753, which were closed by a doc-only PR); `fuzz.yml` now has a `notify` job that opens
a `fuzz-alert` issue
([#1241](https://github.com/kubestellar/kubestellar-mcp/issues/1241)), so a failed scheduled run of any of the six
opens an issue automatically. `build-test.yml`'s daily run was
a particularly important case before #1216: per `docs/slo.md` "Alerting
Guidance", it is the only automated check that re-validates SLO 2
(Cluster Discovery Latency) and SLO 4 (Tool-Call Accuracy) against
environmental drift during windows with no commits — a silent failure
there would mean that drift-detection signal goes dark with no one aware
of it. `fuzz.yml`'s weekly run is similarly the only automated check
continuously exercising every `FuzzXxx` target the fuzz matrix pins
(`FuzzValidateRepoURL`, `FuzzValidateBranchName`,
`FuzzValidateHelmIdentifier`, `FuzzValidateHelmSetKey`,
`FuzzValidateHelmSetValue`, `FuzzValidateHelmVersion`,
`FuzzValidateHelmTimeout`, `FuzzValidateNamespace`,
`FuzzSanitizeControlChars`, and `FuzzIsBlockedIP`; the authoritative list
is the matrix in `.github/workflows/fuzz.yml`, kept in sync with the Go
source by `scripts/check-fuzz-matrix-completeness.sh --strict` in
`build-test.yml`) against newly generated inputs — a silent
failure there means that input-validation/sanitization regression net is
down with no one aware, for an unbounded number of weeks.

### Manual safeguards (scheduled runs of `codeql.yml`, `scorecard.yml`, `stale.yml`, and `fuzz.yml` are now auto-alerted; use these for `workflow_dispatch` runs and as a backstop)

1. **Enable per-repo/per-user "Failed workflows only" notifications:** GitHub
   Settings → Notifications → Actions → "Only notify for failed workflows".
   This surfaces a failed scheduled run in your notification feed without
   needing to poll the Actions tab.
2. **Periodically check scheduled-run status directly:**
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow codeql.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow scorecard.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow stale.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow release.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow fuzz.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow build-test.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow actionlint.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow alert-canary.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow startup-failure-patrol.yml --limit 5
   ```
   A `failure` conclusion on the most recent scheduled (non-push, non-PR,
   non-`workflow_dispatch`) run means the scan/triage did not complete;
   investigate before assuming everything is up to date. `actionlint.yml`
   has no notify job and no canary watch (see safeguard 10), so this manual
   check is the only failure signal it has.
3. **If CodeQL's weekly run has failed silently:** treat `main` as unscanned
   for the affected window. Re-run manually via `workflow_dispatch` once the
   underlying failure (e.g. a toolchain or query-pack change) is fixed, rather
   than waiting for the next Monday's cron.
4. **If Scorecard's weekly run has failed silently:** the public
   supply-chain score badge may be stale rather than reflecting current
   `main`. Do not treat an unexpectedly high/unchanged score as confirmation
   of a clean posture without checking the run actually succeeded.
5. **If `stale.yml`'s daily run has failed silently:** issue/PR staleness
   labeling and auto-closing (delegated to `kubestellar/infra`'s
   `reusable-stale.yml`) has stopped accumulating repo-wide. This runs daily,
   so a silent failure compounds faster than the weekly scans above — check
   run status more frequently, and re-run manually via `workflow_dispatch`
   once the underlying failure is fixed rather than waiting for the next
   midnight cron.
6. **`release.yml`'s scheduled runs are now auto-alerted** (see
   [`runbooks/release-rollback.md`](release-rollback.md) §0), but manual
   `workflow_dispatch` runs are not, so still check those directly:
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow release.yml --limit 5
   ```
   `ghcr-publish.yml` and the Homebrew tap publish step are downstream of a
   successful `release.yml` run, so a `release.yml` failure silently means
   those never fire either. Follow
   [`runbooks/release-rollback.md`](release-rollback.md) if a *bad* (not
   failed) release shipped instead.
7. **`build-test.yml`'s daily scheduled run is now auto-alerted** (since
   [#1216](https://github.com/kubestellar/kubestellar-mcp/pull/1216)): its
   `notify` job opens a `build-test-alert`-labeled issue when
   `github.event_name == 'schedule'` and any of `build`,
   `validate-server-json`, `lint`, or `duplication-check` fail, mirroring `release.yml`'s
   pattern. Manual `workflow_dispatch` runs still need a direct check:
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow build-test.yml --limit 5
   ```
   A `failure` conclusion means `go build -v ./...` and/or the integration
   test suite failed outside any code change — e.g. a Go toolchain update, a
   transitive dependency regression, or a flaky `envtest` binary. Per
   `docs/slo.md` "Alerting Guidance", this run is the only mechanism
   re-validating SLO 2 (Cluster Discovery Latency) and SLO 4 (Tool-Call
   Accuracy) against environmental drift during windows with no commits.
8. **The `notify` jobs in `build-test.yml`, `release.yml`, `fuzz.yml`, `codeql.yml`,
   `scorecard.yml`, and `stale.yml` would otherwise be unmonitored**: if a
   `notify` job's own `github-script` step errors — a token-permission
   change, an Actions API change, a typo introduced in a future edit — it can
   fail silently and the scheduled-run-failure alert for that workflow stops
   firing with no one aware, the same "no symptom surfaced" problem `notify`
   exists to prevent. `kubestellar/homebrew-tap` closed the equivalent gap for
   its own alerting via an `alert-canary.yml` workflow
   ([homebrew-tap#709](https://github.com/kubestellar/homebrew-tap/pull/709));
   this repo now has `.github/workflows/alert-canary.yml` (added in #1245 for
   `build-test.yml`/`release.yml`/`fuzz.yml`, extended in #1264 to also cover
   `codeql.yml`/`scorecard.yml`/`stale.yml`), which runs daily, checks the
   `notify` job of the latest scheduled run of all six workflows, and files
   an `alert-canary` issue if one failed. To spot-check manually:
   ```bash
   gh run view --repo kubestellar/kubestellar-mcp --job <job-id>  # notify job from the latest scheduled run
   ```
   A `failure` conclusion on `notify` itself (not just on `build`/`lint`/etc.)
   means the alert step broke, not just the thing it was watching.
   The canary as merged checks only the *conclusion* of the newest
   scheduled run's `notify` job, whichever run that happens to be
   (kubestellar-mcp#1432). Two gaps follow from that, both tracked in #1432
   with the exact replacement text for `alert-canary.yml`:
   - **Staleness.** If a watched workflow stops triggering entirely —
     disabled via the Actions UI, its `schedule:` trigger dropped in a
     refactor, or GitHub's 60-day inactivity auto-disable of scheduled
     workflows — its newest run stays the last one before the stop, that
     run's `notify` conclusion stays `success` forever, and the canary
     keeps exiting green while the safety net is dark. The canary's own
     log makes this easy to miss: on 2026-12-05 it printed
     `fuzz.yml ... notify job conclusion: success` for a run created
     2026-11-29 (legitimately, the weekly cron had not come due yet), and
     nothing in the output distinguishes "expected weekly cadence" from
     "stopped two weeks ago". #1432's replacement adds a per-workflow
     staleness leg: the newest scheduled run's age is compared against
     that workflow's cron period plus a 36h grace window, and an overdue
     workflow files a distinct `Alert canary: scheduled run overdue for
     ...` issue.
   - **A run with no `notify` job.** The job-matching expression selects
     `.jobs[] | select(.name == "notify")`, which returns nothing when the
     job is renamed or dropped; the conclusion variable is then empty and
     the failure gate (which tests only for `failure`) treats that as
     healthy. #1432's replacement treats an empty conclusion as a
     `no-notify-job` failure.
   Until that replacement lands, the manual backstop for both gaps is the
   `gh run list --workflow <wf> --event schedule --limit 5` check in
   safeguard 2 above: look at the *created* timestamps, not only the
   conclusions, and confirm each workflow's newest scheduled run is no
   older than its cron period plus a day or two.
9. **If `fuzz.yml`'s weekly run has failed** (auto-alerted via a `fuzz-alert`
   issue, [#1241](https://github.com/kubestellar/kubestellar-mcp/issues/1241)): every target in the
   fuzz matrix (`.github/workflows/fuzz.yml`; see the list in the section
   intro above) has stopped being exercised against
   new inputs for at least a week. A `failure` conclusion can mean either a
   genuine crasher was found (check the uploaded `fuzz-crashers-*` artifact
   on the failed run) or an environmental issue (Go toolchain update,
   runner regression). Re-run manually via `workflow_dispatch` (with an
   explicit `fuzztime` input) once triaged, rather than waiting for the
   next Sunday's cron.
10. **`actionlint.yml`'s weekly scheduled run is not auto-alerted** (see the
   section intro above; the folded [operations] finding in
   kubestellar-mcp#1432, superseding the keyword-closed kubestellar-mcp#1425):
   it has no `notify` job and is not in `alert-canary.yml`'s watched set, so
   its scheduled leg has no
   automated failure signal at all - the `gh run list` check in safeguard 2
   is the only one. That leg is the only automated lint of the workflow
   files themselves against *environmental* drift (a new actionlint release
   tightening a rule, an Actions platform change) rather than against a
   diff: the `push`/`pull_request` legs cover diffs, so a silent weekly
   failure means `main`'s workflows go unlinted for an unbounded number of
   weeks. That folded finding in #1432 carries the exact `notify`-job and
   canary-watch-list replacement text for a workflows-capable lane or a
   human to apply (issue #1425, its original home, was closed by PR #1426's
   `Closes #1425` keyword while this half was still open); until it lands,
   re-run manually via `workflow_dispatch` once triaged, rather
   than waiting for the next Monday 12:00 UTC cron.
11. **The ShellCheck version pin in `shellcheck.yml` can go stale without
   any gate noticing** (kubestellar-mcp#1453): the advisory `Shellcheck`
   job runs a *pinned* ShellCheck (currently `v0.12.0`, the release the
   scripts have been clean under since the #1381/#1431 SC2337 rewrites),
   while `make
   shell-lint` in the required `build` job of `build-test.yml` runs the
   *runner image's* distro ShellCheck. The two gates therefore disagree by
   construction, and both of the disagreement's failure modes are silent:
   a stale pin means the advisory gate is blind to every check new in
   newer releases (the blindness that let three merged PRs reintroduce 11
   pipe-into-grep sites while the pin sat at v0.11.0, #1430), and a runner
   image that moves past the pinned version turns the *required* check red
   on unchanged files - the #1382 incident replayed against a
   merge-gating check. The pin's own comment records the bump contract
   (rewrite the scripts and bump the pin together); the bump to `v0.12.0`
   landed with its comment rewrite in #1454, closing #1453.
   Manual backstop: after any scripts-touching change merges, check that
   the advisory job's log shows the pinned version (`version: vX.Y.Z`) and
   run the pinned release locally over `scripts/*.sh` and
   `scripts/__tests__/*.sh`:
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow shellcheck.yml --limit 3
   gh run view <run-id> --repo kubestellar/kubestellar-mcp --log | grep -E "version: v"
   ```
   `scripts/__tests__/shellcheck-pin-doc-drift.test.sh` fails CI if the
   pin is unpinned to `stable`, if the comment above it loses the bump
   contract, if `make shell-lint` stops watching the same script trees
   the advisory gate watches, or if this paragraph's stated pin and the
   workflow's actual pin drift apart - the last check is
   version-agnostic, so any pin change (the #1454 bump included) must
   carry its runbook edit in the same PR.

## Detecting a Broken PR-Gating Check (`pull_request_target` startup_failure)

**Current status:** fixed since `pr-verifier.yml` was restored to a
self-contained, fork-guarded check in
[#923](https://github.com/kubestellar/kubestellar-mcp/pull/923) (merged
2026-09-17), which removed the dependency on
`kubestellar/infra/.github/workflows/reusable-pr-verifier.yml` entirely —
the workflow no longer has a `uses:` reference that can go missing
upstream. Runs were `success`, not `startup_failure`, until the correlated
cross-repo incident class first hit this repository on 2026-12-04 (see the
[recurrence record](#the-day-did-not-stop-there-recurrence-record): 82 of
82 `pull_request_target` runs that day, all four workflows, zero
successes). This section is
kept because two distinct failure modes produce the same `startup_failure`
conclusion here: a repo-local one (the historical
[#567](https://github.com/kubestellar/kubestellar-mcp/issues/567) /
[#877](https://github.com/kubestellar/kubestellar-mcp/issues/877) class,
recurring if `pr-verifier.yml` is ever changed back to call a reusable
workflow) and a correlated cross-repo one (the
[incident class](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
first observed 2026-12-04). Triage must tell them apart before anything is
changed — see "Diagnosis steps" below.

**Symptom:** Every PR shows a red X on the **PR Verifier** check
(`.github/workflows/pr-verifier.yml`), but the failure is a
`startup_failure` — zero jobs actually run, so no title-format validation
happens at all. This is different from the scheduled-workflow gap above: it
fires on *every* PR (making it highly visible), yet because it fails before
any job starts, reviewers can misread the red X as "the check ran and the
title is wrong" when in fact the check never ran.

**Root cause (of the past repo-local occurrences):** `pr-verifier.yml`'s
only job called a reusable workflow —
`uses: kubestellar/infra/.github/workflows/reusable-pr-verifier.yml@<sha>` —
that did not exist in `kubestellar/infra` at the pinned SHA or at `main`.
This recurred at least twice: first reported and closed via
[#567](https://github.com/kubestellar/kubestellar-mcp/issues/567) (fixed by
re-pinning the `uses:` SHA), then found broken again by the same symptom in
[#877](https://github.com/kubestellar/kubestellar-mcp/issues/877) —
re-pinning the SHA did not help because the target file still didn't exist
at that revision in `infra`. [#923](https://github.com/kubestellar/kubestellar-mcp/pull/923)
resolved this by dropping the reusable-workflow dependency altogether
rather than re-pinning it again. A second, externally caused failure mode
produces the identical conclusion and is documented in the
[incident class](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
subsection below.

### Diagnosis steps

```bash
gh run list --repo kubestellar/kubestellar-mcp --workflow=pr-verifier.yml --limit 5
gh run view <run-id> --repo kubestellar/kubestellar-mcp --log-failed
```

A `startup_failure` conclusion (not `failure`) with "This run likely failed
because of a workflow file issue" means one of two things. **First, check
for the correlated burst class** (see
[Incident class: correlated `startup_failure` bursts across all `pull_request_target` workflows](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
below): if sibling `kubestellar/*` repositories show the same signature in
the same window, the cause is external and no repository change is needed.
**Only if this repository is failing alone** does the repo-local
reusable-workflow explanation apply — but note `pr-verifier.yml` has called
no reusable workflow since #923, so that check only applies if it has since
been changed back; in that case check whether
`kubestellar/infra/.github/workflows/reusable-pr-verifier.yml` exists at
the SHA/ref `pr-verifier.yml` currently points to.

### Interim manual safeguards (if this recurs)

1. **Do not treat the red X as a title-format failure.** Open the run and
   confirm it is `startup_failure` with zero jobs executed before asking a
   contributor to "fix the title" — there may be nothing wrong with it.
2. **Manually validate the PR title** against the Conventional Commits
   pattern this check is supposed to enforce before merging:
   `^(\[(scanner|agent|ci-maintainer|quality|sec-check)\] )?(feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert)(\(.+\))?!?: .+`
3. **If `pr-verifier.yml` has been changed to call a reusable workflow
   again, do not re-pin the `uses:` SHA as a fix without first confirming
   the target file exists at that ref** (`gh api
   repos/kubestellar/infra/contents/.github/workflows/reusable-pr-verifier.yml?ref=<sha>`) —
   this is exactly how the #567 fix silently stopped working again. The
   more durable fix, applied in #923, is to keep the check self-contained
   instead of depending on `kubestellar/infra` at all.

### Incident class: correlated `startup_failure` bursts across all `pull_request_target` workflows

Added after the 2026-12-04 burst on PR
[#1379](https://github.com/kubestellar/kubestellar-mcp/pull/1379) (see
[#1380](https://github.com/kubestellar/kubestellar-mcp/issues/1380) for the
finding and evidence).

**Covered only by the scheduled patrol (`.github/workflows/startup-failure-patrol.yml`).**
The `notify` jobs in
`build-test.yml`, `release.yml`, `fuzz.yml`, `codeql.yml`, `scorecard.yml`,
and `stale.yml` gate on a `failure` conclusion of *scheduled* runs, and
`alert-canary.yml` watches only those `notify` jobs — none of the watched
workflows triggers on `pull_request_target` at all, so the patrol is the
one automated signal for this class. A run that GitHub
rejects before creating any job concludes `startup_failure`, not
`failure`, so this class is invisible to every automated signal in the
repository and is found only by looking at the Actions tab. Four workflows
in this repository trigger on `pull_request_target`: `pr-verifier.yml`,
`greetings.yml`, `ai-fix.yml`, and `copilot-automation.yml` (the
`scripts/__tests__/pr-target-burst-doc-drift.test.sh` drift test pins this
list against the actual workflow files).

#### Observed instance (2026-12-04)

At 03:33:29-30Z on 2026-12-04, all four `pull_request_target` workflows
failed `startup_failure` simultaneously on PR
[#1379](https://github.com/kubestellar/kubestellar-mcp/pull/1379)'s head
`6d9b41a` (branch `telemetry/protocol-error-metrics-1378`):

| Run | Workflow | Created | Conclusion | Jobs |
|-----|----------|---------|------------|------|
| [47260084130](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260084130) | PR Verifier | 03:33:29Z | `startup_failure` | 0 |
| [47260085580](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260085580) | Greetings | 03:33:29Z | `startup_failure` | 0 |
| [47260086916](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260086916) | Copilot PR Automation | 03:33:30Z | `startup_failure` | 0 |
| [47260088221](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260088221) | AI Fix with Copilot | 03:33:30Z | `startup_failure` | 0 |

Every `pull_request`-triggered workflow on the identical head SHA in the
same minute was green: `build-test.yml`
([47260083621](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260083621)),
`codeql.yml` (47260083485), `integration-test.yml` (47260083496),
`dashboard-alert-lint.yml` (47260083492); `copilot-dco.yml` (47260083881)
was skipped by its guard. All four failing runs share the burst signature:
zero jobs (`GET /actions/runs/<id>/jobs` is empty), zero check runs, and
404 on the run-logs endpoint — the run was rejected at parse/dispatch time,
not at a step.

Why this is external, not repo-local:

- `pr-verifier.yml` has been self-contained since #923 (no `uses:` at all),
  so the historical missing-reusable-workflow cause cannot explain its
  `startup_failure`.
- The `kubestellar/infra` pins used by the other three workflows
  (`220beeeb8dae67e2fd8e89338ada8144609fc6ef`) still resolve and still
  contain `reusable-greetings.yml`, `reusable-ai-fix.yml`, and
  `reusable-copilot-automation.yml` with `workflow_call:` triggers
  (verified 2026-12-04).
- The workflow files are byte-identical to the last known-good runs:
  `greetings.yml` last changed in `97a7d74` (#941, 2026-09-18),
  `ai-fix.yml` and `copilot-automation.yml` in `19a108d` (#1258,
  2026-10-11), and `pr-verifier.yml` in `b7caa1a` (#1363, 2026-11-11);
  PR Verifier run 46406463928 (2026-11-30) and Greetings run
  46548532340 (2026-12-01) were both `success` on those exact files.
- Sibling repositories showed the same class in the same window, including
  workflows with no `kubestellar/infra` pin at all: `kubestellar/docs` from
  02:54:36Z (five workflows), `kubestellar/console` from 03:09Z through at
  least 05:41Z (self-contained `hold-issue-guard.yml`,
  `tier-classifier.yml`, `new-contributor-pr-gate.yml`),
  `kubestellar/console-kb` from 02:55:46Z, and
  `kubestellar/console-marketplace` at 04:12:39Z. No `pull_request_target`
  run in any of the five affected repositories has succeeded since
  2026-12-02, while `pull_request`-triggered runs stayed green throughout.

The same incident class is documented for the sibling repositories in
[console-kb PR #3966](https://github.com/kubestellar/console-kb/pull/3966)
and [console-marketplace PR #1072](https://github.com/kubestellar/console-marketplace/pull/1072).

#### The day did not stop there (recurrence record)

Those four runs were the first 28 seconds of an **all-day outage**, not the
whole event. Every `pull_request_target` run in this repository on
2026-12-04 failed `startup_failure` — **82 of 82 runs, zero successes** —
across 16 branches, 03:33:29Z through at least 16:12:26Z (the last run
observed while writing this record; per-workflow totals re-verified from
each workflow's own run page, which paginates more reliably than the
combined all-runs page). Per workflow: PR Verifier 27/27,
Greetings 15/15, AI Fix with Copilot 15/15, Copilot PR Automation 25/25.
No PR event in this repository received a working title-format check,
greeting comment, or Copilot convenience at any point that day, including
the PRs that documented the outage itself — the four runs on the
recording PR's own branch at 16:12:23-26Z are part of the count.

The sharpest discrimination the day produced: **`greetings.yml` ran green
on every `issues` event and failed `startup_failure` on every
`pull_request_target` event, interleaved through the same hours, from the
same file** — 14/14 `success` on `issues` (runs
[47258538885](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47258538885)
through
[47372257304](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47372257304),
last green 16:06:38Z — the issue tracker path never stopped working —
while its 15 `pull_request_target` attempts that day all concluded
`startup_failure`, the last at 16:12:24Z). The same workflow, the same
repository, the same token, differing only in trigger event: whatever
rejected these runs did so on the privileged-trigger dispatch path, not on
anything the repository controls.

Per-branch windows (all runs `startup_failure`, all with the verified
zero-jobs / 404-logs signature):

| Branch | Runs | Window (UTC) |
|--------|------|--------------|
| `telemetry/protocol-error-metrics-1378` (PR #1379) | 4 | 03:33:29-03:33:30 |
| `ops/pr-target-startup-failure-triage` (PR #1381) | 8 | 06:04:42-07:17:23 |
| `outreach/marketplace-preset-count-readme` | 4 | 07:02:04-07:02:05 |
| `scanner/fix-1382-shellcheck-pin` (PR #1385) | 6 | 07:11:55-07:23:17 |
| `strategy/roadmap-v09-refresh` | 6 | 09:30:23-09:31:54 |
| `quality/workloads-error-arms-1389` (PR #1390) | 4 | 09:44:34-09:44:35 |
| `quality/upgrades-status-arms-1391` (PR #1392) | 4 | 09:51:41-09:51:43 |
| `architect/remove-gitops-deadvar` (PR #1395) | 4 | 10:22:53-10:22:54 |
| `quality/audit-error-ladder-1387` (PR #1388) | 15 | 09:39:06-11:11:00 |
| `scanner/fix-1393-rbac-arms` (PR #1396) | 4 | 11:45:53-11:45:54 |
| `telemetry/exec-fanout-metrics-1397` (PR #1398) | 4 | 12:46:04-12:46:05 |
| `guide/changelog-backfill-1401` (PR #1402) | 4 | 13:02:33-13:02:34 |
| `guide/homebrew-migration-fix-1400` (PR #1403) | 7 | 13:05:33-13:08:35 |
| `scanner/fix-1400-docs-gate` (PR #1404) | 4 | 16:03:31-16:03:34 |
| `ops/pr-target-burst-day-recurrence` (PR #1406) | 4 | 16:12:23-16:12:26 |

The burst **outlived the PR that documented it**: PR #1381 merged at
09:16:15Z, and 12 of the 16 affected branches failed after that merge,
most recently all four workflows on PR
[#1406](https://github.com/kubestellar/kubestellar-mcp/pull/1406) — the
PR carrying this very record — at 16:12:23-26Z (runs
[47373312528](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373312528),
[47373315052](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373315052),
[47373318312](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373318312),
[47373321614](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373321614)),
and before that on PR
[#1404](https://github.com/kubestellar/kubestellar-mcp/pull/1404) at
16:03:31-34Z (runs
[47371670941](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371670941),
[47371674113](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371674113),
[47371676661](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371676661),
[47371680296](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371680296)).
PR #1404's own status rollup at that moment carried 11 check runs, every
one from a `pull_request`-triggered workflow (`build`, `lint`,
`integration`, CodeQL, shellcheck, and the rest, green or in progress) and
**zero** from the four failed `pull_request_target` workflows — the
invisibility this section documents, concretely: a contributor or reviewer
looking at that PR page had no signal anything was missing.

Org-wide, the window the sibling bullet above cites ("through at least
05:41Z") was only the morning. Verified 2026-12-04 16:04Z: the burst
remained active **more than 40 hours** after the first org-wide failure
(2026-12-02T23:27:52Z, `Hold Issue Guard` in `kubestellar/console`), with
same-window failures on `kubestellar/console` PR #25242's branch
`scanner/fix-25236-triage-text` at 15:50:54Z, `kubestellar/console-kb` PR
#3993 at 15:40:43Z, `kubestellar/homebrew-tap` PR #821 at 15:40:33Z,
`kubestellar/console-marketplace` at 15:44:41Z, and this repository's PR
#1404 at 16:03:34Z and PR #1406 at 16:12:26Z. Every
`pull_request_target` run since 2026-12-02
23:27:52Z in every checked `kubestellar/*` repository concluded
`startup_failure`; the last successes predate the event (`kubestellar-mcp`
2026-12-01T00:50:46Z, `console` 2026-12-02T05:08:02Z, `docs`
2026-12-01T23:07:23Z, `console-kb` 2026-12-02T06:02:28Z,
`console-marketplace` 2026-12-01T06:28:15Z, `homebrew-tap`
2026-11-30T07:49:54Z), and no repository change anywhere cleared it. The
recalibration of the same event for a sibling repository is
[homebrew-tap issue #817](https://github.com/kubestellar/homebrew-tap/issues/817)
(closed by
[PR #818](https://github.com/kubestellar/homebrew-tap/pull/818)).

#### The burst did not stop there either (Dec 5-7 extension)

The 16:12:26Z bound above was the last run observed while writing the
2026-12-04 record, not the end of the outage. Re-verified 2026-12-07
~01:55 UTC with this repository's own
`scripts/startup_failure_patrol.sh list-runs` (76-hour lookback): the
burst ran on for **three more days**: 199 further `startup_failure` runs
across 33 branches, 2026-12-04T16:19:48Z through 2026-12-07T00:18:59Z
(the newest run observed in this repository; every one still carries the
zero-jobs / 404-logs signature, sampled on the four newest). Per day:
39 on 2026-12-04 after the bound, 68 on 2026-12-05, 88 on 2026-12-06,
4 on 2026-12-07. Per workflow: PR Verifier 72, Copilot PR Automation 63,
AI Fix with Copilot 32, Greetings 32. Still zero `pull_request_target`
successes in this repository since 2026-12-01T00:50:46Z, and the
org-wide condition held across all six `kubestellar/*` repositories
through at least 2026-12-07T01:55:52Z (`Hold Issue Guard` in
`kubestellar/console`), which pushes the org-wide duration to nearly
**100 hours** (98.5, measured from the 2026-12-02T23:27:52Z first
org-wide failure). The classification is unchanged (external,
sibling-correlated; same-minute correlation still true in every sibling,
`pull_request`-triggered checks still green on the affected heads, the
four workflow files still unchanged since `243ff3b`, #1370,
2026-11-16), so response step 2 still applies: no workflow churn. The
2026-12-05 recurrence was also recorded live in
[homebrew-tap issue #867](https://github.com/kubestellar/homebrew-tap/issues/867)
(the org-wide tracker), and this repository's own burst-tracking issue
carrying the 2026-12-07 window is
[#1463](https://github.com/kubestellar/kubestellar-mcp/issues/1463).

The per-branch windows of the extension, all runs `startup_failure`
(branches with 4 runs are a single PR event's four-workflow set):

| Branch | Runs | Window (UTC) |
|--------|------|--------------|
| `telemetry/startup-failure-patrol-1440` (PR #1443) | 22 | 2026-12-06T00:06:23Z..21:13:55Z |
| `telemetry/response-write-failure-metric-1425` | 14 | 2026-12-05T07:23:14Z..19:45:38Z |
| `ops/shellcheck-pin-record-guard2` (PR #1460) | 13 | 2026-12-06T16:40:11Z..21:45:56Z |
| `strategy/changelog-tag-containment-1457` | 8 | 2026-12-06T16:25:13Z..18:36:14Z |
| `telemetry/active-clusters-discovery-publish-1422` | 8 | 2026-12-05T01:10:12Z..01:51:34Z |
| `architect/canary-watch-arm-1444` (PR #1445) | 7 | 2026-12-06T01:55:34Z..06:29:33Z |
| `ops/actionlint-canary-gap-1425` | 7 | 2026-12-05T18:51:56Z..19:04:29Z |
| `ops/canary-staleness-doc-drift-1432` | 7 | 2026-12-05T13:01:00Z..17:46:25Z |
| `ops/goreleaser-skip-upload-1414` | 6 | 2026-12-04T22:39:27Z..23:00:04Z |
| `ops/scrape-down-job-drift-1420` | 6 | 2026-12-05T01:00:27Z..01:04:47Z |
| `ops/shellcheck-pin-drift-guard` | 6 | 2026-12-06T16:24:41Z..16:32:30Z |
| `quality/policy-lifecycle-error-arms` | 6 | 2026-12-05T23:10:14Z..23:17:09Z |
| `scanner/fix-1399-helm-version-timeout` | 6 | 2026-12-04T16:41:09Z..17:04:25Z |
| `sec/fix-argv-property-tests` | 6 | 2026-12-04T19:13:16Z..19:34:56Z |
| `sec/g204-exec-site-ledger` | 6 | 2026-12-04T19:43:29Z..20:38:31Z |
| `ops/pr-target-burst-day-recurrence` (PR #1406) | 3 | 2026-12-04T16:19:48Z..16:20:33Z |
| 17 further branches (4 runs each, one PR event per branch) | 68 | 2026-12-04T17:53:28Z..2026-12-07T00:18:59Z |

The last line's branches are single PR events (`architect/`,
`guide/`, `outreach/`, `quality/`, `scanner/`, `strategy/`, `telemetry/`,
`ci/fix-sc2337-regression` among them), the same four-workflow-per-event
shape the 2026-12-04 table records; they are grouped because a
per-branch row each adds no discrimination the count does not.

The patrol landed mid-extension (merged 2026-12-06T21:32:13Z, after that
day's 08:13 UTC cron slot), so its first scheduled run is
2026-12-07 08:13 UTC, and every run in this extension table predates the
patrol's first window and was found only by running the patrol's own
query manually. That is the coverage gap the patrol closes going
forward, not a retroactive record: the counts above are the API-verified
record of what the burst did while no detector existed.

#### Triage and response

1. **Correlate across sibling repositories before changing anything.** The
   discriminator between this external class and the repo-local classes of
   #567/#877 (and the #940/#968 permission classes) is *same-minute
   correlation across repositories*, not duration or recurrence count:

   ```bash
   for repo in kubestellar-mcp docs console console-kb console-marketplace homebrew-tap; do
     gh api "repos/kubestellar/$repo/actions/runs?per_page=100" \
       --jq '.workflow_runs[] | select(.conclusion=="startup_failure") |
             [.name, .event, .created_at] | @tsv' | sed "s/^/$repo /"
   done
   ```

   Two or more repositories showing `startup_failure` on
   `pull_request_target` workflows in the same window means external:
   **do not churn `.github/workflows/` in response** — there is nothing
   repo-local to fix, and a repin/reguard would add real risk against a
   transient. The repo-local startup_failure classes this repository has
   hit before were permanent (every run for days) and repo-unique (no
   sibling showed the same signature at the same time); a cross-repo
   correlated burst is not that, and duration alone does not convert one
   into the other — the 2026-12-04 window ran for hours across five
   repositories and was still ongoing (no repository change made anywhere)
   at the time this section was written; the recurrence record above
   extends that lower bound to 16:12:26Z in this repository (82/82 runs)
   and past 40 hours org-wide, and the Dec 5-7 extension extends it to
   2026-12-07T00:18:59Z in this repository (199 further runs after the
   16:12:26Z bound, 280 in the patrol script's 76-hour window overall) and
   nearly 100 hours org-wide, which makes it an incident that outlasts a
   normal triage session but is still not evidence of a repo-local fault
   either way, per the same-minute correlation check.
2. **Verify the burst signature** on the failing runs: zero jobs, zero
   check runs, 404 on `gh run view <run-id> --log-failed`. A run with jobs
   and logs that failed at a step is a different problem (use the
   scheduled-workflow section above).
3. **Impact is limited to the privileged-trigger conveniences.** Merge
   safety is unaffected: every merge-gating check in this repository
   (`build-test.yml`, `codeql.yml`, `integration-test.yml`,
   `dashboard-alert-lint.yml`) runs on the `pull_request` event and was
   green on the affected head SHA. What is lost during a burst is the PR
   title-format gate's enforcement, the greeting comment on new PRs, and
   the Copilot PR-automation/ai-fix conveniences; the manual safeguards
   above cover the title gate, and the others re-run on the next matching
   PR event after the transient clears.
4. **Escalate as repo-local only if the sibling check is clean** and the
   same workflows keep failing `startup_failure` on later, different PRs
   while `pull_request`-triggered workflows stay green — then re-triage
   from the #567/#877 playbook (check that any `uses:` pin resolves and the
   caller file parses), or the #940/#968 playbook if the failure follows a
   permissions change.
5. If bursts recur at a rate that materially delays PR processing, an
   automated `startup_failure` detector would need a new workflow or an
   arm in an existing `.github/workflows/` monitor — both need the
   `workflows` permission to land, so park that with an issue rather than
   a direct edit. **The 2026-12-04 event crossed this criterion** (a full
   day at a 100% failure rate: the PR-title gate, greetings, and both
   Copilot conveniences ran on zero PR events, 82/82 runs), so a detection
   proposal is warranted for that day's class even though the response in
   step 2 (no workflow churn) remains correct. Be aware of the constraint
   proven in
   [kubestellar/console-kb#3980](https://github.com/kubestellar/console-kb/issues/3980):
   a `workflow_run`-triggered arm **cannot fire** for this class — GitHub
   never starts a `workflow_run`-triggered run for a source run that
   concluded `startup_failure` (22 post-merge exposures of that arm's
   watch list produced 81 downstream alert runs, all skipped, zero
   issues), so a watch-list-plus-arm edit to an existing monitor cannot
   work. The only viable detector is a scheduled Actions-API patrol (a
   `cron` workflow querying `gh api .../actions/runs?status=startup_failure`
   over a lookback window and filing a deduplicated issue), which also
   lives under `.github/workflows/` and needs the same permission to land.
   It has landed: `.github/workflows/startup-failure-patrol.yml` runs
   daily at 08:13 UTC (offset from build-test's 06:00 and the
   alert-canary's 08:00), delegating the query, window filter,
   pagination and body rendering to the regression-tested
   `scripts/startup_failure_patrol.sh` (`list-runs` and `patrol-body`
   modes; `scripts/__tests__/startup-failure-patrol.test.sh`), dedups
   against one open issue titled "Workflow failure: pull_request_target
   startup_failure burst", and labels the auto-filed issue
   `workflow-failure,kind/bug,lifecycle/frozen` so `stale.yml` cannot
   auto-close an unresolved burst tracker. It exits non-zero on a dead
   query so a broken patrol fails loudly rather than reporting a false
   all-clear. The gap was tracked in
   [#1440](https://github.com/kubestellar/kubestellar-mcp/issues/1440)
   (which supersedes the collateral-closed
   [#1405](https://github.com/kubestellar/kubestellar-mcp/issues/1405),
   shut by PR #1406's closing keyword landing only the docs half).

## Escalation

| Condition | Action |
|-----------|--------|
| Server crashes repeatedly on startup | File a bug at https://github.com/kubestellar/kubestellar-mcp/issues |
| Cluster discovery returns wrong clusters | Verify kubeconfig; file a bug with kubeconfig excerpt (redact credentials) |
| Security concern (credential leak, RBAC bypass) | Follow https://github.com/kubestellar/kubestellar-mcp/blob/main/SECURITY.md |
| Data loss or incorrect drift detection | File a bug with reproducible steps |

**Issue tracker:** https://github.com/kubestellar/kubestellar-mcp/issues  
**Security policy:** https://github.com/kubestellar/kubestellar-mcp/blob/main/SECURITY.md
