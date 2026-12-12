## [Unreleased]

### Added

- Added the `LIVENESS_WORKFLOW` env override to `patrol-liveness-count` (kubestellar-mcp#1575, the script half of the dependency-audit liveness tracker): the mode was born hardcoded to the patrol's own workflow file (#1536), and the daily `dependency-audit.yml` gate (landed #1564, the option-A govulncheck gate accepted on #1559) needs the same never-runs watch - the runbook documents it as "self-signaling the same way the patrol is", but that self-signaling covers an audit run that fails (its own red job, its own filed issue), not one that never runs again (GitHub's 60-day scheduled-workflow inactivity auto-disable, a dropped `schedule:` block, a manual disable in the Actions UI), the exact hole #1536 closed for the patrol with a liveness leg and the audit still carries. The override defaults to `startup-failure-patrol.yml`, so every existing caller (the canary's `Check startup-failure patrol ran in last 24h` step) and every existing stub-argv assertion is byte-identical; a value that is not a bare `.yml` file name (a path, a missing suffix) is refused loudly before any query, so a typo'd override cannot silently count some other workflow's runs, and the failed-query and unparsable diagnostics name the overridden workflow so a responder sees which liveness is unreadable. Eighteen new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` (285 -> 303) cover the override argv, the byte-stable default, the non-`.yml` and path refusals (including a no-query-before-guard assertion), and the overridden-workflow diagnostics; red-first verified (11 of the new assertions fail on the pristine script). A new `scripts/__tests__/dependency-audit-liveness-wiring-doc-drift.test.sh` (6 checks) holds the runbook's tenth-workflow paragraph to the canary's actual wiring state in both directions, the stuck-queued-wiring shape (#1567): the paragraph now carries the unwired caveat (the audit has no liveness watch yet, with the by-hand backstop command and the #1575 citation) instead of ending at "the same report-don't-redden contract the patrol carries" with the never-runs hole undocumented. The workflow half (a `Check dependency-audit ran in last 24h` step in `alert-canary.yml` binding `LIVENESS_WORKFLOW=dependency-audit.yml`) is specced on #1575 for a workflows-capable lane; the battery is 25/25 files with the suite discovered by `run_shell_tests.sh`.
- Added `scripts/__tests__/stuck-queued-wiring-doc-drift.test.sh` (kubestellar-mcp#1567, the script half of the stuck-queued-count wiring tracker): a five-check drift suite holding the runbook's manual safeguard item 12 to the alert canary's actual wiring state of the `stuck-queued-count` mode, in both directions. The mode (#1551's script half, landed #1552) detects the run-that-never-starts class - a run that enters `queued` and never starts has no conclusion, no jobs and no events, so the canary's notify-job reads, the patrol's `startup_failure` queries and every `notify` alert are all blind to it - but it is CI-tested dead code from the workflow layer's perspective until a workflow step invokes it, and the wiring half has now lost two trackers to closing keywords (#1551 via #1552's `Fixes`, #1557 via #1562's `Closes` 48 seconds after a sweep comment reopened it reading the unlanded state; the complete branch `scanner/fix-1557` sits blocked behind PR #1550's overlap guard), so nothing held the documented state to the real one. The suite reads the wired state from `alert-canary.yml` (any step invoking the mode) and the documented state from item 12's sliced, newline-joined paragraph (the unwired caveat vs. the wired step name) and fails any disagreement with the PR that causes it: a step landing without its runbook flip, a runbook claiming coverage the canary does not carry (the #1546 false-coverage shape), a paragraph recording neither state, or the citation-regression case (the caveat must cite the live tracker #1567 while unwired, and retire the citation when the step lands - the same rule the burst suite's case 15 holds for the patrol's own gap). Red-first verified in all four directions: the pristine tree fails the citation case, a simulated step-without-flip fails the disagreement case, a simulated flip-without-step fails it, and the full post-landing state (the fix-1557 branch's step plus its flip) passes 5/5. Item 12's caveat sentence now names #1567 as the live carrier of the wiring spec instead of the lane-agnostic "belongs to a workflows-capable lane" phrasing that left the half unfindable; the battery is 24/24 files with the suite discovered by `run_shell_tests.sh` (23 before).
- Pinned the `setup-envtest` fetch in `.github/workflows/integration-test.yml` to `v0.25.3` via an `ENVTEST_VERSION` env constant (kubestellar/console#25319, the workflow-site instance the ruling application named for a workflows-capable lane): the integration-test job's `go install sigs.k8s.io/controller-runtime/tools/setup-envtest@latest` resolved whatever the module proxy served as newest and executed it in CI - the Go-ecosystem channel of the same floating-tag tool fetch the #25319 owner ruling pins out of CI (its npm instances were already held by `makefile-jscpd-pin.test.sh`). The pin matches the `sigs.k8s.io/controller-runtime v0.25.3` the repository already requires in `go.mod`, the pairing the step's comment records; a new `scripts/__tests__/envtest-version-pin.test.sh` (4 assertions, red-first: all 4 fail on the pre-pin workflow) holds the exact-pin form, the constant interpolation, the go.mod pairing and the absence of any remaining `@latest` fetch, so the pin cannot silently regress or drift from the module it mirrors.
- Added the daily `dependency-audit.yml` scheduled workflow (#1559, the accepted option-A gate): every reachable Go vulnerability this repository has shipped since 2026 (#412, #486, #548, #1228, #1343, #1559) was found by the sec-check agent's manual govulncheck pass, never by CI - CodeQL finds codeQL-shaped bugs rather than module/toolchain advisories, Scorecard scores practices rather than versions, and Dependabot covers only the gomod module arms (weekly, 7-day cooldown) and never the `toolchain` directive where the stdlib arms live, so the toolchain-keyed arms (4 of the 6 findings on #1559) were invisible to every automated detector. The workflow runs `govulncheck ./...` daily at 06:40 UTC (after build-test's 06:00, before the alert-canary batch, never inside fuzz's Sunday slot) with SHA-pinned actions, `go-version-file: go.mod`, and the `github.repository == 'kubestellar/kubestellar-mcp'` fork guard; exit-code polarity follows the patrol contracts (0 clean, 3 findings, any other code including timeout 124 reds the job so a dead scanner can never read as a clean window), and the findings branch files or comments on a `dependency-audit`-labeled issue with the build-test notify job's label-ensure + title-dedup shape, exiting 0 after filing so a recorded finding keeps the job green. The runbook's "Detecting a Failed Scheduled Workflow" section records it as the tenth scheduled workflow, self-signaling like the patrol (no `notify` job, but it is itself a detector), and the `gh run list` manual backstop gains its line; `scheduled-workflow-doc-drift.test.sh` passes 11/11 with the workflow registered.
- Wired the `stuck-queued-count` mode into the alert canary (#1557, the workflow half of #1551 the closed tracker left unwired): `alert-canary.yml`'s `canary` job gains a `Check for stuck queued runs` step between the patrol-liveness leg and the notify-job health step, invoking the regression-tested mode on every daily canary run and taking over the alarm branch the mode deliberately leaves to its caller (a non-zero count dedups onto the `Workflow failure: run stuck in queued and never started` tracker through the `select-tracker` mode with its default `workflow-failure` label, comments the existing tracker or files a frozen one, and exits 1 so a detected zombie reds the canary run; a failed or unparsable query already exits 1 inside the mode, so a dead query cannot read as a clean window under the step's `set -euo pipefail`). The mode was CI-tested dead code from the workflow layer's perspective since #1552 landed it: `grep -rn "stuck-queued" .github/workflows/` returned nothing, while the live instance (Label Helper run 47900771092, `queued` with zero jobs since 2026-12-07) and the worst case the runbook names (a PR-gating check stuck `queued` with no failure to alert on, silently blocking the merge) both remained detectable only by a person remembering the by-hand count. The runbook's manual-safeguard item 12 flips from "No workflow invokes the detector mode yet" to name the wired step, with the by-hand count kept as the manual backstop between canary runs; the runbook's wiring caveat sentence is gone with the same change.
- Added the `stuck-queued-count` mode to `scripts/startup_failure_patrol.sh` (#1551, the run-that-never-starts class): a workflow run that enters `queued` and never starts has no conclusion, no jobs and no events, so every existing detector is blind to it - `alert-canary.yml` reads the newest scheduled run's `notify` job conclusion, `list-runs` queries runs that concluded `startup_failure`, `patrol-liveness-count` counts the patrol's own runs, and every `notify` job fires on a failure conclusion. The live instance: Label Helper run 47900771092 (event `issue_comment`, created 2026-12-07T19:29:27Z) sat `queued` with zero jobs for days, the only non-completed run in the repository's history, while the class's worst case is a PR-gating workflow stuck the same way - a pending check with no failure to alert on, silently blocking the merge. The mode queries `repos/<repo>/actions/runs?status=queued&created=*..<before>` (the server-side closed window excludes legitimately-queued young runs: this repository's queue latency is ~0s, so `STUCK_THRESHOLD_HOURS` defaults to 6) and prints one `run_count=<N>` line whose N is the API's server-computed `total_count` (`per_page=1`, the #1515 exact-total mechanism). Exit contract mirrors `patrol-liveness-count`: 0 on a successful query whether the count is zero or non-zero (the alarm branch belongs to the caller), 1 on a failed or unparsable query or a non-numeric `STUCK_THRESHOLD_HOURS`, with gh's stderr captured to a scratch file so a warning cannot corrupt the count line (the #1538 review shape). Ten new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` (235 -> 266 with the suite's own additions) cover the argv shape, the count line, the zero/failed/unparsable/non-numeric-threshold/missing-env contracts, the threshold override, and the warn-on-stderr single-line contract; red-first verified against the pristine script. The runbook's manual-safeguards list gains item 12 documenting the class and the by-hand count. Verified live: the mode returns `run_count=1` (the zombie run) today. The workflow half (a scheduled step invoking the mode) is specced on #1551 for a workflows-capable lane; the runbook paragraph records the mode as landed-but-unwired until then.
- Added the burst cutoff to the startup-failure patrol's `list-runs` mode (the console #25668 canonical fix, ported to this repository's shell copy): a run created before the repository Actions policy that allows `pull_request_target` existed cannot evidence a current failure, so `list-runs` now drops every such run. The 2026-12-10 08:13 UTC slot's org-wide re-filing was exactly this class - five sibling patrols re-filed or re-commented settled bursts because their 26-hour lookbacks still held runs created 15:01-15:14Z Dec 9, before the remediation policies (ids 28092-28097) existed at 15:27Z; in this repository the patrol commented the four 07:38Z residual runs on the open tracker (the recorded continuation). Resolution order: the earliest active enabling policy's `created_at` read from `repos/<owner>/<repo>/actions/policies` (earliest, not latest, so a later enabling policy cannot push the cutoff past genuine post-activation failures), then the `POLICY_CUTOFF` env override, then the recorded activation instant `2026-12-09T15:27:20Z` - and because the policies endpoint is not readable by the repository token the patrol runs with (a 403 is the expected live shape), the fallback is loud on stderr, never silent, while a malformed `POLICY_CUTOFF` fails the patrol instead of widening the window (the `LOOKBACK_HOURS` refusal contract). A window holding only pre-policy runs reads as a clean window, so the workflow's `run_count`-gated burst steps carry the "at least one post-policy `startup_failure` before filing" rule by construction. 17 new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` (235 -> 252): the drop-pre-policy/keep-post-policy split, the all-pre-policy clean window (the re-filing's exact live shape), the disallowing-policy no-cutoff arm with its loud fallback, the 403 fallback and the recorded-default arm, and the malformed-override refusal - red-first verified (11 fail against the pristine script, 252 pass with the cutoff). Four new drift pins in `scripts/__tests__/pr-target-burst-doc-drift.test.sh` (84 -> 88) hold the runbook's triage-step-5 record, the shared activation instant in both files, and the script's two resolution arms. The workflow half (wiring the `STARTUP_PATROL_POLICY_CUTOFF` repository variable into the patrol job's env) needs a workflows-capable lane; the script reads `POLICY_CUTOFF` from its environment either way, and the un-wired default (the recorded instant) is already correct for this repository.
- Added the `select-tracker` mode to `scripts/startup_failure_patrol.sh` (#1543, this repository's instance of the accepted console-marketplace#1245 ruling, Option A): the search-then-reduce dedup selection (`gh issue list --state open` + the exact-title jq reduce) that four alerting workflow sites pasted inline - `startup-failure-patrol.yml`'s open-issue check and `alert-canary.yml`'s liveness, notify-failure and staleness legs, three of the four landed within 72 hours of each other, each re-pasting rather than invoking a shared mode - now lives once, tested. Contract: `REPOSITORY`/`SEARCH_TITLE` (required env), `LABEL` (default `workflow-failure`, the canary's legs override to `alert-canary`), the selected number on stdout, a multi-match reduced to the OLDEST open tracker with a `::warning::` on stderr naming every match and citing the runbook's tracker-line reopens record (a second open tracker is exactly what split the Dec-7/8 burst count record across #1472 and #1502), and exit 1 on a dead or unparseable query so a broken dedup never reads as no-open-issue - the polarity rule every other mode here carries. The jq title binding uses `env.SEARCH_TITLE`, not `--arg`: gh's embedded `--jq` rejects the external jq binary's `--arg` flag (the docs#7861 porting rule), and the env form is the shell-injection hardening console's #13720 fix established for this same query. Seven new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` (205 -> 235 with the suite's own additions): the argv shape (repo, state, label, search, json fields, the env binding, and the absence of `--arg`), the LABEL override, the multi-match reduce + stderr warning split, the no-match silence, the dead query, the unparsable refusal, both missing-env messages, and an env-binding probe proving the title reaches the gh child through the environment. Red-first verified: 25 of the new/pinned checks fail on the pristine script, 235/235 pass with the mode. The four sites' rewiring to the mode and the copy-identity drift gate's port stay specced on #1543 for a workflows-capable lane (this lane's token cannot push workflow files). The runbook's patrol-modes paragraph records the mode as landed-but-unwired until that follow-up.

- Added the burst-tracker close audit to the startup-failure patrol: `scripts/startup_failure_patrol.sh` gained an `audit-tracker-closes` mode (the console-kb spec 9 port, #1502's reopen ask - the merged #1505 landed the clean-window wiring but the tracker kept being collateral-closed, twice silently, because nothing observed the closes) that re-derives the tracker-state contract post-hoc on every patrol run: a closed burst-tracking issue is compliant only when its comment timeline carries the clean-window all-clear the `clean-window-body` mode renders, so whatever closed the tracker - a PR-body closing keyword, the PR-claim metadata sweep, a Development-side connection, or the silent no-comment close the runbook's Dec-7/8 record documents (three instances on this tracker line alone, one of which split the count record across a second issue) - is now reported as a per-tracker verdict line plus the `BURST_TRACKER_CLOSE_AUDIT_SUMMARY` record and the `$GITHUB_STEP_SUMMARY` table. The closed-issue listing walk pages to its end with a loud page cap and a failed query exits 1 (the #1515 polarity rule: a truncated or dead read must never read as a clean audit); historical violations are reported and exit 0, recorded facts rather than gate regressions. The audit's classification key is the same `CLEAN_WINDOW_HEADING` constant the renderer uses, cross-pinned by the test suite, so the two modes cannot drift apart. 12 new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` cover the violation verdict, both query shapes and their server-side projections, the all-clear heading (exact, leading-whitespace, and the prose-describing-the-condition non-match), the title skip, the dead query, the partial page, the step-summary table, the missing-env error, and the cross-mode heading pin. The workflow half lands in the same PR: `.github/workflows/startup-failure-patrol.yml` gains the "Audit closed burst trackers" step after the patrol-summary step (`if: always() && steps.list.outcome == 'success'`), so the close contract is observed on every patrol run rather than only by a lane reading the tracker by hand.
- Added `mcpserver_deprecated_tool_calls_total` to `docs/slo.md`'s "Prometheus metrics (opt-in)" enumeration and extended `scripts/__tests__/metrics-inventory-doc-drift.test.sh` with a slo.md direction (case 5, #1496's remainder): the v1.0 deprecation cycle (#1469) shipped the counter with its runbook inventory row, `MCPServerDeprecatedToolCalls` alert rule and dashboard panel, but the SLO reference's own enumeration - which explicitly cross-references the alerts built on the listed metrics - omitted it, and nothing failed, because the runbook arm was the only doc-drift gate over the registered metric set. The enumeration now names all 19 registered `mcpserver_*` metrics (the deprecation counter carries the same one-line informational framing the runbook and alerts README have: a migration signal, not an outage, since an alias call still succeeds until its removal version), and the test's new case applies the same source-driven extraction (`Name: "mcpserver_..."` literals in `pkg/metrics/metrics.go`) to the slo.md bullet, so the next metric cannot land with a slo.md gap again. Red-first verified: reverting only the doc makes the new case fail naming `mcpserver_deprecated_tool_calls_total`.
- Added `docs/tool-schemas.md`, the published reference for every MCP tool's input contract (#1492, the "Publish tool schemas" half of the v1.0 stable-API roadmap line): a new source-driven generator, `scripts/generate_tool_schemas.py`, reads the same registration sites `check_docs_tool_coverage.py` reads (the ops server's typed `protocol.Property` maps, the deploy server's `map[string]interface{}` literals, and the shared `tooldef`/`protocol` property helpers) and renders one section per tool - name, server, domain, description, and a parameter table with type, required flag, enum values and array item types - sorted for stable diffs. The v1.0 promise is that tool names and parameter schemas become a stable contract; until now that contract existed only in Go source and a live `tools/list` response, so an integrator had to either read `pkg/mcp/server/*/register.go` or run a server to learn that `detect_drift` takes `repo_url`, or that `analyze_subject_permissions` classifies subjects across three enum kinds. The page was verified byte-equivalent to a live `tools/list` from both built binaries (every parameter's type, description, required flag and enum, plus both servers' `detect_drift` variants, which register different schemas). A drift gate rides the existing `make docs-check` target (`--check` mode: exit 1 when the page is stale or missing, exit 2 on an unparsable registrar, an unknown property helper, or a required key the properties map does not carry), so a renamed parameter shows up as a reviewable docs diff instead of silently riding a refactor - exactly the visibility the #1469 deprecation cycle needs to be enforceable. Eight new cases in `scripts/__tests__/generate-tool-schemas.test.sh` (red-first verified against a missing and a stale page) cover both Go shapes, helper resolution, the stale/missing drift arms, and the usage errors; the README, `docs/index.md` Developer Documentation section, and both ROADMAP v1.0 stable-API lines now point at the page. The kubestellar/docs site mirror is a follow-on, as the issue scopes it.

- Added a post-publish verification step to `publish-mcp-registry.yml` and bumped its `mcp-publisher` pin from v1.8.1 (Aug 6, 22 patches behind) to v1.8.23 (#1506): the publish job being green said the tool exited 0, never that the Registry had received the version - which is exactly how #1497's "frozen registry" misreading went unchallenged for a day (the registry search endpoint's default page returns only the oldest 30 entries with no next_cursor, so a naive check reads a healthy registry as frozen). The new step reads the published version from `server.json`, queries `https://registry.modelcontextprotocol.io/v0/servers?search=kubestellar&limit=100` (pagination-safe), retries 3x at 60s for the registries-cache delay, and fails the job with `::error::` when the version is not listed. The pin bump's SHA256 was cross-checked against the GitHub release asset digest (`d3385617...a2d449c`). `registry-discovery-drift.test.sh` still passes 7/7: its case 5 pins the publish step this change keeps intact.
)

- Added checks 5 (environment variables) and 6 (CLI subcommands) to the source-driven docs-coverage gate (#1448 Option A, the owner-approved ruling): `scripts/check_docs_tool_coverage.py` now pins two more code-derived inventories to the twin entry-point docs, the same way checks 1-4 pin the MCP tool and slash-command tables. Check 5 collects every `os.Getenv`/`os.LookupEnv` literal from non-test Go files under `pkg/`, `cmd/` and `internal/` (test-only reads are skipped: a `t.Setenv` fixture is not part of the documented runtime surface) and requires a table row in each doc's Environment Variables section - a backticked prose mention is deliberately not enough, matching check 4's row-level convention, so a reader can find every variable in one place. Check 6 collects each binary's cobra subcommand tree from the `Use:` literals at its registration sites (`pkg/cmd/root.go` and its subcommand files for `kubestellar-ops`, `pkg/deploy/cmd/root.go` for `kubestellar-deploy`, `internal/version/versioncmd/cmd.go` for the shared `version` command), plus cobra's injected `completion` and `help`, and requires the full `binary [group] subcommand` invocation form in each doc's CLI Usage listing - the nested `kubestellar-ops clusters list` form, not a bare `list`, because a nested command is only discoverable through its parent. Registration sites stay explicit (never globbed) so a moved file is a usage error (exit 2), never a silently-shrunk tree - the same contract the tool registrars carry. Both checks found live drift on first run: neither doc's CLI Usage listing carried `kubestellar-ops completion`, `kubestellar-ops help` or `kubestellar-deploy help`, the informational commands the deploy section's own prose already names; both docs now list them. Six new cases in `scripts/__tests__/check-docs-tool-coverage.test.sh` (13 total, red-first verified: all six fail against the pristine checker) cover the env-var row requirement, the test-only-read exemption, the moved-source-dir and moved-subcommand-site usage errors, the nested-invocation form, and the cobra-injected requirement.

- Added end-to-end envtest coverage for `deploy_app` and `find_clusters_for_workload` (#1507), the two of `pkg/deploy/mcp/deploy`'s five MCP tools the integration suite never dispatched (`TestDeployAppAndFindClusters` in `test/integration/deploy_test.go`): `deploy_app` now runs with the real factories the production `*Server` binds - the `gitops.ManifestReader` for the inline manifest string and the real `gitops.Syncer` for the dynamic-client create plus the server-side-apply re-apply round-trip - so RESTMapper discovery and the created/updated/unchanged classification run against the live apiserver (the package's own unit tests stub the syncer with a `fakeManifestSyncer`, and `newDeployDeps` left the factories nil with a comment deferring them to unit tests, so `HandleDeployApp` sat at 0/33 integration statements, `ApplyManifest` at 0/40). The dry-run arm asserts `would-apply` plus that no ConfigMap lands, and the sensitive-kind gate is asserted end-to-end (a Secret manifest is rejected before any cluster call). `find_clusters_for_workload` runs behind a real `multicluster.Selector` over a kubeconfig-backed `ClientManager`/`Executor` - the exact wiring `pkg/deploy/mcp/server.go` builds - against a seeded GPU Node carrying a `topology.kubernetes.io/region` label, so `GetCapabilitiesForCluster` -> `isClusterLabel` -> `clusterMeetsRequirements` all run live for both the match case (GPU type/count, memory, CPU, region label) and the no-match case (`selector.go`'s real-path arms ran only against `httptest` fakes before). The seeded Node carries no Ready condition and is deleted in a `t.Cleanup`, so `cluster_test.go`'s "Nodes Ready: 0/0" and `upgrades_test.go`'s "All nodes ready (0/0)" assertions keep holding regardless of test order. `test/integration/README.md`'s coverage entry and CONTRIBUTING.md's suite summary now say all five deploy tools.
- Added the runbook triage for the alert canary's `no-notify-job` false-alarm window (#1501, triaged live on #1500): `alert-canary.yml`'s no-notify-job arm compares the newest *scheduled* run's job list against the workflow definition on `main` as of the canary run, so a `notify` job that lands between a workflow's cron slots reads as missing until that workflow's next scheduled slot fires (a `workflow_dispatch` or push run does not refresh the canary's `--event schedule` sample). The 2026-12-08 firing was exactly that window: the actionlint `notify` job landed at 2026-12-07T21:38Z, nine hours after that week's scheduled run had started, and the weekly cron meant six days of daily false comments on #1500. The runbook's safeguard 8 no-notify-job bullet now carries the window class with the main-side verify command (`gh api contents .github/workflows/<wf>.yml?ref=main | base64 -d | grep -c '^  notify:'`: non-zero means the run predates the landing - leave the auto-filed issue open, the canary dedups by open title, and close it once the next scheduled run carries a `notify` conclusion; zero means a genuinely dropped job), the leave-open rule, and the #1501 pointer to the verbatim workflow-half replacement for a workflows-capable lane. Three new drift pins in `scripts/__tests__/alert-canary-staleness-doc-drift.test.sh` (12 total, red-first verified: the three fail against the pristine runbook) keep the window heading, the #1500/#1501 citations and the verify command from being rewritten away.
- Added the script half of the startup-failure patrol's clean-window resolution and per-run outcome record: `scripts/startup_failure_patrol.sh` gained a `clean-window-body` mode (renders the resolution comment a clean patrol window owes the still-open burst-tracking issue - until now every patrol step was skipped on a clean window, so the tracker's close condition "the burst clears **and** a patrol window reports a clean pass" waited forever for an all-clear the patrol never delivered) and a `patrol-summary` mode (emits the single-line `PATROL_SUMMARY: {"status","run_count","lookback_hours","action"}` record plus the `$GITHUB_STEP_SUMMARY` table, so a clean window, a detected burst and a dead query stop being indistinguishable in the job log - the patrol is the only detector for its class, so its own outcome record is the one place a silently skipped or failing patrol would otherwise leave nothing grep-able behind; `query_error` emits `run_count` as the literal `unknown` and exits 1 so a dead query can never read as a clean zero). Both mirror the landed `kubestellar/homebrew-tap` implementations (PRs #879 and #845), the hardened sibling this patrol was cut from; the runbook's incident-class triage step 5 and a new "Closing the loop" section document the modes and the tracker's close condition durably (it previously lived only in a closed issue's comments), naming that the workflow has not wired the two modes yet. 36 new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` (93 total, red-first verified: 28 fail against the pristine script) and seven new drift pins in `scripts/__tests__/pr-target-burst-doc-drift.test.sh` (46 total) in both directions - the modes must exist in the script, the runbook must keep its not-yet-wired sentence while the workflow still lacks the steps, and the pins flip together when a workflows-capable lane lands the workflow half (the exact steps are specified in the folded finding on the closed #1432).
- Added the script half of the startup-failure patrol's clean-window resolution and per-run outcome record: `scripts/startup_failure_patrol.sh` gained a `clean-window-body` mode (renders the resolution comment a clean patrol window owes the still-open burst-tracking issue - until now every patrol step was skipped on a clean window, so the tracker's close condition "the burst clears **and** a patrol window reports a clean pass" waited forever for an all-clear the patrol never delivered) and a `patrol-summary` mode (emits the single-line `PATROL_SUMMARY: {"status","run_count","lookback_hours","action"}` record plus the `$GITHUB_STEP_SUMMARY` table, so a clean window, a detected burst and a dead query stop being indistinguishable in the job log - the patrol is the only detector for its class, so its own outcome record is the one place a silently skipped or failing patrol would otherwise leave nothing grep-able behind; `query_error` emits `run_count` as the literal `unknown` and exits 1 so a dead query can never read as a clean zero). Both mirror the landed `kubestellar/homebrew-tap` implementations (PRs #879 and #845), the hardened sibling this patrol was cut from; the runbook's incident-class triage step 5 and a new "Closing the loop" section document the modes and the tracker's close condition durably (it previously lived only in a closed issue's comments), naming that the workflow has not wired the two modes yet. 36 new regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` (93 total, red-first verified: 28 fail against the pristine script) and seven new drift pins in `scripts/__tests__/pr-target-burst-doc-drift.test.sh` (46 total) in both directions - the modes must exist in the script, the runbook must keep its not-yet-wired sentence while the workflow still lacks the steps, and the pins flip together when a workflows-capable lane lands the workflow half (the exact steps are specified in the folded finding on the closed #1432).
- Added the v1.0 deprecation cycle for MCP tool names (#1469), the mechanism behind the roadmap's "breaking changes only via deprecation cycle" promise: `RegisterDeprecatedTool` (package-level on `kubestellar-ops`, a `Server` method on `kubestellar-deploy`) registers a renamed tool's old name as a deprecated alias that keeps dispatching the replacement's handler and keeps appearing in `tools/list` with a `DEPRECATED since ... use ... instead` description until its removal version, so a rename is no longer a hard break for existing clients (Claude Code plugin, VS Code/Cursor/Windsurf stdio, MCP Registry consumers). Each call through an alias records `mcpserver_deprecated_tool_calls_total{tool}` (the old name is the label, bounded by the fixed registry) and emits a `deprecated tool alias called` structured log line carrying the replacement and removal version; the informational `MCPServerDeprecatedToolCalls` alert, the dashboard's "Deprecated tool calls" panel, the runbook inventory row, and the `docs/ARCHITECTURE.md` policy section (both names for two minor releases, then remove once the counter goes quiet) all ship in this PR because the repository's metric-landing gates require alert, dashboard, and runbook coverage in the same change as a new counter. The alias registration panics if the replacement names no registered tool, so a typo'd migration target fails at startup instead of at the first client call.
- Landed the workflow half of the actionlint alerting gap (#1484): `.github/workflows/actionlint.yml` gained a `notify` job (files an `actionlint-alert` issue on a failed scheduled run, deduped against one open issue with the exact title, label auto-created with a 422 carve-out for its existing) and `.github/workflows/alert-canary.yml`'s `WATCHED` table gained `actionlint.yml:168` (weekly, Monday 12:00 UTC cron), so the seventh scheduled workflow's failure and stop signals are now automated like the other six: a failed weekly lint run files an issue and a stopped one is caught by the canary's staleness leg. The runbook's "Detecting a Failed Scheduled Workflow" intro and safeguard 10 dropped their "not auto-alerted" phrasing, item 8's canary enumeration grew the seventh workflow, and `scheduled-workflow-doc-drift.test.sh` case 5 flipped from pinning the gap to pinning the coverage (notify job present, canary watch present, no not-auto-alerted doc for actionlint.yml - the last one positional, the way case 3 matches, because the intro legitimately keeps the phrase for `alert-canary.yml` and `startup-failure-patrol.yml`); `alert-canary-staleness-doc-drift.test.sh`'s `PINNED_WATCHED` grew the seventh entry, which its case 2 already compares against the canary's referenced set.
- Added a distinct `drift_type="error"` value to `mcpserver_gitops_drift_total` and the `MCPServerGitOpsDriftCheckErrors` alert (#1490): a GitOps drift check that could not be completed (an API error, an RBAC denial, a REST-mapper failure in `pkg/gitops/drift.go`'s `DetectDrift`, or a whole-cluster `GetConfig`/detector-construction/`DetectDrift` failure in `pkg/deploy/mcp/gitops`'s `HandleDetectDrift`) is an unknown state, not drift, but was recorded as `DriftTypeMissing` since the metrics landed - so `mcpserver_gitops_drift_total{drift_type="missing"}` counted "we could not look" together with "genuinely absent", and an operator watching the series could not tell them apart (closed #1101 documented this and deferred the fix as a follow-up that was never tracked; `docs/alerts/README.md` told readers to correlate `gitops drift check failed` log lines instead). An RBAC regression on a cluster made every manifest read as missing drift, the exact condition a human reconciles by re-applying resources that already exist. The closed `DriftType` enum gains `error` (no new metric or label), the `detect_drift` tool summaries on both binaries count it separately from `missing`/`modified` and name it "state unknown, not drift", the new count-based alert (like `MCPServerProtocolErrors`, not a rate over drift volume) fires on any `error` increase in 15m, and the `metricsWithoutAlertCoverage` "permanent" exemption for `mcpserver_gitops_drift_total` is removed since the counter is alert-covered now - its informational `missing`/`modified` counts stay un-alerted by design, as `docs/alerts/README.md` continues to document. Ships with a new runbook section (`runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md#diagnosing-gitops-drift-check-failures`) the alert's annotation links to, an updated inventory row, dashboard-README row, `commands/gitops-drift.md` drift-types list, and `docs/slo.md` parenthetical; the dashboard itself needed no change because the "GitOps drift detected" panel already groups by `drift_type`.
- Added end-to-end envtest coverage for the six `pkg/mcp/server/workloads` tools the integration suite never dispatched (#1470): `TestWorkloadsRemainingTools` in `test/integration/workloads_test.go` seeds a Deployment, Service, Event, Node, and a Pod directly against the envtest apiserver and then drives `get_deployments`, `get_services`, `get_nodes`, `get_events`, `describe_pod`, and `get_pod_logs` through `workloads.Register` + `handlers.Registry.Find` - the same dispatch path the real protocol server uses and the same pattern every sibling package's integration test already follows (diagnostics 6/6 tools, rbac 9/9, cluster 2/2, drift 1/1, policy 6/6). Until now `workloads_test.go` contained a single test (`TestWorkloadsGetPods`, unchanged since the #1064 harness landed), so six of the package's seven tools had zero real-apiserver coverage while their unit tests ran only against `fake.NewSimpleClientset` - which never exercises what the suite exists to pin: the apiserver-defaulted ClusterIP column `get_services` renders, the real `Get` round-trip behind `describe_pod` (including its omitted-namespace-to-`default` arm), and `get_events`' live field-selector evaluation. `get_pod_logs` is asserted on its real-round-trip contract only (a pod log needs a kubelet, which envtest does not run - the same carve-out `app_test.go` documents for `get_app_logs`): the envtest apiserver answers the log subresource with HTTP 200 and an empty body, and the subtest pins that the round-trip completes without crashing and the tool fabricates no log content; the DoRaw-error arm stays unit-covered by `TestToolGetPodLogs_DoRawError`. The seeded Node carries no Ready condition and is deleted in a `t.Cleanup`, so `cluster_test.go`'s "Nodes Ready: 0/0" and `upgrades_test.go`'s "All nodes ready (0/0)" assertions keep holding regardless of test order. `test/integration/README.md`'s coverage entry and CONTRIBUTING.md's suite summary now say all seven tools instead of `get_pods`.
- Added a Community section to `README.md` and `docs/index.md` (#1427): the repository is discoverable through the MCP Registry (since 2026-09-25) and glama.ai, so new users' first stop is one of those two entry points, but neither told them where to ask questions or meet the community - no Slack channel, no `kubestellar.io/joinus` pointer, no meeting calendar, no mailing lists anywhere in either file (the channels existed in the parent project and in ROADMAP.md's influence section; they were simply never surfaced at the README entry point a registry-referred newcomer actually reads). Both files now carry a Community section linking the parent project's `#kubestellar-dev` CNCF Slack channel, joinus, both mailing lists, the community meeting calendar, and the YouTube recordings, and route this repository's own bug reports and feature requests to its issues. The workspace join link is `https://slack.cncf.io/` (verified live, 200): the parent repo's `communityinviter.com` link is a dead endpoint now (404, "Community Inviter has moved to Inviter"), so it is not propagated here.
- Landed the workflow half of the startup-failure patrol (#1440): `.github/workflows/startup-failure-patrol.yml` runs daily at 08:13 UTC (offset from build-test's 06:00 and the alert-canary's 08:00), invoking the regression-tested `scripts/startup_failure_patrol.sh` for both the query (`list-runs`: server-side `created=<since>..*` window, `pull_request_target` filter, pagination past the 100-run page cap, exit 1 on a dead query) and the body rendering (`patrol-body`: escaped workflow-name/branch cells), dedups against one open issue titled "Workflow failure: pull_request_target startup_failure burst", and labels the auto-filed issue `workflow-failure,kind/bug,lifecycle/frozen` so `stale.yml` cannot auto-close an unresolved burst tracker. A `workflow_run`-triggered arm can never observe a `startup_failure` source run (GitHub does not start the downstream run), so this scheduled patrol is the only viable detector for the class the runbook's incident section documents; the runbook's "Detecting a Failed Scheduled Workflow" section now names the patrol as the ninth scheduled workflow, and `pr-target-burst-doc-drift.test.sh` pins the landed state (the workflow exists, invokes both tested modes, is the only workflow running the class query, and the runbook names it). Carries `scripts/startup_failure_patrol.sh`, `scripts/md_escape.sh` and their suite forward verbatim from the script-half PR so the two halves land in one reviewable unit on `main`.

### Changed

- Linked every slash-command table row to its reference doc (issue #1540): `README.md`'s and `docs/index.md`'s kubestellar-ops and kubestellar-deploy Slash Commands tables listed all 20 commands with one-line descriptions and linked none of them, while `commands/` carried the full per-command reference (Usage, Examples, step-by-step behavior, MCP Tools Used) for every one - the directory `CONTRIBUTING.md` points contributors at, verified unreachable from every reader entry point (`commands/README.md` itself had zero inbound links). All 20 rows in both files now link to their `commands/<name>.md`, each table gains a pointer line to the directory index and `TEMPLATE.md`, and `commands/README.md` becomes the real index it was named for: a one-paragraph statement of what the directory holds, two tables mapping every command to its reference, and a note on the `docs-check` gate that keeps the tables and the directory from drifting apart. The gate's forward direction (`scripts/check_docs_tool_coverage.py`) still passes - the backticked `/<name>` it requires survives the link wrap - and the reverse gap it cannot check (rows that never link out) is closed by construction. The claude-plugins marketplace route is degraded for Linux/Intel-macOS per the README's own Step 3 note, so more users than usual are on the bare-binary and README-only path this improves.

- Widened the startup-failure patrol's burst-tracker close audit to judge every close a tracker's history carries, not only the finally-closed state (#1533, the console-kb #4131 contract ported): the `audit-tracker-closes` mode's closed-only issue-listing walk could not see a collateral-closed tracker that a lane reopens - the established remediation for the class - because the reopened tracker returns to `state=open` and vanishes from that listing, and its finally-closed fallback judged one verdict per tracker on the listing's last `closed_at`, so all but a tracker's final close went unjudged. Measured on this repository before the widening: the Dec-9 patrol run's audit step reported 2 trackers / 2 verdicts (#1472, #1463) while the API's event history held 14 close events across 3 trackers - 6 on #1472, 4 on #1463, and all 4 on the then-live reopened #1502, the one tracker the burst actually ran on, invisible to the closed-only walk the runbook's own collateral-close section contradicts ("a re-verification of a burst tracker must read the issue's events, not its comments"). The mode now walks an `state=open` listing beside the closed one (same page-size/cap contract, deduped by tracker number with the closed walk first, so a close landing between the two reads judges a tracker once), reads each tracker's close-event history from the events endpoint (`repos/{repo}/issues/{n}/events`, paged to its end with a loud `EVENTS_PAGE_CAP` - a missed close event is a missed verdict, so a history still full at the cap exits 1 unjudged), and emits one verdict per `closed` event, each judged by the same clean-window all-clear rule (the all-clear remains present-or-absent on the timeline, not time-ordered against each close). A `state=closed` tracker whose event history returns no close events keeps the listing-`closed_at` fallback, so the finally-closed verdicts cannot silently disappear; a `state=open` tracker with no close events yields no verdicts, because the reopen is the remediation, not the violation. The `BURST_TRACKER_CLOSE_AUDIT_SUMMARY` record and the `$GITHUB_STEP_SUMMARY` table gain a `closes` field ("close events judged") so "N trackers, M closes" stays distinguishable from "N trackers, N closes" - the under-judging this fixes read as complete. Live-verified before filing: the widened mode over this repository reads 3 trackers / 14 closes / 14 violations against the API's own event history. 26 new or updated regression checks in `scripts/__tests__/startup-failure-patrol.test.sh` cover the per-close verdicts, the open-listing and events query shapes with their server-side projections, the dedup between the two listing walks, the never-closed open tracker, the events page cap refusal, the paged events walk, and the closed_at fallback; five new doc-drift pins in `scripts/__tests__/pr-target-burst-doc-drift.test.sh` hold the open-listing walk, the events read, the `EVENTS_PAGE_CAP` constant, the summary record's `closes` field, and the runbook's per-close-event sentence together, so the widening cannot silently un-land; the runbook's Closing-the-loop and triage-step-5 paragraphs record the widened contract with the before/after measurement. The wired "Audit closed burst trackers" step invokes the same mode, so the fix flows through the patrol workflow with no workflow edit.

### Fixed

- Repaired the policy-arm stub gap that kept the patrol suite green over a dead primary arm (the console-marketplace #1285 review finding, named for this sibling; the fix shape is console-marketplace PR #1289, ported): `make_policy_stub_gh` in `scripts/__tests__/startup-failure-patrol.test.sh` printed its fixed JSON verbatim and never evaluated the `--jq` argument, where real `gh` replaces the response body with the projection's output - so a policy-detail projection that failed to compile (exactly what the mp port shipped: 7 opening parens against 6 closing, the error swallowed by the script's `2>/dev/null || true`) would have parsed as raw JSON TSV fields and every cutoff assertion would still have passed on the fallback arms. This repository's projection is the balanced form #1554 landed and is correct today (verified against the allowing, disallowing and empty-rules detail shapes: it emits `created_at<TAB>enforcement<TAB>pull_request_target` when the rule's allow-list names the event and an empty third field otherwise), but nothing held it there. The stub now captures the `--jq` argument and pipes its fixed JSON through `jq -r` the way real gh does, so a projection that does not compile fails the stub (exit 98) instead of passing raw JSON through; and the 4b scenario's stub policy `created_at` is deliberately distinct from the recorded default fallback instant (15:00:00Z vs 2026-12-09T15:27:20Z) with run 112 (15:10Z) between the two, so the keeps-112 and no-fallback-line assertions survive only when the cutoff actually resolved from the policy API - a dead primary arm fails them red. Red-first verified in the stub's own harness: the mp-unbalanced expression exits the `run_jq` guard at 98 with the compile diagnostic, and the balanced projection emits the exact TSV contract; the 4c/4d scenarios keep their original semantics (both sit entirely before both instants or exercise the disallow arm).
- Recorded the whole-cluster failure arms of the GitOps adapter fan-out into the existing GitOps metrics (#1548): `HandleDetectDrift`'s `GetConfig`/`NewDriftDetector`/`DetectDrift`-error arms and `HandleSyncFromGit`'s `GetConfig`/`NewManifestSyncer` arms (and the `HandleReconcile`/`HandlePreviewChanges` paths that delegate to sync) produced an in-band failure entry in the tool response - a `DriftTypeError` drift result or a `Failed:1` sync summary - while recording nothing, because `metrics.RecordGitOpsDrift`/`RecordGitOpsSync` live inside `DriftDetector.DetectDrift` and `Syncer.Sync`, which never run when the arm fires. The blind spot was exactly the signal chain #1490 built: `MCPServerGitOpsDriftCheckErrors`'s annotation says it fires on "a whole-cluster detector failure", and the runbook's "Diagnosing GitOps Drift Check Failures" section lists the `Failed to get config` / `Failed to create detector` / `Failed to detect drift` arms as conditions a `drift_type="error"` value marks - but a kubeconfig whose context was removed, an expired credential, or an unreachable control plane for every named cluster produced a 100%-clean metrics window (zero `error` series, zero `action="failed"` counts) while every cluster failed in the response, so neither that alert nor `MCPServerHighGitOpsSyncFailureRate` could fire, and the runbook's own triage step 2 ("if every checked resource on one cluster is error, suspect a whole-cluster failure") had no `error` series to read for the whole-cluster case at all. Each arm now records its own observation through the existing counters - one `mcpserver_gitops_drift_total{drift_type="error"}` or `mcpserver_gitops_sync_total{action="failed"}` count per failed cluster plus the duration companion, the same call and label values the detector/syncer paths use - so no new metric, label, alert rule, or dashboard panel is involved, and the alert expressions, SLO 6/SLO 7 numerators, and the runbook's cluster-isolation steps work unchanged. No arm both appends a failure entry and runs the detector/syncer for the same cluster, so nothing double-counts (guarded by dedicated no-double-count tests). Tests: the two existing GetConfig-error tests assert the recorded series, and new stub-driven cases cover the `NewDriftDetector`, `DetectDrift`-error, `NewManifestSyncer`, and `syncer.Sync`-error arms (the real `DriftDetector` returns `(drifts, nil)` unconditionally, so its error arm needs a stub to reach). The runbook's drift and sync sections record the before/after so a responder knows a lone `error` observation with no per-resource entries is the `GetConfig`/constructor arm, not a per-resource denial. The observation's `cluster` label is bounded against the discovered kubeconfig set (PR #1549's review): before the arms existed the gitops series were recorded only inside `DetectDrift`/`Sync`, which run after `GetConfig` resolved the name, so the label was capped to the kubeconfig contexts - the invariant `pkg/metrics` documents. The arms record caller-supplied strings directly, so a caller naming an unknown or garbage cluster would otherwise mint a new series per distinct string (unbounded cardinality on `mcpserver_gitops_drift_total`/`mcpserver_gitops_sync_total` and both duration histograms, plus `MCPServerGitOpsDriftCheckErrors` alert noise). Unrecognized names now map to the fixed `cluster="other"` label value - the same shape `pkg/mcp/server`'s `boundedClusterLabel` uses on the tool-call path - while the tool response keeps the raw name so the caller still learns which name failed (the #1490 in-band contract); a discovery failure or an empty kubeconfig bounds every label to `other` rather than minting series. Tests: the mapping itself, the known-name passthrough (so the runbook's cluster-isolation step still attributes failures to the right context), the nil-Access fallback, and full-fan-out buckets on both the drift and sync sides.
- Corrected the last pre-#1489 coverage claim in the scheduled-workflow runbook (#1546): safeguard 2's closing sentence still said `actionlint.yml` "has no notify job and no canary watch ... so this manual check is the only failure signal it has" while the section's own intro and safeguard 10 (flipped by the landing PR #1489/commit 962ca76) state the weekly run is auto-alerted on both legs. The stale sentence survived its own landing PR because it uses none of the words the drift suite keys on (it never says "not auto-alerted"), and `scheduled-workflow-doc-drift.test.sh` read only the section intro slice, the workflow files, and the `gh run list` block - never the section body. The sentence now states the current world (every workflow in safeguard 2's manual block is auto-alerted except `alert-canary.yml` itself, the watcher, and `startup-failure-patrol.yml`, self-signaling with the canary's liveness leg; the block remains the manual way to read a conclusion directly, `workflow_dispatch` runs included), and the suite's new case 7 reads the whole newline-joined section slice positionally - for every scheduled workflow that carries a `notify:` job, no sentence may claim it lacks one or lacks a canary watch - so the pre-landing world cannot survive a future coverage landing in body prose either. Source-driven both directions like the sibling cases: a workflow that legitimately loses its notify job flips the arm only if the runbook still claims coverage. Red-first verified: case 7 fails on pristine `main` naming `actionlint.yml`; with the doc fix the suite is 11/11, the full shell battery 22/22 files, and the same-runbook neighbours (`alert-canary-staleness-doc-drift` 17/17, `check-runbook-anchors` 5/5, `pr-target-burst-doc-drift` 84/84) stay green. The PR-review follow-up closed a word-order hole in case 7's awk: the first claim loop mutated `$0` down to the text after the last "has no notify job" occurrence, so the "no canary watch" loop only searched that truncated remainder and a canary-watch claim preceding an innocent no-notify mention elsewhere in the section was never judged - each loop now walks a preserved copy of the record (`line = $0`, restored before the second loop), verified by injection in both word orders.
- Closed the duplicate-package hole in the per-package coverage ratchet (#1531): `scripts/check-go-coverage-ratchet.sh` read `.github/go-package-coverage-ratchet.txt` line by line and enforced every entry independently, so a package listed twice kept only the state a reader happened to see first - a stricter later floor was silently skipped (the loop enforced the second entry but the report carried two contradictory rows for one package), and a later `-`/`none` sentinel silently deleted a real floor (the package flipped to `excluded` and its floor stopped being enforced at all). Both gates stayed green because `check-go-ratchet-completeness.sh` deduplicates its own view (`sort -u`) and the ratchet treated the duplicate as two independent rows. The defect was live on `main` for two months: `pkg/deploy/mcp/testsupport -` appeared at both line 27 and line 72, the residue of two parallel PRs (#1237 and #1240) that fixed kubestellar-mcp#1236 with the same one-line sentinel addition nine seconds apart on 2026-10-10. The script now scans the threshold file for duplicate package keys before the per-package loop and fails with `::error::Duplicate package threshold entry for <pkg> in <file>: only the first entry is enforced. Keep exactly one line per package.`, and the stale line-72 entry is deleted. Two red-first cases in `scripts/__tests__/check-go-coverage-ratchet.test.sh` pin both failure shapes - a package listed twice with floors that both pass (exit 1 naming the package, never the pre-guard green run with doubled `::notice::` rows), and a floor entry duplicated by a later exclusion sentinel (same error, never a green excluded row) - verified against the pre-guard script where both stay green. The full shell battery is 21/21 files.
- Recorded the Dec-10 patrol observation that verifies the window-end record's prediction (#1502's open state): the 2026-12-10 08:13 UTC patrol slot ran at 08:26 UTC (run 48504575784) and did exactly what the two-clock record said it would - its 26-hour lookback (edge 2026-12-09T06:26:13Z) still contained the four 07:38:03-05Z residual runs on `scanner/fix-1520-comment-page-guard`, so `PATROL_SUMMARY` reported `{"status":"burst","run_count":"4","lookback_hours":26,"action":"commented"}` and the dedup step commented the four-run table on the open tracker (`Found existing issue #1502`) instead of filing a duplicate - the continuation the prediction framed as expected, not a regression, now observed and pinned rather than only predicted. Beside the prediction, two re-verified facts: the post-policy inversion held through the patrol moment (64 `pull_request_target` runs from the 16:30:17Z first healthy start through 08:26 Dec 10 - 35 success, 29 skipped, zero `startup_failure`, across 10 branches, queried as `event = pull_request_target, created >= 2026-12-09T16:30:17Z and < 2026-12-10T08:26:30Z` so the count is re-derivable, so the burst half of the close condition remains met with only the clean-window half pending), and the widened close audit ran in the same job reporting `{"trackers":3,"closes":14,"violations":14}` - all four of the tracker's own collateral closes still recorded VIOLATIONS, the audit exiting success with violations recorded being the contract working (historical violations are recorded facts, not gate regressions). A new "The Dec-10 patrol commented as predicted, and the tracker stayed open (2026-12-10 morning)" subsection carries the observation; the next slot (2026-12-11 08:13 UTC, lookback edge 2026-12-10T06:13) is the first that reaches fully past the last in-class run, its `run_count: "0"` plus clean-window all-clear being the close evidence on the hold-labeled tracker. Six new cases in `scripts/__tests__/pr-target-burst-doc-drift.test.sh` (heading slug, the run id, the run_count and action outcome, the same-run audit summary, the inversion-through-patrol-moment counts), red-first verified against pristine `main` where all six fail; the full suite is 83/83.
- Recorded the end of the 2026-12-04-through-2026-12-09 `pull_request_target` `startup_failure` burst and corrected the first-clean-window arithmetic a responder would otherwise close the tracker on (#1502's open state): the burst ended 2026-12-09 by owner action, not repository change - root cause GitHub's default Actions event policy rejecting `pull_request_target` on public repositories since 2026-12-02, remedy the owner's narrowly scoped repository Actions policy (id 28096, applied 15:41 UTC, the same fix across all six sibling repositories within the same minutes). The boundary runs, verified from the Actions API: the last in-class run in this repository is Copilot PR Automation run 48253650433 at 2026-12-09T07:38:05Z (one of 26 in-class runs that day, 03:32:57Z through 07:38:05Z), and the first healthy `pull_request_target` start after the policy is PR Verifier run 48349854285 at 16:30:17Z, followed by 33 healthy starts and zero `startup_failure` across 5 branches through the end of the day - the exact inversion of the burst's signature. The correction this record carries: the tracker's own residual note (18:30 UTC) says the 2026-12-10 08:13 UTC patrol "should be the first with a fully post-fix window", but the patrol's 26-hour lookback from that slot reaches back only to 2026-12-09T06:13, which still contains the 07:38:05Z in-class runs, so the Dec-10 patrol will comment the burst count again on the open tracker (a continuation, not a regression); the first slot whose lookback reaches fully past the last in-class run is 2026-12-11 08:13 UTC (edge 2026-12-10T06:13), and that run's `PATROL_SUMMARY` reporting `run_count: "0"` plus its clean-window all-clear comment is the close evidence. A new "The window ended by owner action, and the close condition runs on two clocks (2026-12-09 evening)" subsection records the policy, both boundary runs, the post-policy inversion, the two-clock framing (the owner's stated close condition was satisfied at 16:30:17Z; the runbook's clean-window contract waits for Dec-11; the record keeps both readings and picks neither, the same shape the console-kb record uses for its tenth close), and why this lane neither reopens nor closes the hold-labeled tracker; the Dec-7-9 continuation bullet gains an end-pointer so its frozen 03:15 UTC verification reads as a snapshot, not a live claim. `scripts/__tests__/pr-target-burst-doc-drift.test.sh` gains eight cases (heading slug, both boundary run ids, the policy id, the post-policy inversion counts, the Dec-11 first-clean-window slot, the Dec-10 lookback-edge arithmetic, and the both-readings framing), red-first verified against pristine `main` where all eight fail; the full suite is 72/72 and the shell battery 20/20 files.
- Made `scripts/check-go-coverage-ratchet.sh` the single coverage gate and single total-coverage number in `build-test.yml`: the workflow's inline "Check coverage threshold" step computed its total via `go tool cover -func=coverage.out | grep total` while the enforcing `check-go-coverage-ratchet.sh` computes a different total with its own awk over the same profile, and the two arithmetics disagreed on every build since #1495 - the inline step printed `Total coverage: 98.9% (ratchet: 98.8%)` and its "lock in gains" line recommended bumping `.github/go-coverage-ratchet.txt` to 98.9, while the enforcing script measured 98.8 and failed the build on exactly that floor (`Go coverage 98.8% is below ratchet floor 98.9%`, PR #1529's first revision). CI was permanently printing advice that fails the build when followed, and the two step summaries carried two different totals for one profile. The inline step is removed; the one script invocation now enforces the total floor (it already did), emits the total and per-package improvement `::notice::`s, and appends its own markdown report to `$GITHUB_STEP_SUMMARY`, so the workflow has exactly one coverage number and one enforcement path. `scripts/__tests__/coverage-total-single-source.test.sh` (auto-discovered by `run_shell_tests.sh`) pins the class: the gate still invokes the enforcing script with both floor files, no `go tool cover -func` total reappears in build-test.yml, the script runs exactly once, and the per-package floors file still names build-test.yml as its enforcement site - red-first verified against the pre-change workflow where the inline-total and single-invocation cases fail, and the full shell battery is 21/21 files.

- Corrected `scripts/generate_tool_schemas.py`'s own documentation of how helper properties resolve (#1524): both the module docstring and the `PROPERTY_HELPERS` table comment said helpers are "resolved from the helper's own definition", but the generator never parses the helper bodies - the table is a hand-maintained Python mirror of the Go definitions, and `--check` compares it to the generated page, never to the Go source (red-first verified: a Go-side description edit passes the gate; the same edit inside the table fails it). The docstring now states the actual mechanism and what keeps the table honest (the Go tests in `pkg/mcp/protocol/protocol_test.go` and `pkg/deploy/mcp/tooldef/schema_test.go` pin the same literals; an unknown helper is a usage error), so a maintainer improving a helper's description knows the change must update the Go test, the table, and the regenerated page together instead of assuming source-side propagation. No behavior change; all 8 generator test cases and the full shell suite pass unchanged.
- Mirrored the Linux/Intel-macOS plugin-path caveat into `docs/index.md`'s three plugin-verification sites (#1526): the README has carried the note since #1442 (the plugin manifests in `kubestellar/claude-plugins` hardcode `/opt/homebrew/bin/<binary>`, the Apple-Silicon Homebrew prefix, so `/mcp` verification fails on Linux and Intel macOS even though the binaries installed correctly), but the index twin - maintained as the README's mirror, the drift the #1448 gate exists to catch - had none of it. The Quick Start "Verify Installation" step, the "Verifying Connection" section, and the Troubleshooting "Plugin shows disconnected" entry all promised `✓ connected` with `which kubestellar-ops` diagnostics that pass for the affected user while the plugin still cannot start the binary (verified against the live manifest: `plugins/kubestellar-ops/.claude-plugin/plugin.json` still resolves `command` at `/opt/homebrew/bin/kubestellar-ops`). All three sites now name the hardcoded path as a cause a PATH check cannot see and point at the page's own OpenCode configuration (the same servers as bare PATH-resolving `--mcp-server` commands), matching the README's wording and workaround.
- Corrected `ROADMAP.md`'s MCP Registry row, which still stated the withdrawn "frozen registry" caveat as live fact (#1522): the row said the entry is stale, that the stable releases were absent from the channel (framed as "ten stable releases (v0.9.17-v0.9.26)", itself a miscount carried from #1497 - v0.9.20 never shipped, its 2026-10-25 stable release run failed on the GoReleaser nightly-tag collision #1331, so nine stables exist in that range), that no post-publish verification exists, and that the gap is tracked in #1497 - every clause false after #1497's pagination-artifact correction (the default search page returns only the oldest 30 entries with no `next_cursor`; with `limit=100` every shipped stable is present - nine in the v0.9.17-v0.9.26 range - and the nightly cadence is current) and after #1513 landed the "Verify registry received the published version" step in `publish-mcp-registry.yml` (it ran green on the 2026-12-09 release run 48234101530). The row now records the corrected state - the entry is current, the publish job verifies receipt, and any manual check must pass `limit=100` - while keeping the withdrawn-reading history so the same default-page trap is not rediscovered as an outage. The `registry-discovery-drift.test.sh` suite still passes 7/7 (its pins cover the checkbox, citations, and publish wiring, none of which this changes).
- Recorded the Dec 7 evening through Dec 9 continuation of the `pull_request_target` `startup_failure` burst and the seventh through thirteenth collateral closes of its tracker line, two of them silent (#1502's reopen): the runbook's collateral-close record ended at #1472's sixth close (17:26:29Z) and handed the count record to #1472 - but #1472 closed three more times that evening (the metadata sweep at 17:47:59Z and 19:28:35Z over explicit reopens, then **silently** at 20:21:02Z: no comment, no marker, nothing a comments-list read would find), nobody reopened the silent close, and the predicted consequence then happened on schedule: the patrol's Dec-8 run (48018763178, 08:21 UTC) found no open tracker with the dedup title and filed #1502 with all 124 in-window runs across 22 branches, splitting the count record across a second issue. #1502 was itself closed four times while the burst was live (PR #1505's `Fixes #1502` keyword at 10:30:17Z, the metadata sweep at 11:43:45Z, **silently** at 11:55:20Z, and silently again 46 seconds after a 03:15 UTC reopen-and-comment on Dec 9 - the close-after-comment shape), with the 03:18 UTC reopen holding. The burst outran the week: 73 in-class runs across 14 branches on 2026-12-08 alone (newest 48190416711 at 23:49:58Z), still zero `pull_request_target` successes since 2026-12-01T00:50:46Z, sibling correlation unchanged across all six repositories. A new "The tracker line closed seven more times, two of them silently, and the burst outran the week (Dec 7 evening through Dec 9)" subsection records every close with its timestamp and vector, the silent shapes get their own operational rule (a burst-tracker re-verification must read the issue's **events**, not its comments - and a reopen followed by a comment must be re-checked minutes later for the close-after-comment shape), the count-record hand-off and the Refs-not-Closes rule are repointed from the closed #1472 at the live tracker #1502, and `scripts/__tests__/pr-target-burst-doc-drift.test.sh` gains ten cases (heading slug, the 20:21:02Z silent close, the Dec-8 run/tracker citations, the 124-run/22-branch filing count, the 11:55:20Z silent close, the 23:49:58Z newest-observed bound, the 73-run/14-branch continuation count, the close-after-comment caveat, the events-not-comments rule, and the Refs-rule live-tracker repoint), red-first verified against pristine `main` where all ten fail.
- Made `TestValidateRepoURL` hermetic: its "valid https" row resolves `github.com` through the live system resolver to apply the SSRF blocked-IP guard, so a CI runner whose stub resolver (`127.0.0.53:53`) stalls for the 3s DNS budget fails `main`'s Build and Test with "DNS lookup failed ... i/o timeout" - a network-environment failure, not a code failure, observed as the sole main-branch red of 2026-12-06 (run 47673853700, the only main failure since early November). `pkg/gitops/repourl.go` now resolves through a package-level `gitopsHostResolver` seam (defaulting to `net.DefaultResolver.LookupHost`, the same injection point `pkg/security/netguard`'s `DefaultResolver` variable and the Helm side's `helmHostResolver` already provide), and the test stubs it to return a public IP, so the row no longer depends on the host's DNS. Two new tests pin the previously untestable arms of the hostname path deterministically: `TestValidateRepoURL_HostnameBlockedIPRejected` (a DNS answer containing an RFC 1918 address must be rejected) and `TestValidateRepoURL_DNSFailurePropagates` (an unresolvable host must fail closed), which the live-lookup row could never reach on a healthy network.
- Recorded the Dec-7 continuation of the `pull_request_target` `startup_failure` burst and the fourth, fifth and sixth collateral closes of its live tracker (#1472): the runbook's first-firing subsection ended its record at the patrol's 08:23 UTC firing (83 in-window runs, newest observed 08:04:50Z) and handed the count record to the tracker's own dated comments - but the burst ran on all day (134 in-class runs across 24 branches in this repository at the 17:16 UTC re-verification, 89 of them on Dec 7 through 17:08:38Z, newest run 47875125700 still carrying the zero-jobs/404-log signature with `pull_request` checks green on the same head; sibling-correlated as before, console at 1104 in-window runs where the patrol script's 10-page pagination reports only the newest 1000), and during the same window the tracker was closed three more times while the burst was live: by PR #1474's `Closes #1472` keyword at 11:22:16Z (the third keyword-misfire close in this repository, the class filed as #1483), by the hive's PR-claim metadata sweep at 12:24:27Z - five minutes after an explicit 12:19:26Z reopen had established the misfire - and by the same sweep again at 17:26:29Z, one minute after a PR whose body carried only a plain non-closing `Refs #1472` mention was opened and GitHub connected the issue to it: the connection itself triggers the close, so no PR-body writing rule can prevent that vector. The tracker was reopened at 17:12 and 17:29 UTC with the re-verification counts recorded as its dated comment, because the patrol dedups against one open issue with the exact title: a closed tracker during a live burst makes the next 08:13 UTC patrol run file a fresh issue and orphan the count record the runbook hands off to #1472. A new "The tracker was collateral-closed three times on Dec 7 and the burst kept running (17:16 UTC re-verification)" subsection records the sizing, all three close vectors with their timestamps, and the Refs-not-Closes rule for burst-record PRs, and `scripts/__tests__/pr-target-burst-doc-drift.test.sh` gains six cases (re-verification heading slug, 134-run/24-branch count, 17:08:38Z newest-observed bound, the 12:24:27Z metadata-sweep re-close, the 17:26:29Z connection-triggered close, the Refs-not-Closes rule), red-first verified against `origin/main` where all six fail, so the record cannot silently regress to the first-firing framing again.
- Landed the alert-canary staleness leg and no-notify-job arm, the workflow half of #1432, and repaired the post-tag edit it made to a released CHANGELOG section: the workflow-half PR rewrote the `v0.9.26` `### Fixed` entry that documents the canary's two blind spots in place, changing its tail from "the workflow-file half of the fix lives in #1432 (this lane's token cannot push workflow files)" to "has since landed in `alert-canary.yml` (#1432)" - but a released section's entries are the record of what that tag shipped, and `changelog-tag-containment-drift.test.sh`'s at-tag carve-out matches the entry line against the tag's own CHANGELOG, so the rewrite made the checker see a mislabel: the entry's `(#1432)` citation now resolves to the post-tag merge itself and the line no longer matches the tag. The daily scheduled build-test run (the only one with a full, tagged checkout) has failed the suite since. The released entry is restored to its at-tag text (verbatim from `v0.9.26`'s tree) and this entry now carries the post-release fact instead, under `Unreleased` where post-tag changes belong: `.github/workflows/alert-canary.yml`'s watched loop gained the per-workflow staleness leg (newest scheduled run's age vs that workflow's cron period plus a 36h grace window, createdAt printed in the log) and the no-notify-job arm (an empty notify conclusion is a failure, not healthy), with a distinct `Alert canary: scheduled run overdue for ...` issue title so staleness and notify-failure findings can coexist; `alert-canary-staleness-doc-drift.test.sh` case 3 flipped from pinning the leg's absence to pinning its presence, and `scheduled-workflow-doc-drift.test.sh` case 4 learned the `WATCHED="name:period"` form. Rule for the future: a landed follow-up never edits a released section's entry - it adds its own entry under `Unreleased`, which the containment test then evaluates against the next tag (#1432's workflow half, merge 2f7e95a).
- Repointed the actionlint alerting-gap citations at a live tracker and guarded the dead-tracker class (#1484): the runbook's "Detecting a Failed Scheduled Workflow" section and safeguard 10, plus `scripts/__tests__/scheduled-workflow-doc-drift.test.sh`'s case-3/5 failure messages, all cited kubestellar-mcp#1425 as the carrier of the `notify`-job and canary-watch replacement text - but #1425 was closed by PR #1426's `Closes #1425` keyword (correct for #1426's own subject) while the folded actionlint workflow half was still open, the re-filed fold-tracker #1432 was then closed the same way by PR #1445's `Closes #1432` (again correct for #1445's own canary-replacement subject), leaving the live gap with zero open trackers and the docs sending a reader to two closed issues for an unlanded replacement. The citations now name #1484 (the fresh tracker carrying the verbatim replacement text), the closed issues are cited only with their closure qualified on the same line, and a new case 6 in the drift suite fails CI on any unqualified #1425 or #1432 citation that reads as a live tracker in the section (qualified = the same line names the closure, the supersession, or the landed fact), red-first verified against pristine `main` where it names the three offending lines - the same pin-then-flip convention case 5 already uses for the gap itself.
- Recorded the startup-failure patrol's first firing and pinned it with drift tests (#1472): the runbook's Dec 5-7 extension ended its record at the 2026-12-07T00:18:59Z manual bound and stated the patrol's first scheduled run (2026-12-07 08:13 UTC) as still pending - but the patrol has now run, succeeded, and auto-filed the burst tracker it was built for. Run 47779949761 (08:23 UTC, `success`) found the burst still in-window and opened issue #1472 with all 83 in-window runs across 15 branches (65 from Dec 6, 18 from Dec 7, the newest observed run 47777105791 at 2026-12-07T08:04:50Z; PR Verifier 31, Copilot PR Automation 26, AI Fix with Copilot 13, Greetings 13), extending the record's last-observed bound past the manual one and proving the detector works end to end on live data: dedup title, label set, escaped table, and the runbook link all rendered from the regression-tested `patrol-body` mode. A new "The patrol's first firing (Dec 7, 08:13 UTC slot)" subsection records the firing, its sizing, the tracker hand-off (the closed #1463 tracker line re-opens as #1472, whose dated patrol comments are the running count record from Dec 7 forward), and the unchanged external/sibling-correlated classification, and `scripts/__tests__/pr-target-burst-doc-drift.test.sh` gains four cases (first-firing heading slug, 83-run/15-branch count, patrol-run and issue citations, 08:04:50Z newest-observed bound), red-first verified against pristine `main`, so the hand-off cannot silently regress to the pre-patrol framing.
- Recorded the single-cluster leg of `multicluster.Executor` operations into the SLO 7 per-cluster metrics (#1467): `executeSingle` (reached by `list_cluster_capabilities` with a `cluster` argument, the only production single-cluster `Execute` caller) recorded nothing at all, while the fan-out legs (`executeAll`/`ExecuteOnSelected` via `executeAcrossClusters`) record `mcpserver_multicluster_operation_total{cluster,status}` on both the `GetClient`-failure and fn-outcome arms plus `mcpserver_multicluster_operation_duration_seconds` for the fn arm. A session pinned to one cluster therefore contributed nothing to the SLO 7 SLI's numerator or denominator: a single-cluster `GetClient` failure (expired credentials, a context removed mid-session) - the exact per-cluster failure signal `MCPServerHighMulticlusterOperationFailureRate` fires on for fan-out traffic - was logged and returned in the tool response but never counted, and single-cluster latency was invisible to `MCPServerHighMulticlusterOperationLatencyP95`. The same tool called without `cluster` recorded the per-cluster series via the all-clusters path, so the gap was per-arm, not per-tool. `executeSingle` now records at the same three arms as `executeAcrossClusters` (no new metric, label, alert rule, or dashboard panel - the existing series and their SLO 7 alerts/panels cover the leg the moment it records), red-first tested for the success, fn-error, and `GetClient`-error arms, and the runbook's metric inventory row names both legs. This is the operation-metrics twin of #1422, which fixed the same asymmetry for `mcpserver_active_clusters`.
- Recorded the Dec 5-7 extension of the `pull_request_target` `startup_failure` burst and pinned it with drift tests (#1463): the runbook's recurrence record ended at the 2026-12-04T16:12:26Z last-observed bound ("the last run observed while writing this record"), which a later reader takes for the end of the outage - but the burst ran on for three more days, 199 further in-class runs across 33 branches in this repository alone (39 on Dec 4 after the bound, 68 on Dec 5, 88 on Dec 6, 4 on Dec 7 through 00:18:59Z; PR Verifier 72, Copilot PR Automation 63, Greetings 32, AI Fix with Copilot 32), every one still carrying the zero-jobs/404-logs signature, with the org-wide condition live in all six `kubestellar/*` repositories through 2026-12-07T01:55:52Z (nearly 100 hours from the 2026-12-02T23:27:52Z first org-wide failure). A new "The burst did not stop there either (Dec 5-7 extension)" subsection records the per-day, per-workflow and per-branch windows, the unchanged external/sibling-correlated classification (the four workflow files untouched since #1370, 2026-11-16, and `pull_request`-triggered checks green on every affected head), and the patrol's coverage gap: the patrol merged 2026-12-06T21:32:13Z after that day's 08:13 UTC cron slot, so its first scheduled run (2026-12-07 08:13 UTC) covers none of the extension - every count in it was found by running the patrol's own query manually. Triage step 1's duration sentence now cites the extension instead of stopping at the 16:12:26Z bound, and `scripts/__tests__/pr-target-burst-doc-drift.test.sh` gains five cases (extension heading slug, 199-run count, 33-branch count, 2026-12-07T00:18:59Z bound, patrol first-run note), red-first verified against pristine `main`, so the record cannot silently regress to a one-day framing again.
- Fixed `docs/dashboards/mcpserver-overview.json` blending `kubestellar-ops` and `kubestellar-deploy` on every panel (#1461): both binaries record into the same `mcpserver_*` series with no binary-distinguishing label, and `docs/alerts/README.md` makes scraping them as separate `job`s a MUST before applying the alert rules, but all 33 panel-target expressions used bare selectors or job-blind `sum by (...)` aggregation - so a Prometheus configured per the README's own scrape example merged both binaries into one series per panel, and the "Tool call error rate (%)" panel could show a healthy line while one binary was fully degraded (the exact "masking a real outage with healthy volume" failure the alerts README, `docs/slo.md` and the runbook all warn about). The `Active clusters` stat was worse: a bare `mcpserver_active_clusters` selector also matched the `kubestellar-ops` job, where the gauge never leaves its zero default (#1090), so the panel showed a 0 next to the real `kubestellar-deploy` value with no way to tell them apart. Every panel target now carries `job=~"$job"` and groups by `job`, a `job` template variable offers the per-binary selection (its `label_values` query pinned to the same anchored `kubestellar-(ops|deploy)` regex `MCPServerScrapeTargetDown` uses), legends distinguish the binary, `docs/dashboards/README.md` documents the two-job scoping requirement next to the import instructions, and `scripts/__tests__/dashboard-job-scope-drift.test.sh` (auto-discovered by `run_shell_tests.sh`, no workflow edit) fails CI if a panel loses its matcher, an aggregate loses its `job` grouping, the variable's regex drifts from the README's `job_name` values, or the scope note is dropped - the gate class the #848-to-#1420 alert-selector rot showed was missing.
- Documented the ShellCheck version-pin gap and pinned it with a drift test (#1453): the advisory `Shellcheck` job in `.github/workflows/shellcheck.yml` runs a pinned ShellCheck (v0.11.0 from the #1382 incident until the #1454 bump to v0.12.0) while `make shell-lint` in the required `build` job runs the runner image's distro ShellCheck, so the two gates disagree by construction and both failure modes are silent - a stale pin leaves the advisory gate blind to every check new in newer releases (the blindness that let three merged PRs reintroduce 11 pipe-into-grep sites while the pin sat at v0.11.0, #1430), and a runner image that moves past the pinned version turns the required check red on unchanged files, the #1382 replay against a merge-gating check. The bump itself is workflow-file work tracked in #1453 (PR #1454); this lands the operational half: `runbooks/mcp-server-operations.md` safeguard 11 documents the two-gate disagreement, the pin's bump contract, and a manual backstop (check the advisory job's log for the pinned version after any scripts-touching merge), and `scripts/__tests__/shellcheck-pin-doc-drift.test.sh` fails CI if the pin is unpinned to `stable`, if the comment above it loses the bump contract or its #1382 rationale, if `make shell-lint` stops watching the same script trees the advisory gate watches, or if the runbook paragraph drifts from the actual pin - the pin-then-flip cases that go stale the moment #1454 merges are flipped in the same PR as the bump.

- Fixed two mislabeled CHANGELOG.md entries and added a containment drift test (#1457): the manual Unreleased-to-release rollover (the #1401 ruling's manual step) mislabels entries when a PR carrying an Unreleased entry rebases across it, because the post-roll insertion point is the just-released section. The first roll already had one: the Community-section entry (#1427, merge 9bd13c44, not an ancestor of the `v0.9.26` tag) sat inside `## [v0.9.26]`'s `### Fixed` - an Added-class change recorded under Fixed in a release that does not contain it - after PR #1447 landed ten seconds behind the roll PR #1449. The scan also surfaced one backfill-era mislabel: the `--metrics-addr` entry (#1026, in tag `v0.9.17`) sat one section early under `## [v0.9.16]`. Both entries now sit in their correct sections and categories, and `scripts/__tests__/changelog-tag-containment-drift.test.sh` (auto-discovered by `run_shell_tests.sh`, no workflow edit needed) fails CI naming any released-section entry whose cited merge commits are not ancestors of that section's tag, with an at-tag line carve-out so backfilled sections and inner-issue citations do not false-fire; CONTRIBUTING.md's changelog section now states the move-your-entry rule the roll's own commit message only predicted.
- Repaired the ops runbook's operational metric inventory (#1432, folded telemetry finding): the "What to look for" list under "Using the Metrics Endpoint" in `runbooks/mcp-server-operations.md` named 14 of the 18 registered `mcpserver_*` metrics — every metric added after October (`mcpserver_discovery_latency_seconds` from #1213, the `mcpserver_multicluster_operation_*` pair from #1154, `mcpserver_response_write_failures_total` from #1426) landed with dashboard panels, alert rules and `docs/slo.md`/`docs/dashboards/README.md` rows but no inventory row, and nothing failed. The sharpest instance: `mcpserver_discovery_latency_seconds` is the direct SLO 2 SLI with its own alert, and appeared nowhere in any runbook — the section `MCPServerHighDiscoveryLatencyP95` links to grepped only the tool-error metrics, so an operator following that link during an SLO 2 breach was never shown the metric the alert fired on. All four rows are added in the list's own format, the latency section's step-2 grep now includes the discovery metric with a pointer to its triage path, and `scripts/__tests__/metrics-inventory-doc-drift.test.sh` (auto-discovered by `run_shell_tests.sh`, no workflow edit needed) pins both directions — every metric registered in `pkg/metrics/metrics.go` must have an inventory row, and every inventory row must name a registered metric — plus the SLO 2 section's grep, following the repo's source-driven pin-then-flip convention so a future metric must add its row in the same PR.

## [v0.9.26] - 2026-12-06

### Added
- Added `mcpserver_response_write_failures_total` and the `MCPServerResponseWriteFailures` alert (#1425): a JSON-RPC response that cannot be written to the stdio transport (closed pipe after the MCP client exited, EPIPE from a crashed client) is now counted by `rpcloop.SendResponse` itself, the single shared write point, where previously every caller dropped its write error. A broken transport is the one failure mode in which `mcpserver_tool_calls_total` keeps recording `status="success"` while each response is lost, so every ratio-based SLO 1 alert stayed silent by construction and no rule in `docs/alerts/mcpserver-rules.yaml` could see a server whose client is gone. The new alert is count-based like `MCPServerProtocolErrors` (the failure mode is "the client is gone", not "N% of calls failed"), applies to both binaries via the shared `rpcloop` write point, and ships with a dashboard panel and a runbook triage section (`runbooks/mcp-server-operations.md#diagnosing-response-write-failures`). Both binaries additionally register SIGPIPE notification while the MCP server runs and drain it on a dedicated goroutine, without which the counter could never fire on the real stdio transport: on fd 1 the Go runtime turns an EPIPE write into a SIGPIPE whose default disposition kills the process, before the counter's increment site in `SendResponse` ever runs - so a server whose client died would exit 141 (signal 13) with the counter at zero rather than count the lost responses.

### Fixed
- Documented the plugin install path's platform limitation in the README's Claude Code Plugins Step 3 (#1442): the plugin manifests in kubestellar/claude-plugins hardcode the MCP server command to `/opt/homebrew/bin/kubestellar-{ops,deploy}` (the Apple-Silicon Homebrew prefix), so the documented `/mcp` verification fails on Linux and Intel macOS even though the binaries install correctly on those platforms' own prefixes (`/home/linuxbrew/.linuxbrew`, `/usr/local`). The note routes affected users to the Other AI Clients stdio configuration, which uses the bare `kubestellar-ops --mcp-server` / `kubestellar-deploy --mcp-server` commands that resolve from PATH everywhere, until the upstream manifests are fixed.
- Restored the `**Prerequisites:** Go 1.26+` line to `docs/index.md`'s From Source section: the same squash-merged commit that added it to the README's From Source section (d2ec3d2) left the docs entry point without it, so a reader following `docs/index.md` hit the `go build` block with no version warning while README and CONTRIBUTING.md readers got one.
- Fixed ROADMAP.md's CNCF-alignment goal naming two landscape categories that do not exist (#1434): the long-term line targeted "Multi-Cluster Management" + "AI/MLOps", but `cncf/landscape` `landscape.yml` (the file that renders landscape.cncf.io) has neither category, so a landscape submission following the roadmap would have been rejected by the landscape validators before review. The line now targets the "AI Agent" category (subcategories "Agent Tool" or "Protocol"), the natural fit for an MCP server exposing multi-cluster Kubernetes operations, and records that the umbrella project (kubestellar/kubestellar) is already listed as a Sandbox project under "Orchestration & Management" > "Scheduling & Orchestration" — a kubestellar-mcp entry would sit alongside it, not be the project's first presence.
- Marked ROADMAP.md's discovery checkboxes done with live evidence (#1409): the MCP Registry has carried `io.github.kubestellar/kubestellar-mcp` since 2026-09-25 (published by every release run via `publish-mcp-registry.yml`, #951; the one-off 422 description-length failure fixed by #979), glama.ai's listing is live and auto-ingested, and modelcontextprotocol/servers' README now routes community servers to the Registry instead of accepting directory PRs. `scripts/__tests__/registry-discovery-drift.test.sh` pins those rows to the repository facts (workflow wiring, citations, and server.json's 100-char description cap) so the ticked state cannot silently rot.
- Documented two blind spots in `.github/workflows/alert-canary.yml`'s notify-job check and filed the exact replacement text for them (#1432): the canary compares only the *conclusion* of the newest scheduled run's `notify` job, so a watched workflow that stops triggering entirely (workflow disabled, `schedule:` trigger dropped, or GitHub's 60-day inactivity auto-disable) keeps its last `success` conclusion forever and the canary stays green while the scheduled-run-failure safety net is dark, and a run whose `notify` job was renamed or dropped matches no job and is treated as healthy. `runbooks/mcp-server-operations.md` item 8 now documents both gaps with a manual backstop (check the newest scheduled run's *age*, not only its conclusion), and `scripts/__tests__/alert-canary-staleness-doc-drift.test.sh` fails CI if the runbook, the canary's watched set, or the runbook's fuzz-target list drifts apart. The workflow-file half of the fix lives in #1432 (this lane's token cannot push workflow files).
- Refreshed the runbook's fuzz-target lists to the ten-target matrix reality (the prose had been pinned to the pre-#1407 seven-target list, silently missing `FuzzValidateHelmVersion`, `FuzzValidateHelmTimeout`, and `FuzzIsBlockedIP`): the lists now name every target and defer to `.github/workflows/fuzz.yml` plus `check-fuzz-matrix-completeness.sh --strict` as the authoritative sync mechanism, enforced by the same drift test (#1432).
- Fixed the scheduled-workflow failure map in `runbooks/mcp-server-operations.md` omitting `actionlint.yml` and `alert-canary.yml` (#1425): the "Detecting a Failed Scheduled Workflow" section enumerated six scheduled workflows, but the repository has eight — `actionlint.yml` (weekly, Monday 12:00 UTC) has no `notify` job and is not in `alert-canary.yml`'s watched set, and `alert-canary.yml` itself (daily, 08:00 UTC) is likewise un-alerted, so both were invisible to the section a responder starts from and to its manual `gh run list` backstop. The section now names both with their status, safeguard 10 gives actionlint's weekly lint-of-the-workflows leg a manual backstop, and `scripts/__tests__/scheduled-workflow-doc-drift.test.sh` fails CI when the repository's scheduled-workflow set and the runbook section drift apart (a workflow gaining or dropping a `schedule:` trigger, the canary watching a non-scheduled workflow, or an un-alerted workflow losing its not-auto-alerted doc).
- Fixed `mcpserver_active_clusters` going stale on explicit-cluster sessions (#1422): the gauge was published only by the all-clusters fan-out leg (`Executor.executeAll`), so a `kubestellar-deploy` process whose traffic named clusters explicitly (`deploy_app`/helm/kustomize/gitops/labels with a `clusters` list, or any single-cluster call) kept the last all-clusters value forever — `MCPServerActiveClustersDroppedToZero` could miss a real all-clusters-lost event or fire permanently on a healthy pinned-cluster server. Every Executor entry point now publishes the discovered reachable-cluster count; no metric, label, alert, or dashboard changed.
- Fixed `MCPServerScrapeTargetDown` so it can actually fire under the documented deployment (#1420): the rule's `up` selector pinned `job="kubestellar-mcp"`, a job name no scrape config in this repository's docs ever creates (the copy-pasteable `scrape_configs` example in `docs/alerts/README.md` names its jobs `kubestellar-ops` and `kubestellar-deploy`), so the only alert able to page on a fully-down `/metrics` target selected zero series and never fired. The selector is now the anchored two-branch regex `kubestellar-(ops|deploy)`, the README and runbook state the pinned job names, and `scripts/__tests__/scrape-down-job-drift.test.sh` fails CI if the alert's job matcher and the README's `job_name` list drift apart again.
- Fixed the Homebrew publish so nightly releases can no longer overwrite the stable `Formula/kubestellar-{ops,deploy}.rb` in `kubestellar/homebrew-tap` (#1414, port of kubestellar/console#25207): `.goreleaser.yaml`'s `brews` entries now carry `skip_upload` keyed on `HOMEBREW_TAP_TOKEN`, and `release.yml` withholds that token on nightly releases (`goreleaser.yml`, the manual re-run fallback, gates the same withhold on the tag name), with `scripts/__tests__/homebrew-skip-upload.test.sh` guarding all three halves.

### Security
- Bumped `golang.org/x/net` v0.62.0 to v0.64.0 and the toolchain/builder image go1.27.4 to go1.27.5 (#1560, the console #25678 twin): govulncheck (DB 2026-12-10) reports six package-level advisories on main - GO-2026-7052 (ReverseProxy trailer CPU exhaustion, CVE-2026-97047), GO-2026-7051 (IDNA CPU exhaustion), GO-2026-7049 (HTTPS proxy HTTP/2 connection pooling under the target authority), GO-2026-7039 (Content-Disposition memory pinning in mime/multipart), GO-2026-7038 (excessive memory from unused JSON decode errors) and GO-2026-7037 (media-type parse allocations) - of which the 7052/7051 pair carries a `golang.org/x/net` module arm (v0.62.0, fixed v0.64.0) and all six carry a stdlib arm keyed to the go1.27.4 toolchain (fixed go1.27.5). All six packages are in the dependency closure of both shipped binaries (`net/http`, `encoding/json`, `mime/multipart` directly; `net/http/httputil` via `k8s.io/client-go`'s forked httpcache; `golang.org/x/net/http2` and `idna` via `client-go/rest`), with `pkg/ai/claude/client.go` and `pkg/metrics/metrics.go` the direct `net/http` users. The toolchain directive is the fix for the stdlib arms because every CI job already resolves its Go version through `go-version-file: go.mod` (no literal go-version pins exist in this repository's workflows), so the directive bump and the `Dockerfile` builder-image pin (digest `sha256:373193...e45c8d`, verified identical on the docker.io and public.ecr.aws mirrors) move CI and the published image in one change with no workflow edit. The `go get`/`go mod tidy` ripple also carries x/sync 0.25.0, x/sys 0.50.0, x/term 0.48.0, x/text 0.44.0, x/mod 0.42.0 and x/tools 0.52.0, the minimal versions v0.64.0 requires. Why this shipped undetected is the standing detection gap filed as #1559 (no scheduled vulnerability scan; Dependabot's weekly gomod arm cannot see the toolchain directive at all).
- Validated the `helm_install` `version` and `timeout` parameters before they reach the helm argv (#1399): `version` must be a semver literal or comma-separated semver range (no flag injection, `/`, `:`), `timeout` must be a Go duration string (blocks `--post-renderer` command execution via `--timeout`). Fuzz targets `FuzzValidateHelmVersion` and `FuzzValidateHelmTimeout` added to the weekly fuzz matrix.
- Added property tests proving every argv-bound request field is validated before it reaches a subprocess (#1399 option B, #1413): reflection sweeps over `helmInstallParams`, the kustomize apply/delete/build params, and `ManifestSource` reject a flag-injection canary placed in any string field, so a new field fails CI until a validator is wired in.
- Added the G204 exec-site ledger gate (#1412, ruling option A on #1399): every non-test `exec.Command` / `exec.CommandContext` site under `pkg/ cmd/ internal/` is listed in `.github/gosec-g204-sites.txt` with its validators, enforced by `scripts/check-g204-ledger.sh --strict` in `build-test`; a new or moved exec site fails CI until it is reviewed and ledgered.

## [v0.9.25] - 2026-11-23

### Changed
- Dependency updates only: `sigs.k8s.io/controller-runtime` 0.25.2 to 0.25.3 (#1372) and the `golang` Docker builder image (#1373).

## [v0.9.24] - 2026-11-16

### Changed
- Dependency updates only: `alpine` base image (#1371), `docker/login-action` (#1370), `sigstore/cosign-installer` (#1369), and the `codeql-action` group (#1368).

## [v0.9.23] - 2026-11-11

### Added
- Added `timeout-minutes` to 22 jobs across 13 workflows so a hung job fails instead of running to the 360-minute default (#1363).
- Added advisory shellcheck lint for `scripts/*.sh`, jscpd duplication-check, and the fuzz-matrix completeness check to `build-test` (#1358).

### Fixed
- Fixed Go toolchain to 1.27.4 to resolve GO-2026-6859, and bumped the Dockerfile builder image to `golang:1.27.4-alpine` (#1365, #1367).
- Fixed GoReleaser to release the calculated tag instead of selecting a nightly tag during a stable release (root cause documented in `runbooks/release-rollback.md`).
- Fixed CI to enable the Go build cache in the integration-test workflow (#1361).

## [v0.9.22] - 2026-11-07

### Added
- Added an actionlint gate for `.github/workflows/` and a jscpd duplication-check configuration plus `make` target (#1323).

### Changed
- Deduplicated cluster+namespace+client bootstrap across diagnostics/RBAC/workloads handlers (#1336) and locked in stale Go coverage-ratchet floors (#1350).

### Fixed
- Fixed `golang.org/x/net` to v0.62.0 for GO-2026-6866 and GO-2026-6860 (#1344).

## [v0.9.21] - 2026-10-31

### Changed
- Deduplicated cluster/namespace argument extraction across pod-listing diagnostics handlers (#1342), the Node Versions table between upgrades status.go and version.go (#1339), and pod namespace/name tool-schema literals into protocol helpers (#1337).

### Fixed
- Fixed Codecov coverage upload to use OIDC (#1333).

## [v0.9.20] - 2026-10-23

### Added
- Added envtest integration coverage exercising the real multicluster ClientManager/Executor fan-out (#1316).

### Changed
- Deduplicated event-listing client+ListOptions boilerplate across diagnostics and workloads (#1329), upgrades-handler client creation (#1327), not-found/failed result classification across kubectl and labels (#1322), and Helm release-resolution and result-aggregation logic (#1318).
- Stopped the signal-notification and shutdown goroutine when the MCP server stops without a signal (leak fix in both `--mcp-server` entry points) (#1313).

### Fixed
- Fixed Go toolchain to 1.27.3 for the compromised-intermediate-cert distrust (GO-2026-6809) (#1320).
- Fixed jscpd to a pinned version in the duplication-check target (#1324).

## [v0.9.19] - 2026-10-17

### Changed
- Refactored the labels handlers to extract shared orchestration and kind-dispatch (#1299), kustomize apply/delete to a shared `handleKustomizeOperation` (#1294), and RBAC `audit_kubeconfig` to the `handlers.Deps` seam (#1292).
- Refreshed the stale ROADMAP.md technical-debt checklist (#1301), added package-level doc comments to `multicluster` and `mcp/server` (#1290), and bumped stale coverage floors (#1297).

### Fixed
- Fixed missing namespace guardrail in helm/OLM upgrade-check tools (#1296) and bumped the Go toolchain to 1.27.2 for stdlib CVEs (#1287).

## [v0.9.18] - 2026-10-11

### Added
- Added formal SLO 6 (GitOps Sync Reliability) and SLO 7 (Multi-Cluster Fan-Out Reliability) definitions to `docs/slo.md`, tying the existing `MCPServerHighGitOpsSyncFailureRate` and `MCPServerHighMulticlusterOperationFailureRate` alerts to error budgets instead of a general operational threshold (#1233).
- Added a dedicated `blocked_ip` `error_kind` label value: Helm and GitOps SSRF rejections (`pkg/security/netguard.ErrBlockedIP`) are now classified by `pkg/metrics.ClassifyError` instead of falling into the generic `unknown` bucket, so `mcpserver_tool_errors_total{error_kind="blocked_ip"}` surfaces the rate of blocked outbound-URL attempts (#1151).
- Added a fuzz target for the `pkg/security/netguard` SSRF predicate (#1235) and a notify alert plus alert-canary workflow for fuzz failures (#1248).

### Changed
- Unified `ClusterInfo` discovery across `pkg/cluster` and `pkg/multicluster` (#1244) and delegated Helm identifier validation to `sanitize.ValidateK8sName` (#1252).
- Documented the fuzz.yml scheduled-run and notify-job alerting gaps in the operations runbook (#1242, #1246).

### Fixed
- Fixed silent per-cluster executor failures in the multicluster path to log via klog (#1250).

## [v0.9.17] - 2026-10-04

### Added
- Added `--metrics-addr` and a `/metrics` endpoint to `kubestellar-deploy`, matching `kubestellar-ops`; see `docs/slo.md` and `docs/alerts/README.md` for the shared-registry scraping guidance this requires (#1026).
- Added `trace_id`/`span_id` fields to the tool-call structured log lines in `pkg/mcp/rpcloop.InstrumentToolCall`, so an operator who wires a real `TracerProvider` can correlate these logs with the matching exported span (#1123).
- Added envtest integration coverage for `pkg/deploy/mcp/gitops`'s `sync_from_git`/`reconcile`/`preview_changes` tools, exercising the real `gitops.Syncer` apply path against a live apiserver via a local `file://` git source (#1126), and for `audit_kubeconfig`/`find_resource_owners` (#1129).

### Changed
- Removed the dead Bar/MultiBar progress-bar code in favor of the LiveBar implementation (#1122).

### Fixed
- Fixed a build break on main introduced by #1110 (#1120).
- Fixed the sensitive-kinds blocklist to also cover ValidatingAdmissionPolicy/Binding (#1116) and MutatingAdmissionPolicy/Binding (#1119) in the kubectl tools.

## [v0.9.16] - 2026-09-26

### Added

### Changed
- Introduced the `pkg/mcp/server/handlers` leaf package (`Deps`, `ToolHandler`, `Registry`); ops tool handlers now receive `*handlers.Deps` instead of `*server.Server`, unblocking per-domain sub-packages (#1002, #1009).
- Unified `ToolDef` into the shared `pkg/deploy/mcp/tooldef` leaf package (#1001, #1008) and retired the root compatibility scaffolding after domain extraction (#997, #1007).

### Fixed
- Fixed the `mcpserver_active_clusters` gauge update dropped from `executeAll` (#1011), the `--help` chaining in the Homebrew brews test template (#1003), the `inputs.tag` pass-through in the publish-mcp-registry workflow (#1013), and a script-injection vector in fuzz.yml dispatch input handling (#1006).

## [v0.9.15] - 2026-09-20

### Security
- Fixed host-file exfiltration via symlinks in `pkg/gitops` `ReadFromPath`: symlinked paths are now skipped (#946).

### Fixed
- Fixed cluster discovery to log skipped clusters in `multicluster.DiscoverClusters` instead of failing silently (#944), an invalid pinned SHA for `anchore/sbom-action` in the release workflow (#935), greetings-workflow startup failures (#936, #941), and release-alert label auto-creation (#939).

## [v0.9.14] - 2026-09-13

### Added
- Added OpenTelemetry tracing to the MCP tool-dispatch path (#708), `scripts/check-go-coverage-ratchet.sh` as a per-package enforcer (#864), and `scripts/check-go-ratchet-completeness.sh` with tests (#853).

### Changed
- Documented manual detection steps for silently-failed release runs and scheduled-workflow-failure detection in `runbooks/release-rollback.md` (#772, #770), an Operations pointer section in README and docs/index (#768), and repointed stale tracker references in the runbooks (#784, #852).

## [v0.9.13] - 2026-09-06

### Changed
- Refactored the labels handlers' shared orchestration and expanded test coverage across handler error branches (#764-#774).

## [v0.9.12] - 2026-08-30

### Fixed
- Fixed `applyManifestDynamic` to accumulate all results on multi-document validation failure instead of stopping at the first (#628), and resolved the Build and Test lint job failure (#621).

## [v0.9.11] - 2026-08-22

### Changed
- Added coverage for `watchUpgrade` error paths (#581) and previously uncovered helper functions (#579).

## [v0.9.10] - 2026-08-15

### Security
- Fixed Go 1.26.6 upgrade for GO-2026-6089/6090/6091/6218 in both `go.mod` (#573) and the Dockerfile builder image (#575).

## [v0.9.9] - 2026-08-08

### Security
- Hardened the Helm chart ref against path traversal and flag injection, blocked Secrets in `add_labels`/`remove_labels` (#564), blocked system-Namespace deletes via `kubectl_delete` (#562), and enforced `deploy_app` manifest validation (#558).

### Fixed
- Fixed the PR verifier reusable workflow (#568).

## [v0.9.8] - 2026-07-27

### Changed
- Dependency updates only (`k8s.io/cli-runtime`, `codeql-action` group, `docker/login-action`, `actions/checkout`).

## [v0.9.7] - 2026-07-24

### Security
- Fixed `golang.org/x/text` to v0.39.0 (GO-2026-5970) (#549).

### Changed
- Added tests covering gitops constructors and `ReadFromGit` validation (#547).

## [v0.9.6] - 2026-07-18

### Changed
- Expanded unit-test coverage across the app/dispatch/multicluster handler surface (fan-out, patch paths, log aggregation, capability matching) (#534-#542).

## [v0.9.5] - 2026-07-10

### Added
- Added OpenCode integration support to the client docs (#491).

### Security
- Fixed sensitive-kind and namespace validation enforcement in `kustomize_apply`/`kustomize_delete` (#492), and bumped Go to 1.26.5 for GO-2026-5856 (CVE-2026-42505) (#487).

### Changed
- Hardened workflow token permissions to job-level scopes (#472-#485) and added fork guards to `copilot-automation.yml` and `greetings.yml` (#479).

### Fixed
- Fixed CodeQL to run on all commits via `workflow_dispatch` (#501, #498) and resolved the Copilot PR Automation startup failure (#483).

## [v0.9.4] - 2026-07-04

### Changed
- Added top-level read-only permissions across workflows (#436, #433), inline fixes for the greetings and CodeQL jobs (#427, #429), `go mod tidy` before the CodeQL build step (#427), and the `go.mod` go-directive update the release workflow requires (#431).
- Added tests for the sensitiveKinds blocklist in kubectl tools (#390) and the RFC 1123 namespace validation behavior change (#384).

### Fixed
- Fixed the remaining unpinned `@main` workflow references to SHAs (#419), the codecov-action SHA and go.mod format (#422), and removed an invalid bare `read-all` from permissions blocks (#438).

## [v0.9.3] - 2026-06-27

### Security
- Fixed namespace arguments to prevent prompt injection (#377, #379): `ValidateNamespace` now uses an RFC 1123 allowlist regex instead of a blocklist (#383).
- Fixed MCP tool inputs to be validated before Kubernetes API calls (#378) and cluster names sanitized before AI prompt use (#370).

### Changed
- Added `server.json` schema validation to CI (#372), explicit token permissions to workflows (#374), and expanded protocol-layer and RBAC-handler test coverage (#357, #363).

## [v0.9.2] - 2026-06-20

### Changed
- Synced workflows from `kubestellar/infra` (#295, #333), added a fork guard to the `ai-fix.yml` `pull_request_target` (#323) and `copilot-automation` (#330), removed the unused PR verifier workflow (#331), and fixed the Homebrew formula test blocks to use `bin/"name"` syntax (#322).
- Updated the README console card count from 160+ to 300+ (#18719).

## [v0.9.1] - 2026-06-11

### Added
- Added MCP Registry submission infrastructure (`server.json`, publish workflow) (#279) with comprehensive registry validation tests (#274).

### Security
- Fixed Helm `release_name`/`namespace` against DNS label rules to prevent flag injection (#269, #270), `--set` keys/values and cluster names against injection (#288, #289, #290), and cluster-name validation in kustomize tools (#293, #294).
- Fixed DNS-rebinding TOCTOU gaps in the Helm SSRF protection (#278) and the GitOps repo URL validation (#277).
- Upgraded the Dockerfile base from Alpine 3.20 (EOL Apr 2026) to Alpine 3.22 (#285).

### Changed
- Extracted the upgrade tools into `pkg/mcp/tools/upgrades` (#262), shared MCP protocol types into `pkg/mcp/protocol` (#261), and co-located tool schemas with implementations via the registry pattern (#256); added unit tests for the tool registry and policy/RBAC/upgrade tools (#258, #254, #273).

### Fixed
- Fixed the PR Verifier and Copilot PR Automation workflows (#292), scorecard.yml permissions (#264), golangci-lint errcheck/staticcheck failures (#282), test assertions aligned to current behavior (#286), and the re-exported `MCPVersion` constant (#281).

## [v0.9.0] - 2026-06-08

### Security
- Upgraded Go to 1.26.4 for CVE-2026-32283 (TLS DoS) and CVE-2026-42507 (textproto injection) (#188).
- Blocked the `file://` and other unsafe schemes in Helm `--repo` URLs to prevent SSRF and local file disclosure (#184, #204), and blocked the HTTP scheme in GitOps repo URL validation.
- Pinned workflow references, removed `secrets:inherit`, and added fork guards for workflow execution (#129, #138).

### Added
- Added ROADMAP.md (#182), SECURITY.md (#165), CHANGELOG.md (#166), `commands/TEMPLATE.md` (#158), architecture docs (#96), multi-client MCP setup docs for VS Code/Cursor/Windsurf/generic clients (#128, #131), a README troubleshooting section (#132), `kubestellar-deploy` CLI usage documentation (#146), Homebrew availability guidance for former kubectl-claude users (#143), and integration-test guidance in CONTRIBUTING.md (#117).
- Added a coverage threshold gate to the CI pipeline (#113) and ratcheted the coverage threshold.

### Changed
- Switched API discovery from static GVR maps to dynamic discovery (#136) and synced CI workflows from `kubestellar/infra` (#106).
- Fixed apply-method handling, resource kind handling, path traversal checks, and the `tempDir` leak (#156); nil panics in `scaleApp` and bounded goroutine fan-out (#155); the nil pointer panic in `findAppInCluster` (#134); cluster discovery source handling (#135); and `syncResource` dry-run to detect unchanged resources (#168).

## [v0.8.21] - 2026-05-31

### Added
- Expanded contributor and operator documentation, including README installation updates and RBAC guidance.
- Added broad unit test coverage across CLI commands, MCP handlers, deploy tooling, upgrades, and multi-cluster flows.

### Changed
- Pinned reusable workflow references and updated GitHub Actions to Node.js 24-compatible versions.
- Applied tighter timeout handling to health checks.

### Fixed
- Fixed context propagation in `kubectl_apply`, Helm tooling, and GitOps `ReadFromGit` flows.
- Fixed multiple security-related error handling and path validation issues.

### Security
- Upgraded `golang.org/x/net` to address known CVEs.
- Bumped Kubernetes client libraries from EOL `v0.30.4` to `v0.36.1`.
- Pinned Docker base images by digest and ran the image as a non-root user.

## [v0.8.20] - 2026-05-14

### Changed
- Retagged the `v0.8.19` codebase with no additional code changes.

## [v0.8.19] - 2026-05-14

### Changed
- Replaced hardcoded kind-to-resource mapping with dynamic RESTMapper-based GVR resolution.
- Aligned and pinned Go versions across `go.mod`, the Dockerfile, and CI workflows.

### Removed
- Removed unused `SyncOptions.Prune` and `DriftTypeExtra` paths.

### Fixed
- Fixed GET error classification in sync and drift detection flows.

## [v0.8.18] - 2026-05-08

### Added
- Added a Dockerfile for running and distributing the MCP server.

### Changed
- Synced repository workflows from `kubestellar/infra`.

## [v0.8.17] - 2026-04-25

### Changed
- Retagged the `v0.8.16` codebase with no additional code changes.

## [v0.8.16] - 2026-04-25

### Changed
- Disabled Copilot workflows to reduce GitHub API rate limiting.
- Removed the PR title emoji checker caller from CI automation.

## [v0.8.15] - 2026-04-16

### Fixed
- Fixed the MCP handshake to handle `notifications/initialized` correctly.

## [v0.8.14] - 2026-04-06

### Added
- Added the `label` command.

### Changed
- Added marketplace release automation.

## [v0.8.13] - 2026-03-31

### Changed
- Cleaned up `OWNERS` metadata by removing an invalid username entry.

## [v0.8.12] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.11] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.10] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.9] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.8] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.7] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.6] - 2026-02-11

### Changed
- Retagged the `v0.8.5` codebase with no additional code changes.

## [v0.8.5] - 2026-02-11

### Changed
- Clarified plugin setup documentation and added explicit `/plugin install` steps.

### Fixed
- Fixed a nil pointer crash in `get_pods` when `StartTime` is absent.

## [v0.8.4] - 2026-02-05

### Changed
- Retagged the `v0.8.3` codebase with no additional code changes.

## [v0.8.3] - 2026-02-05

### Changed
- Synced repository workflows from `kubestellar/infra`.

## [v0.8.2] - 2026-01-29

### Added
- Added nightly release automation for MCP binaries.

### Changed
- Renamed the binaries from `klaude-ops` and `klaude-deploy` to `kubestellar-ops` and `kubestellar-deploy`.
- Updated the Go module path to `kubestellar-mcp`.
- Synced CI workflows from `kubestellar/infra`.

### Removed
- Removed the redundant docs-release workflow.

## [v0.8.1] - 2026-01-16

### Added
- Added enhanced CRUD tooling to `klaude-deploy`.
- Added kustomize support and resource labeling support to deployment workflows.
- Added a build-and-test CI workflow.

### Changed
- Updated the README to document the expanded deploy tooling.

### Fixed
- Fixed lint failures and improved CI execution.

## [v0.8.0] - 2026-01-16

### Added
- Added the `detect_drift` GitOps drift-detection tool.

### Changed
- Added docs version branch triggering to the release workflow.
- Documented the new drift-detection workflow in the CLI docs.

### Fixed
- Fixed an unused import in `server.go`.

## [v0.7.1] - 2026-01-15

### Added
- Added a generic progress bar component.
- Added the `watch-upgrade` command.
- Added documentation for plugin setup, allowed-tools configuration, and upgrade watching.

## [v0.7.0] - 2026-01-15

### Added
- Added `klaude-deploy` and combined the project into a monorepo.

## [v0.6.0] - 2026-01-15

### Changed
- Renamed `kubectl-claude` to `klaude`.
- Added manual `workflow_dispatch` support to the docs-release workflow.

## [v0.5.0] - 2026-01-15

### Added
- Added upgrade tools and slash commands for cluster upgrades.

## [v0.4.3] - 2026-01-14

### Fixed
- Fixed the docs-release workflow JSON payload format.

## [v0.4.2] - 2026-01-14

### Fixed
- Fixed docs-release workflow `client_payload` parsing.

## [v0.4.1] - 2026-01-14

### Added
- Added a Quick Start section.
- Added a dedicated `docs/` directory for versioned documentation.
- Added docs-release automation support.

### Changed
- Updated the README for the expanded documentation set.

## [v0.4.0] - 2026-01-14

### Added
- Added resource ownership tooling.
- Added OPA Gatekeeper policy tooling.

## [v0.3.2] - 2026-01-14

### Added
- Enhanced `audit_kubeconfig` with kubeconfig consolidation suggestions.

## [v0.3.1] - 2026-01-14

### Fixed
- Fixed GoReleaser workflow handling for `HOMEBREW_TAP_TOKEN`.

## [v0.3.0] - 2026-01-14

### Added
- Added the `audit_kubeconfig` tool for kubeconfig cleanup.
- Added documentation for allowing MCP tools to run without repeated prompts.

## [v0.2.0] - 2026-01-14

### Added
- Added diagnostic tools for finding errors and misconfigurations.

## [v0.1.0] - 2026-01-14

### Added
- Initial implementation of the project.
- Added MCP server mode for Claude Code integration.
- Added Claude-powered natural-language query support.
- Added RBAC analysis tools.
- Added CI/CD workflows and GoReleaser-based Homebrew publishing.

### Removed
- Removed the image-scanning workflow that did not apply to the CLI binary release flow.

[Unreleased]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.26...HEAD
[v0.9.26]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.25...v0.9.26
[v0.9.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.21...v0.9.0
[v0.9.1]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.0...v0.9.1
[v0.9.2]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.1...v0.9.2
[v0.9.3]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.2...v0.9.3
[v0.9.4]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.3...v0.9.4
[v0.9.5]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.4...v0.9.5
[v0.9.6]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.5...v0.9.6
[v0.9.7]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.6...v0.9.7
[v0.9.8]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.7...v0.9.8
[v0.9.9]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.8...v0.9.9
[v0.9.10]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.9...v0.9.10
[v0.9.11]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.10...v0.9.11
[v0.9.12]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.11...v0.9.12
[v0.9.13]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.12...v0.9.13
[v0.9.14]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.13...v0.9.14
[v0.9.15]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.14...v0.9.15
[v0.9.16]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.15...v0.9.16
[v0.9.17]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.16...v0.9.17
[v0.9.18]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.17...v0.9.18
[v0.9.19]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.18...v0.9.19
[v0.9.20]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.19...v0.9.20
[v0.9.21]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.20...v0.9.21
[v0.9.22]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.21...v0.9.22
[v0.9.23]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.22...v0.9.23
[v0.9.24]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.23...v0.9.24
[v0.9.25]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.9.24...v0.9.25
[v0.8.21]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.20...v0.8.21
[v0.8.20]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.19...v0.8.20
[v0.8.19]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.18...v0.8.19
[v0.8.18]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.17...v0.8.18
[v0.8.17]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.16...v0.8.17
[v0.8.16]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.15...v0.8.16
[v0.8.15]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.14...v0.8.15
[v0.8.14]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.13...v0.8.14
[v0.8.13]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.12...v0.8.13
[v0.8.12]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.11...v0.8.12
[v0.8.11]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.10...v0.8.11
[v0.8.10]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.9...v0.8.10
[v0.8.9]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.8...v0.8.9
[v0.8.8]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.7...v0.8.8
[v0.8.7]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.6...v0.8.7
[v0.8.6]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.5...v0.8.6
[v0.8.5]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.4...v0.8.5
[v0.8.4]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.3...v0.8.4
[v0.8.3]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.2...v0.8.3
[v0.8.2]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.1...v0.8.2
[v0.8.1]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.8.0...v0.8.1
[v0.8.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.7.1...v0.8.0
[v0.7.1]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.7.0...v0.7.1
[v0.7.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.6.0...v0.7.0
[v0.6.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.5.0...v0.6.0
[v0.5.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.4.3...v0.5.0
[v0.4.3]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.4.2...v0.4.3
[v0.4.2]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.4.1...v0.4.2
[v0.4.1]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.4.0...v0.4.1
[v0.4.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.3.2...v0.4.0
[v0.3.2]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.3.1...v0.3.2
[v0.3.1]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.3.0...v0.3.1
[v0.3.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.2.0...v0.3.0
[v0.2.0]: https://github.com/kubestellar/kubestellar-mcp/compare/v0.1.0...v0.2.0
[v0.1.0]: https://github.com/kubestellar/kubestellar-mcp/releases/tag/v0.1.0
