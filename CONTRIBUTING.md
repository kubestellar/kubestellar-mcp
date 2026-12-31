# Contributing to kubestellar-mcp

Thanks for contributing to kubestellar-mcp.

## Before you start

- Check the open issues and claim the one you want to work on.
- This repo has two binaries:
  - `cmd/kubestellar-ops` for diagnostics, RBAC, and security tools
  - `cmd/kubestellar-deploy` for deployment and GitOps tools
- Keep docs in sync when tool behavior changes, especially `README.md`, `docs/index.md`, `CONTRIBUTING.md`, and the matching file in `commands/`.

## Local development

### Prerequisites

- **Go 1.27+** is required to build the binaries. Check your version with `go version`. See the [Go installation guide](https://go.dev/doc/install) or the [README From Source section](README.md#from-source) for setup instructions.

### Building and Testing

- Build the target binary with `go build ./cmd/kubestellar-ops` or `go build ./cmd/kubestellar-deploy`.
- Run `go test ./...` before opening a PR.
- Use `git commit -s` so commits are DCO-signed.

### PR gates beyond `go test`

CI runs more than `go test`. The `build` job of `.github/workflows/build-test.yml` chains enforcement gates before and after the tests (a new-file gofmt ratchet, `make shell-lint`, then the gates below), the same workflow's other jobs add `validate-server-json`, a jscpd `duplication-check` and golangci-lint, and the `lint` job of `.github/workflows/dashboard-alert-lint.yml` runs the docs gates. Each gate names the file it enforces and fails the PR that violates it, so a red check you did not expect is usually one of these, not a flake. All of them are local-runnable:

- **Coverage ratchet (total + per-package):** `scripts/check-go-coverage-ratchet.sh` fails if total or any per-package coverage drops below the floors in `.github/go-coverage-ratchet.txt` and `.github/go-package-coverage-ratchet.txt`. When coverage *rises*, CI prints a `::notice::` telling you to lock in the new floor in a follow-up ratchet PR (the established shape: #1680, #1730); follow it, since a stale floor is the silent window a later regression can hide in. `scripts/check-go-ratchet-completeness.sh` fails if a Go package under `pkg/`, `cmd/`, `internal/` ships non-test code but is missing from the per-package file, because an unlisted package is silently unenforced (kubestellar-mcp#802).
- **Fuzz matrix completeness:** `scripts/check-fuzz-matrix-completeness.sh` fails if any `func FuzzXxx(f *testing.F)` under `pkg/`, `cmd/`, `internal/` is missing from `.github/workflows/fuzz.yml`'s matrix; an unlisted target is never run by the weekly fuzz job (#1169, #1357).
- **G204 exec-site ledger:** `scripts/check-g204-ledger.sh` fails if a non-test `exec.Command`/`exec.CommandContext` site under `pkg/`, `cmd/`, `internal/` is missing from `.github/gosec-g204-sites.txt`, or a ledger entry has gone stale (site moved or deleted). This is the enforced form of the repo's subprocess-argv policy (#1399 ruling, option A, landed as #1412): every exec site that places a user-controlled string into a subprocess argv element must pass a named validator and be ledgered. Adding or moving an exec site means adding or re-pinning its ledger line in the same PR.
- **Shell tests:** `./scripts/run_shell_tests.sh` auto-discovers `scripts/__tests__/*.test.sh` (80 files) and runs each; they are the regression suites for the gates above and the doc-drift suites below. Run the one that matches your change, or all of them, locally: `make test-shell`. The file count here is enforced by `scripts/check_contributing_count_drift.py` (issue #1754, the count-drift class accepted as kubestellar/console#25685 option A): a PR that adds or removes a suite must carry this count in the same edit, or its own build reds.
- **Hand-copied GVR triples:** `scripts/check_gvr_triplets.py --strict` fails when a hand-built `schema.GroupVersionResource` literal's (group, version, resource) triple appears at more than one non-test site under `pkg/`, `cmd/`, `internal/` (#1836, option A): each 4-10-line copy sits under jscpd's per-clone floor, so the duplication gate cannot see the paste-drift class (the founding instance: the two Gatekeeper GVRs at nine sites in `pkg/mcp/server/policy`, now the `constraintTemplateGVR`/`constraintGVR` constants). The second paste of an existing triple must reuse the constant; `scripts/__tests__/check-gvr-triplets.test.sh` pins the gate.
- **Inline workflow-logic drift:** `scripts/check_workflow_inline_drift.py` fails when the same pasted shell/jq block at multiple `.github/workflows/*.yml` sites drifts between its copies (#1543), and `scripts/__tests__/check-workflow-inline-drift.test.py` pins it.
- **Docs coverage + tool schemas** (`dashboard-alert-lint.yml`): `make docs-check` runs `scripts/check_docs_tool_coverage.py` (the tool/slash-command/env-var/subcommand tables in `README.md` and `docs/index.md` are pinned to the Go registration sites, #1400/#1448) and `scripts/generate_tool_schemas.py --check` (the generated `docs/tool-schemas.md` must match the registration sources, #1492). A tool added, renamed, re-parametered, or removed without the doc tables and the regenerated schema page fails here. Regenerate with `python3 scripts/generate_tool_schemas.py` (never edit `docs/tool-schemas.md` by hand). The same job also runs `make dashboard-lint` (JSON validity of `docs/dashboards/`, plus a per-panel `datasource` binding requirement, kubestellar-mcp#1794) and `make alert-lint` (YAML validity of `docs/alerts/`, plus `scripts/check-runbook-anchors.py` for the runbook anchors the alert rules cite). Note the workflow's `paths:` filter covers `README.md`, `docs/index.md`, `commands/**`, and the `register.go` files, so a Go-side registration change triggers it, not just a docs change.

The doc-drift suites in `scripts/__tests__/*-doc-drift.test.sh` pin individual prose surfaces (runbook anchors, alert scopes, metric inventories, scheduled-workflow claims) to the code they describe; the one that pins a file you touched is the one that reddens when your doc edit and code edit disagree.

### Integration tests

- The repository has a `test/integration/` package (kubestellar-mcp#1063) that exercises MCP tool handlers end-to-end against a real `kube-apiserver`, using [`sigs.k8s.io/controller-runtime/pkg/envtest`](https://pkg.go.dev/sigs.k8s.io/controller-runtime/pkg/envtest) to start a local `kube-apiserver` + `etcd` pair (no kubelet, no container runtime, no `kind`/Docker, no live cluster required).
- Every file in `test/integration/` carries the `//go:build integration` build tag, so it is excluded from the default `go test ./...` / `make test` fast path and from the per-package coverage ratchet (`.github/go-package-coverage-ratchet.txt`, which only scans `pkg/`, `cmd/`, `internal/`). See `test/integration/README.md` for what is covered (currently `pkg/deploy/mcp/kubectl` apply/delete, all seven `pkg/mcp/server/workloads` tools, all five `pkg/deploy/mcp/deploy` tools, and the `pkg/mcp/tools/upgrades` tools incl. `check_helm_release_upgrades` over seeded Helm release secrets) and why `pkg/deploy/mcp/helm` is a documented gap for this harness.
- Run it locally with:

  ```sh
  go install sigs.k8s.io/controller-runtime/tools/setup-envtest@latest
  export KUBEBUILDER_ASSETS="$(setup-envtest use -p path 1.30.x)"
  make test-integration
  ```

- `make test-integration` runs `go test -tags integration -race ./test/integration/...`. CI runs it via `.github/workflows/integration-test.yml` on pull requests touching `pkg/**`, `internal/**`, `test/integration/**`, `Makefile`, `go.mod`, or `go.sum`.
- Both suites run under the Go race detector: the unit suite's `go test -race` in `build-test.yml` and the integration suite's `-race` flag (kubestellar-mcp#1745; `scripts/__tests__/integration-race-detector.test.sh` pins the parity). The integration suite is the only place the two servers' concurrent wire loops and the real `multicluster` fan-out run, and both production data races in this repository's history (#631, #857) were caught by the race detector - a `WARNING: DATA RACE` in either suite is a release blocker, not a flake to re-run past. `-race` needs `CGO_ENABLED=1` (gcc), the same requirement the unit suite's flag has always carried.
- `go test ./...` (no tags) is still worth running locally because CI runs the same command as part of `.github/workflows/build-test.yml` and it catches package-loading and compile regressions even before dedicated tests are added.
- If your change needs verification against a real cluster beyond what envtest can exercise (e.g. kubelet/Pod-lifecycle behavior, Helm chart installs), validate it manually with a working Kubernetes context before opening a PR. At minimum, make sure `kubectl get nodes` works and that `kubectl config current-context` points at the cluster you expect, and describe that manual verification in your PR.
- New integration coverage should stay in `test/integration/` (or another clearly named, build-tag-gated integration-only package) with the required tooling documented alongside it.

## Adding or changing a tool

1. Update the tool registration and handler in the relevant package under `pkg/`.
2. Add or update the command doc in `commands/`.
3. Update the README if the tool changes user-facing permissions, examples, or setup steps.
4. Keep the change focused to the tool and its docs.

### Command Documentation Format

Files in `commands/` are **Claude Code slash-command reference docs**. They document how users invoke MCP tools through the Claude Code interface.

**File naming:** Use the bare command name (e.g., `deploy.md`, `app-logs.md`).

**Required sections:**
- **Title** (`# Command Name`) — The slash-command name
- **Usage** — Brief description of what the command does
- **Examples** — Natural language requests users might type
- **What it does** — Step-by-step explanation of the command's behavior
- **MCP Tools Used** — List of MCP tools the command calls (with brief descriptions)

**Optional sections:**
- **Implementation** — Details on tool parameters or behavior
- **Smart Placement** or other feature-specific notes

**Example:** See [`commands/deploy.md`](commands/deploy.md) for a canonical reference.

## Pull requests

- Reference the related issue in the PR body.
- Prefer small, reviewable documentation or tool changes.

## Release notes and the changelog

The release automation (`.github/workflows/release.yml`) writes the per-release record as a commit list on each GitHub Release and does not update `CHANGELOG.md`. Both artifacts have a role:

- **GitHub Release body** — the complete per-release record, generated by the release workflow. Do not edit it by hand.
- **`CHANGELOG.md`** — the operator-facing summary of each stable release, grouped in Keep a Changelog categories (Added / Changed / Fixed / Security). Update it as part of a PR that ships an operator-visible change, under `## [Unreleased]`; when a stable release is cut, the entries move under that release's heading with its date.

When backfilling or reclassifying entries, derive them from `git log <prev-tag>..<tag>` and the release's GitHub Release body, and keep one entry per user-visible change rather than per commit. Nightly prereleases are never listed individually; the file covers stable releases only.

When a PR that adds an `## [Unreleased]` entry rebases across a rollover, move its entry under the new empty `## [Unreleased]` block in the same PR - the insertion point after a roll is the just-released section, so the entry otherwise lands inside it and records work the release does not contain. `scripts/__tests__/changelog-tag-containment-drift.test.sh` (run by `scripts/run_shell_tests.sh` in CI) enforces this by comparing every released section's entries to tag containment and fails naming any entry whose change is not in the section's tag; it reads every citation form the changelog writes (the trailing merge citation, the mid-sentence `kubestellar-mcp#N` keyword form, and a bare `#N`), and it skips a version section whose tag has not been pushed yet - that staged state is the promotion the release pre-flight gate requires before the tag exists (kubestellar-mcp#1628), not a mislabel.

The release workflow enforces the promotion itself: before a stable tag is pushed, the `Changelog pre-flight` step runs `TAG=<version> bash scripts/check-release-changelog.sh` (kubestellar-mcp#1596), which fails the release when entry bullets still sit under `## [Unreleased]`, the `## [vX.Y.Z]` section for the version being cut does not exist, or that section's heading is not `## [vX.Y.Z] - YYYY-MM-DD` with exactly one date (the doubled-date shape a heading rewrite landed on `main` unseen before v0.9.28's tag, kubestellar-mcp#1675) - the first class being the state that shipped v0.9.27 with commit-subject release notes while the curated record sat unpromoted. Nightly tags are exempt (the changelog covers stable releases only); the checker derives the exemption from the tag shape, so the step runs on every release path. `scripts/__tests__/check-release-changelog.test.sh` (also run by `scripts/run_shell_tests.sh`) pins all three drift classes, the release-ready state, and the nightly exemption against a synthetic repository.

Between a promotion and its tag, every merged PR with an operator-visible change re-arms that gate (nothing empties `[Unreleased]` between armings - four re-promotion PRs in the two days before the fold landed, kubestellar-mcp#1676). The standing mechanism for the arming class is `scripts/fold-unreleased-changelog.sh`: it moves the `[Unreleased]` bullets into the staged section (the newest `## [vX.Y.Z]` heading whose tag does not exist yet - the same pre-tag state the containment suite skips by name, #1628), matching each bullet to the section's `### <Category>` block, and is idempotent (a clean window writes nothing). The fold never creates the section itself: the original promotion of a version heading into existence stays a deliberate pre-tag act, exactly as above. `--dry-run` prints the would-be fold without writing; `--check` exits 1 when a fold is pending. `scripts/__tests__/fold-unreleased-changelog.test.sh` (auto-discovered by `run_shell_tests.sh`) pins the fold's contract against a synthetic repository, including the gate agreement (the pre-flight reds before the fold and greens after it).


The Release cadence row of `ROADMAP.md` is refreshed by the release itself: `release.yml`'s `Refresh roadmap cadence row` step runs `scripts/refresh-roadmap-cadence-row.sh` after the tag push on every stable release (kubestellar-mcp#1902), deriving the row's three-stable tail from `git for-each-ref` exactly as the `roadmap-cadence-drift` gate's checker does, and publishing through a dated branch + PR (main requires `build-gate` on every direct push, the changelog fold's publishing path). Before this step, every Sunday release reddened the 06:04 `build-test` scheduled run on unchanged main for ~3.5h until a hand refresh landed (proven 2026-12-27: tag 05:09, red run 06:04, auto-issue, agent dispatch, hand PR, green 09:56). The script is idempotent (`--check` exits 1 when a refresh is pending); `scripts/__tests__/refresh-roadmap-cadence-row.test.sh` (auto-discovered by `run_shell_tests.sh`) pins the rewrite, the gate agreement, the idempotence and the `--check` polarity against a synthetic repository.

The project is governed by the
[KubeStellar Project Governance](https://github.com/kubestellar/kubestellar/blob/main/GOVERNANCE.md).
