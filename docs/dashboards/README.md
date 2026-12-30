# Dashboards

This directory holds importable Grafana dashboard JSON for `kubestellar-mcp`.
These are static artifacts only — nothing in this repository scrapes metrics
or ships data anywhere. A maintainer who already runs Prometheus + Grafana
and has opted into the MCP server's metrics endpoint (`--metrics-addr`, see
`pkg/metrics`) can import a dashboard here as-is.

## `mcpserver-overview.json`

Overview of MCP tool-dispatch traffic for the metrics defined in
`pkg/metrics/metrics.go`:

- `mcpserver_tool_calls_total` — call rate by tool and status
- `mcpserver_tool_errors_total` — error rate and breakdown by `error_kind`
- `mcpserver_tool_duration_seconds` — p50/p95/p99 latency
- `mcpserver_active_clusters` — reachable cluster count, published by both binaries' discovery operations (kubestellar-mcp#1721): `kubestellar-deploy`'s `pkg/multicluster/executor.go` (every Executor entry point — all-clusters fan-out, explicit-cluster fan-out, single-cluster leg — publishes the discovered count, so explicit-cluster-only sessions keep it current, issue #1422) and `kubestellar-ops`'s `pkg/cluster.Discoverer.DiscoverClusters` (run at startup and on every cluster-labeled tool call; until #1721 that binary never published the gauge and the panel read 0 on an ops-only selection — see the "Scope note" in `../slo.md`)
- `mcpserver_ai_query_total` — AI provider query rate by provider and status
- `mcpserver_ai_query_duration_seconds` — AI provider query p50/p95/p99 latency
- `mcpserver_ai_query_errors_total` — AI provider error rate and breakdown by `error_kind`
- `mcpserver_ai_query_error_status_total` — AI provider rejections by closed `status_class` (`rate_limited`/`auth`/`client_error`/`server_error`/`other`, mapped from the HTTP status code by `metrics.ClassifyAIStatus` at `pkg/ai/claude`'s non-2xx arm); subdivides the `error_kind="ai_api"` population by why the provider rejected the request, so the panel beside it (errors by kind) tells you the rejection was provider-side while this one tells you which triage branch it routes to. Recorded only on rejections that carry an HTTP response; transport failures stay classified by `error_kind` alone

  These four AI panels read empty on a target scraped per this repository's documented setup (kubestellar-mcp#1881): the `mcpserver_ai_query_*` series are recorded only by the one-shot `kubestellar-ops query "..."` CLI, which never starts the metrics listener, and no MCP tool runs an AI provider query. An empty panel here is the expected state on a standard target, not evidence of healthy provider traffic.
- `mcpserver_gitops_sync_total` — GitOps sync resource outcomes by cluster and action
- `mcpserver_gitops_sync_duration_seconds` — GitOps sync p50/p95/p99 latency
- `mcpserver_gitops_drift_total` — GitOps drift detections by cluster and drift type (`missing`/`modified` are drift; `error` is a check that could not be completed — unknown state, not drift — recorded distinctly since kubestellar-mcp#1490 and covered by the `MCPServerGitOpsDriftCheckErrors` alert)
- `mcpserver_gitops_drift_duration_seconds` — GitOps drift-detection p50/p95/p99 latency
- `mcpserver_multicluster_operation_total` — per-cluster outcomes of multi-cluster fan-out operations (kubestellar-deploy only, see `pkg/multicluster/executor.go`)
- `mcpserver_multicluster_operation_duration_seconds` — per-cluster multi-cluster fan-out operation p50/p95/p99 latency (kubestellar-deploy only)
- `mcpserver_discovery_latency_seconds` — SLO 2 cluster discovery p50/p95/p99 latency (`initialize` receipt to first `tools/list` response)
- `mcpserver_exec_fanout_total` — per-cluster outcomes of the exec-based fan-out tools (`helm`/`kustomize` domains, `kubestellar-deploy` only, see `pkg/deploy/mcp/helm` and `pkg/deploy/mcp/kustomize`)
- `mcpserver_exec_fanout_duration_seconds` — per-cluster exec fan-out latency p50/p95/p99 (`kubestellar-deploy` only, same scope as `mcpserver_exec_fanout_total`)
- `mcpserver_protocol_errors_total` - JSON-RPC protocol errors replied before tool dispatch, by closed `kind` (`parse_error`/`unknown_method`/`invalid_params`/`unknown_tool`); these never reach `mcpserver_tool_calls_total`, so this panel is the only metrics-visible trace of a client that is connected but cannot make a single valid request. Well-formed `notifications/`-namespace notifications are ignored by the method table (no reply, no count, kubestellar-mcp#1804), so the panel never carries a user's in-flight cancellations
- `mcpserver_response_write_failures_total` - JSON-RPC responses that failed to write to the stdio transport (closed pipe after the client exited, EPIPE), counted by `rpcloop.SendResponse` itself, the single shared write point in both binaries and reachable only because both binaries register SIGPIPE notification while the MCP server runs (on fd 1 the Go runtime would otherwise turn an EPIPE write into a process-killing SIGPIPE before the counter's increment site runs); a broken transport leaves every `mcpserver_tool_*` series reporting success while each response is lost, so this panel is the only metrics-visible trace of a server whose client is gone (issue #1425)
- `mcpserver_deprecated_tool_calls_total` - tool calls dispatched through a deprecated tool-name alias rather than the tool's current name, by old name (the v1.0 deprecation cycle, kubestellar-mcp#1469; both binaries record it from their dispatch legs). Informational: the call still succeeds through the alias until its removal version, so a non-zero rate here is migration signal, not an outage - the panel and the `MCPServerDeprecatedToolCalls` alert exist so an alias's sunset stays data-driven
- `mcpserver_discovery_failures_total` - failed cluster-discovery runs, counted once per failed run by the discovery choke points themselves (`pkg/cluster.Discoverer.DiscoverClusters`'s error arms on `kubestellar-ops`, the shared `pkg/multicluster.ClientManager` choke point's error arm on `kubestellar-deploy`, kubestellar-mcp#1736); the counterpart signal to the `mcpserver_active_clusters` gauge's silent-by-design failure rule (a failed discovery publishes nothing to the gauge), so a permanently-failing discovery is visible as a sustained non-zero rate here while the gauge holds its last value
- `mcpserver_build_info` - build identity of the running process (constant 1, labels `version`/`commit`/`builddate`), recorded once at startup by both binaries when `--metrics-addr` is set, from the same `internal/version` ldflags values `--version` and the MCP `initialize` handshake report. The `Build info` stat panel surfaces it so a dashboard reader can anchor every other panel to the exact build answering the query; without it a mixed fleet (a nightly, a stable, a locally built `dev`) scraped as separate jobs rendered as indistinguishable targets

**Scope: the two binaries must be scraped as separate `job`s.** Both
`kubestellar-ops` and `kubestellar-deploy` record into the same
`mcpserver_*` series with no binary-distinguishing label, so this
dashboard's panels select and group by the Prometheus-maintained `job`
label to keep them apart. The `job` variable's options come from the same
anchored two-job regex `MCPServerScrapeTargetDown` matches
(`up{job=~"kubestellar-(ops|deploy)"}`), which is pinned to the
copy-pasteable `scrape_configs` example in
[`../alerts/README.md`](../alerts/README.md): configure your Prometheus
per that example and every panel here renders one series per binary
(`kubestellar-ops - ...` / `kubestellar-deploy - ...` in the legend);
scrape both binaries into one job and the panels blend them exactly the
way the alerts README's scope note warns the alert rules would.
`scripts/__tests__/dashboard-job-scope-drift.test.sh` fails CI if a panel
loses its `job` matcher or the variable's regex drifts from the README's
`job_name` values. The `Active clusters` stat is published by both
binaries' discovery operations (see its row above): on a
`kubestellar-ops`-only `job` selection it reads that binary's discovered
context count (kubestellar-mcp#1721; before #1721 it read its zero default
there, a scoping artifact rather than a connectivity signal).

Import via Grafana's "Import dashboard" flow (paste JSON or upload the file)
and select a Prometheus datasource that scrapes the MCP server's `/metrics`
endpoint.

## Validating changes

`make dashboard-lint` checks that every `*.json` file here is syntactically
valid JSON, contains the minimum fields (`title`, `panels`) a Grafana
dashboard needs, and carries a `datasource` binding on every panel
(kubestellar-mcp#1794: a panel without one ignores the `datasource`
template variable above and falls back to the Grafana workspace default).
It does not require a running Grafana or Prometheus instance. The shell
suite's `scripts/__tests__/dashboard-datasource-drift.test.sh`
additionally pins every bound panel's datasource uid to the
`${datasource}` variable and requires the variable itself to exist.

`make dashboard-lint` is wired into CI via
[`.github/workflows/dashboard-alert-lint.yml`](../../.github/workflows/dashboard-alert-lint.yml),
which runs on pushes and pull requests that touch `docs/dashboards/**`.
