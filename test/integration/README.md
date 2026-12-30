# Integration tests

This package holds the end-to-end integration suite for kubestellar-mcp's
MCP tool surface, added to close kubestellar-mcp#1063 ("no end-to-end /
integration test suite for MCP tool surface"). Every file in this package
carries the `//go:build integration` build tag, so it is excluded from the
default `go test ./...` / `make test` fast path and from the per-package
coverage ratchet (`.github/go-package-coverage-ratchet.txt`), which only
scans `pkg/`, `cmd/`, and `internal/`.

## What it tests (Option A: controller-runtime envtest)

We use [`sigs.k8s.io/controller-runtime/pkg/envtest`](https://pkg.go.dev/sigs.k8s.io/controller-runtime/pkg/envtest)
to start a real `kube-apiserver` + `etcd` pair per test binary, with no
kubelet and no container runtime. That gives every MCP tool handler a real
API server round-trip (discovery, RBAC error mapping, dynamic-GVR
resolution) for the price of a local process, and it runs unmodified on
GitHub-hosted runners — no Docker-in-Docker, no `kind` cluster, no cluster
secrets.

Covered packages:

- `pkg/mcp/server` + `pkg/mcp/rpcloop` + `pkg/mcp/protocol` — the wire
  layer (`server_test.go`, kubestellar-mcp#1679): the production
  kubestellar-ops server built by `server.NewServer` with the envtest
  kubeconfig, its transport pointed at an in-memory pipe pair through
  `Server.SetTransport` (the exported form of the reader/writer seam the
  in-package unit tests set directly), driven through the full JSON-RPC
  wire cycle in one process: a malformed line (`-32700` parse error that
  does not stop the loop), `initialize` (serverInfo.name
  `kubestellar-ops`, the protocol version, the tools capability),
  `notifications/initialized` (no reply), `tools/list` (the real
  registered tool set through `registeredTools()`), `tools/call` of
  `list_clusters` (rpcloop.ToolsCall → InstrumentToolCall → the real
  `pkg/cluster.Discoverer` behind the real `handlers.Deps`: clientcmd
  loading, TLS, discovery - the envtest context reported as current),
  `ping` (the shared result shape), an unknown method (`-32601`), and the
  tools/call unknown-tool arm (the shared `-32602` "Unknown tool" reply).
  This is the only place the composition the binary actually serves -
  rpcloop framing on the server's transport, the shared method table, the
  shared write-mutex serialization - runs end-to-end; the suite's other
  files dispatch tool handlers through `handlers.Registry.Find` directly.
- `pkg/deploy/mcp` (root) — the deploy binary's wire composition
  (`deploy_server_test.go`, kubestellar-mcp#1720): the production
  kubestellar-deploy server built by `mcp.NewServer` over the envtest
  kubeconfig (set via the `KUBECONFIG` environment, since the deploy
  `NewServer` takes no kubeconfig argument and builds its
  `multicluster.ClientManager` from the default clientcmd loading
  rules), driven through `Server.Run` with `os.Stdin`/`os.Stdout` swapped
  to `os.Pipe` ends carrying the request and reply streams (the deploy
  server has no `SetTransport` seam and both handles are typed `*os.File`,
  so the in-memory reader/writer the ops server's seam accepts cannot be
  assigned; `Run` reads both handles at call time, the technique
  `server_lifecycle_success_test.go` uses). The same JSON-RPC cycle as
  the ops twin: a malformed line (`-32700`), `initialize`
  (serverInfo.name `kubestellar-deploy`), the `notifications/initialized`
  no-reply notification, `tools/list` (the real registered tool set
  through `toolDefs()`, the cached registry the dispatch path shares), a
  real `tools/call` of `list_cluster_capabilities` (rpcloop.ToolsCall →
  InstrumentToolCall → `handleToolCall`'s decode/`findToolDef` → the real
  `multicluster.Selector`/`ClientManager` fan-out: clientcmd loading,
  TLS, a live `Nodes().List` - zero nodes, since envtest runs no
  kubelet), `ping`, an unknown method (`-32601`), and the tools/call
  unknown-tool arm (the shared `-32602` both servers reply with since
  #1643). This is the only place the deploy binary's own composition -
  `handleRequest`'s method table, `handleToolCall`'s `toolCallParams`
  decode, the registry cache - runs end-to-end; the suite's other
  deploy-domain files dispatch through adapters (`Deps` wiring or
  `handlers.Registry.Find`).
- `pkg/deploy/mcp/kubectl` — `kubectl_apply.go`
  (`kubectl_test.go`): applies a ConfigMap manifest via
  `kubectl.HandleKubectlApply`, confirms it round-trips (create then a
  second apply reports `updated`), then deletes it via
  `kubectl.HandleDeleteResource` and confirms envtest reports `not-found`
  on a second delete.
- `pkg/mcp/server/workloads` — all seven tools (`workloads_test.go`):
  `get_pods` creates a Pod object directly against the envtest API server,
  then drives the tool handler (via `workloads.Register` +
  `handlers.Registry.Find`, exactly as the real MCP protocol server
  dispatches it) and asserts the pod shows up in the tool's output.
  `TestWorkloadsRemainingTools` dispatches the other six the same way
  against a seeded Deployment, Service, Event, Node, and the Pod above:
  `get_deployments`, `get_services` (including the apiserver-defaulted
  ClusterIP column), `get_nodes` (role label and kubelet version render;
  the seeded Node is deleted in a `t.Cleanup` so the zero-node assertions
  in `cluster_test.go` and `upgrades_test.go` stay valid), `get_events`
  (seeded Event renders with its involved object), `describe_pod` (real
  `Get` round-trip plus the omitted-namespace-to-`default` arm), and
  `get_pod_logs` (real-round-trip only — a pod log needs a kubelet, which
  envtest does not run, and the apiserver answers the log subresource with
  HTTP 200 and an empty body, so the subtest pins that the request completes
  without crashing and the tool fabricates no log content; the DoRaw-error
  arm stays unit-covered by `TestToolGetPodLogs_DoRawError`).
- `pkg/mcp/server/rbac` — `get_roles`, `get_cluster_roles`,
  `get_role_bindings`, `get_cluster_role_bindings`,
  `analyze_subject_permissions`, `describe_role` (`rbac_test.go`): creates a
  Role, ClusterRole, RoleBinding, and ClusterRoleBinding directly against the
  envtest API server, then drives each tool (via `rbac.Register` +
  `handlers.Registry.Find`) and asserts on the returned output.
  `analyze_subject_permissions` only Lists/matches RoleBindings and
  ClusterRoleBindings — unlike `can_i` below, it never calls
  `SelfSubjectAccessReview`, so it is not affected by envtest's RBAC
  authorizer bypass.
- `pkg/deploy/mcp/labels` — `add_labels`/`remove_labels`
  (`labels_test.go`): seeds a ConfigMap directly against the envtest API
  server, then drives `labels.HandleAddLabels`/`labels.HandleRemoveLabels`
  (wired the same way as `kubectl_test.go`'s `newKubectlDeps`) and asserts
  the label round-trips on both the tool's own result and a direct client
  `Get`, plus a not-found case for a resource that was never created.
- `pkg/deploy/mcp/kustomize` — `kustomize_apply`/`kustomize_delete`
  (`kustomize_test.go`): seeds a namespace directly against the envtest API
  server, writes a real kustomization fixture under the test temp dir, then
  drives the handlers through a `handlers.Registry.Find` dispatch adapter.
  `KUBEBUILDER_ASSETS` is put on `PATH` so the real setup-envtest `kubectl`
  binary exercises both the `kubectl kustomize` fallback build path and the
  `kubectl apply`/`delete` exec paths against the envtest apiserver.
- `pkg/mcp/server/diagnostics` — `find_pod_issues`,
  `find_deployment_issues`, `check_resource_limits`,
  `check_security_issues`, `analyze_namespace`, `get_warning_events`
  (`diagnostics_test.go`): seeds an unhealthy Pod (CrashLoopBackOff,
  privileged, no resource limits), a healthy control Pod, a partially
  available Deployment, a Service, and a Warning Event — including
  `/status` subresource writes, since envtest runs no kubelet or
  controller-manager — then drives each tool through
  `diagnostics.Register` + `handlers.Registry.Find` and asserts on the
  returned output. This covers the real `type=Warning` field selector and
  real status round-trips that the package's unit tests fake.
- `pkg/mcp/server/cluster` — `list_clusters`, `get_cluster_health`
  (`cluster_test.go`): writes a real kubeconfig for the envtest control
  plane and wires the real `pkg/cluster.Discoverer` behind
  `handlers.Deps`, so context enumeration, TLS client construction,
  `Discovery().ServerVersion()`, and `Nodes().List()` all run live (envtest
  has no kubelet, so health reports `0/0` nodes ready).
- `pkg/mcp/server/drift` — `detect_drift` (`drift_test.go`): stubs only the
  git half (the `ManifestReader`) and lets the real
  `gitops.DriftDetector` run against envtest, so RESTMapper discovery,
  dynamic-client GETs, and the missing/modified/synced classification are
  exercised end-to-end against seeded ConfigMaps.
- `pkg/mcp/server/policy` — `check_gatekeeper`,
  `get_ownership_policy_status`, `list_ownership_violations`,
  `install_ownership_policy`, `set_ownership_policy_mode`,
  `uninstall_ownership_policy` (`policy_test.go`): installs open-schema
  CRDs for `ConstraintTemplate` and the `K8sRequiredLabels` constraint
  (Gatekeeper itself has no controller or webhook in envtest, but the tools
  only do dynamic Get/List/Create/Update/Delete on those GVRs), then walks
  the whole install → inspect → change mode → list violations → uninstall
  lifecycle, including the "already exists" update branch and the
  not-found branches before install and after uninstall.
- `pkg/deploy/mcp/deploy` — all five tools (`deploy_test.go`):
  `scale_app`, `patch_app`, `list_cluster_capabilities`
  (`TestDeployScalePatchCapabilities`: seeds a Deployment directly through
  the typed clientset, then drives `deploy.HandleScaleApp` (verifying the
  new replica count on the live object), `deploy.HandlePatchApp` (verifying
  a strategic-merge label patch on the live object), and
  `deploy.HandleListClusterCapabilities` (the real `Nodes().List` path —
  envtest has no kubelet, so it reports zero nodes), plus an app-not-found
  case). `deploy_app` and `find_clusters_for_workload`
  (`TestDeployAppAndFindClusters`): `deploy_app` runs with the REAL
  factories the production `*Server` binds — the `gitops.ManifestReader`
  for the inline manifest string and the real `gitops.Syncer` for the
  dynamic-client create plus the server-side-apply re-apply round-trip —
  so RESTMapper discovery and the create/update classification run against
  the live apiserver (the package's unit tests stub the syncer); the
  dry-run arm asserts `would-apply` plus that no object lands, and the
  sensitive-kind gate is asserted end-to-end through the same validator
  shape. `find_clusters_for_workload` runs behind a real
  `multicluster.Selector` over a kubeconfig-backed
  `ClientManager`/`Executor` (the exact wiring `pkg/deploy/mcp/server.go`
  builds) against a seeded GPU Node carrying a
  `topology.kubernetes.io/region` label, so `GetCapabilitiesForCluster` →
  `isClusterLabel` → `clusterMeetsRequirements` all run live — the match
  case (GPU type/count, memory, CPU, region label) and the no-match case.
  The Node is deleted in a `t.Cleanup` so the zero-node assertions in
  `cluster_test.go` and `upgrades_test.go` keep holding.
- `pkg/deploy/mcp/app` — `get_app_instances`, `get_app_status`
  (`app_test.go`): seeds a Deployment with a hand-written `/status`
  reporting full availability (envtest runs no controller-manager), then
  drives `app.GetAppInstances` and `app.GetAppStatus` through the exported
  handlers the `app_adapter.go` wires into the deploy server, asserting the
  instance is found and the app aggregates as `healthy`, plus a not-found
  case. `get_app_logs` is out of scope — pod-log streaming needs a real
  kubelet.
- `pkg/mcp/tools/upgrades` — `detect_cluster_type`,
  `get_cluster_version_info`, `get_upgrade_status`,
  `get_upgrade_prerequisites` (`upgrades_test.go`): wires the real typed +
  dynamic clients behind `upgrades.ClusterAccess`, so each tool's OpenShift
  `ClusterVersion` probe (a real dynamic Get that returns not-found here)
  falls through to its vanilla-Kubernetes branch —
  `Discovery().ServerVersion`, `Nodes().List`, and `Pods().List` all run
  live against the apiserver. The OpenShift arms of the same four
  dual-branch tools run in `upgrades_openshift_test.go`
  (kubestellar-mcp#1604): it seeds the three OpenShift CRDs
  (`ClusterVersion`, `ClusterOperator`, `MachineConfigPool`) with the same
  open-schema `createOpenCRD` pattern `policy_test.go` uses, creates a
  `version` ClusterVersion plus one ClusterOperator and one
  MachineConfigPool with hand-written status blocks, and asserts each
  tool's OpenShift render (`**Cluster Type:** OpenShift`, the target
  version and progress message, the CO/MCP table rows, the
  OpenShift-specific prerequisite checks) against the live apiserver.
- `pkg/mcp/tools/upgrades` - `check_helm_release_upgrades`
  (`upgrades_helm_test.go`): the tool was long scoped here as "Helm
  machinery", but it never invokes Helm: it Lists `owner=helm` Secrets
  and decodes them in-process, so the suite seeds two revisions of one
  release secret (the exact `helm.sh/release.v1` gzip+base64+JSON payload
  Helm's SDK storage driver writes) plus an unlabeled decoy and a
  mistyped-typed decoy, and drives the real label-selector List, the
  type filtering, the revision dedup, and the render table against the
  live apiserver. The OpenShift/OLM-only tools
  (`check_olm_operator_upgrades`, `trigger_openshift_upgrade`) still need
  OLM machinery beyond plain CRDs and stay with the package's unit
  tests.

- `pkg/deploy/mcp/gitops` — `sync_from_git`, `reconcile`, `preview_changes`
  (`gitops_test.go`): builds a real local git repository (the same
  `file://`-scheme clone path `pkg/gitops`'s own unit tests use, via
  `NewManifestReaderWithSchemes`) containing a ConfigMap manifest, then
  drives `sync_from_git` through the real `gitops.Syncer` (a dynamic-client
  create/update round-trip against the envtest apiserver) and asserts the
  object lands in the cluster. `reconcile` and `preview_changes` are
  exercised against the same repo to assert the "unchanged" branch and that
  dry-run mode never mutates the cluster. `detect_drift` on this server is
  out of scope here — it is already covered end-to-end via
  `pkg/mcp/server/drift` in `drift_test.go` above.

- `pkg/mcp/server/rbac` — `audit_kubeconfig`, `find_resource_owners`
  (`rbac_more_test.go`): `audit_kubeconfig` writes a real kubeconfig for the
  envtest control plane (the same `writeIntegrationKubeconfig` helper
  `cluster_test.go` uses) and asserts the context is reported accessible —
  unlike `can_i` below, this tool never calls `SelfSubjectAccessReview`, so
  it is not affected by envtest's RBAC authorizer bypass. `find_resource_owners`
  seeds a Deployment and a directly-owned Pod (the OwnerReference is set by
  hand, since envtest runs no controller-manager to materialize the
  ReplicaSet link) and asserts the tool reports the owner chain on the live
  object.

- `pkg/deploy/cmd` + `pkg/metrics` — the metrics observability path
  (`deploy_metrics_test.go`, kubestellar-mcp#1760): the root command's
  `--mcp-server --metrics-addr` startup wiring — `setBuildInfo` →
  `startMetricsServer` → `runMCPServer` → deferred `shutdownMetricsServer`
  — with all four seams real (the unit tests stub them all), scraped over
  a real TCP socket. See the "Metrics observability path" section below
  for the full shape and the three documented remainders.
- `pkg/cmd/clusters`, `pkg/cmd/upgrade`, `pkg/cmd/ai` — the CLI command
  layer (`cmd_test.go`, kubestellar-mcp#1143): unlike the packages' own unit
  tests, which inject fakes (`run_test.go`'s `fakeDiscoverer`,
  `watch_command_test.go`'s fake `dynamic.Interface`,
  `query_test.go`'s `stubQueryDependencies`), this drives the real exported
  `cobra.Command` constructors — `clusters.NewClustersCommand`,
  `upgrade.NewWatchCommand`, `ai.NewQueryCommand`, the same ones
  `pkg/cmd/root.go` registers — through `cmd.ExecuteContext`, with
  `genericclioptions.ConfigFlags.KubeConfig` pointed at a real kubeconfig
  for the envtest control plane. `clusters list`/`clusters health` exercise
  the real `pkg/cluster.Discoverer` end-to-end (clientcmd loading, live
  `Discovery().ServerVersion()`/`Nodes().List()`); `watch-upgrade` issues a
  real dynamic `Get` for the OpenShift `ClusterVersion` CRD and returns the
  genuine apiserver not-found error before the watch loop starts. The
  `query` command's Claude API call has no local override hook reachable
  from the CLI, so — mirroring how `pkg/deploy/mcp/helm` below is a
  documented out-of-scope external dependency — this test only drives it
  up to the real, deterministic `ANTHROPIC_API_KEY`-missing error from
  `pkg/ai/claude.NewClient`, which still exercises the real cobra
  Args/RunE wiring a user hits running `kubestellar-ops query "..."`.

Still uncovered: `pkg/deploy/mcp/helm` (see below), the OpenShift/OLM-only
`upgrades` tools noted above, plus `can_i` noted in `rbac_test.go` — it calls
`SelfSubjectAccessReview`, which the default envtest apiserver answers with a
short-circuit "allowed by RBAC authorizer bypass" that does not reflect the
created Role/Binding, so the assertion surface would test the bypass rather
than the tool's real behavior.

Three `pkg/metrics` recording functions remain e2e-uncovered by design
(kubestellar-mcp#1760, which delivered the metrics-path composition test
below and documented these remainders): `RecordAIQuery` needs a live
Anthropic API (the same out-of-scope external dependency as `query`
above and `pkg/deploy/mcp/helm` below); `RecordDeprecatedToolCall` is
wired on the live wire arm (`rpcloop.ToolsCall`'s alias hook) but
production registers no deprecated alias yet, so the arm is unreachable
until the v1.0 deprecation cycle (#1469) arms one; and
`RecordResponseWriteFailure` needs a dead stdout mid-loop (a closed reply
pipe forcing EPIPE through the SIGPIPE registration the root command
wires), a harness of its own that the composition test does not attempt.

### Metrics observability path (`deploy_metrics_test.go`)

`test/integration/deploy_metrics_test.go`
(kubestellar-mcp#1760) drives the metrics observability path end-to-end
for the first time: the real `kubestellar-deploy` root command
(`pkg/deploy/cmd.NewRootCommand`, the same constructor
`cmd/kubestellar-deploy`'s `Execute` uses) with `--mcp-server` and
`--metrics-addr` set, so the full RunE startup wiring runs exactly as a
monitoring-enabled deployment runs it — the real `metrics.SetBuildInfo`
on `internal/version`'s values, the real `metrics.StartServer` listener
with its `/metrics` + `/healthz` mux, the real `mcp.RunMCPServer` over
swapped `os.Stdin`/`os.Stdout`, and the deferred `metrics.Shutdown` after
the loop exits on input EOF. Every unit test of this wiring
(`pkg/deploy/cmd/root_metrics_test.go`, `root_build_info_test.go`)
stubs all four seams, so the composition is what only this test sees: the
`mcpserver_build_info` series present on the listener's **first** scrape
(recorded before the listener starts), `/healthz` answering `200 ok` on
a real socket, the wire-path series (`mcpserver_discovery_latency_seconds`,
`mcpserver_tool_calls_total`) landing on the same registry the scrape
reads, and the listener actually closed after the command returns. The
stdio swap is `deploy_server_test.go`'s technique with a keep-open
request write end (the metrics listener is torn down by RunE's deferred
shutdown the moment the loop exits on EOF, so every scrape has to happen
while the loop is still blocked reading stdin).

### Why `pkg/deploy/mcp/helm` is out of scope for envtest

`envtest` only runs `kube-apiserver` + `etcd`; there is no kubelet, no
container runtime, and no `helm` binary in the CI image by default. A real
`helm install` round-trip also depends on chart repository access (network)
or a bundled local chart plus the Helm SDK's storage driver, which layers
significant harness complexity on top of the base envtest setup for a tool
that is a thin wrapper around the `helm` CLI/SDK rather than direct
apiserver calls. Per the issue's own recommendation, this is a documented
gap rather than a forced-fit envtest test: revisit if/when a kind-based
(Option B) suite is introduced, which does have a real kubelet and can
install a chart end-to-end.

## Running locally

Prerequisites: Go (matching `go.mod`), and `setup-envtest` to fetch the
`kube-apiserver`/`etcd`/`kubectl` binaries envtest needs (no live cluster or
kubeconfig required):

```sh
go install sigs.k8s.io/controller-runtime/tools/setup-envtest@latest
export KUBEBUILDER_ASSETS="$(setup-envtest use -p path 1.30.x)"
make test-integration
```

`make test-integration` runs `go test -tags integration -race ./test/integration/...`.

The `-race` flag matches the unit suite's `build-test.yml` invocation
(kubestellar-mcp#1745): this suite is the only place the two servers'
concurrent wire compositions run - `rpcloop.Loop.Run` with the shared
`writeMu` write serialization, the deploy server's `os.Pipe` stdio swap
and its drain goroutine (`swapDeployStdio`), and the real
`multicluster.ClientManager`/`Selector` fan-out behind the wire tests -
plus the `gitops.Syncer` round-trips against a live apiserver, the
package #857's production race lived in. A `WARNING: DATA RACE` here is
a release blocker, not a flake to re-run past: both production races in
this repository's history (#631, #857) were caught by the race detector.
`scripts/__tests__/integration-race-detector.test.sh` pins the parity
in both directions. `-race` needs `CGO_ENABLED=1` (gcc) locally.

## CI

`.github/workflows/integration-test.yml` runs this suite on pull requests
that touch `pkg/**`, `internal/**`, `test/integration/**`, `Makefile`,
`go.mod`, or `go.sum`. It installs `setup-envtest`, downloads the
`kube-apiserver`/`etcd` binaries into `KUBEBUILDER_ASSETS`, and runs
`make test-integration`.
