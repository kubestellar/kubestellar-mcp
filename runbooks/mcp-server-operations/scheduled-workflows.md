<!-- Part of the MCP Server Operations runbook (README.md is the index). -->

## Detecting a Failed Scheduled Workflow (Security Scans, Stale Triage, Release, Build/Test)

**Symptom:** No symptom is surfaced automatically — this is the problem. `codeql.yml`
(weekly, Monday 04:00 UTC), `scorecard.yml` (weekly, Monday 06:00 UTC),
`stale.yml` (daily, midnight UTC), `release.yml` (nightly 05:00 UTC and
weekly Sunday 05:00 UTC), `build-test.yml` (daily, 06:00 UTC), and
`fuzz.yml` (weekly, Sunday 07:00 UTC) all run unattended on a cron schedule
in addition to their other triggers. A seventh scheduled workflow,
`actionlint.yml` (weekly, Monday 12:00 UTC), is **not auto-alerted**: it has
no `notify` job and is not in `alert-canary.yml`'s watched set, so a failed
or stopped weekly run is visible only as a red X in the Actions tab (see
safeguard 10 below; kubestellar-mcp#1425). An eighth, `alert-canary.yml`
itself (daily, 08:00 UTC), is likewise **not auto-alerted**: it is the
watcher, and watching the watcher is explicitly out of scope (#1432, "Not
in scope"); its manual backstop is safeguard 2's run check plus the
spot-check in item 8. A ninth, `startup-failure-patrol.yml` (daily, 08:13
UTC), is **not auto-alerted** in the notify-job sense (it has no `notify`
job), but it is self-signaling: it is itself a detector (the
`pull_request_target` `startup_failure` burst patrol, incident-class
section below), it files or comments on its own tracking issue when it
finds a burst, and it exits non-zero on a dead query so a broken patrol
run shows red in the Actions tab rather than reporting a false
all-clear. For the six auto-alerted
workflows,
`release.yml`'s `notify` job (as of
[#865](https://github.com/kubestellar/kubestellar-mcp/issues/865)) and
`build-test.yml`'s `notify` job (as of
[#1216](https://github.com/kubestellar/kubestellar-mcp/pull/1216), closing
[#1214](https://github.com/kubestellar/kubestellar-mcp/issues/1214)) now
have an `if: failure()`-equivalent step that opens an alert-labeled issue
on a failed *scheduled* run; `codeql.yml`, `scorecard.yml`, and `stale.yml`
now have `notify` jobs too
([#1262](https://github.com/kubestellar/kubestellar-mcp/issues/1262), superseding
#730/#753, which were closed by a doc-only PR); `fuzz.yml` now has a `notify` job that opens
a `fuzz-alert` issue
([#1241](https://github.com/kubestellar/kubestellar-mcp/issues/1241)), so a failed scheduled run of any of the six
opens an issue automatically. `build-test.yml`'s daily run was
a particularly important case before #1216: per `docs/slo.md` "Alerting
Guidance", it is the only automated check that re-validates SLO 2
(Cluster Discovery Latency) and SLO 4 (Tool-Call Accuracy) against
environmental drift during windows with no commits — a silent failure
there would mean that drift-detection signal goes dark with no one aware
of it. `fuzz.yml`'s weekly run is similarly the only automated check
continuously exercising every `FuzzXxx` target the fuzz matrix pins
(`FuzzValidateRepoURL`, `FuzzValidateBranchName`,
`FuzzValidateHelmIdentifier`, `FuzzValidateHelmSetKey`,
`FuzzValidateHelmSetValue`, `FuzzValidateHelmVersion`,
`FuzzValidateHelmTimeout`, `FuzzValidateNamespace`,
`FuzzSanitizeControlChars`, and `FuzzIsBlockedIP`; the authoritative list
is the matrix in `.github/workflows/fuzz.yml`, kept in sync with the Go
source by `scripts/check-fuzz-matrix-completeness.sh --strict` in
`build-test.yml`) against newly generated inputs — a silent
failure there means that input-validation/sanitization regression net is
down with no one aware, for an unbounded number of weeks.

### Manual safeguards (scheduled runs of `codeql.yml`, `scorecard.yml`, `stale.yml`, and `fuzz.yml` are now auto-alerted; use these for `workflow_dispatch` runs and as a backstop)

1. **Enable per-repo/per-user "Failed workflows only" notifications:** GitHub
   Settings → Notifications → Actions → "Only notify for failed workflows".
   This surfaces a failed scheduled run in your notification feed without
   needing to poll the Actions tab.
2. **Periodically check scheduled-run status directly:**
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow codeql.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow scorecard.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow stale.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow release.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow fuzz.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow build-test.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow actionlint.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow alert-canary.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow startup-failure-patrol.yml --limit 5
   ```
   A `failure` conclusion on the most recent scheduled (non-push, non-PR,
   non-`workflow_dispatch`) run means the scan/triage did not complete;
   investigate before assuming everything is up to date. `actionlint.yml`
   has no notify job and no canary watch (see safeguard 10), so this manual
   check is the only failure signal it has.
3. **If CodeQL's weekly run has failed silently:** treat `main` as unscanned
   for the affected window. Re-run manually via `workflow_dispatch` once the
   underlying failure (e.g. a toolchain or query-pack change) is fixed, rather
   than waiting for the next Monday's cron.
4. **If Scorecard's weekly run has failed silently:** the public
   supply-chain score badge may be stale rather than reflecting current
   `main`. Do not treat an unexpectedly high/unchanged score as confirmation
   of a clean posture without checking the run actually succeeded.
5. **If `stale.yml`'s daily run has failed silently:** issue/PR staleness
   labeling and auto-closing (delegated to `kubestellar/infra`'s
   `reusable-stale.yml`) has stopped accumulating repo-wide. This runs daily,
   so a silent failure compounds faster than the weekly scans above — check
   run status more frequently, and re-run manually via `workflow_dispatch`
   once the underlying failure is fixed rather than waiting for the next
   midnight cron.
6. **`release.yml`'s scheduled runs are now auto-alerted** (see
   [`runbooks/release-rollback.md`](../release-rollback.md) §0), but manual
   `workflow_dispatch` runs are not, so still check those directly:
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow release.yml --limit 5
   ```
   `ghcr-publish.yml` and the Homebrew tap publish step are downstream of a
   successful `release.yml` run, so a `release.yml` failure silently means
   those never fire either. Follow
   [`runbooks/release-rollback.md`](../release-rollback.md) if a *bad* (not
   failed) release shipped instead.
7. **`build-test.yml`'s daily scheduled run is now auto-alerted** (since
   [#1216](https://github.com/kubestellar/kubestellar-mcp/pull/1216)): its
   `notify` job opens a `build-test-alert`-labeled issue when
   `github.event_name == 'schedule'` and any of `build`,
   `validate-server-json`, `lint`, or `duplication-check` fail, mirroring `release.yml`'s
   pattern. Manual `workflow_dispatch` runs still need a direct check:
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow build-test.yml --limit 5
   ```
   A `failure` conclusion means `go build -v ./...` and/or the integration
   test suite failed outside any code change — e.g. a Go toolchain update, a
   transitive dependency regression, or a flaky `envtest` binary. Per
   `docs/slo.md` "Alerting Guidance", this run is the only mechanism
   re-validating SLO 2 (Cluster Discovery Latency) and SLO 4 (Tool-Call
   Accuracy) against environmental drift during windows with no commits.
8. **The `notify` jobs in `build-test.yml`, `release.yml`, `fuzz.yml`, `codeql.yml`,
   `scorecard.yml`, and `stale.yml` would otherwise be unmonitored**: if a
   `notify` job's own `github-script` step errors — a token-permission
   change, an Actions API change, a typo introduced in a future edit — it can
   fail silently and the scheduled-run-failure alert for that workflow stops
   firing with no one aware, the same "no symptom surfaced" problem `notify`
   exists to prevent. `kubestellar/homebrew-tap` closed the equivalent gap for
   its own alerting via an `alert-canary.yml` workflow
   ([homebrew-tap#709](https://github.com/kubestellar/homebrew-tap/pull/709));
   this repo now has `.github/workflows/alert-canary.yml` (added in #1245 for
   `build-test.yml`/`release.yml`/`fuzz.yml`, extended in #1264 to also cover
   `codeql.yml`/`scorecard.yml`/`stale.yml`), which runs daily, checks the
   `notify` job of the latest scheduled run of all six workflows, and files
   an `alert-canary` issue if one failed. To spot-check manually:
   ```bash
   gh run view --repo kubestellar/kubestellar-mcp --job <job-id>  # notify job from the latest scheduled run
   ```
   A `failure` conclusion on `notify` itself (not just on `build`/`lint`/etc.)
   means the alert step broke, not just the thing it was watching.
   The canary as merged checks only the *conclusion* of the newest
   scheduled run's `notify` job, whichever run that happens to be
   (kubestellar-mcp#1432). Two gaps follow from that, both tracked in #1432
   with the exact replacement text for `alert-canary.yml`:
   - **Staleness.** If a watched workflow stops triggering entirely —
     disabled via the Actions UI, its `schedule:` trigger dropped in a
     refactor, or GitHub's 60-day inactivity auto-disable of scheduled
     workflows — its newest run stays the last one before the stop, that
     run's `notify` conclusion stays `success` forever, and the canary
     keeps exiting green while the safety net is dark. The canary's own
     log makes this easy to miss: on 2026-12-05 it printed
     `fuzz.yml ... notify job conclusion: success` for a run created
     2026-11-29 (legitimately, the weekly cron had not come due yet), and
     nothing in the output distinguishes "expected weekly cadence" from
     "stopped two weeks ago". #1432's replacement adds a per-workflow
     staleness leg: the newest scheduled run's age is compared against
     that workflow's cron period plus a 36h grace window, and an overdue
     workflow files a distinct `Alert canary: scheduled run overdue for
     ...` issue.
   - **A run with no `notify` job.** The job-matching expression selects
     `.jobs[] | select(.name == "notify")`, which returns nothing when the
     job is renamed or dropped; the conclusion variable is then empty and
     the failure gate (which tests only for `failure`) treats that as
     healthy. #1432's replacement treats an empty conclusion as a
     `no-notify-job` failure.
   Until that replacement lands, the manual backstop for both gaps is the
   `gh run list --workflow <wf> --event schedule --limit 5` check in
   safeguard 2 above: look at the *created* timestamps, not only the
   conclusions, and confirm each workflow's newest scheduled run is no
   older than its cron period plus a day or two.
9. **If `fuzz.yml`'s weekly run has failed** (auto-alerted via a `fuzz-alert`
   issue, [#1241](https://github.com/kubestellar/kubestellar-mcp/issues/1241)): every target in the
   fuzz matrix (`.github/workflows/fuzz.yml`; see the list in the section
   intro above) has stopped being exercised against
   new inputs for at least a week. A `failure` conclusion can mean either a
   genuine crasher was found (check the uploaded `fuzz-crashers-*` artifact
   on the failed run) or an environmental issue (Go toolchain update,
   runner regression). Re-run manually via `workflow_dispatch` (with an
   explicit `fuzztime` input) once triaged, rather than waiting for the
   next Sunday's cron.
10. **`actionlint.yml`'s weekly scheduled run is not auto-alerted** (see the
   section intro above; kubestellar-mcp#1425): it has no `notify` job and is
   not in `alert-canary.yml`'s watched set, so its scheduled leg has no
   automated failure signal at all - the `gh run list` check in safeguard 2
   is the only one. That leg is the only automated lint of the workflow
   files themselves against *environmental* drift (a new actionlint release
   tightening a rule, an Actions platform change) rather than against a
   diff: the `push`/`pull_request` legs cover diffs, so a silent weekly
   failure means `main`'s workflows go unlinted for an unbounded number of
   weeks. #1425 carries the exact `notify`-job and canary-watch-list
   replacement text for a workflows-capable lane or a human to apply; until
   it lands, re-run manually via `workflow_dispatch` once triaged, rather
   than waiting for the next Monday 12:00 UTC cron.
11. **The ShellCheck version pin in `shellcheck.yml` can go stale without
   any gate noticing** (kubestellar-mcp#1453): the advisory `Shellcheck`
   job runs a *pinned* ShellCheck (currently `v0.12.0`, the release the
   scripts have been clean under since the #1381/#1431 SC2337 rewrites),
   while `make
   shell-lint` in the required `build` job of `build-test.yml` runs the
   *runner image's* distro ShellCheck. The two gates therefore disagree by
   construction, and both of the disagreement's failure modes are silent:
   a stale pin means the advisory gate is blind to every check new in
   newer releases (the blindness that let three merged PRs reintroduce 11
   pipe-into-grep sites while the pin sat at v0.11.0, #1430), and a runner
   image that moves past the pinned version turns the *required* check red
   on unchanged files - the #1382 incident replayed against a
   merge-gating check. The pin's own comment records the bump contract
   (rewrite the scripts and bump the pin together); the bump to `v0.12.0`
   landed with its comment rewrite in #1454, closing #1453.
   Manual backstop: after any scripts-touching change merges, check that
   the advisory job's log shows the pinned version (`version: vX.Y.Z`) and
   run the pinned release locally over `scripts/*.sh` and
   `scripts/__tests__/*.sh`:
   ```bash
   gh run list --repo kubestellar/kubestellar-mcp --workflow shellcheck.yml --limit 3
   gh run view <run-id> --repo kubestellar/kubestellar-mcp --log | grep -E "version: v"
   ```
   `scripts/__tests__/shellcheck-pin-doc-drift.test.sh` fails CI if the
   pin is unpinned to `stable`, if the comment above it loses the bump
   contract, if `make shell-lint` stops watching the same script trees
   the advisory gate watches, or if this paragraph's stated pin and the
   workflow's actual pin drift apart - the last check is
   version-agnostic, so any pin change (the #1454 bump included) must
   carry its runbook edit in the same PR.

