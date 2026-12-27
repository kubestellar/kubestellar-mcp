---
title: kubestellar-mcp
description: AI-powered multi-cluster Kubernetes tools for Claude Code
---

# kubestellar-mcp

AI-powered multi-cluster Kubernetes tools for Claude Code.

**Single-cluster UX for multi-cluster reality** - work with your **apps**, not your **clusters**.

## Components

| Binary | Plugin | Description |
|--------|--------|-------------|
| **kubestellar-ops** | kubestellar-ops | Multi-cluster diagnostics, RBAC analysis, security checks |
| **kubestellar-deploy** | kubestellar-deploy | App-centric deployment, GitOps, smart workload placement |

## Quick Start

### 1. Install the Binaries

```bash
# Install via Homebrew
brew tap kubestellar/tap
brew install kubestellar-ops kubestellar-deploy

# Or install individually
brew install kubestellar-ops      # Diagnostics only
brew install kubestellar-deploy   # Deployment only
```

### 2. Install the Claude Code Plugins

```
/plugin marketplace add kubestellar/claude-plugins
```

Then go to `/plugin` → **Marketplaces** tab → click **Update** on kubestellar marketplace.

Go to `/plugin` → **Discover** tab and install:
- **kubestellar-ops** - for diagnostics, RBAC, security
- **kubestellar-deploy** - for deployment, GitOps

### 3. Verify Installation

Run `/mcp` in Claude Code - you should see:
```
plugin:kubestellar-ops:kubestellar-ops · ✓ connected
plugin:kubestellar-deploy:kubestellar-deploy · ✓ connected
```

