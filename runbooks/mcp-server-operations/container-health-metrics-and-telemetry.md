# MCP Server Operations — Container Health, Metrics, and Telemetry
> Part of the [MCP Server Operations Runbook](README.md). See its [Table of Contents](README.md#table-of-contents) for the full section map.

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

### Read the image's built-in health status

The published image (`ghcr.io/kubestellar/kubestellar-mcp`) carries its own `HEALTHCHECK` instruction (Dockerfile, `pgrep -x kubestellar-ops` at a 30s interval with a 5s timeout and 3 retries), so Docker, Podman, and orchestrators that honor image-level health checks (Docker Swarm, Nomad's docker driver, ECS with an inherited `healthCheck`) maintain a health verdict without any operator configuration:

```bash
docker inspect <container_id> --format '{{.State.Health.Status}}'
# Expected: healthy
```

Read the verdict for exactly what it proves: **`healthy` means the `kubestellar-ops` process exists in the container's PID namespace — nothing more.** It catches the failure classes that remove the process (OOM kills, panics that terminate the process) but **not hangs**: a hung, deadlocked, or wedged-but-running server still matches pgrep, so the verdict stays `healthy` through the exact class this runbook's stdin/stdout connectivity check (above) and the `MCPServerResponseWriteFailures`/`MCPServerScrapeTargetDown` signals (when `--metrics-addr` is set) exist to catch. An `unhealthy` verdict, conversely, means the process is gone — go straight to the exit-code check below for why. Do not wire alerting or restart policy to the verdict alone expecting hang coverage; the Dockerfile's HEALTHCHECK comment carries the same caveat, and `scripts/__tests__/dockerfile-healthcheck-doc-drift.test.sh` holds the two surfaces together.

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

6. **After an unclean exit or kill, sweep the orphaned GitOps clone directories.** `kubestellar-deploy`'s gitops tools (`sync_manifests`, `detect_drift`) and `kubestellar-ops`' `detect_drift` clone the caller-supplied repo into a fresh `os.MkdirTemp("", "kubestellar-deploy-*")` directory per call (`pkg/gitops/manifest.go`). Every call site removes its own clone through `defer reader.Cleanup()`, and the graceful-shutdown paths (SIGTERM/SIGINT, the `docker stop` 10-second grace window) let that deferred removal run. The classes that skip it leave the clone behind on disk with nothing to reclaim it later: a SIGKILL, an OOM kill (the HEALTHCHECK class above that removes the process), a container stop whose grace period expires, or a host-level crash. Each orphaned directory holds a full shallow git clone of a GitOps repo - manifests that may contain Secrets - and they accumulate with no bound on a long-lived host (one per killed call, every call a fresh `MkdirTemp`). The name prefix is the deterministic handle; nothing else on this host writes `kubestellar-deploy-*` into the temp root:

   ```bash
   # List orphaned clones (directories older than the process's current run;
   # a live server may hold the directory of an in-flight call)
   find "$(dirname "$(mktemp -u)")" -maxdepth 1 -type d -name 'kubestellar-deploy-*' -mmin +60 -print
   # Remove them once no live call owns one (the server is stateless between
   # requests, so nothing reuses a past call's directory)
   find "$(dirname "$(mktemp -u)")" -maxdepth 1 -type d -name 'kubestellar-deploy-*' -mmin +60 -exec rm -rf {} +
   ```

   A leak beyond those classes (directories accumulating while the process keeps running) is a `Cleanup()`-wiring regression, not this class: `ManifestReader.Cleanup()` logs `gitops manifest reader cleanup failed` through klog when a removal fails, so check the logs before sweeping while the process is live. This step is the disk-full triage path for the stateful side effect of an otherwise stateless server: when `/tmp` (or `$TMPDIR`) fills, gitops tool calls fail at `MkdirTemp` with `no space left on device` and classify as `error_kind="unknown"`.

7. If `--metrics-addr` was set for this run, check `mcpserver_tool_errors_total` and `mcpserver_tool_calls_total` (see [Using the Metrics Endpoint](#using-the-metrics-endpoint) below) to see whether failures are concentrated on a specific tool, cluster, or `error_kind` before digging into logs further.

8. Each `"tool call succeeded"`/`"tool call failed"` structured log line from `InstrumentToolCall` (`pkg/mcp/rpcloop/instrument.go`) carries `trace_id`/`span_id` fields alongside `tool`, `cluster`, and `duration`. The success-side line is verbosity-gated (klog `V(2)`), so pass `--v=2` to the binary to see it - both `kubestellar-ops` and `kubestellar-deploy` register klog's flags (`--v`, `--logtostderr`, `--log_file`, ...; kubestellar-mcp#1672 wired the deploy half). If an operator has wired a real `TracerProvider` (this package uses OpenTelemetry's default no-op provider otherwise, in which case both IDs log as the fixed all-zero hex string and carry no correlation value), use these IDs to pivot from a failing log line to its matching exported span/trace for request-scoped context before falling back to the tool/cluster/error_kind breakdown in step 7.

---

## Using the Metrics Endpoint

**Availability:** The `/metrics` endpoint is opt-in. It is only served when the operator passes `--metrics-addr <host:port>` at startup; by default no listener is started and no metrics are exposed (see `pkg/metrics`).

### Enabling for a diagnostic session

```bash
kubestellar-ops --mcp-server --metrics-addr 127.0.0.1:9090
curl -s http://127.0.0.1:9090/metrics | grep mcpserver_
```

**The `mcpserver_ai_query_*` family is CLI-only (kubestellar-mcp#1881).**
The four AI-provider series (`mcpserver_ai_query_total`,
`mcpserver_ai_query_errors_total`, `mcpserver_ai_query_error_status_total`,
`mcpserver_ai_query_duration_seconds`) have exactly one producer:
`pkg/ai/claude/client.go`'s `sendRequest`, reachable only through the
one-shot `kubestellar-ops query "..."` subcommand and the root's
natural-language routing (`pkg/cmd/ai/query.go` is the only caller that
constructs the client; no MCP tool on either binary does). Neither path
starts the metrics listener: on this binary the listener is started only
on the `--mcp-server` code path (`pkg/cmd/root.go`), and the `query` CLI
exits when the query completes, so `--metrics-addr` is parsed on that
invocation and never served. On a target configured exactly as the
scrape-config example below describes, the four series therefore never
exist: the `MCPServerHighAIQueryErrorRate`, `MCPServerAIQueryRateLimited`
and `MCPServerHighAIQueryLatencyP95` alerts cannot fire, the dashboard's
four AI panels read empty, and SLO 5's SLI is unmeasurable.
`MCPServerScrapeTargetDown` does not cover this: the target is up; the
series simply have no producer. Until the gap is closed (the options are
tracked on kubestellar-mcp#1881), read SLO 5 and its three alerts as
describing the `query` CLI's provider traffic only.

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
- `mcpserver_tool_errors_total{tool,cluster,error_kind}` — error volume by tool, cluster, and a closed `error_kind` enum: `marshal` (a JSON encode/decode failure), `k8s_api` (a Kubernetes API error), `timeout`, `blocked_ip` (the netguard SSRF guard), `auth_forbidden` (a 403/401 authorization rejection), `ai_api` (a non-2xx AI provider response), and `unknown` (the unclassified fallback — a classification gap, not a mystery; see [Diagnosing High Tool Error Rate or Latency](#diagnosing-high-tool-error-rate-or-latency) for the per-kind triage ladder). Both dispatch loops classify (`kubestellar-deploy` since #881 via `metrics.ClassifyError`; `kubestellar-ops` since kubestellar-mcp#1609 via the handler-reported kind — `metrics.ClassifyError` at each handler's typed failure points plus the hand-set `auth_forbidden` on the RBAC tools' authorization-rejection arms), with the dispatch site's context signal as the `timeout` fallback.
- `mcpserver_tool_duration_seconds{tool,cluster}` — latency histogram; compare against [SLO 1/2](../../docs/slo.md) targets.
- `mcpserver_discovery_latency_seconds` — the [SLO 2](../../docs/slo.md) SLI measured directly: time from `initialize` request receipt to the first `tools/list` response, recorded once per connection by `pkg/mcp/rpcloop.DiscoveryTimer` (unlike `mcpserver_tool_duration_seconds` above, which aggregates every tool call and only approximates SLO 2); watch alongside `MCPServerHighDiscoveryLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High Tool Error Rate or Latency](#diagnosing-high-tool-error-rate-or-latency) when it fires.
- `mcpserver_active_clusters` — reachable cluster count from the most recent discovery; a sudden drop indicates connectivity loss (see [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss)). Published by both binaries' discovery operations (kubestellar-mcp#1721): `kubestellar-deploy`'s `multicluster.Executor` entry points (`pkg/multicluster/executor.go`) — the all-clusters fan-out (`executeAll`), the explicit-cluster fan-out (`ExecuteOnSelected`), and the single-cluster leg (`executeSingle`) all publish the discovered count, so explicit-cluster-only sessions keep it current (issue #1422) — and `kubestellar-ops`'s `pkg/cluster.Discoverer.DiscoverClusters`, which runs at server startup and on every cluster-labeled tool call, `list_clusters`, and `get_cluster_health` (until #1721 that binary never published the gauge, and this row scoped it away as deploy-only — the #1090 stopgap #1721 retired). A discovery that finds nothing publishes 0 on both binaries; a failed discovery publishes nothing to the gauge, leaving the last value in place — the failure itself is counted by `mcpserver_discovery_failures_total` (kubestellar-mcp#1736). Watch alongside `MCPServerActiveClustersDroppedToZero` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [`docs/slo.md`](../../docs/slo.md) for the scope note.
- `mcpserver_ai_query_total{provider,status}` / `mcpserver_ai_query_duration_seconds{provider}` — AI provider query volume, outcome, and latency (see `pkg/ai/claude/client.go`) — **CLI-only: no MCP-tool producer, so these series never appear on a `--metrics-addr` server target** (see the scope note under [Using the Metrics Endpoint](#using-the-metrics-endpoint); kubestellar-mcp#1881); watch alongside `MCPServerHighAIQueryErrorRate` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml).
- `mcpserver_ai_query_errors_total{provider,error_kind}` — AI provider query error volume, classified by the same closed `error_kind` enum as `mcpserver_tool_errors_total`, plus an AI-specific `ai_api` kind for non-2xx provider responses (`metrics.ErrAIAPIResponse`, classified by `metrics.ClassifyError` itself since kubestellar-mcp#1786; the sentinel is aliased as `pkg/ai/claude`'s `ErrAPIResponse`); use to tell a local/timeout failure apart from a provider-side rejection before escalating.
- `mcpserver_ai_query_error_status_total{provider,status_class}` — subdivides the `ai_api` population above by why the provider rejected the request (kubestellar-mcp#1848): a closed `status_class` enum (`rate_limited` for HTTP 429, `auth` for 401/403, `client_error` for other 4xx, `server_error` for 5xx, `other` for anything unmapped) derived from the status code by `metrics.ClassifyAIStatus` at `pkg/ai/claude`'s non-2xx arm (`metrics.RecordAIQueryErrorStatus`) — never the raw code, body, or error text, so the label stays bounded. Recorded only on rejections that carry an HTTP response; transport/decode failures have no status and stay classified by `error_kind` alone. Watch alongside `MCPServerAIQueryRateLimited` (which fires on any non-zero `rate_limited` count in 15m) — see [Diagnosing High AI Provider Query Error Rate or Latency](#diagnosing-high-ai-provider-query-error-rate-or-latency) step 3 for the per-class triage branches.
- `mcpserver_gitops_sync_total{cluster,action}` / `mcpserver_gitops_sync_duration_seconds{cluster}` — GitOps sync resource outcomes (`created`/`updated`/`unchanged`/`failed`/`skipped`) and latency per cluster (see `pkg/gitops/sync.go`, and since kubestellar-mcp#1548 also the whole-cluster failure arms in `pkg/deploy/mcp/gitops` — the `GetConfig`/`NewManifestSyncer`/`Syncer.Sync`-error paths of the fan-out, which never reach the `Syncer` and so record their own `action="failed"` observation); watch alongside `MCPServerHighGitOpsSyncFailureRate` and `MCPServerHighGitOpsSyncLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency) if the latter fires.
- `mcpserver_multicluster_operation_total{cluster,status}` / `mcpserver_multicluster_operation_duration_seconds{cluster}` — per-cluster outcomes and latency of multi-cluster fan-out operations (`pkg/multicluster.Executor`'s `executeAcrossClusters` and, since kubestellar-mcp#1467, `executeSingle` — the single-cluster leg records the same per-cluster series, so an explicitly-named cluster contributes to the SLO 7 SLI too; and since kubestellar-mcp#1577 also the in-band failure entries of the Executor-backed mutation tools — `kubectl_apply`/`delete_resource` (`pkg/deploy/mcp/kubectl`), `add_labels`/`remove_labels` (`pkg/deploy/mcp/labels`), and `deploy_app` (`pkg/deploy/mcp/deploy`), whose handlers report a per-cluster `"failed"` result entry with a nil error through `multicluster.RecordInBandMutationFailure`, so a fully-failing fan-out of these tools no longer reads as `status="success"` on every cluster); `kubestellar-deploy`-only (only it constructs an Executor), and a fan-out call's overall `mcpserver_tool_calls_total` entry records `cluster="none"`, so this is the only place per-cluster success/failure is observable for those calls. A slow cluster can still record `status="success"`, so the duration histogram surfaces what the outcome counter cannot. Watch alongside `MCPServerHighMulticlusterOperationFailureRate` and `MCPServerHighMulticlusterOperationLatencyP95` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency](#diagnosing-high-gitops-sync-failure-rate-or-multi-cluster-fan-out-failureslatency) when either fires.
- `mcpserver_deprecated_tool_calls_total{tool}` — tool calls dispatched through a deprecated tool-name alias rather than the tool's current name (the v1.0 deprecation cycle, kubestellar-mcp#1469; recorded by both servers' dispatch legs when a `tools/call` name resolves through a registered alias). Informational: the call succeeds through the alias until its removal version, so watch alongside `MCPServerDeprecatedToolCalls` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — the tool label is the old name, which is what a migration effort needs to count, and each dispatch also emits a `deprecated tool alias called` structured log line carrying the replacement and removal version.
- `mcpserver_gitops_drift_total{cluster,drift_type}` / `mcpserver_gitops_drift_duration_seconds{cluster}` — detected drift count (`missing`/`modified`) and detection latency per cluster, on both binaries: `kubestellar-ops`' `detect_drift` tool and `kubestellar-deploy`'s gitops paths both record it (see `pkg/gitops/drift.go`, and since kubestellar-mcp#1548 also the whole-cluster failure arms in `pkg/deploy/mcp/gitops` — the `GetConfig`/`NewDriftDetector`/`DetectDrift`-error paths of the fan-out, which never run the detector and so record their own `error` observation; since kubestellar-mcp#1702 the ops discovery path registers the discovered set the `cluster` label is bounded against, so per-cluster isolation works on a `kubestellar-ops` target too); **`error` is not drift** — it marks a resource whose check could not be completed (API errors, RBAC denials in `checkResource`, or a whole-cluster detector failure), i.e. an unknown state, recorded distinctly since kubestellar-mcp#1490 so it can be told from genuinely-missing resources (it was previously folded into `missing` with no distinct label). Watch `drift_type="error"` alongside `MCPServerGitOpsDriftCheckErrors` in [`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml) — see [Diagnosing GitOps Drift Check Failures](#diagnosing-gitops-drift-check-failures) when it fires; `MCPServerHighGitOpsDriftLatencyP95` covers the duration series (see [Diagnosing High GitOps Sync or Drift-Detection Latency](#diagnosing-high-gitops-sync-or-drift-detection-latency)). The informational `missing`/`modified` counts have no count/rate alert by design (see [`docs/alerts/README.md`](../../docs/alerts/README.md)).
- `mcpserver_protocol_errors_total{kind}` - JSON-RPC requests rejected before tool dispatch, by closed kind (`parse_error` for `-32700`, `unknown_method` for `-32601`, `invalid_params` for `-32602`, `unknown_tool` for a decoded `tools/call` naming no registered tool; recorded by `pkg/mcp/rpcloop` (the parse/unknown-method kinds in the loop and method table, the invalid-params and unknown-tool kinds in the shared `rpcloop.ToolsCall` skeleton both servers' `tools/call` handlers run since kubestellar-mcp#1643; the method table ignores unrecognized `notifications/`-namespace notifications outright - no reply, no count - since kubestellar-mcp#1804, so `notifications/cancelled` on a user interrupt never lands here). These never appear in `mcpserver_tool_calls_total`, so a non-zero count here with zero tool-call traffic means a client is connected but cannot make a single valid request - see [Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)](networking-and-protocol.md#diagnosing-protocol-errors-parse-unknown-method-invalid-params) when `MCPServerProtocolErrors` fires.
- `mcpserver_build_info{version,commit,builddate}` — the build identity of the process itself (constant-1 gauge), recorded once at startup from `internal/version`'s ldflags values - the same version `--version` prints and the MCP `initialize` handshake reports. Read this FIRST on any triage: it tells you which build you are diagnosing, so a fix verified on one target can be reconciled against the build the alerting target actually runs (a mixed fleet - a nightly, a stable, a locally built `dev` - otherwise scrapes into indistinguishable series, and an alert firing on one target is triaged with no version anchor on any of them). Absent on a target with `--metrics-addr` set means the startup recording was dropped by a wiring regression, not that the build is unknown.
- `mcpserver_response_write_failures_total` — JSON-RPC responses that failed to write to the stdio transport, counted by `rpcloop.SendResponse` itself (the single shared write point in both binaries). The only metrics-visible signal of a broken transport: the server keeps dispatching, so every `mcpserver_tool_calls_total` series keeps recording `status="success"` while each response is lost, and every ratio-based SLO 1 alert stays silent by construction. A single series per process, no labels (the transport is stdio-only and per-server). See [Diagnosing Response Write Failures](networking-and-protocol.md#diagnosing-response-write-failures) when `MCPServerResponseWriteFailures` fires.
- `mcpserver_discovery_failures_total` — failed cluster-discovery runs, counted once per failed run by the discovery choke points themselves (`pkg/cluster.Discoverer.DiscoverClusters`'s error arms on `kubestellar-ops`; the shared `pkg/multicluster.ClientManager` choke point's error arm on `kubestellar-deploy`, kubestellar-mcp#1736 — that arm is intentionally unreachable today, the counter wired before the first real failure mode lands there). The counterpart signal to the `mcpserver_active_clusters` gauge's silent-by-design failure rule: a failed discovery publishes nothing to the gauge (the last value stays in place, so a transient kubeconfig error does not page), which left the permanent-failure case — a kubeconfig that became unreadable after a startup discovery that succeeded — indistinguishable from a transient one in any other metrics series (the gauge never moves, and the in-band tool-call errors classify as `error_kind="unknown"`). Watch alongside `MCPServerDiscoveryFailures`; read one blip as a transient kubeconfig error the gauge deliberately rode out and a sustained non-zero rate as the permanent failure. See [Cluster Discovery Failures](README.md#cluster-discovery-failures).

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
   `mcpserver_exec_fanout_total` increment and no
   `mcpserver_exec_fanout_duration_seconds` observation either (the
   histogram's observation scope is the operation population the counter
   counts, so a slow discovery sweep can neither fire the latency alert
   nor dilute the operation latency it reads; kubestellar-mcp#1657). If
   every fan-out target seems missing, check for a
   kubeconfig or connectivity problem per [Multi-Cluster Connectivity
   Loss](README.md#multi-cluster-connectivity-loss) before assuming the releases
   are gone.

6. If the affected cluster is unreachable or degraded, follow
   [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss).

7. If failures/latency span multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade and whether the `helm` /
   `kubectl` binaries on the server's PATH changed (an exec-based fan-out
   failure across all clusters is more likely a broken binary than a
   broken cluster), then follow [Diagnosing Silent
   Failures](#diagnosing-silent-failures) for panic/log inspection.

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
   Stopping](README.md#starting-and-stopping)).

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
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_tool_errors_total\|mcpserver_tool_calls_total\|mcpserver_tool_duration_seconds\|mcpserver_discovery_latency_seconds'
   ```
   Compare `mcpserver_tool_errors_total{tool,cluster,error_kind}` and
   `mcpserver_tool_duration_seconds{tool,cluster}` across tools/clusters —
   a spike concentrated on one `cluster` label usually points to that
   cluster's API server rather than the MCP server itself. The firing
   alert is a ratio — `mcpserver_tool_errors_total` over
   `mcpserver_tool_calls_total` — so read the two together before
   triaging: a tiny error count over an almost-stalled call volume
   fires the same 5% threshold as a large one, and the denominator
   tells you which you are looking at. If the firing
   alert is `MCPServerHighDiscoveryLatencyP95`, the metric it measures is
   `mcpserver_discovery_latency_seconds` — the direct SLO 2 SLI (per-
   connection `initialize`-to-first-`tools/list` time), not a subset of
   the per-tool histogram above; see the runbook's [Using the Metrics
   Endpoint](#using-the-metrics-endpoint) inventory for its panel and
   [Cluster Discovery Failures](README.md#cluster-discovery-failures) for the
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
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for panic/log
   inspection.

5. If `error_kind` shows a concentration of `timeout`: confirm the target
   cluster is reachable at all per
   [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss).
6. If `error_kind` shows a concentration of `auth_forbidden` (kubestellar-mcp#1570, classified on this binary since kubestellar-mcp#1609):
   the API server is rejecting the reads the tools themselves need - a
   locked-down kubeconfig (restricted-view, CI identity, read-only
   operator) or an authorization mode that does not admit this identity,
   not an MCP server defect. The RBAC tools' responses carry the
   remediation hint (check the kubeconfig's user with
   `kubectl auth can-i --list` and the server's authorization mode);
   re-run the tool and read the hint before investigating the MCP server.
   On `kubestellar-ops` the producers are the RBAC tools' forbidden/unauthorized
   arms (`can_i`'s SelfSubjectAccessReview rejection, the role/binding list
   and get denials in `get_roles`/`get_cluster_roles`/`get_role_bindings`/
   `get_cluster_role_bindings`/`analyze_subject_permissions`/`describe_role`);
   on `kubestellar-deploy` the same kind appears on any tool whose cluster
   API call is rejected, via `metrics.ClassifyError`.
7. If `error_kind` shows a concentration of `k8s_api` (kubestellar-mcp#1784;
   the generic Kubernetes API error - any failure satisfying
   `apierrors.APIStatus` that is not a Forbidden/Unauthorized rejection):
   the tool reached the cluster's API server and the server returned an
   error, so triage the named `cluster` label, not the MCP server - a
   degraded or restarting API server, a resource gone mid-read, or a
   request the server refused outright. On `kubestellar-deploy` this is
   the expected kind for most cluster-side failures (every non-forbidden
   API error classifies here via `metrics.ClassifyError` since #881); on
   `kubestellar-ops` it appears on any handler whose typed failure point
   passes an API error through `metrics.ClassifyError` (#1609). Confirm
   the cluster's health per step 3; failures attributable to the target
   cluster API server itself being unavailable are excluded from the SLO 1
   error budget (see [SLO 1 exclusions](../../docs/slo.md#slis-and-slos)),
   so a `k8s_api` concentration concentrated on one cluster is that
   exclusion, not this service's budget burning.
8. If `error_kind` shows a concentration of `marshal` (kubestellar-mcp#1784):
   a JSON encode or decode failure inside one tool's argument or response
   path, not a cluster problem. The `tool` label names the defective
   tool - check that tool's input schema in `tools/list` against what the
   client is sending, and the tool's response shaping, before looking at
   any cluster. A `marshal` concentration across many tools points at a
   client sending malformed arguments (see the `invalid_params` kind on
   `mcpserver_protocol_errors_total`, which catches undecodable `tools/call`
   params before dispatch).
9. If `error_kind` shows a concentration of `unknown` (kubestellar-mcp#1784):
   this is a classification gap, not an unexplained failure - the closed
   enum's fallback for a failure no `ClassifyError` site recognized, the
   same signal that diagnosed the pre-#1609 all-unknown state on
   `kubestellar-ops` (#859/#748) and the pre-#881 state on
   `kubestellar-deploy` (#748). Size it against
   `mcpserver_tool_calls_total` (the ratio the alert already fired on),
   isolate it by `tool` and `cluster`, and read the tool's own error text
   from the client response or the structured `tool call failed` log line
   (`--v=2`, both binaries register klog's flags). A growing `unknown`
   share on a specific tool means a new failure mode landed without its
   handler-side classification site - a defect to file, not an
   environment problem to chase.
10. The remaining two kinds have their own dedicated sections: a
   `blocked_ip` concentration is a security signal (the netguard SSRF
   guard rejected an outbound URL) - see
   [Diagnosing Blocked-IP (SSRF Guard) Attempts](networking-and-protocol.md#diagnosing-blocked-ip-ssrf-guard-attempts);
   an `ai_api` concentration on `mcpserver_ai_query_errors_total` is a
   provider-side rejection - see
   [Diagnosing High AI Provider Query Error Rate or Latency](#diagnosing-high-ai-provider-query-error-rate-or-latency).

---

## Diagnosing High AI Provider Query Error Rate or Latency

**Symptom:** The `MCPServerHighAIQueryErrorRate`,
`MCPServerAIQueryRateLimited`, or `MCPServerHighAIQueryLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired (see [SLO 5](../../docs/slo.md)). Note that these alerts are
independent signals: a degraded AI provider endpoint can return slow
*successful* responses (latency alert only, no error-rate signal) or fail
outright (error-rate alert), so check both.

**These three alerts cannot fire on a target scraped per this
repository's own documented setup (kubestellar-mcp#1881).** The
`mcpserver_ai_query_*` series they read have one producer, the
`kubestellar-ops query "..."` CLI, which never starts the metrics
listener; the `--mcp-server` process that does serve `/metrics` runs no
AI-provider path at all. A firing of any of the three means either a
target outside the documented shape or a future wiring change landed;
until the gap is closed, read the steps below as the triage path for the
CLI's provider traffic, and read an empty `curl` in step 2 as the
expected state on a standard target, not as a healthy signal.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected provider:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_ai_query_total\|mcpserver_ai_query_duration_seconds\|mcpserver_ai_query_errors_total\|mcpserver_ai_query_error_status_total'
   ```
   Compare `mcpserver_ai_query_total{provider,status}` and
   `mcpserver_ai_query_duration_seconds{provider}` across providers — a
   spike concentrated on one `provider` label points to that provider's
   endpoint rather than the MCP server itself. Check
   `mcpserver_ai_query_errors_total{provider,error_kind}` to tell a
   provider-side rejection (`error_kind="ai_api"`, e.g. rate limiting or
   auth failure) apart from a local `timeout` or `marshal` failure before
   escalating to the provider's status page.

3. If `error_kind="ai_api"` is the concentration, subdivide it by why the
   provider rejected the request — `mcpserver_ai_query_error_status_total{provider,status_class}`
   is recorded only on the non-2xx arm (the population `ai_api` covers),
   with a closed `status_class` enum mapped from the HTTP status code by
   `metrics.ClassifyAIStatus` at the provider client's non-2xx arm
   (`pkg/ai/claude/client.go`; never the raw code or body):
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_ai_query_error_status_total'
   ```
   - `status_class="rate_limited"` (HTTP 429): the provider is throttling
     this client. The remediation is the client's own — back off, reduce
     request volume, check the provider's rate limits. The
     `MCPServerAIQueryRateLimited` alert fires on any non-zero count of
     this class in 15m, so it can page well before the 5% error-rate
     budget burns on a low-volume target.
   - `status_class="auth"` (HTTP 401/403): the provider rejected the
     credential. Retrying cannot succeed until the credential changes —
     rotate the API key (check `ANTHROPIC_API_KEY` and the account's
     standing) before anything else.
   - `status_class="client_error"` (other 4xx): the provider understood
     the request and refused it — the request itself is defective (schema,
     model name, payload), so check the client's request construction,
     not the provider's health.
   - `status_class="server_error"` (HTTP 5xx): the provider failed on its
     own side. Check the provider's status page (step 4) — a sustained
     concentration here is a provider outage, not a client defect.
   - `status_class="other"` (1xx/3xx or an unmapped code): the enum's
     fallback. A non-empty concentration here is a classification gap
     worth its own class — file it, do not chase it as an environment
     problem (the same reading `error_kind="unknown"` carries).

4. If latency is elevated but errors are not (latency alert only): treat
   this as a possible upstream AI provider degradation. Check the
   provider's own status page/dashboard before assuming a local issue.

5. If errors are elevated: check `pkg/ai/claude/client.go` request
   handling and recent provider API changes (auth, rate limiting, schema);
   since kubestellar-mcp#1786 the `ai_api` kind is classified by
   `metrics.ClassifyError` itself from the `metrics.ErrAIAPIResponse`
   sentinel (aliased as `claude.ErrAPIResponse`), so a shift of provider
   rejections to `unknown` there means the classification path regressed,
   not that the provider started failing differently.
   Cross-reference with [Diagnosing Silent Failures](#diagnosing-silent-failures)
   for panic/log inspection if errors span all providers.

6. Per [SLO 5 exclusions](../../docs/slo.md#slo-5--ai-provider-query-availability),
   failures attributable to the underlying cluster/API server rather than
   the AI provider integration itself are excluded from this SLO, but still
   merit follow-up via [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss)
   if relevant.

---

## Diagnosing High GitOps Sync or Drift-Detection Latency

**Symptom:** The `MCPServerHighGitOpsSyncLatencyP95` or
`MCPServerHighGitOpsDriftLatencyP95` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. `MCPServerHighGitOpsSyncLatencyP95` is `kubestellar-deploy`-only
(`kubestellar-ops` never calls the GitOps `Syncer`);
`MCPServerHighGitOpsDriftLatencyP95` applies to both binaries —
`kubestellar-ops`' `detect_drift` tool runs the same drift detector
(kubestellar-mcp#1702).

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
   [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss) if
   it is unreachable or degraded.

4. For sync latency specifically: a stalled sync can still eventually
   succeed, so `MCPServerHighGitOpsSyncFailureRate` may not have fired —
   treat this alert as an independent early-warning signal, not just a
   precursor to failures.

5. For drift-detection latency: cross-reference `gitops drift check
   failed` log lines and the `drift_type="error"` counts (see
   [Diagnosing GitOps Drift Check
   Failures](#diagnosing-gitops-drift-check-failures)) — a slow drift
   check against a degraded cluster can also surface as elevated
   `drift_type="error"` counts (checks that could not be completed), not
   just elevated latency.

6. If latency spans multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade, and follow
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for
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
   before assuming the MCP server itself is at fault. A cluster whose
   sync never started (the fan-out's `Failed to get config` /
   `Failed to create syncer` arms) also records one `action="failed"`
   observation since kubestellar-mcp#1548 - before that, a whole-cluster
   failure showed only in the tool response's summary while this counter
   read nothing for it. A name that is not in the discovered set the
   server registered records on the fixed `cluster="other"` label
   instead; since kubestellar-mcp#1634 the bound is enforced at the
   recording boundary in `pkg/metrics` itself (`SetDiscoveredClusters`,
   fed from `ClientManager.DiscoverClusters`), so it holds at every
   recording site and the label set stays capped by the discovered
   cluster set. The sync summary in the tool response carries the
   unrecognized name.

4. For `MCPServerHighMulticlusterOperationFailureRate`: this reflects a
   per-cluster failure within a fan-out call — other clusters in the same
   call can still succeed. Treat a failure concentrated on one `cluster`
   label as that cluster's problem, not a systemic one. Since
   kubestellar-mcp#1577 the counter also carries the in-band failure
   entries of the Executor-backed mutation tools
   (`kubectl_apply`/`delete_resource`/`add_labels`/`remove_labels`/
   `deploy_app`): a cluster whose `fn` ran but whose result entry said
   `"failed"` records its own `status="error"` observation here, so a
   fan-out where every cluster's apply/label/delete result failed is no
   longer a clean window. Before #1577 only the Go-error arms (a cluster
   that never resolved, an `fn` that returned an error) recorded. An
   entry on the fixed `cluster="other"` label means the name was outside
   the discovered set at record time — by design for a result entry whose
   cluster name was not among the call's targets, and for **every** name
   while discovery has not registered a set (kubestellar-mcp#1634: the
   bound lives at the recording boundary in `pkg/metrics`, with
   `SetDiscoveredClusters` fed from `ClientManager.DiscoverClusters`, so
   a fan-out during a discovery outage reads all-`other` rather than
   all-per-cluster). A handful of `other` entries with unrecognized names
   in the tool response is the bound working; an all-`other` reading
   across clusters that are individually reachable is a discovery
   problem, not a handler defect — check [Cluster Discovery
   Failures](README.md#cluster-discovery-failures) before suspecting the
   handlers. A `not-found` label/delete result is discovery, not an
   operation failure, and records nothing (matching the exec-fanout
   domains' treatment of a not-found release).

5. For `MCPServerHighMulticlusterOperationLatencyP95`: a slow/degraded
   cluster in a fan-out call can stall and still eventually record
   `status="success"`, so this can fire independently of
   `MCPServerHighMulticlusterOperationFailureRate` — treat it as an
   early-warning signal, not just a precursor to failures.

6. If the affected cluster is unreachable or degraded, follow
   [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss).

7. If failures/latency span multiple clusters: check for a recent
   `kubestellar-deploy` binary/image upgrade, and follow
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for
   panic/log inspection.

---


## Diagnosing GitOps Drift Check Failures

**Symptom:** The `MCPServerGitOpsDriftCheckErrors` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. Applies to both binaries — `kubestellar-ops`' `detect_drift`
tool and `kubestellar-deploy`'s gitops fan-out both record this series
(kubestellar-mcp#1702; only the sync counterpart is deploy-only).

Unlike the `missing`/`modified` drift counts, a `drift_type="error"` value
is **not drift**: it marks a resource whose drift check could not be
completed (an API error, an RBAC denial, a REST-mapper resolution failure)
or, at the cluster level, a whole-cluster failure (`Failed to get config`,
`Failed to create detector`, `Failed to detect drift`). The resource's
cluster state is unknown. Before kubestellar-mcp#1490 every one of these was
folded into `drift_type="missing"` with no distinct signal, so an RBAC
regression on a cluster made every manifest read as missing drift — the
exact condition a human reconciles by re-applying resources that already
exist. Do not reconcile `error` results; fix the check first.

Whole-cluster failures were invisible to this counter before
kubestellar-mcp#1548: the recording call lived only inside
`DriftDetector.DetectDrift`, which never runs when the fan-out's
`GetConfig` or `NewDriftDetector` arms fail, so those arms produced an
in-band `error` entry in the tool response while the alert read a clean
window. Each arm now records its own observation (one `error` count per
failed cluster), so the alert fires on whole-cluster failures too and the
cluster-isolation step below can see them.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](#using-the-metrics-endpoint)
   above).

2. Isolate the affected cluster:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_gitops_drift_total{.*drift_type="error"'
   ```
   Compare the `cluster` labels — an error count concentrated on one
   cluster usually points to that cluster's API server, RBAC, or
   connectivity rather than the MCP server itself. If every checked
   resource on one cluster is `error`, suspect a whole-cluster failure
   (the `Failed to get config` / `Failed to create detector` arms) rather
   than per-resource denials. A whole-cluster failure itself also produces
   exactly one `error` observation for that cluster (kubestellar-mcp#1548):
   a cluster with a lone error count and no per-resource entries in the
   tool response is the `GetConfig`/`NewDriftDetector` arm, not a
   per-resource denial. A whole-cluster failure for a cluster name that is
   **not** in the discovered set the server registered (a typo or a stale
   context) instead records on the fixed `cluster="other"` label: the raw
   name never becomes a series. Since kubestellar-mcp#1634 that bound
   is enforced at the recording boundary in `pkg/metrics` itself
   (`SetDiscoveredClusters`, fed from `ClientManager.DiscoverClusters`),
   so the label set stays capped by the discovered cluster set at every
   recording site. The tool response (not the metrics) is what names the
   unrecognized string. An `other` count with no matching response entry
   means a caller passed a name discovery does not know.

3. Identify the failing resources from the `detect_drift` tool response:
   its summary line `Check errors (state unknown, not drift): N` and each
   resource's `driftType: "error"` entry carry the `Error checking
   resource: ...` message, which names the underlying failure.

4. Correlate with the server's log lines:
   ```bash
   kubectl logs <deploy-pod> | grep 'gitops drift check failed'
   ```
   Each line carries the cluster, kind, and name of the resource whose
   check failed, plus the error itself. An RBAC denial on a `Get` for one
   kind is a per-resource permission gap; a connection refused for every
   resource is a cluster-level problem.

5. For an RBAC denial: verify the identity the MCP server uses against
   that cluster can `get` the failing resource kinds (`kubectl
   --context <context-name> auth can-i get <resource>.<group>`) and follow
   the RBAC runbook if not.

6. If the affected cluster is unreachable or degraded, follow
   [Multi-Cluster Connectivity Loss](README.md#multi-cluster-connectivity-loss);
   if errors span multiple clusters, check for a recent
   `kubestellar-deploy` binary/image upgrade and follow
   [Diagnosing Silent Failures](#diagnosing-silent-failures) for
   panic/log inspection.

---
