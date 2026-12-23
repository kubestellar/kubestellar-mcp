# Architecture and Developer Guide

## Overview

`kubestellar-mcp` ships two Go binaries that expose Kubernetes operations as MCP tools over stdio:

- `kubestellar-ops`: diagnostics, RBAC analysis, security checks, and upgrade helpers
- `kubestellar-deploy`: app-centric multi-cluster deployment, GitOps, Helm, kubectl, kustomize, and labeling workflows

Both binaries follow the same high-level pattern:

1. a Cobra root command parses flags
2. `--mcp-server` switches the process into MCP server mode
3. the MCP server reads JSON-RPC requests from stdin
4. a tool handler performs Kubernetes work through `client-go`
5. the server writes a JSON-RPC response to stdout

## Repository structure

### `cmd/`

`cmd/` contains the compiled entrypoints.

- `cmd/kubestellar-ops/main.go` starts the diagnostics binary
- `cmd/kubestellar-deploy/main.go` starts the deployment binary

The `main` packages stay intentionally thin and delegate almost immediately into `pkg/`.

### `pkg/`

`pkg/` contains the application logic.

#### Shared and diagnostics-oriented packages

- `pkg/cmd/`: Cobra command tree for `kubestellar-ops`
  - `root.go` wires global flags, natural-language query mode, and MCP mode
  - `clusters/`, `ai/`, and `upgrade/` provide subcommands
- `pkg/mcp/server/`: the `kubestellar-ops` MCP server
  - `server.go` defines MCP request/response types, the stdio loop, and dispatch; `tool_registry.go` owns the package-level `handlers.Registry` that fixes the `tools/list` order
  - `handlers/` is a leaf package holding `Deps`, the shared `ToolHandler`/`ToolDef` types, the argument helpers, and the `Registry`; it never imports the server or a domain sub-package, so domain packages can depend on it without an import cycle
  - `pkg/mcp/server/{cluster,diagnostics,drift,policy,rbac,workloads}/`: one sub-package per tool domain, each owning its schemas, handlers, and tests, and each exposing a `Register(*handlers.Registry)` (or `Tools()`) entry point
  - the remaining top-level `*_registry.go` files (plus `cluster_tools.go` and `upgrades.go`) are pure wiring: their `init()` registers a domain into the package registry in the fixed catalog order
  - the upgrade domain lives outside this tree in `pkg/mcp/tools/upgrades/`; `upgrades.go` only bridges its tool defs into the registry
- `pkg/cluster/`: kubeconfig-based cluster discovery and health checks
- `pkg/gitops/`: manifest reading, drift detection, and sync logic reused by MCP handlers
- `pkg/ai/claude/`: optional natural-language CLI query support for `kubestellar-ops query`
- `pkg/progress/`: CLI progress helpers

#### Deployment-oriented packages

- `pkg/deploy/cmd/`: Cobra root command for `kubestellar-deploy`
- `pkg/deploy/mcp/`: the `kubestellar-deploy` MCP server glue
  - `server.go` owns the MCP loop and dispatch; `registry.go` owns the ordered tool catalog, concatenating each domain's tool definitions in the fixed `tools/list` order
  - `tooldef/` is a leaf package holding the single `ToolDef` type (schema + handler) shared by the root package and every domain sub-package
  - `manifest_util.go` holds the cross-domain manifest guards (sensitive kinds, namespace kinds, YAML helpers)
  - `<domain>_adapter.go` files are pure wiring that bind each domain sub-package's `Tools(...)` to the root `Server`
  - `pkg/deploy/mcp/{app,deploy,gitops,helm,kubectl,kustomize,labels}/`: one sub-package per tool domain, each owning its schemas, handlers, and tests; each exposes a `Tools(...)` function that binds its dependencies at construction and returns `[]tooldef.ToolDef`
- `pkg/multicluster/`: kubeconfig-backed client management, cluster selection, and parallel execution across clusters

### `commands/`

`commands/` contains markdown command descriptions used by the Claude Code plugin/marketplace experience. These files explain user-facing workflows such as deploy, delete, app status, and GitOps operations. They are not compiled into the Go binaries, but they should stay aligned with the MCP tools exposed by the servers.

## Running locally

### Build the binaries

```bash
go build -o ./bin/kubestellar-ops ./cmd/kubestellar-ops
go build -o ./bin/kubestellar-deploy ./cmd/kubestellar-deploy
```

