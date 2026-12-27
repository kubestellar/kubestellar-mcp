# kubestellar-mcp Roadmap

> **Status**: Living document — updated each minor release cycle.

This roadmap describes the planned direction for `kubestellar-mcp` across three horizons.
It is not a commitment; priorities shift with community feedback and upstream changes.
File an issue or comment here to influence what gets prioritized.

## Current State - v0.9.x (December 2026)

### What works today

| Capability | Status |
|------------|--------|
| **kubestellar-ops** MCP server | ✅ Stable |
| **kubestellar-deploy** MCP server | ✅ Stable |
| Claude Code plugin (Homebrew + marketplace) | ✅ Stable |
| VS Code / Cursor / Windsurf (stdio) | ✅ Stable |
| Multi-cluster cluster listing and health | ✅ Stable |
| RBAC audit and permission analysis | ✅ Stable |
| Gatekeeper / OPA policy tools | ✅ Stable |
| App-centric deployment across clusters | ✅ Stable |
| GitOps drift detection | ✅ Stable |
| Helm install / rollback across clusters | ✅ Stable |
| Kustomize build + apply | ✅ Stable |
| Prometheus reconciliation metrics | ✅ Shipped - GitOps sync/drift counters (`pkg/gitops/sync.go`, `pkg/gitops/drift.go`) |
| Prometheus metrics from the MCP servers | ✅ Shipped - opt-in `--metrics-addr` on both binaries, `/metrics` endpoint (`pkg/metrics`), Grafana dashboard and alert rules in `docs/` |
| Dynamic API discovery | ✅ Shipped - GVR maps replaced by live discovery |
| Structured per-tool-call audit logging | ✅ Shipped - `pkg/mcp/rpcloop.InstrumentToolCall` with trace/span IDs |
| GitOps SSRF protection | ✅ Shipped - `pkg/security/netguard` blocks disallowed outbound IPs, classified as `blocked_ip` in tool-error metrics |
| Envtest GitOps integration coverage | ✅ Shipped - `pkg/deploy/mcp/gitops` tools exercised against a live apiserver |
| Release cadence | ✅ Weekly stable (v0.9.27 Dec 13, v0.9.28 Dec 20, v0.9.29 Dec 27) plus nightlies |
| Changelog pre-flight on the stable tag | ✅ Shipped - `Changelog pre-flight` in `release.yml` (#1613, issue #1596, the port of console#25389) runs `scripts/check-release-changelog.sh` before the tag push and fails the release when entry bullets still sit under `[Unreleased]`, the `## [vX.Y.Z]` section for the version being cut does not exist, or that section's heading is malformed (anything but `## [vX.Y.Z] - YYYY-MM-DD` with exactly one date - the doubled-date shape PR #1674 landed unseen before v0.9.28's tag, #1675) (nightly tags are exempt by tag shape) |
| OpenSSF Scorecard CI | ✅ Fixed — stale worktree submodule removed (#170) |
| Dependabot / automated dep updates | ✅ Configured — `.github/dependabot.yml` (#179) |
| Workflow action pinning | ✅ Shipped - every `uses:` in `.github/workflows/` resolves to a 40-char commit SHA |
| Scheduled-workflow liveness watch | ✅ Shipped - `startup-failure-patrol.yml` (the `startup_failure` burst class, #1536) plus the `alert-canary.yml` liveness, stuck-queued and dependency-audit legs, and the `incident-label-ensure.yml` liveness leg the canary gained with #1624: every scheduled workflow that carries a guarantee now has a detector for the run-that-never-starts and never-runs classes, with the by-hand backstop recorded in the runbooks |
| Branch protection on `main` | ⚠️ Partial — a repository ruleset blocks deletion and force-pushes and requests Copilot review, but no rule requires a human approver or status checks yet; the #178 ask (PR + 1 approver + required checks) remains a repo-admin action |

---

## Near-term - v0.9.x close-out (Q1 2027)

### Discovery and distribution
- [x] Publish to the [MCP Registry](https://registry.modelcontextprotocol.io) — [listed as `io.github.kubestellar/kubestellar-mcp`](https://registry.modelcontextprotocol.io/v0/servers?search=kubestellar), active since 2026-09-25 (`publish-mcp-registry.yml`, wired into `release.yml` by #951; the one-off 422 from the over-100-char description was fixed by #979). A direct `modelcontextprotocol/servers` PR is superseded: that repository's README now routes community servers to the Registry instead of accepting directory PRs, so the Registry entry this repo already ships is the current submission channel. **Status (2026-12-23): the entry is current** (newest listed version `0.9.29-nightly.20261223`, published by that morning's nightly; stables listed through `0.9.28`). The registry receives every release (the eleven stables v0.9.17-v0.9.28 — v0.9.20 never shipped: its 2026-10-25 stable release run failed on the GoReleaser nightly-tag collision, #1331 — plus the nightly cadence) and the publish job now verifies it did: the "Verify registry received the published version" step added by #1513 queries the registry pagination-safely and fails the release when the published version is not listed. The 2026-12-08 "frozen at 0.9.16-nightly" reading that briefly rode this row (#1497, withdrawn) was a pagination artifact of the search endpoint's default page - it returns only the oldest 30 entries with no `next_cursor` - so any manual check of the entry must pass `limit=100` (#1506).
- [x] List on [glama.ai/mcp/servers](https://glama.ai/mcp/servers) — [listed as `kubestellar/kubestellar-mcp`](https://glama.ai/mcp/servers/kubestellar/kubestellar-mcp) with the README, LICENSE, and release-download links (auto-ingested from the GitHub repository and the MCP Registry; no manual form submission was needed)
- [x] Add GitHub topics: `mcp`, `model-context-protocol`, `kubernetes`, `multi-cluster`, `ai-agents` - set 2026-12-04 in the org-wide settings pass (this repo now carries `ai`, `kubernetes`, `kubernetes-operator`, `kubestellar`, `llm`, `mcp`, `model-context-protocol`)
- [x] Link from main `kubestellar/kubestellar` README ecosystem section - linked in the ecosystem table and the AI-native stack callout

### Technical debt / hardening
- [x] Gate the weekly stable tag on the changelog promotion state — the `Changelog pre-flight` step in `release.yml` (#1596, ported from console#25389's gate by PR #1613) runs `scripts/check-release-changelog.sh` between the version calculation and the tag push, failing the release when `[Unreleased]` still carries entry bullets, the version section is missing, or the version heading is malformed (the state that shipped v0.9.27 with commit-subject release notes while the curated record sat unpromoted); `scripts/__tests__/check-release-changelog.test.sh` pins all three drift classes, the release-ready state and the nightly exemption, and `scripts/__tests__/changelog-tag-containment-drift.test.sh` carries the pre-tag promotion state (#1628) so the containment guard and the pre-flight agree on the staged-promotion shape. The third drift class (malformed version heading) was added after PR #1674's heading rewrite doubled the v0.9.28 date on `main` and both existing classes stayed green - classes 1 and 2 count bullets and grep the bracketed version as a substring, neither reads the heading's shape (#1675)
- [x] Fix OpenSSF Scorecard CI — remove stale `.worktrees/docs-61-62` from git index (#170)
- [x] Configure Dependabot for automated Go module updates (#179)
- [ ] Enforce branch protection on `main` (require PR + 1 approver + status checks) — repo-admin action, not fixable in a code PR; closed not-planned, remains outstanding (#178). Partial protection exists since January 2026: the "Copilot review for default branch" ruleset blocks deletion and force-pushes and requests Copilot review on default-branch PRs, but adds no human-approver or check requirement
- [x] Harden workflow token permissions to least-privilege (`read-all` default, scoped writes) (#172)
- [x] Pin all GitHub Actions to commit SHAs - every `uses:` in `.github/workflows/` now resolves to a 40-char commit SHA, including the `kubestellar/infra` reusable workflow references; done after #171 was closed not-planned
- [x] Validate and restrict URL schemes in GitOps manifest fetching (HTTP → HTTPS only) (#175)
- [x] Pin GoReleaser action version (remove `version: latest`) (#176)

### Tooling expansion
- [x] Domain-split `pkg/mcp/server/tools.go` (65KB → focused files) — architect PR #177 (merged); `pkg/mcp/server/` is now split into `tool_registry.go` and per-domain `tools_*_registry.go` files
- [x] Add Prometheus metrics to ops server reconciliation path — `kubestellar-deploy`'s GitOps `reconcile`/`sync_from_git` path records `mcpserver_gitops_sync_total`/`mcpserver_gitops_sync_duration_seconds` (`pkg/gitops/sync.go`), and `detect_drift` records `mcpserver_gitops_drift_total`/`mcpserver_gitops_drift_duration_seconds` (`pkg/gitops/drift.go`)
- [x] Split ops tool handlers into the `pkg/mcp/server/handlers` leaf package - handlers receive `*handlers.Deps` instead of `*server.Server`, unblocking per-domain sub-packages (#1002)
- [x] Improve error messages for RBAC analysis on locked-down clusters (#1570): authorization rejections on the RBAC tools' own reads (the `can_i` SelfSubjectAccessReview, `analyze_subject_permissions`' two binding lists, `describe_role`'s Role/ClusterRole get) now carry a remediation hint routing the caller to the kubeconfig's user and the server's authorization mode instead of reading as tool defects, and the subject analysis returns its computed half with a named gap instead of discarding it when only one of the two list reads is denied; `metrics.ClassifyError` gained the `auth_forbidden` kind so the observability side can route the class

---

## Mid-term — v1.0 (Q4 2026 / Q1 2027)

### Stable API contract
- Finalize MCP tool names and parameter schemas — breaking changes only via deprecation cycle (the deprecation-cycle machinery shipped: `RegisterDeprecatedTool` alias dispatch with a DEPRECATED notice in `tools/list`, `mcpserver_deprecated_tool_calls_total`, and the `MCPServerDeprecatedToolCalls` alert, #1469/PR #1495; the parameter-schemas half now has its published reference: `docs/tool-schemas.md`, generated from the registration sites with a `make docs-check` drift gate, #1492)
- Publish tool schemas to docs site (tracked in #1492: the source-driven generator `scripts/generate_tool_schemas.py` emits `docs/tool-schemas.md` for all 61 registered tools, with a drift gate in `make docs-check`; the kubestellar/docs site page mirrors it as a follow-on)

### KubeStellar core integration
- Use KubeStellar `BindingPolicy` for intelligent workload placement via `kubestellar-deploy`
- Surface KubeStellar WDS/ITS/WEC topology in `kubestellar-ops` cluster listing
- Connect drift detection to KubeStellar reconciliation loop

### A2A (Agent-to-Agent) protocol
- Evaluate implementing A2A server protocol so kubestellar-mcp can participate in multi-agent orchestration pipelines
- Target: LangChain, CrewAI, AutoGen as consumer frameworks
- Related: [kubestellar/a2a](https://github.com/kubestellar/a2a) (KubeStellar's earlier A2A and MCP server component; **archived 2026-04-28**, last commit that day, last release `v1.0.0` 2025-12-03) and its promotion thread kubestellar/kubestellar#3790 (closed stale 2026-11-17, announcement landed in kubestellar/docs#5722) — there is no active sibling effort to coordinate with, so any A2A work here starts from this repository's own decision on direction (revive the component's approach, or proceed independently) rather than cross-repo coordination

### Observability
- [x] Structured logging for all MCP tool calls (audit trail) — `pkg/mcp/rpcloop.InstrumentToolCall` emits a `klog.InfoS`/`klog.ErrorS` line per dispatched tool call (tool, cluster, duration, trace/span IDs), shared by both `kubestellar-ops` and `kubestellar-deploy`
- [x] Expose Prometheus metrics from the MCP servers themselves — both binaries support an opt-in `--metrics-addr` flag serving `/metrics` (`pkg/metrics`, `pkg/deploy/cmd/root.go`); see `docs/dashboards/` and `docs/alerts/` for the importable Grafana dashboard and alert rules
- [x] Formal SLO definitions with error budgets - SLO 6 (GitOps Sync Reliability) and SLO 7 (Multi-Cluster Fan-Out Reliability) in `docs/slo.md`, tied to the `MCPServerHighGitOpsSyncFailureRate` and `MCPServerHighMulticlusterOperationFailureRate` alerts

---

## Long-term — v1.x+ (2027+)

- **CNCF alignment**: pursue inclusion in CNCF landscape under the "AI Agent" category (subcategories "Agent Tool" or "Protocol"), the natural fit for an MCP server exposing multi-cluster Kubernetes operations; the umbrella project is already listed as a Sandbox project under "Orchestration & Management" > "Scheduling & Orchestration", so this entry would sit alongside it. Category names verified against `cncf/landscape` `landscape.yml` (the file that renders landscape.cncf.io).
- **Additional AI runtimes**: Gemini, Claude API (direct), OpenAI function calling
- **Web UI**: lightweight dashboard for cluster operations (complements console project)
- **Plugin SDK**: public API for third-party tool contributions

---

## Non-goals

- **Replacing kubectl**: kubestellar-mcp is an AI-native layer on top of kubectl, not a replacement
- **Single-cluster management**: the ops/deploy binaries work on any kubeconfig, but the unique value is multi-cluster orchestration
- **Implementing KubeStellar core features**: controller logic lives in `kubestellar/kubestellar`

---

## How to Influence This Roadmap

1. **Upvote issues** using 👍 reactions
2. **Comment** on items you depend on
3. **Open a PR** — contributions accelerate everything
4. **Join the community**: [Slack #kubestellar-dev](https://cloud-native.slack.com/archives/C097094RZ3M) on CNCF Slack

---

*Maintained by the KubeStellar MCP sub-project. Last updated: 2026-12-26.*
