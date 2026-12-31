# kubestellar-mcp

AI-powered multi-cluster Kubernetes tools for Claude Code.

**Single-cluster UX for multi-cluster reality** - work with your **apps**, not your **clusters**.

## Why KubeStellar

`kubestellar-mcp` is the AI entry point to the **KubeStellar platform** — a CNCF Sandbox ecosystem for multi-cluster Kubernetes orchestration.

| Sub-project | Role |
|-------------|------|
| [kubestellar](https://github.com/kubestellar/kubestellar) | Core engine — BindingPolicy, WDS, ITS, WEC workload propagation |
| [console](https://github.com/kubestellar/console) | Web dashboard — 350+ card types, AI missions, GPU and LLM-d monitoring |
| [console-marketplace](https://github.com/kubestellar/console-marketplace) | 70+ community card presets, dashboards, and themes (GPU/AI/ML, ArgoCD, OPA, Falco, security) |
| [console-kb](https://github.com/kubestellar/console-kb) | AI knowledge base — community missions and operational runbooks |
| **kubestellar-mcp** | **This repo** — MCP server for Claude, Cursor, Windsurf, VS Code |

`kubestellar-mcp` lets AI agents inspect and operate clusters through natural language. For visual dashboards and AI missions, see [KubeStellar Console](https://console.kubestellar.io).

## Components

| Binary | Description |
|--------|-------------|
| **kubestellar-ops** | Multi-cluster diagnostics, RBAC analysis, security checks |
| **kubestellar-deploy** | App-centric deployment, GitOps, smart workload placement |

## Documentation

Additional documentation lives in [`docs/`](docs/):

- [`docs/index.md`](docs/index.md) - expanded setup, plugin workflow, CLI usage, and operational guidance
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) - architecture overview and contributor guide for the two MCP servers, request lifecycle, and how to add new tools
- [`docs/tool-schemas.md`](docs/tool-schemas.md) - every MCP tool's parameter contract, generated from the registration sites (what a live `tools/list` returns, in readable form)

If you are contributing new MCP capabilities, start with [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md); it is the best guide to how the servers are organized and where new tools should be added.

### Operations

- [`docs/slo.md`](docs/slo.md) - Service Level Objectives and Indicators
- [`docs/alerts/`](docs/alerts/README.md) - importable Prometheus alert rules aligned with the SLOs
- [`docs/dashboards/`](docs/dashboards/README.md) - importable Grafana dashboard
- [`runbooks/`](runbooks/) - operational runbooks (startup/shutdown, cluster discovery failures, credential rotation, connectivity loss, release rollback)
- [`docs/postmortem-template.md`](docs/postmortem-template.md) - incident postmortem template
- [`docs/severity-levels.md`](docs/severity-levels.md) - P1-P4 incident severity scale used by the incident template and postmortem requirement

## Installation

### Homebrew (Recommended)

```bash
brew tap kubestellar/tap

# Install diagnostics tools
brew install kubestellar-ops

# Install deployment tools
brew install kubestellar-deploy

# Or install both
brew install kubestellar-ops kubestellar-deploy
```

Coming from the retired `kubectl-claude` tool? See [`docs/HOMEBREW.md`](docs/HOMEBREW.md) for the migration guide.

### From Releases

Download from [GitHub Releases](https://github.com/kubestellar/kubestellar-mcp/releases).

### From Source

**Prerequisites:** Go 1.26+ (`go version` to verify)

```bash
git clone https://github.com/kubestellar/kubestellar-mcp.git
cd kubestellar-mcp

# Build both binaries
go build -o bin/kubestellar-ops ./cmd/kubestellar-ops
go build -o bin/kubestellar-deploy ./cmd/kubestellar-deploy

sudo mv bin/kubestellar-* /usr/local/bin/
```

## Claude Code Plugins

### Step 1: Add the KubeStellar Marketplace

In Claude Code, run:

```
/plugin marketplace add kubestellar/claude-plugins
```

### Step 2: Install the Plugins

```
/plugin install kubestellar-ops
/plugin install kubestellar-deploy
```

Or:
1. Go to `/plugin` → **Marketplaces** tab → click **Update** on kubestellar marketplace
2. Go to `/plugin` → **Discover** tab → Install **kubestellar-ops** and/or **kubestellar-deploy**

### Step 3: Verify

Run `/mcp` in Claude Code - you should see:

```
plugin:kubestellar-ops:kubestellar-ops · ✓ connected
plugin:kubestellar-deploy:kubestellar-deploy · ✓ connected
```

> **Linux and Intel-macOS users:** the plugin manifests currently resolve the
> binaries at `/opt/homebrew/bin` (the Apple-Silicon Homebrew prefix), so this
> verification step fails on those platforms even though the binaries installed
> correctly on your own prefix. Until the claude-plugins manifests are fixed,
> use the [Other AI Clients](#other-ai-clients-vs-code-cursor-windsurf)
> configuration instead: the same servers, run with the bare
> `kubestellar-ops --mcp-server` / `kubestellar-deploy --mcp-server` commands
> that resolve from your PATH on every platform.

### Allow Tools Without Prompts

Add to `~/.claude/settings.json`:

```json
{
  "permissions": {
    "allow": [
      "mcp__plugin_kubestellar-ops_kubestellar-ops__*",
      "mcp__plugin_kubestellar-deploy_kubestellar-deploy__*"
    ]
  }
}
```

Or run in Claude Code:

```
/allowed-tools add mcp__plugin_kubestellar-ops_kubestellar-ops__*
/allowed-tools add mcp__plugin_kubestellar-deploy_kubestellar-deploy__*
```


## Other AI Clients (VS Code, Cursor, Windsurf)

You can run either binary as a generic MCP stdio server with `kubestellar-ops --mcp-server` or `kubestellar-deploy --mcp-server`. Any MCP-compatible client can use the binary over stdio.

### VS Code (GitHub Copilot)

Create `.vscode/mcp.json`:

```json
{
  "servers": {
    "kubestellar-ops": {
      "command": "kubestellar-ops",
      "args": ["--mcp-server"]
    }
  }
}
```

### Cursor

Create `.cursor/mcp.json`:

```json
{
  "mcpServers": {
    "kubestellar-ops": {
      "command": "kubestellar-ops",
      "args": ["--mcp-server"]
    }
  }
}
```

### Windsurf

Add to `~/.codeium/windsurf/mcp_config.json`:

```json
{
  "mcpServers": {
    "kubestellar-ops": {
      "command": "kubestellar-ops",
      "args": ["--mcp-server"]
    }
  }
}
```

### OpenCode

[OpenCode](https://opencode.ai) is an open-source AI coding agent.
Add the following to your project's `opencode.json` or `opencode.jsonc`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "kubestellar-ops": {
      "type": "local",
      "command": ["kubestellar-ops", "--mcp-server"],
      "enabled": true
    },
    "kubestellar-deploy": {
      "type": "local",
      "command": ["kubestellar-deploy", "--mcp-server"],
      "enabled": true
    }
  }
}
```

After adding, run `opencode mcp list` and verify both servers show as connected.

> **For your AI agent** — Copy and paste this message into your OpenCode session to have it configure the MCP tools automatically:
>
> ```
> Install kubestellar-ops and kubestellar-deploy:
>
>   # macOS — Homebrew
>   brew tap kubestellar/tap
>   brew install kubestellar-ops kubestellar-deploy
>
>   # Linux — download from GitHub Releases (assets are named with the
>   # version, so resolve it first; releases/latest points at the newest
>   # stable, not the nightlies)
>   VER=$(curl -s -o /dev/null -w '%{redirect_url}' https://github.com/kubestellar/kubestellar-mcp/releases/latest | grep -o 'tag/[^/]*$' | cut -d / -f 2 | tr -d v)
>   curl -LO "https://github.com/kubestellar/kubestellar-mcp/releases/latest/download/kubestellar-ops_${VER}_linux_amd64.tar.gz"
>   curl -LO "https://github.com/kubestellar/kubestellar-mcp/releases/latest/download/kubestellar-deploy_${VER}_linux_amd64.tar.gz"
>   tar xzf "kubestellar-ops_${VER}_linux_amd64.tar.gz"
>   tar xzf "kubestellar-deploy_${VER}_linux_amd64.tar.gz"
>   sudo mv kubestellar-ops kubestellar-deploy /usr/local/bin/
>
>   # Or build from source (any OS, requires Go 1.26+)
>   git clone https://github.com/kubestellar/kubestellar-mcp.git
>   cd kubestellar-mcp
>   go build -o /usr/local/bin/kubestellar-ops ./cmd/kubestellar-ops
>   go build -o /usr/local/bin/kubestellar-deploy ./cmd/kubestellar-deploy
>
> Then create opencode.jsonc in the project root with:
>   {
>     "$schema": "https://opencode.ai/config.json",
>     "mcp": {
>       "kubestellar-ops": {
>         "type": "local",
>         "command": ["kubestellar-ops", "--mcp-server"],
>         "enabled": true
>       },
>       "kubestellar-deploy": {
>         "type": "local",
>         "command": ["kubestellar-deploy", "--mcp-server"],
>         "enabled": true
>       }
>     }
>   }
>
> Verify with: opencode mcp list
> ```

### Generic MCP Client (stdio)

```bash
kubestellar-ops --mcp-server
kubestellar-deploy --mcp-server
```

## Kubernetes RBAC

The MCP binaries use your active kubeconfig by default. If you run them in-cluster, bind the same permissions to the pod ServiceAccount.

| Use case | Typical permissions |
|----------|---------------------|
| **kubestellar-ops** read-only | `get`, `list`, `watch` on namespaces, nodes, pods, pods/log, services, endpoints, deployments, replica sets, statefulsets, daemonsets, jobs, cronjobs, events, resourcequotas, limitranges, roles, rolebindings, clusterroles, and clusterrolebindings |
| **kubestellar-deploy** write | Everything above, plus `create`, `update`, `patch`, and `delete` on the resource types you plan to manage |

Example read-only ClusterRole:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubestellar-mcp-readonly
rules:
  - apiGroups: [""]
    resources: ["namespaces", "nodes", "pods", "pods/log", "services", "endpoints", "events", "resourcequotas", "limitranges"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["apps", "batch"]
    resources: ["deployments", "replicasets", "statefulsets", "daemonsets", "jobs", "cronjobs"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["rbac.authorization.k8s.io"]
    resources: ["roles", "rolebindings", "clusterroles", "clusterrolebindings"]
    verbs: ["get", "list", "watch"]
```

For write workflows, add `create`, `update`, `patch`, and `delete` to the resource rules you actually need.

### OPA Gatekeeper ownership-policy tools

The six ownership-policy tools (`check_gatekeeper`, `get_ownership_policy_status`, `list_ownership_violations`, `install_ownership_policy`, `set_ownership_policy_mode`, `uninstall_ownership_policy`) read and write two API groups the rules above do not cover: `templates.gatekeeper.sh` (resource `constrainttemplates`) and `constraints.gatekeeper.sh` (resource `k8srequiredlabels`).

Read-only use (`get_ownership_policy_status`, `list_ownership_violations`) needs `get` on both resources:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubestellar-mcp-gatekeeper-readonly
rules:
  - apiGroups: ["templates.gatekeeper.sh"]
    resources: ["constrainttemplates"]
    verbs: ["get"]
  - apiGroups: ["constraints.gatekeeper.sh"]
    resources: ["k8srequiredlabels"]
    verbs: ["get"]
```

Policy management (`install_ownership_policy`, `set_ownership_policy_mode`, `uninstall_ownership_policy`) additionally needs `create`, `update`, and `delete` on the same two resources.

Gatekeeper itself must be installed on the cluster first (in its `gatekeeper-system` namespace); `check_gatekeeper` verifies that using only the core-group permissions the example role above already grants. Note that with the read permissions above missing, `get_ownership_policy_status` and `list_ownership_violations` report the policy as not installed rather than as a permission error, so a Forbidden read looks like an absent policy.

## Troubleshooting

### Plugin not showing
- Restart Claude Code, VS Code, Cursor, or Windsurf after installing or upgrading the binary.
- Verify the binary is on your PATH with `which kubestellar-ops`.
- If it is not found, reinstall it or move it into a directory already on your PATH.

### Permission / RBAC errors
- Run `kubectl auth can-i --list` to see what your current identity can access.
- Compare the output with the permissions described in the [Kubernetes RBAC](#kubernetes-rbac) section above.
- If needed, update your Role, ClusterRole, or binding before retrying the MCP client.

### kubeconfig problems
- Confirm the active context with `kubectl config current-context`.
- Check whether `KUBECONFIG` is set and points to the kubeconfig file you expect.
- If the wrong cluster is selected, switch contexts or update the environment variable and retry.

### Manual smoke test
- You can verify the MCP server starts without opening an AI client.
- Run the initialize request below and confirm you get a JSON-RPC response back.
```bash
echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}' | ./bin/kubestellar-ops --mcp-server
```

### Updating

Update the CLI tools via Homebrew:

```bash
brew update
brew upgrade kubestellar-ops kubestellar-deploy
```

Update the plugins in Claude Code:

```
/plugin update kubestellar-ops
/plugin update kubestellar-deploy
```

---

## kubestellar-ops

Multi-cluster Kubernetes diagnostics, RBAC analysis, and security checks.

### Example Usage

- "List my Kubernetes clusters"
- "Find pods with issues across all clusters"
- "Check for security misconfigurations"
- "What permissions does the admin service account have?"
- "Show me warning events in kube-system"

### Features

| Category | Tools |
|----------|-------|
| **Cluster** | `list_clusters`, `get_cluster_health`, `get_nodes` |
| **Workloads** | `get_pods`, `get_deployments`, `get_services`, `get_nodes`, `get_events`, `describe_pod`, `get_pod_logs` |
| **RBAC** | `get_roles`, `get_cluster_roles`, `get_role_bindings`, `get_cluster_role_bindings`, `can_i`, `analyze_subject_permissions`, `describe_role`, `audit_kubeconfig`, `find_resource_owners` |
| **Diagnostics** | `find_pod_issues`, `find_deployment_issues`, `check_resource_limits`, `check_security_issues`, `analyze_namespace`, `get_warning_events` |
| **Gatekeeper** | `check_gatekeeper`, `get_ownership_policy_status`, `list_ownership_violations`, `install_ownership_policy`, `set_ownership_policy_mode`, `uninstall_ownership_policy` |
| **Upgrades** | `detect_cluster_type`, `get_cluster_version_info`, `check_olm_operator_upgrades`, `check_helm_release_upgrades`, `get_upgrade_prerequisites`, `trigger_openshift_upgrade`, `get_upgrade_status` |
| **GitOps** | `detect_drift` |

### Slash Commands

| Command | Description |
|---------|-------------|
| [`/k8s-health`](commands/k8s-health.md) | Check health of all clusters |
| [`/k8s-issues`](commands/k8s-issues.md) | Find pod and deployment issues |
| [`/k8s-security`](commands/k8s-security.md) | Check for security misconfigurations |
| [`/k8s-rbac`](commands/k8s-rbac.md) | Analyze RBAC permissions |
| [`/k8s-analyze`](commands/k8s-analyze.md) | Comprehensive namespace analysis |
| [`/k8s-audit-kubeconfig`](commands/k8s-audit-kubeconfig.md) | Audit kubeconfig clusters and recommend cleanup |
| [`/k8s-ownership`](commands/k8s-ownership.md) | Manage ownership tracking with OPA Gatekeeper |
| [`/k8s-upgrade-check`](commands/k8s-upgrade-check.md) | Check for available upgrades |
| [`/k8s-upgrade`](commands/k8s-upgrade.md) | Upgrade cluster (master and nodes) |

Each command has a full reference in [`commands/`](commands/README.md) (usage, examples, and the MCP tools it calls); start from [`commands/TEMPLATE.md`](commands/TEMPLATE.md) when adding a new one.

---

## kubestellar-deploy

App-centric multi-cluster deployment and operations.

### Example Usage

- "Where is nginx running?"
- "Get logs from my api service"
- "Deploy my ML model to clusters with GPUs"
- "Are my clusters in sync with git?"
- "Scale my app to 5 replicas across all clusters"

### Features

| Category | Tools |
|----------|-------|
| **App Discovery** | `get_app_instances`, `get_app_status`, `get_app_logs` |
| **Deployment** | `deploy_app`, `scale_app`, `patch_app` |
| **Placement** | `list_cluster_capabilities`, `find_clusters_for_workload` (clusters that could not be queried are named in `uncheckedClusters`, never recommended) |
| **GitOps** | `sync_from_git`, `detect_drift`, `reconcile`, `preview_changes` |
| **Helm** | `helm_install`, `helm_uninstall`, `helm_list`, `helm_rollback` |
| **Kustomize** | `kustomize_build`, `kustomize_apply`, `kustomize_delete` |
| **Resources** | `kubectl_apply`, `delete_resource` |
| **Labels** | `add_labels`, `remove_labels` |

### Slash Commands

| Command | Description | Type |
|---------|-------------|------|
| [`/app-status`](commands/app-status.md) | Show status of an app across all clusters | Plugin skill |
| [`/app-logs`](commands/app-logs.md) | Get aggregated logs from an app | Plugin skill |
| [`/deploy`](commands/deploy.md) | Deploy or update an app | Plugin skill |
| [`/gitops-sync`](commands/gitops-sync.md) | Sync clusters from git | Plugin skill |
| [`/gitops-drift`](commands/gitops-drift.md) | Check for drift from git | Plugin skill |
| [`/delete`](commands/delete.md) | Delete a resource across clusters | Natural language only |
| [`/helm-install`](commands/helm-install.md) | Install or upgrade a Helm chart across clusters | Natural language only |
| [`/helm-rollback`](commands/helm-rollback.md) | Rollback a Helm release to a previous revision | Natural language only |
| [`/helm-uninstall`](commands/helm-uninstall.md) | Uninstall a Helm release from clusters | Natural language only |
| [`/kustomize`](commands/kustomize.md) | Build and apply a kustomize overlay across clusters | Natural language only |
| [`/label`](commands/label.md) | Add or remove labels on a resource across clusters | Natural language only |

Commands marked **Plugin skill** arrive as `/commands` when you install the `kubestellar-deploy` plugin in Claude Code. Commands marked **Natural language only** are not plugin skills; invoke them by asking in natural language (e.g., "install the nginx chart on the gpu cluster") — the underlying MCP tools are fully available to any MCP-compatible client.

Each command has a full reference in [`commands/`](commands/README.md) (usage, examples, and the MCP tools it calls); start from [`commands/TEMPLATE.md`](commands/TEMPLATE.md) when adding a new one.

### Example Workflows

**"Where is my app running?"**
```
nginx is running on 3 clusters:
  - prod-east: 3 replicas, healthy
  - prod-west: 3 replicas, healthy
  - staging: 1 replica, healthy
```

**"Deploy to GPU clusters"**
```
Found 2 clusters with nvidia.com/gpu
Deployed to gpu-cluster-1, gpu-cluster-2
All healthy
```

**"Check for drift"**
```
Drift detected:
  - prod-west: ConfigMap/app-config differs
  - staging: Deployment/api has extra replicas
```

**"Install nginx-ingress with Helm"**
```
Installing nginx-ingress to 3 clusters...
  - prod-east: Installed nginx-ingress v1.10.0
  - prod-west: Installed nginx-ingress v1.10.0
  - staging: Installed nginx-ingress v1.10.0
All releases healthy
```

**"Apply kustomize overlay"**
```
Building kustomize from overlays/production...
Applied to 2 clusters:
  - prod-east: 5 resources applied
  - prod-west: 5 resources applied
```

**"Delete the test deployment"**
```
Deleted deployment/test from 3 clusters:
  - prod-east: deleted
  - prod-west: deleted
  - staging: deleted
```

---

## CLI Usage

### kubestellar-ops

```bash
# Run as MCP server (for Claude Code)
kubestellar-ops --mcp-server

# List clusters
kubestellar-ops clusters list

# Check cluster health
kubestellar-ops clusters health

# Ask a natural language question about your clusters (requires ANTHROPIC_API_KEY)
kubestellar-ops query "show me all pods that are not running"

# Watch OpenShift upgrade with live progress bar
kubestellar-ops watch-upgrade

# Show version information
kubestellar-ops version

# Generate shell completion
kubestellar-ops completion bash

# List available commands
kubestellar-ops help
```

### kubestellar-deploy

```bash
# Run as MCP server (deployment, GitOps, Helm, kubectl, and kustomize tools)
kubestellar-deploy --mcp-server

# Show version information
kubestellar-deploy version

# Generate shell completion
kubestellar-deploy completion bash

# List available commands
kubestellar-deploy help
```

`kubestellar-deploy` does not currently expose standalone deployment subcommands. Outside MCP server mode, the CLI only provides informational commands such as `version`, `completion`, and `help`. App deployment, GitOps, Helm, kubectl, kustomize, and labeling workflows are available through the MCP tool server started with `--mcp-server`. To target a different Kubernetes environment, point `KUBECONFIG` at the desired kubeconfig (or switch the active context in that kubeconfig) before starting the binary.

## Environment Variables

| Variable | Used by | Description |
|----------|---------|-------------|
| `KUBECONFIG` | `kubestellar-ops`, `kubestellar-deploy` | Path to the kubeconfig file to use instead of the default Kubernetes client lookup path |
| `ANTHROPIC_API_KEY` | `kubestellar-ops` | Required for the `query` command and natural-language cluster queries backed by Claude |

### Related runtime flags

`kubestellar-ops` also inherits the standard Kubernetes client flags from `kubectl`, so contributors can override cluster selection and request behavior at runtime without additional environment variables. Common examples include:

- `--context` to select a kubeconfig context
- `--namespace` to scope namespaced operations
- `--request-timeout` to override API request timeouts
- `--cluster`, `--user`, `--server`, `--token`, and TLS flags for advanced auth/connection overrides
- `--all-clusters`, `--target-cluster`, and `--mcp-server` for KubeStellar-specific behavior
- `--metrics-addr` to opt in to serving Prometheus `/metrics` (and a `/healthz` liveness endpoint) on an address such as `127.0.0.1:9090`; disabled unless set (see [`docs/slo.md`](docs/slo.md))
- `--v`, `--logtostderr`, and `--log_file` (klog flags) to raise log verbosity for troubleshooting

`kubestellar-deploy` exposes the same `--mcp-server`, `--metrics-addr` (Prometheus `/metrics` on e.g. `127.0.0.1:9091`), and klog flags (`--v`, `--logtostderr`, `--log_file`) as `kubestellar-ops`, and does not require any environment variables beyond Kubernetes client configuration. It does not take the Kubernetes client flags or `--all-clusters`/`--target-cluster`; it reads cluster access from your kubeconfig.

## Related Projects

- [KubeStellar](https://kubestellar.io) - Multi-cluster orchestration platform
- [KubeStellar Console](https://console.kubestellar.io) - AI-powered web dashboard for multi-cluster management

## Community

KubeStellar is a CNCF sandbox project with an active community, and this repository is part of it. The channels below are the parent project's; they are where kubestellar-mcp development is discussed too.

- Instantly get access to our documents and meeting invites at [kubestellar.io/joinus](http://kubestellar.io/joinus)
- The [`#kubestellar-dev` channel](https://cloud-native.slack.com/archives/C097094RZ3M) in the [CNCF Slack workspace](https://slack.cncf.io/)
- The [kubestellar-dev](https://groups.google.com/g/kubestellar-dev) mailing list for development discussions and the [kubestellar-users](https://groups.google.com/g/kubestellar-users) mailing list for user discussions
- The [community meeting calendar](https://calendar.google.com/calendar/event?action=TEMPLATE&tmeid=MWM4a2loZDZrOWwzZWQzZ29xanZwa3NuMWdfMjAyMzA1MThUMTQwMDAwWiBiM2Q2NWM5MmJlZDdhOTg4NGVmN2ZlOWUzZjZjOGZlZDE2ZjZmYjJmODExZjU3NTBmNTQ3NTY3YTVkZDU4ZmVkQGc&tmsrc=b3d65c92bed7a9884ef7fe9e3f6c8fed16f6fb2f811f5750f547567a5dd58fed%40group.calendar.google.com&scp=ALL) for community meetings and events
- Recordings of past community meetings on [YouTube](https://www.youtube.com/@kubestellar)
- The [KubeStellar governance](https://github.com/kubestellar/kubestellar/blob/main/GOVERNANCE.md) and [roadmap](ROADMAP.md) for how decisions are made here

Questions about using these tools are welcome in `#kubestellar-dev`; bug reports and feature requests for this repository belong in [issues](https://github.com/kubestellar/kubestellar-mcp/issues).

## Contributing

Contributions are welcome! Please read our [contributing guidelines](CONTRIBUTING.md).

## License

Apache License 2.0 - see [LICENSE](LICENSE) for details.