### Run an MCP server directly

The servers speak newline-delimited JSON-RPC over stdio, so they can be launched directly from a terminal:

```bash
./bin/kubestellar-ops --mcp-server
./bin/kubestellar-deploy --mcp-server
```

They will wait for MCP requests on stdin and write responses to stdout.

### Connect a local build to Claude Code

The README documents the supported plugin workflow. For local development, the easiest path is:

1. build the binary into `./bin`
2. prepend that directory to your `PATH`
3. install or update the `kubestellar/claude-plugins` marketplace in Claude Code
4. install the `kubestellar-ops` and/or `kubestellar-deploy` plugins
5. run `/mcp` in Claude Code and verify the plugin connects

Example shell setup:

```bash
export PATH="$PWD/bin:$PATH"
```

Because the plugin launches the named binary from `PATH`, putting your local build first lets Claude Code exercise your in-repo changes without publishing a release.

If you want a quick manual smoke test before opening Claude Code, send an initialize request yourself:

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' | ./bin/kubestellar-ops --mcp-server
```

## Request/response lifecycle for an MCP tool call

The two binaries implement the same lifecycle, with slightly different internal helper packages.

### 1. Process startup

- `cmd/kubestellar-ops/main.go` calls `pkg/cmd.Execute()`
- `cmd/kubestellar-deploy/main.go` calls `pkg/deploy/cmd.Execute()`
- the root Cobra command checks `--mcp-server`
- MCP mode creates a server instance (`pkg/mcp/server.NewServer` or `pkg/deploy/mcp.NewServer`)

### 2. MCP handshake

Once started, the server reads JSON-RPC messages from stdin.

- `initialize` returns protocol version, server name/version, and tool capability metadata
- `tools/list` returns the tool catalog and JSON schema for each tool
- `initialized` / `notifications/initialized` is accepted as a notification without a response

Both servers share one stdio loop: `pkg/mcp/rpcloop` owns newline-delimited framing (`bufio.Scanner`, bounded by `rpcloop.DefaultMaxFrameSize`, 1 MiB), parse-error replies, context cancellation, EOF-as-clean-shutdown, and mutex-serialized response writes.
`rpcloop.Dispatch` owns the shared method table (`initialized` / `notifications/initialized`, `ping`, and `-32601 Method not found: <method>`), so `pkg/mcp/server/server.go` and `pkg/deploy/mcp/server.go` each supply only their own `initialize`, `tools/list`, and `tools/call` handlers. Since kubestellar-mcp#1804 an id-less unrecognized method under the `notifications/` prefix (`notifications/cancelled`, `notifications/roots/list_changed`, ...) is swallowed with no reply and no protocol-error counter - an unrecognized notification, not an unknown method - while an id-bearing method on the same prefix keeps the counted `-32601` reply (a notification never carries an id, so one that does is a spec violation worth counting). Since kubestellar-mcp#1643 the `tools/call` body is shared too: `rpcloop.ToolsCall` owns the params-decode failure reply, the `InstrumentToolCall` wrap, the single `-32602` unknown-tool reply code (both binaries; `kubestellar-deploy` previously replied `-32601`), and the deprecated-alias record/log leg, so each server supplies only its decode, registry lookup plus handler invocation, and reply shaping.

### 3. Tool dispatch

When Claude Code invokes `tools/call`:

1. the server unmarshals the tool name and arguments
2. `handleToolsCall` / `handleToolCall` looks the tool up by name in its registry — `findToolHandler` over the package-level `handlers.Registry` in `pkg/mcp/server/server.go`, `findToolDef` over the server's once-built `toolDefs()` slice in `pkg/deploy/mcp/server.go`; there is no per-tool switch in either server (registration is the only dispatch wiring)
3. the selected handler validates input and performs the operation

Examples:

- ops handlers receive a `*handlers.Deps` (`pkg/mcp/server/handlers`) and call `deps.GetClientForCluster()` or `deps.Discoverer`
- deploy handlers commonly use `multicluster.ClientManager`, `Executor`, and `Selector`
- GitOps handlers call into `pkg/gitops`

### 4. Kubernetes work

Handlers then execute the real operation:

- read-only diagnostics call Kubernetes list/get APIs
- multi-cluster operations fan out across all discovered contexts
- deploy workflows aggregate per-cluster results
- GitOps workflows load manifests, compare desired state, and optionally apply changes

### 5. Response encoding

Finally the server wraps the result into an MCP `tools/call` response and writes one JSON line to stdout.

There is one important implementation difference:

- `kubestellar-ops` handlers usually return `(string, bool, metrics.ErrorKind)` where the string is preformatted human-readable output, the boolean marks error state, and the third value is the handler's own classification of its failure into the closed `error_kind` enum (`kubestellar-mcp#1609`; see the `ToolHandler` doc in `pkg/mcp/server/handlers/registry.go`)
- `kubestellar-deploy` handlers usually return structured Go values that `server.go` marshals into formatted JSON text for the MCP response body

