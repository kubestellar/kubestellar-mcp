# MCP Server Operations Runbook
## Table of Contents

1. [Overview](#overview)
2. [Starting and Stopping](#starting-and-stopping)
3. [Cluster Discovery Failures](#cluster-discovery-failures)
4. [Credential Rotation](#credential-rotation)
5. [Multi-Cluster Connectivity Loss](#multi-cluster-connectivity-loss)
6. [Container Health Verification](container-health-metrics-and-telemetry.md#container-health-verification)
7. [Diagnosing Silent Failures](container-health-metrics-and-telemetry.md#diagnosing-silent-failures)
8. [Using the Metrics Endpoint](container-health-metrics-and-telemetry.md#using-the-metrics-endpoint)
9. [Diagnosing High Exec Fan-Out Failure Rate or Latency](container-health-metrics-and-telemetry.md#diagnosing-high-exec-fan-out-failure-rate-or-latency)
10. [Diagnosing a Scrape Target Outage](container-health-metrics-and-telemetry.md#diagnosing-a-scrape-target-outage)
11. [Diagnosing High Tool Error Rate or Latency](container-health-metrics-and-telemetry.md#diagnosing-high-tool-error-rate-or-latency)
12. [Diagnosing High AI Provider Query Error Rate or Latency](container-health-metrics-and-telemetry.md#diagnosing-high-ai-provider-query-error-rate-or-latency)
13. [Diagnosing High GitOps Sync or Drift-Detection Latency](container-health-metrics-and-telemetry.md#diagnosing-high-gitops-sync-or-drift-detection-latency)
14. [Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency](container-health-metrics-and-telemetry.md#diagnosing-high-gitops-sync-failure-rate-or-multi-cluster-fan-out-failureslatency)
15. [Diagnosing Blocked-IP (SSRF Guard) Attempts](networking-and-protocol.md#diagnosing-blocked-ip-ssrf-guard-attempts)
16. [Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)](networking-and-protocol.md#diagnosing-protocol-errors-parse-unknown-method-invalid-params)
17. [Diagnosing Response Write Failures](networking-and-protocol.md#diagnosing-response-write-failures)
18. [Detecting a Failed Scheduled Workflow (Security Scans, Stale Triage, Release, Build/Test)](ci-incidents-and-escalation.md#detecting-a-failed-scheduled-workflow-security-scans-stale-triage-release-buildtest)
19. [Stuck-Run Detectors and the Canary Outcome Record](stuck-run-detectors.md#stuck-run-detectors-and-the-canary-outcome-record) (the manual safeguards for the stuck-queued, stuck-inprogress, event-caller and canary-record classes, split from the CI-incidents list)
20. [Detecting a Broken PR-Gating Check (`pull_request_target` startup_failure)](ci-incidents-and-escalation.md#detecting-a-broken-pr-gating-check-pull_request_target-startup_failure)
21. [Escalation](ci-incidents-and-escalation.md#escalation)
22. [Release Rollback](../release-rollback.md) (separate runbook, for a bad automated nightly/weekly release)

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

Send `SIGTERM` or `SIGINT` to the process. The server performs a graceful shutdown: the signal cancels the server's context, the rpc loop's cancellable-read seam (`pkg/mcp/rpcloop`, kubestellar-mcp#1918) unblocks a read waiting on an idle stdin, and the process exits 0 within the SLO 3 5-second window:

```bash
kill -TERM <pid>
# exit code 0, klog line "MCP server stopped after shutdown signal"
```

The clean path logs no ERROR-severity line: the rpc loop's cancellation is recorded at klog `V(2)` ("mcp rpc loop stopped by context cancellation", visible with `--v=2`), so `docker logs ... | grep -i "panic\|fatal\|error"` staying quiet after a stop is itself the healthy signal ([Diagnosing Silent Failures](container-health-metrics-and-telemetry.md#diagnosing-silent-failures) step 1's grep; before kubestellar-mcp#1922 the cancellation reached the scan-error branch and every clean stop matched it).

If the exit is slow or the code is 1, read the last klog lines: "MCP server stopped with an error" names the loop's error (a scan error, not a signal), while a hang with no further output means the cancellable-read seam regressed (see SLO 3's Measurement paragraph in `docs/slo.md` for the two rpcloop tests that pin it).

In Docker:

```bash
docker stop <container_id>
```

`docker stop` sends SIGTERM to the image's PID 1 (the server, per the Dockerfile ENTRYPOINT) and waits 10 seconds before SIGKILL; the 5-second SLO 3 window means the graceful path completes inside that grace period.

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

6. If the server runs with `--metrics-addr` (see
   [Container Health Verification](container-health-metrics-and-telemetry.md#container-health-verification)),
   check `mcpserver_discovery_failures_total` and read it against
   `mcpserver_active_clusters` — the reading the
   `MCPServerDiscoveryFailures` alert (which links here) is built on:
   ```bash
   curl -s http://127.0.0.1:9090/metrics | grep 'mcpserver_discovery_failures_total\|mcpserver_active_clusters'
   ```
   A single blip on the counter is a transient kubeconfig error the gauge
   deliberately rode out (a failed discovery publishes nothing to it by
   design, so it does not page on transients); a sustained non-zero rate
   with the gauge holding its last value is the permanent failure case —
   an unreadable, truncated, or mispathed kubeconfig after a startup
   discovery that succeeded — which no other `mcpserver_*` series can
   surface (the gauge never moves on failure, and the in-band tool-call
   errors classify as `error_kind="unknown"`, kubestellar-mcp#1736). The
   steps above distinguish the cause; this step tells the transient case
   from the permanent one.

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

> **Note:** `mcpserver_active_clusters` / `MCPServerActiveClustersDroppedToZero` reflects both binaries' reachable-cluster counts since kubestellar-mcp#1721 (see [`docs/slo.md`](../../docs/slo.md) and [`docs/alerts/README.md`](../../docs/alerts/README.md)): `kubestellar-deploy` publishes it from `multicluster.Executor`'s entry points and `kubestellar-ops` from `pkg/cluster.Discoverer.DiscoverClusters` (at startup and on every cluster-labeled tool call). The CLI checks below remain the faster per-cluster diagnosis on either binary; a 0 gauge reading now means discovery genuinely found no contexts, not an unwired metric.

### Diagnosis

```bash
# Check health of all clusters
kubestellar-ops clusters health --all-clusters

# Check a specific cluster (the positional argument takes the cluster NAME,
# i.e. the kubeconfig context name; `--context` is a cli-runtime flag the
# health command parses but never reads - it selects the CURRENT context's
# health, not the named one, so it misdiagnoses here)
kubestellar-ops clusters health <cluster-name>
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

