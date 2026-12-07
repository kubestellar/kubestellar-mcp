# MCP Server Operations Runbook

**Service:** `kubestellar-ops --mcp-server` (kubestellar-mcp)  
**Transport:** stdio (stdin/stdout JSON-RPC)  
**Container image:** `ghcr.io/kubestellar/kubestellar-mcp`

---

## Table of Contents

The runbook is split by area (#1465). Every section anchor below stays
stable; this index links each one into its area file.

### Operations
- [Overview](<operations.md#overview>)
- [Starting and Stopping](<operations.md#starting-and-stopping>)
- [Cluster Discovery Failures](<operations.md#cluster-discovery-failures>)
- [Credential Rotation](<operations.md#credential-rotation>)
- [Multi-Cluster Connectivity Loss](<operations.md#multi-cluster-connectivity-loss>)
- [Container Health Verification](<operations.md#container-health-verification>)
- [Diagnosing Silent Failures](<operations.md#diagnosing-silent-failures>)

### Metrics and alert diagnosis
- [Using the Metrics Endpoint](<metrics-and-diagnosis.md#using-the-metrics-endpoint>)
- [Diagnosing High Exec Fan-Out Failure Rate or Latency](<metrics-and-diagnosis.md#diagnosing-high-exec-fan-out-failure-rate-or-latency>)
- [Diagnosing a Scrape Target Outage](<metrics-and-diagnosis.md#diagnosing-a-scrape-target-outage>)
- [Diagnosing High Tool Error Rate or Latency](<metrics-and-diagnosis.md#diagnosing-high-tool-error-rate-or-latency>)
- [Diagnosing High AI Provider Query Error Rate or Latency](<metrics-and-diagnosis.md#diagnosing-high-ai-provider-query-error-rate-or-latency>)
- [Diagnosing High GitOps Sync or Drift-Detection Latency](<metrics-and-diagnosis.md#diagnosing-high-gitops-sync-or-drift-detection-latency>)
- [Diagnosing High GitOps Sync Failure Rate or Multi-Cluster Fan-Out Failures/Latency](<metrics-and-diagnosis.md#diagnosing-high-gitops-sync-failure-rate-or-multi-cluster-fan-out-failureslatency>)
- [Diagnosing Blocked-IP (SSRF Guard) Attempts](<metrics-and-diagnosis.md#diagnosing-blocked-ip-ssrf-guard-attempts>)
- [Diagnosing Protocol Errors (Parse, Unknown Method, Invalid Params)](<metrics-and-diagnosis.md#diagnosing-protocol-errors-parse-unknown-method-invalid-params>)
- [Diagnosing Response Write Failures](<metrics-and-diagnosis.md#diagnosing-response-write-failures>)

### CI detector runbooks
- [Detecting a Failed Scheduled Workflow (Security Scans, Stale Triage, Release, Build/Test)](<scheduled-workflows.md#detecting-a-failed-scheduled-workflow-security-scans-stale-triage-release-buildtest>)
- [Detecting a Broken PR-Gating Check (`pull_request_target` startup_failure)](<pr-gating-checks.md#detecting-a-broken-pr-gating-check-pull_request_target-startup_failure>)

### Escalation and rollback
- [Escalation](<operations.md#escalation>)
- [Release Rollback](../release-rollback.md) (separate runbook, for a bad automated nightly/weekly release)