## How to add a new tool

Start by deciding which MCP server owns the capability:

- add diagnostics, RBAC, security, and upgrade tools to `pkg/mcp/server/`
- add deployment and app-operation tools to `pkg/deploy/mcp/`

### Step 1: choose the domain sub-package

Every tool domain lives in its own sub-package, owning its schemas, handlers, and tests:

- add diagnostics logic to `pkg/mcp/server/diagnostics/` or a new domain-specific sub-package under `pkg/mcp/server/`
- add deploy/GitOps/Helm/kubectl logic to the matching `pkg/deploy/mcp/{app,deploy,gitops,helm,kubectl,kustomize,labels}/` sub-package

### Step 2: define the tool and add it to the domain's catalog

Expose the tool to MCP clients by adding it to your domain sub-package's catalog entry point:

- for `kubestellar-ops` domains, add the schema and handler to the package's `Register(reg *handlers.Registry)` (`pkg/mcp/server/drift/register.go`, `rbac/register.go`, `policy/register.go`, `workloads/register.go`, `diagnostics/register.go`) or its `Tools() []handlers.ToolDef` (`pkg/mcp/server/cluster/register.go`); a plain new domain may instead call the package-level `RegisterTool(schema, handler)` from `pkg/mcp/server/tool_registry.go` in a new `tools_<domain>_registry.go` wiring file, the way `upgrades.go` bridges `pkg/mcp/tools/upgrades`
- for `kubestellar-deploy` domains, add the `tooldef.ToolDef` to the package's `Tools(...)` constructor (`pkg/deploy/mcp/app/register.go` and its siblings), which binds the domain's dependencies at construction

At this stage define:

- the tool name
- a clear description
- the JSON input schema
- required fields

### Step 3: register the domain with the server

Registration is the only dispatch wiring; there is no per-tool switch in either server.

- for `kubestellar-ops`, the domain bridge files (`pkg/mcp/server/tools_<domain>_registry.go`, `cluster_tools.go`, `upgrades.go`) call the domain's `Register`/`Tools` from `init()`, which adds it to the package-level `handlers.Registry` that `handleToolsCall` looks the tool up in by name
- for `kubestellar-deploy`, the server's `toolDefs()` (`pkg/deploy/mcp/registry.go`) concatenates each domain's `Tools(...)` via the `<domain>_adapter.go` files; a new domain adds one adapter method and one `append` line there, and `handleToolCall` dispatches by looking the name up in that registry

This is what connects the public MCP tool name to your Go handler.

### Step 4: implement the handler

Implementation conventions differ slightly by binary:

#### `kubestellar-ops`

- implement a plain function with the `handlers.ToolHandler` signature: `func(ctx context.Context, d *handlers.Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind)`; handlers never receive `*Server`
- use `d.GetClientForCluster`, `d.GetDynamicClientForCluster`, `d.GetRESTConfigForCluster`, `d.Discoverer`, or shared helpers
- return a readable text summary, whether the call should be marked as an error, and the handler's own `error_kind` classification of the failure ("" for a success, or when the cause cannot be classified; `metrics.ClassifyError` at typed failure points, hand-set kinds only where the classification is the point - see `pkg/mcp/server/handlers/registry.go`, kubestellar-mcp#1609)

#### `kubestellar-deploy`