> **Linux and Intel-macOS users:** the plugin manifests currently resolve the
> binaries at `/opt/homebrew/bin` (the Apple-Silicon Homebrew prefix), so this
> verification step fails on those platforms even though the binaries installed
> correctly on your own prefix. Until the claude-plugins manifests are fixed,
> use the [OpenCode configuration](#opencode) below instead: the same servers,
> run with the bare `kubestellar-ops --mcp-server` / `kubestellar-deploy
> --mcp-server` commands that resolve from your PATH on every platform.

### 4. Start Using

Ask Claude:
- "List my Kubernetes clusters"
- "Find pods with issues"
- "Where is nginx running?"
- "Check for security misconfigurations"

---

## Developer Documentation

- [Architecture and Developer Guide](./ARCHITECTURE.md)
- [MCP Tool Schemas](./tool-schemas.md) - every tool's parameter contract, generated from the Go registration sites

## Operations

- [Service Level Objectives (SLOs/SLIs)](./slo.md)
- [Alert rules](./alerts/README.md) - importable `PrometheusRule` aligned with the SLOs above
- [Grafana dashboard](./dashboards/README.md) - importable overview dashboard for `pkg/metrics` series
- [Runbooks](https://github.com/kubestellar/kubestellar-mcp/tree/main/runbooks) - startup/shutdown, cluster discovery failures, credential rotation, connectivity loss, release rollback
- [Postmortem template](./postmortem-template.md) - used for incident writeups
- [Severity levels](./severity-levels.md) - P1-P4 incident severity scale used by the incident template and postmortem requirement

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

Coming from the retired `kubectl-claude` tool? See [`HOMEBREW.md`](HOMEBREW.md) for the migration guide.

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

---

## Claude Code Plugin Setup

### Adding the Marketplace

1. In Claude Code, run:
   ```
   /plugin marketplace add kubestellar/claude-plugins
   ```

2. Go to `/plugin` → **Marketplaces** tab

3. Click **Update** on the kubestellar marketplace to refresh the plugin list

### Installing Plugins

1. Go to `/plugin` → **Discover** tab

2. Search for "kubestellar" or browse the list

3. Select and install:
   - **kubestellar-ops** - Multi-cluster diagnostics, RBAC analysis, security checks
   - **kubestellar-deploy** - App-centric deployment, GitOps, smart workload placement

4. The plugins will automatically connect to the installed binaries

### Verifying Connection

Run `/mcp` in Claude Code to see connected MCP servers:

```
plugin:kubestellar-ops:kubestellar-ops · ✓ connected
plugin:kubestellar-deploy:kubestellar-deploy · ✓ connected
```

If a plugin shows disconnected, ensure the binary is installed and in your PATH:
```bash
which kubestellar-ops
which kubestellar-deploy
```

> **Linux and Intel-macOS users:** a `which` hit does not clear this failure.
> The plugin manifests resolve the binaries at `/opt/homebrew/bin` (the
> Apple-Silicon Homebrew prefix) regardless of your prefix, so the plugin
> cannot start them even though they are installed and working. Until the
> claude-plugins manifests are fixed, use the [OpenCode
> configuration](#opencode) instead: the same servers, run with the bare
> `kubestellar-ops --mcp-server` / `kubestellar-deploy --mcp-server` commands
> that resolve from your PATH on every platform.

### Allow Tools Without Prompts

To avoid permission prompts for each tool call, add to `~/.claude/settings.json`:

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

### Troubleshooting

**Plugins not showing in Discover tab:**
1. Go to `/plugin` → **Marketplaces** tab
2. Click **Update** on the kubestellar marketplace
3. Return to **Discover** tab and search again

**Plugin shows disconnected:**
1. Verify binary is installed: `which kubestellar-ops`
2. Verify binary works: `kubestellar-ops version`
3. Restart Claude Code
4. On Linux or Intel macOS, the above can all pass and the plugin still
   fails: the plugin manifests hardcode `/opt/homebrew/bin/<binary>` (the
   Apple-Silicon Homebrew prefix), which does not exist on those platforms.
   Until the claude-plugins manifests are fixed, use the [OpenCode
   configuration](#opencode) instead (the same servers as bare
   PATH-resolving commands).

**Marketplace not found:**
```
/plugin marketplace remove kubestellar
/plugin marketplace add kubestellar/claude-plugins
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

---

## kubestellar-ops

Multi-cluster Kubernetes diagnostics, RBAC analysis, and security checks.

### Example Usage

- "List my Kubernetes clusters"
- "Find pods with issues across all clusters"
- "Check for security misconfigurations"
- "What permissions does the admin service account have?"
- "Show me warning events in kube-system"
- "Analyze the default namespace"

### Tools

#### Cluster Management
| Tool | Description |
|------|-------------|
| `list_clusters` | Discover clusters from kubeconfig |
| `get_cluster_health` | Check cluster health status |
| `get_nodes` | List cluster nodes with status |
| `audit_kubeconfig` | Audit all clusters for connectivity and recommend cleanup |

#### Workload Tools
| Tool | Description |
|------|-------------|
| `get_pods` | List pods with filtering options |
| `get_deployments` | List deployments |
| `get_services` | List services |
| `get_nodes` | List nodes in a cluster |
| `get_events` | Get recent events |
| `describe_pod` | Get detailed pod information |
| `get_pod_logs` | Retrieve pod logs |

#### RBAC Analysis
| Tool | Description |
|------|-------------|
| `get_roles` | List Roles in a namespace |
| `get_cluster_roles` | List ClusterRoles |
| `get_role_bindings` | List RoleBindings |
| `get_cluster_role_bindings` | List ClusterRoleBindings |
| `can_i` | Check if you can perform an action |
| `analyze_subject_permissions` | Full RBAC analysis for any subject |
| `describe_role` | Detailed view of Role/ClusterRole rules |
| `audit_kubeconfig` | Audit all kubeconfig clusters for connectivity and recommend cleanup |
| `find_resource_owners` | Find who owns/manages resources |

#### Diagnostic Tools
| Tool | Description |
|------|-------------|
| `find_pod_issues` | Find CrashLoopBackOff, ImagePullBackOff, OOMKilled, pending pods |
| `find_deployment_issues` | Find stuck rollouts, unavailable replicas, ReplicaSet errors |
| `check_resource_limits` | Find pods without CPU/memory limits |
| `check_security_issues` | Find privileged containers, root users, host network |
| `analyze_namespace` | Comprehensive namespace analysis |
| `get_warning_events` | Get only Warning events |
| `find_resource_owners` | Find who owns/manages resources |

#### OPA Gatekeeper Policy Tools
| Tool | Description |
|------|-------------|
| `check_gatekeeper` | Check if OPA Gatekeeper is installed and healthy |
| `get_ownership_policy_status` | Get ownership policy configuration and violation count |
| `list_ownership_violations` | List resources missing required ownership labels |
| `install_ownership_policy` | Install ownership labels policy (dryrun/warn/enforce modes) |
| `set_ownership_policy_mode` | Change policy enforcement mode |
| `uninstall_ownership_policy` | Remove the ownership policy |

#### Upgrade Tools
| Tool | Description |
|------|-------------|
| `detect_cluster_type` | Detect cluster distribution (OpenShift, EKS, GKE, AKS, kubeadm, k3s, kind) |
| `get_cluster_version_info` | Get current version and available upgrades |
| `check_olm_operator_upgrades` | Check OLM operators for pending upgrades |
| `check_helm_release_upgrades` | List Helm releases and their versions |
| `get_upgrade_prerequisites` | Validate upgrade readiness |
| `trigger_openshift_upgrade` | Trigger OpenShift cluster upgrade (requires confirmation) |
| `get_upgrade_status` | Monitor upgrade progress |

#### GitOps Tools
| Tool | Description |
|------|-------------|
| `detect_drift` | Detect configuration drift between Git manifests and cluster state |

### Slash Commands

| Command | Description |
|---------|-------------|
| [`/k8s-health`](../commands/k8s-health.md) | Check health of all clusters |
| [`/k8s-issues`](../commands/k8s-issues.md) | Find pod and deployment issues |
| [`/k8s-security`](../commands/k8s-security.md) | Check for security misconfigurations |
| [`/k8s-rbac`](../commands/k8s-rbac.md) | Analyze RBAC permissions |
| [`/k8s-analyze`](../commands/k8s-analyze.md) | Comprehensive namespace analysis |
| [`/k8s-audit-kubeconfig`](../commands/k8s-audit-kubeconfig.md) | Audit kubeconfig clusters |
| [`/k8s-ownership`](../commands/k8s-ownership.md) | Manage ownership tracking with OPA Gatekeeper |
| [`/k8s-upgrade-check`](../commands/k8s-upgrade-check.md) | Check for available upgrades (cluster, OLM, Helm) |
| [`/k8s-upgrade`](../commands/k8s-upgrade.md) | Guided cluster upgrade with safety checks |

Each command has a full reference in [`commands/`](../commands/README.md) (usage, examples, and the MCP tools it calls); start from [`commands/TEMPLATE.md`](../commands/TEMPLATE.md) when adding a new one.

---

## kubestellar-deploy

App-centric multi-cluster deployment and operations.

### Example Usage

- "Where is nginx running?"
- "Get logs from my api service"
- "Deploy my ML model to clusters with GPUs"
- "Are my clusters in sync with git?"
- "Scale my app to 5 replicas across all clusters"

### Tools

#### App Discovery & Status
| Tool | Description |
|------|-------------|
| `get_app_instances` | Find all instances of an app across clusters |
| `get_app_status` | Unified health view (healthy/degraded/failed) |
| `get_app_logs` | Aggregated logs with cluster labels |

#### Smart Deployment
| Tool | Description |
|------|-------------|
| `deploy_app` | Deploy to clusters matching criteria (GPU, memory, labels) |
| `scale_app` | Scale across all clusters where app runs |
| `patch_app` | Apply patches everywhere at once |

#### Cluster Resources
| Tool | Description |
|------|-------------|
| `list_cluster_capabilities` | GPU, CPU, memory per cluster; unqueryable clusters named in `uncheckedClusters` |
| `find_clusters_for_workload` | Find clusters that can run a workload; unqueryable clusters named in `uncheckedClusters` |

#### GitOps
| Tool | Description |
|------|-------------|
| `detect_drift` | Find clusters that diverged from git |
| `sync_from_git` | Apply manifests from git repository |
| `reconcile` | Bring clusters back in sync |
| `preview_changes` | Dry-run to see what would change |

#### Helm
| Tool | Description |
|------|-------------|
| `helm_install` | Install or upgrade a Helm chart to clusters |
| `helm_uninstall` | Uninstall a Helm release from clusters |
| `helm_list` | List Helm releases across clusters |
| `helm_rollback` | Rollback a Helm release to a previous revision |

#### Kustomize
| Tool | Description |
|------|-------------|
| `kustomize_build` | Build kustomize output from a directory containing kustomization.yaml |
| `kustomize_apply` | Build and apply kustomize output to clusters |
| `kustomize_delete` | Build kustomize output and delete those resources from clusters |

#### Resources
| Tool | Description |
|------|-------------|
| `kubectl_apply` | Apply any Kubernetes manifest to clusters |
| `delete_resource` | Delete a Kubernetes resource from clusters |

#### Labels
| Tool | Description |
|------|-------------|
| `add_labels` | Add labels to a Kubernetes resource across clusters |
| `remove_labels` | Remove labels from a Kubernetes resource across clusters |

### Slash Commands

| Command | Description | Type |
|---------|-------------|------|
| [`/app-status`](../commands/app-status.md) | Show status of an app across all clusters | Plugin skill |
| [`/app-logs`](../commands/app-logs.md) | Get aggregated logs from an app | Plugin skill |
| [`/deploy`](../commands/deploy.md) | Deploy or update an app | Plugin skill |
| [`/gitops-sync`](../commands/gitops-sync.md) | Sync clusters from git | Plugin skill |
| [`/gitops-drift`](../commands/gitops-drift.md) | Check for drift from git | Plugin skill |
| [`/delete`](../commands/delete.md) | Delete Kubernetes resources from clusters | Natural language only |
| [`/helm-install`](../commands/helm-install.md) | Install or upgrade a Helm chart to multiple clusters | Natural language only |
| [`/helm-rollback`](../commands/helm-rollback.md) | Rollback a Helm release to a previous revision | Natural language only |
| [`/helm-uninstall`](../commands/helm-uninstall.md) | Uninstall a Helm release from clusters | Natural language only |
| [`/kustomize`](../commands/kustomize.md) | Apply kustomize configurations to multiple clusters | Natural language only |
| [`/label`](../commands/label.md) | Add or remove labels from resources across clusters | Natural language only |

Commands marked **Plugin skill** arrive as `/commands` when you install the `kubestellar-deploy` plugin in Claude Code. Commands marked **Natural language only** are not plugin skills; invoke them by asking in natural language (e.g., "install the nginx chart on the gpu cluster") — the underlying MCP tools are fully available to any MCP-compatible client.

Each command has a full reference in [`commands/`](../commands/README.md) (usage, examples, and the MCP tools it calls); start from [`commands/TEMPLATE.md`](../commands/TEMPLATE.md) when adding a new one.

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
kubestellar-ops watch-upgrade --context=prod-cluster --interval=5s

# Show version information
kubestellar-ops version

# Generate shell completion
kubestellar-ops completion bash

# List available commands
kubestellar-ops help
```

#### Live Progress Bar

The `watch-upgrade` command displays a self-updating progress bar that overwrites itself:

```
⏳ 4.18.30 [###########---------------------------------------]  22% (200/906) cloud-controller-manager
```

When complete:
```
✅ 4.18.30 [##################################################] 100%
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

| Variable | Description |
|----------|-------------|
| `KUBECONFIG` | Path to kubeconfig file to use instead of the default Kubernetes client lookup path |
| `ANTHROPIC_API_KEY` | Required for the `query` command and natural language cluster queries backed by Claude |

## Contributing

Contributions are welcome! Please read our [contributing guidelines](https://github.com/kubestellar/kubestellar-mcp/blob/main/CONTRIBUTING.md).

## Community

KubeStellar is a CNCF sandbox project with an active community, and this repository is part of it. The channels below are the parent project's; they are where kubestellar-mcp development is discussed too.

- Instantly get access to our documents and meeting invites at [kubestellar.io/joinus](http://kubestellar.io/joinus)
- The [`#kubestellar-dev` channel](https://cloud-native.slack.com/archives/C097094RZ3M) in the [CNCF Slack workspace](https://slack.cncf.io/)
- The [kubestellar-dev](https://groups.google.com/g/kubestellar-dev) mailing list for development discussions and the [kubestellar-users](https://groups.google.com/g/kubestellar-users) mailing list for user discussions
- The [community meeting calendar](https://calendar.google.com/calendar/event?action=TEMPLATE&tmeid=MWM4a2loZDZrOWwzZWQzZ29xanZwa3NuMWdfMjAyMzA1MThUMTQwMDAwWiBiM2Q2NWM5MmJlZDdhOTg4NGVmN2ZlOWUzZjZjOGZlZDE2ZjZmYjJmODExZjU3NTBmNTQ3NTY3YTVkZDU4ZmVkQGc&tmsrc=b3d65c92bed7a9884ef7fe9e3f6c8fed16f6fb2f811f5750f547567a5dd58fed%40group.calendar.google.com&scp=ALL) for community meetings and events
- Recordings of past community meetings on [YouTube](https://www.youtube.com/@kubestellar)

Questions about using these tools are welcome in `#kubestellar-dev`; bug reports and feature requests for this repository belong in [issues](https://github.com/kubestellar/kubestellar-mcp/issues).

## License

Apache License 2.0 - see [LICENSE](https://github.com/kubestellar/kubestellar-mcp/blob/main/LICENSE) for details.
