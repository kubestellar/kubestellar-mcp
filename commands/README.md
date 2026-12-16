# Commands

Reference docs for every slash command kubestellar-mcp documents: how to ask for it in natural language, examples, step-by-step behavior, and the MCP tools it calls.

**What ships as plugin skills:** The `kubestellar-ops` plugin ships 9 skills (all ops commands below). The `kubestellar-deploy` plugin ships 5 skills: `/app-status`, `/app-logs`, `/deploy`, `/gitops-sync`, `/gitops-drift`. These 14 commands arrive as `/commands` when you install the plugins in Claude Code.

**Natural-language-only:** The remaining 6 deploy commands — `/delete`, `/helm-install`, `/helm-rollback`, `/helm-uninstall`, `/kustomize`, `/label` — are not plugin skills. They are documented natural-language patterns for MCP tools (`delete_resource`, `helm_install`, `helm_rollback`, `helm_uninstall`, `kustomize_apply`/`kustomize_build`/`kustomize_delete`, `add_labels`/`remove_labels`) that are fully available to any MCP-compatible client (including Claude Code via the plugin's MCP server). In Claude Code, invoke them by asking in natural language (e.g., "install the nginx chart on the gpu cluster") rather than typing a `/command`.

The same MCP tools are available to any MCP-compatible client.

> Contributors: start from [TEMPLATE.md](./TEMPLATE.md) when adding a new command reference doc so the structure stays consistent across this directory.

## kubestellar-ops commands

| Command | Reference |
|---------|-----------|
| `/k8s-health` | [k8s-health.md](k8s-health.md) |
| `/k8s-issues` | [k8s-issues.md](k8s-issues.md) |
| `/k8s-security` | [k8s-security.md](k8s-security.md) |
| `/k8s-rbac` | [k8s-rbac.md](k8s-rbac.md) |
| `/k8s-analyze` | [k8s-analyze.md](k8s-analyze.md) |
| `/k8s-audit-kubeconfig` | [k8s-audit-kubeconfig.md](k8s-audit-kubeconfig.md) |
| `/k8s-ownership` | [k8s-ownership.md](k8s-ownership.md) |
| `/k8s-upgrade-check` | [k8s-upgrade-check.md](k8s-upgrade-check.md) |
| `/k8s-upgrade` | [k8s-upgrade.md](k8s-upgrade.md) |

## kubestellar-deploy commands

| Command | Reference |
|---------|-----------|
| `/app-status` | [app-status.md](app-status.md) |
| `/app-logs` | [app-logs.md](app-logs.md) |
| `/deploy` | [deploy.md](deploy.md) |
| `/gitops-sync` | [gitops-sync.md](gitops-sync.md) |
| `/gitops-drift` | [gitops-drift.md](gitops-drift.md) |
| `/delete` | [delete.md](delete.md) |
| `/helm-install` | [helm-install.md](helm-install.md) |
| `/helm-rollback` | [helm-rollback.md](helm-rollback.md) |
| `/helm-uninstall` | [helm-uninstall.md](helm-uninstall.md) |
| `/kustomize` | [kustomize.md](kustomize.md) |
| `/label` | [label.md](label.md) |

The `docs-check` gate (`scripts/check_docs_tool_coverage.py`) fails CI when a `commands/<name>.md` exists without its row in the README and `docs/index.md` slash-command tables, so the tables and this directory cannot silently drift apart.