- implement a plain function in the domain sub-package that receives the domain's `Deps` as an argument and returns a structured response object and an `error`
- unmarshal the raw arguments into a typed request struct
- the canonical dependency shape for multi-cluster domains is `fanout.Deps` (`pkg/deploy/mcp/fanout`): `DiscoverClusterNames()` plus `ExecuteOnSelected(ctx, clusterNames, fn)`, with `fanout.ResolveTargets(clusters, deps)` supplying the shared "default the target clusters to discovery when the caller passed none" prologue (kubestellar-mcp#1637-#1639). The struct-of-funcs `Deps` shapes in `kubectl`, `kustomize`, `deploy` and the `labels` alias satisfy it through an `AsFanout()` adapter; the `helm` and `gitops` `Server` shapes expose it as a method. `Executor`, `Selector`, and `ClientManager` remain what the root `*Server` wires underneath
- the domain's `Tools(...)` constructor binds the handler into the `tooldef.ToolDef`; handlers are not methods on `*Server`

### Step 5: add tests

Add focused unit tests beside the implementation, in the domain sub-package.

Examples already in the repo:

- `pkg/mcp/server/tools_test.go`
- `pkg/mcp/server/diagnostics/diagnostics_test.go`
- `pkg/deploy/mcp/app/app_test.go`
- `pkg/deploy/mcp/adapters_wiring_test.go` (pins every domain adapter the registry concatenates)

Favor the existing testing style:

- exercise the handler directly
- inject fakes/stubs for cluster discovery, kube clients, or manifest readers where supported
- assert both success output and error cases

### Step 6: update user-facing docs when needed

If the tool changes the user experience, update the relevant files:

- `README.md` or `docs/index.md` tool tables — `make docs-check` fails CI until every registered tool appears in them, so add the row in the same PR
- matching markdown in `commands/` if the Claude Code command descriptions should surface the new workflow (same check: every `commands/<name>.md` needs its slash-command table row)

## Deprecating and renaming a tool (the v1.0 stable-API contract)

The v1.0 roadmap promises "breaking changes only via deprecation cycle" for
MCP tool names (ROADMAP.md, tracked in #1469). A rename is therefore never a
hard break: the old name is registered as a **deprecated alias** of the new
one, and both stay served until the removal version.

- `kubestellar-ops`: call `RegisterDeprecatedTool(oldName, newName,
  sinceVersion, removalVersion)` from `pkg/mcp/server` (it binds the alias
  to the new name's registered handler and panics if `newName` is not
  registered, so a typo'd migration target fails at startup).
- `kubestellar-deploy`: call the `Server.RegisterDeprecatedTool(...)` method
  with the same arguments (same fail-fast contract).

Each call dispatched through an alias still executes the replacement's
handler, so existing clients keep working, and the server records
`mcpserver_deprecated_tool_calls_total{tool}` (the old name is the label)
plus one structured `deprecated tool alias called` log line carrying the
replacement and removal version. `tools/list` keeps serving the old name
with a `DEPRECATED since ... use ... instead` description until the removal.

**Policy: a renamed tool serves both names for two minor releases, then
removes the old one.** The removal itself is a normal registry edit (delete
the `RegisterDeprecatedTool` call); make it once
`mcpserver_deprecated_tool_calls_total` has been quiet for the full window -
the counter and the informational `MCPServerDeprecatedToolCalls` alert exist
precisely so that decision is data-driven rather than a guessed date.

## Testing approach

The repository is mostly covered by Go unit tests colocated with the implementation.

### What is tested

- Cobra command behavior in `pkg/cmd/...` and `pkg/deploy/cmd/...`
- kubeconfig and cluster discovery logic in `pkg/cluster/` and `pkg/multicluster/`
- MCP request handling and tool execution in `pkg/mcp/server/` and `pkg/deploy/mcp/`
- GitOps helpers in `pkg/gitops/`
- Claude prompt/client helpers in `pkg/ai/claude/`

### Recommended local checks

Run these before sending changes for review:

```bash
go test ./...
go vet ./...
```

The GitHub Actions workflow in `.github/workflows/build-test.yml` also runs `go build -v ./...`, `go test -v -race -coverprofile=coverage.out ./...`, and `golangci-lint` - plus many more enforcement gates before and after the tests (a new-file gofmt ratchet, `make shell-lint`, the total and per-package coverage ratchets, the G204 exec-site ledger, the `scripts/__tests__/` shell suites, the inline workflow-logic drift check, and the `dashboard-alert-lint.yml` docs gates). Every gate names the file it enforces and is local-runnable; see [`CONTRIBUTING.md`](../CONTRIBUTING.md)'s "PR gates beyond `go test`" section for the full list with the local command for each, so a red check you did not expect is diagnosable before your first push rather than after it.

That combination keeps command wiring, MCP protocol handling, and Kubernetes helper logic from drifting out of sync.
