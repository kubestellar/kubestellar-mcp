# MCP Server Operations — Networking and Protocol
> Part of the [MCP Server Operations Runbook](README.md). See its [Table of Contents](README.md#table-of-contents) for the full section map.

## Diagnosing Blocked-IP (SSRF Guard) Attempts

**Symptom:** The `MCPServerBlockedIPAttempts` alert in
[`docs/alerts/mcpserver-rules.yaml`](../../docs/alerts/mcpserver-rules.yaml)
has fired. At least one tool call was rejected by
`pkg/security/netguard` because a Helm chart/repo or GitOps repo URL
resolved to a private/internal address. Both binaries produce this series:
`kubestellar-deploy`'s helm/GitOps tools and `kubestellar-ops`' `detect_drift`
(which clones a client-supplied repo URL through the same `netguard`
validation), classified as `error_kind="blocked_ip"` since kubestellar-mcp#1609.

### Steps

1. Enable the metrics endpoint if it is not already running for this
   deployment (see [Using the Metrics Endpoint](container-health-metrics-and-telemetry.md#using-the-metrics-endpoint)).

2. Isolate the affected tool and cluster:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_tool_errors_total{.*error_kind="blocked_ip"'
   ```
   `mcpserver_tool_errors_total{tool,cluster,error_kind="blocked_ip"}`
   identifies which tool (and, if scoped, cluster) triggered the guard.

3. Find the specific rejected URL in the structured tool-call-failed log
   line (see [Diagnosing Silent Failures](container-health-metrics-and-telemetry.md#diagnosing-silent-failures) for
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
   deployment (see [Using the Metrics Endpoint](container-health-metrics-and-telemetry.md#using-the-metrics-endpoint)).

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

   Well-formed JSON-RPC notifications never appear in this counter: an
   id-less method under the `notifications/` namespace that this server
   does not implement (`notifications/cancelled`,
   `notifications/roots/list_changed`, ...) is ignored with no reply and
   no protocol-error count, the same way the lifecycle
   `initialized` notification is (kubestellar-mcp#1804). Before that
   change a single user cancellation of an in-flight tool call (every
   mainstream MCP client emits `notifications/cancelled` on interrupt)
   fired this alert, so a firing here always names a request-shaped
   defect, never spec-conformant cancellation traffic.

3. Interpret each kind:
   - **`parse_error`** - usually a misbehaving or hand-rolled client, or
     something other than an MCP client writing to the server's stdin
     (e.g. a health check, a human, or a load balancer probe). The
     structured `mcp request parse error` log line (verbosity 2, so pass
     `--v=2` to the binary - both `kubestellar-ops` and
     `kubestellar-deploy` register klog's flags; see
     [Diagnosing Silent Failures](container-health-metrics-and-telemetry.md#diagnosing-silent-failures)) records
     the `encoding/json` error message, which never embeds the raw line,
     so it is safe to log and read.
   - **`unknown_method`** - typically a protocol-version or
     client-library mismatch: the client is calling a method this server
     does not implement (renamed, removed, or added in a newer spec
     revision). The `-32601` reply the client received names the method,
     so the client-side error log identifies the exact method string.
     This kind can also indicate a probing attempt against the stdio
     transport. An unrecognized notification never lands here (it is
     ignored outright, kubestellar-mcp#1804); a `notifications/` method
     that lands here arrived carrying an `id`, which no notification
     ever does - a client-side framing bug worth surfacing to the
     client's maintainer.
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
     received names the requested tool (`Unknown tool: <name>`, at the
     single shared code `-32602` both binaries reply since
     kubestellar-mcp#1643's `rpcloop.ToolsCall` skeleton - until #1643
     `kubestellar-deploy` replied `-32601` for the identical condition),
     so the client-side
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
   deployment (see [Using the Metrics Endpoint](container-health-metrics-and-telemetry.md#using-the-metrics-endpoint)).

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
     Failures](container-health-metrics-and-telemetry.md#diagnosing-silent-failures)), so a restart is safe.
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

