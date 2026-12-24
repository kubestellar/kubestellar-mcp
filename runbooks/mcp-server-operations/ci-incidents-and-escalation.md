# MCP Server Operations — CI Incidents and Escalation
> Part of the [MCP Server Operations Runbook](README.md). See its [Table of Contents](README.md#table-of-contents) for the full section map.

## Detecting a Failed Scheduled Workflow (Security Scans, Stale Triage, Release, Build/Test)

**Symptom:** No symptom is surfaced automatically — this is the problem. `codeql.yml`
(weekly, Monday 04:00 UTC), `scorecard.yml` (weekly, Monday 06:00 UTC),
`stale.yml` (daily, midnight UTC), `release.yml` (nightly 05:00 UTC and
weekly Sunday 05:00 UTC), `build-test.yml` (daily, 06:00 UTC), and
`fuzz.yml` (weekly, Sunday 07:00 UTC) all run unattended on a cron schedule
in addition to their other triggers. A seventh scheduled workflow,
`actionlint.yml` (weekly, Monday 12:00 UTC), is now auto-alerted too
(kubestellar-mcp#1484's workflow half landed): it has a `notify` job that
files an `actionlint-alert` issue on a failed scheduled run and sits in
`alert-canary.yml`'s watched set (see safeguard 10 below). An eighth, `alert-canary.yml`
itself (daily, 08:00 UTC), is likewise **not auto-alerted**: it is the
watcher, and watching the watcher is explicitly out of scope (#1432, closed,
"Not in scope"; kept as the decision record); its manual backstop is
safeguard 2's run check plus the
spot-check in item 8. A ninth, `startup-failure-patrol.yml` (daily, 08:13
UTC), is **not auto-alerted** in the notify-job sense (it has no `notify`
job), but it is self-signaling: it is itself a detector (the
`pull_request_target` `startup_failure` burst patrol, incident-class
section below), it files or comments on its own tracking issue when it
finds a burst, and it exits non-zero on a dead query so a broken patrol
run shows red in the Actions tab rather than reporting a false
all-clear. That self-signaling covers a patrol run that *fails*; it does
not cover a patrol that *never runs again* (GitHub's 60-day
scheduled-workflow inactivity auto-disable, a `schedule:` block dropped
or renamed in a refactor, a manual disable in the Actions UI) - zero
runs produce zero `workflow_run` events, zero gate evaluations and zero
signal, and the last run's green `PATROL_SUMMARY` line sits in the
Actions log forever. The patrol therefore also has a liveness leg in
`alert-canary.yml` (#1536): a `Check startup-failure patrol ran in last
24h` step counts the patrol's own runs over a server-side 24h window
through the regression-tested `patrol-liveness-count` mode of
`scripts/startup_failure_patrol.sh` (the API's server-computed
`total_count`, so the count cannot be capped by a page), and zero runs
files a `Workflow failure: pull_request_target startup_failure burst`
issue (deduping onto the patrol's own tracker line, labeled
`workflow-failure,kind/bug,lifecycle/frozen` so stale.yml cannot
auto-close it) and reds the canary run. A dead query also reds the
canary: the mode exits 1 on a failed or unparsable query, so neither
failure mode can read as a clean window. A tenth, `dependency-audit.yml`
(daily, 06:40 UTC), is likewise **not auto-alerted** in the notify-job
sense (it has no `notify` job), but it is self-signaling the same way
the patrol is: it is itself a detector (the daily govulncheck pass
accepted as option A on #1559, closing the class where every reachable
Go vulnerability since 2026 was found only by the sec-check rotation),
it files or comments on its own `dependency-audit`-labeled issue when it
finds vulnerabilities, and it reds the run on a failed or timed-out scan
(exit codes other than 0 clean and 3 findings), so a dead scanner can
never read as a clean window. Its findings branch exits 0 after filing,
so the job stays green while a recorded finding exists - the same
report-don't-redden contract the patrol carries. But that
self-signaling covers an audit run that *fails*; it does not cover an
audit that *never runs again* (GitHub's 60-day scheduled-workflow
inactivity auto-disable, a dropped or renamed `schedule:` block, a
manual disable in the Actions UI) - the exact hole #1536 closed for
the patrol with a liveness leg, so the audit carries the same leg:
`alert-canary.yml`'s `Check dependency-audit ran in last 24h` step
counts the audit's own runs over a server-side 24h window through the
same regression-tested `patrol-liveness-count` mode, bound to the
audit's workflow file via the `LIVENESS_WORKFLOW` env override (the
#1575 script half, PR #1576), and zero runs files a frozen
`Workflow failure: dependency-audit stopped running` issue (deduping
via the `select-tracker` mode, labeled
`workflow-failure,kind/bug,lifecycle/frozen` so stale.yml cannot
auto-close it) and reds the canary run, while a dead query also reds
it (the mode exits 1 on a failed or unparsable query) - so neither
failure mode can read as a clean window. A dead audit - a security
gate that silently stops running - therefore returns the repository
to the pre-gate state only between the audit's death and the next
canary run, at most 24h, and the canary's `CANARY_SUMMARY` record
carries the window as its `audit_liveness` leg (the #1572 record
shape). The by-hand backstop between canary runs stays
`LIVENESS_WORKFLOW=dependency-audit.yml
scripts/startup_failure_patrol.sh patrol-liveness-count` (it prints
`run_count=<N>` over a 24h window and exits 1 on a dead query). An
eleventh, `incident-label-ensure.yml` (daily, 03:23 UTC), is likewise
**not auto-alerted** in the notify-job sense (it has no `notify`
job), but it is self-signaling and self-healing in the same one-step
shape: the job creates the `kind/incident` label when missing (the
incident template's #1581 half; agent tokens are denied the labels
API, the repository `GITHUB_TOKEN` is not) and exits 1 if the label
is still absent after the attempt, so a dead run shows red in the
Actions tab while a healthy one is a one-line no-op - a run that
*fails* is its own alert, and a run that *enters the queue and never
starts* is covered by the stuck-queued detector in
`alert-canary.yml` (safeguard 12). A run that never happens at all -
the workflow disabled (GitHub's 60-day scheduled-workflow inactivity
auto-disable, a dropped or renamed `schedule:` block, a manual
disable in the Actions UI) - is covered by the canary's liveness leg
(the #1536 patrol / #1575 audit never-runs class, label-ensure
instance, #1624's wiring): `alert-canary.yml`'s `Check
incident-label-ensure ran in last 24h` step counts the label-ensure
workflow's own runs over a server-side 24h window through the same
regression-tested `patrol-liveness-count` mode, bound to the
workflow's file via the `LIVENESS_WORKFLOW` env override (the #1575
script half, PR #1576), and zero runs files a frozen `Workflow
failure: incident-label-ensure stopped running` issue (deduping via
the `select-tracker` mode, labeled `workflow-failure,kind/bug,
lifecycle/frozen` so stale.yml cannot auto-close it) and reds the
canary run, while a dead query also reds it (the mode exits 1 on a
failed or unparsable query) - so neither failure mode can read as a
clean window, and the phantom-label defect #886 (the silent
front-matter label drop this workflow exists to close) re-opens for
at most the 24h between the workflow's death and the next canary
run. The canary's `CANARY_SUMMARY` record carries the window as its
`label_liveness` leg (the #1572 record shape). The by-hand backstop
between canary runs is `LIVENESS_WORKFLOW=incident-label-ensure.yml
scripts/startup_failure_patrol.sh patrol-liveness-count` (the mode's
`LIVENESS_WORKFLOW` override, the #1575 script half; it prints
`run_count=<N>` over a 24h window and exits 1 on a dead query). A
twelfth, `changelog-unreleased-fold.yml` (daily, 04:12 UTC), is
likewise **not auto-alerted** in the notify-job sense (it has no
`notify` job) - and its slot is deliberate: the fold runs before
the 05:00 UTC release cluster so its PR can reach main ahead of the
tag attempt (the ordering the fold-cron-window-drift suite pins).
It is the daily [Unreleased] fold (#1676's workflow
half, the standing mechanism for the #1632/#1647/#1665/#1675
re-arming treadmill), and it publishes its fold through a PR rather
than pushing main (the console #25882 GH006 lesson), so a run that
*fails* reds its own PR's CI. A run that never happens at all - the
workflow disabled (GitHub's 60-day scheduled-workflow inactivity
auto-disable, a dropped or renamed `schedule:` block, a manual
disable in the Actions UI) - is covered by the canary's liveness leg
(the #1536 patrol / #1575 audit / #1624 label-ensure never-runs
class, the fold's wiring per issue #1689):
`alert-canary.yml`'s `Check changelog-unreleased-fold ran in last
24h` step counts the fold workflow's own runs over a server-side
24h window through the same regression-tested
`patrol-liveness-count` mode, bound to the workflow's file through
the `LIVENESS_WORKFLOW` env override, and zero runs files a frozen
`Workflow failure: changelog-unreleased-fold stopped running` issue
(deduping via the `select-tracker` mode, labeled
`workflow-failure,kind/bug,lifecycle/frozen` so stale.yml cannot
auto-close it) and reds the canary run, while a dead query also
reds it (the mode exits 1 on a failed or unparsable query) - so
neither failure mode can read as a clean window, and the treadmill
the fold exists to drain re-opens for at most the 24h between the
fold's death and the next canary run. The zero-count alarm carries
a cron-migration gap guard (issue #1769, landed after the canary's
first false alarm of the class, bounded in time by issue #1791): a
cron move that lands after the day's old slot has passed and
before the new slot arrives (the Dec 21 2026 firing - `408f8ec`
moved the fold from 06:43 to 04:12 UTC and landed at 04:14Z, two
minutes after the new slot and ~90 minutes before the old one)
leaves the 24h window with zero runs while the workflow is
healthy, so the step compares the newest scheduled run's
`createdAt` against the fold workflow file's last change on main
and treats a newest run that predates the change by LESS than the
gap bound (`LIVENESS_GAP_MAX_HOURS`, default 48h - the migration
window is one day wide by construction, so 48h covers the whole
class with the next slot's jitter) as informational - the same
shape the staleness leg uses for a notify job that predates its
landing - until the next scheduled slot carries a run; a newest
run that predates the change by the bound or more, that postdates
it, or the absence of any scheduled run (so the schedule had a
window to fire after the change and did not) alarms. The bound is
the #1791 fix: without it the ordering alone read `verdict=gap`
FOREVER on a workflow whose schedule died at its last file edit
(a dropped `schedule:` block in that same edit, a manual disable,
the 60-day inactivity auto-disable) - no new run can ever postdate
the change, so nothing re-armed the alarm, and any later
unrelated edit to the workflow file reset the false gap for
another unbounded window - disarming the only never-runs detector
the workflow had. The canary's `CANARY_SUMMARY`
record carries the window as its `fold_liveness` leg (the #1572
record shape). The by-hand backstop between canary runs is
`LIVENESS_WORKFLOW=changelog-unreleased-fold.yml
scripts/startup_failure_patrol.sh patrol-liveness-count`, and the
guard itself has a shared, regression-tested form since issue
#1771 factored the ordering comparison out of the fold step's
inline copy: `scripts/startup_failure_patrol.sh
liveness-migration-gap` performs the same two queries (the
workflow's newest scheduled run, the workflow file's last change
on main) and prints one `verdict=<gap|stop>` line - `gap` only
within the bound - exit 1 on a dead query. Since issue #1776's
workflow half landed, **every
zero-count liveness step calls the mode**: the patrol's own, the
dependency-audit's, the incident-label-ensure's and the fold's
(the fold's step read the verdict from its own inline copy before
#1776 migrated it, and the
`liveness-migration-gap-wiring-drift.test.sh` suite pins all four
steps' guard state). A cron move on any of the four workflows now
reads as the migration gap - informational until the next
scheduled slot carries a run, and past the 48h bound the
never-runs alarm resumes - instead of false-alarming the canary
exactly once, the #1769 shape.
Every scheduled workflow therefore carries a never-runs watch as of
kubestellar-mcp#1636's gate, in one of two forms (or one documented
exemption): the seven auto-alerted workflows
(`actionlint.yml`, `build-test.yml`, `codeql.yml`, `fuzz.yml`,
`release.yml`, `scorecard.yml`, `stale.yml`) are covered by the
canary's staleness leg (safeguard 8 below, the landed #1432
replacement): the notify-health step compares each watched
workflow's newest scheduled run's age against its cron period plus a
36h grace window - for the weekly rows the same 7d+36h=204h
arithmetic a dedicated liveness leg would use - and an overdue
workflow files a distinct `Alert canary: scheduled run overdue for
...` issue, which catches all three never-runs modes (GitHub's
60-day scheduled-workflow inactivity auto-disable, a dropped or
renamed `schedule:` block, a manual disable in the Actions UI),
because a workflow that stops triggering keeps its last run listed
and aging. The four detector workflows - `startup-failure-patrol.yml`,
`dependency-audit.yml`, `incident-label-ensure.yml` and
`changelog-unreleased-fold.yml` - carry no
`notify` job, so they cannot join the staleness set's notify-health
loop; they are covered by their dedicated liveness legs (the
#1536/#1575/#1624 steps above and the fold's #1689 wiring,
each binding `LIVENESS_WORKFLOW` to its workflow file and counting
runs over a server-side window through the
regression-tested `patrol-liveness-count` mode). The one exemption is
`alert-canary.yml` itself: watching the watcher is explicitly out of
scope (closed #1432's ruling, recorded above), so it carries no liveness leg
and no staleness-set entry, and its backstop is safeguard 2's run
check plus the spot-check in item 8. The
`scheduled-workflow-liveness-doc-drift.test.sh` suite in
`scripts/__tests__/` (landed with #1636's
gate, auto-discovered by `run_shell_tests.sh`) pins this map in both
directions: every workflow file with a `schedule:` block must carry
one of the two coverage forms (or be the documented exemption), every
liveness leg and staleness-set entry must name a workflow that exists
and triggers on schedule, and this paragraph's enumeration must match
the repository's scheduled set - so the next scheduled workflow
cannot land with no never-runs watch, and a dropped or renamed one
cannot leave a stale leg or staleness entry behind. For
the seven auto-alerted workflows,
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
   gh run list --repo kubestellar/kubestellar-mcp --workflow dependency-audit.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow incident-label-ensure.yml --limit 5
   gh run list --repo kubestellar/kubestellar-mcp --workflow changelog-unreleased-fold.yml --limit 5
   ```
   A `failure` conclusion on the most recent scheduled (non-push, non-PR,
   non-`workflow_dispatch`) run means the scan/triage did not complete;
   investigate before assuming everything is up to date. Every workflow
   in that block is auto-alerted except `alert-canary.yml` itself (the
   watcher; #1432, closed, "Not in scope") and `startup-failure-patrol.yml`
   (self-signaling, with the canary's liveness leg watching its runs);
   the block remains the manual way to read a run's conclusion
   directly, including the `workflow_dispatch` runs the notify jobs do
   not cover.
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
   `scorecard.yml`, `stale.yml`, and `actionlint.yml` would otherwise be
   unmonitored**: if a
   `notify` job's own `github-script` step errors — a token-permission
   change, an Actions API change, a typo introduced in a future edit — it can
   fail silently and the scheduled-run-failure alert for that workflow stops
   firing with no one aware, the same "no symptom surfaced" problem `notify`
   exists to prevent. `kubestellar/homebrew-tap` closed the equivalent gap for
   its own alerting via an `alert-canary.yml` workflow
   ([homebrew-tap#709](https://github.com/kubestellar/homebrew-tap/pull/709));
   this repo now has `.github/workflows/alert-canary.yml` (added in #1245 for
   `build-test.yml`/`release.yml`/`fuzz.yml`, extended in #1264 to also cover
   `codeql.yml`/`scorecard.yml`/`stale.yml`, and in #1484 to also cover
   `actionlint.yml`), which runs daily, checks the
   `notify` job of the latest scheduled run of all seven workflows, and files
   an `alert-canary` issue if one failed. To spot-check manually:
   ```bash
   gh run view --repo kubestellar/kubestellar-mcp --job <job-id>  # notify job from the latest scheduled run
   ```
   A `failure` conclusion on `notify` itself (not just on `build`/`lint`/etc.)
   means the alert step broke, not just the thing it was watching.
   The canary as merged now checks both the *conclusion* and the *age*
   of the newest scheduled run's `notify` job (the landed #1432
   replacement): both gaps it used to have were fixed by that change:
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
     "stopped two weeks ago". #1432's replacement landed that per-workflow
     staleness leg: the newest scheduled run's age is compared against
     that workflow's cron period plus a 36h grace window, and an overdue
     workflow files a distinct `Alert canary: scheduled run overdue for
     ...` issue. Each watched workflow's run now prints its `created`
     timestamp in the canary's log, so the cadence is visible without
     opening the run.
   - **A run with no `notify` job.** The job-matching expression selects
     `.jobs[] | select(.name == "notify")`, which returns nothing when the
     job is renamed or dropped; the conclusion variable is then empty.
     the landed #1432 replacement treats an empty conclusion as a `no-notify-job`
     failure, so the canary now files on it instead of exiting green.
     **Triage the mid-week-landing window before acting on a
     `no-notify-job` firing** (#1501): the canary compares the newest
     *scheduled* run's job list against the workflow definition on `main`
     *as of the canary run*, so a `notify` job that lands between a
     workflow's cron slots reads as missing until that workflow's next
     scheduled slot fires (a `workflow_dispatch` or push run does not
     refresh the canary's sample, which only reads `--event schedule`
     runs). This fired live on 2026-12-08 (#1500): the `notify` job
     landed on `main` at 2026-12-07T21:38Z (`962ca762`, #1484's workflow
     half) nine hours after that week's scheduled `actionlint.yml` run
     had started, and the weekly cron meant the canary kept reading the
     pre-landing run - and commenting on #1500 daily - for the six days
     until the 2026-12-14 slot. Verify which world a firing is in before
     changing any workflow file:
     ```bash
     gh api "repos/kubestellar/kubestellar-mcp/actions/runs/<run-id>" --jq '.head_sha'
     gh api "repos/kubestellar/kubestellar-mcp/contents/.github/workflows/<wf>.yml?ref=main" \
       --jq '.content' | base64 -d | grep -c '^  notify:'
     ```
     A non-zero count means the job exists on `main` and the run simply
     predates its landing: leave the auto-filed issue open (the canary
     dedups by open title, so closing it early turns daily comments into
     daily new issues) and close it once the workflow's next scheduled
     run carries a `notify` job conclusion. A zero count means the job
     is genuinely dropped or renamed: that is the real alert, follow it.
     The durable fix - gating the arm on that same main-side check -
     landed with #1501's workflow half: when the newest scheduled run
     has no `notify` job but the workflow file on current `main` still
     defines one, the canary prints an informational note instead of
     filing, so the next mid-week landing no longer opens a six-day
     false-alarm window. The manual `gh api contents` verify above is
     still the triage path for a firing from a run that predates the
     gate itself.
   The manual backstop for both checks remains the
   `gh run list --workflow <wf> --event schedule --limit 5` check in
   safeguard 2 above: the canary files an issue when a watched workflow
   is overdue, but only a human reading the *created* timestamps can say
   whether an overdue window is a disabled workflow or a rescheduled
   cron. `scripts/__tests__/alert-canary-staleness-doc-drift.test.sh`
   case 3 pins the staleness leg's presence in `alert-canary.yml`, so
   this paragraph cannot claim coverage the canary has lost.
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
10. **`actionlint.yml`'s weekly scheduled run is auto-alerted** (since
   kubestellar-mcp#1484's workflow half landed; see the section intro
   above): its `notify` job files an `actionlint-alert` issue on a failed
   scheduled run, and `alert-canary.yml` watches its `notify` job like the
   other six, so a failed or stopped weekly run surfaces automatically.
   That leg is the only automated lint of the workflow
   files themselves against *environmental* drift (a new actionlint release
   tightening a rule, an Actions platform change) rather than against a
   diff: the `push`/`pull_request` legs cover diffs, so a silent weekly
   failure means `main`'s workflows go unlinted for an unbounded number of
   weeks. If its alert fires, re-run manually via
   `workflow_dispatch` once triaged, rather than waiting for the next
   Monday 12:00 UTC cron.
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
12. **A run that enters `queued` and never starts is invisible to every
   detector above** (kubestellar-mcp#1551): the canary reads the newest
   scheduled run's `notify` job conclusion, the patrol reads runs that
   *concluded* `startup_failure`, and every `notify` job fires on a
   failure conclusion - a run with no conclusion, no jobs and no events
   matches none of them. This happened: Label Helper run
   [47900771092](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47900771092)
   (event `issue_comment`, created 2026-12-07T19:29:27Z) sat `queued`
   with zero jobs for days, the only non-completed run in the
   repository's history; the automation self-healed on the next comment
   (the run serving it never started at all). The class matters most for
   a PR-gating workflow: a check stuck `queued` shows no failure to
   alert on while silently blocking the merge. The canary wires the
   detector mode (a `Check for stuck queued runs` step in
   `alert-canary.yml` between the patrol-liveness leg and the
   notify-job health step, invoking the mode on the daily canary run
   and deduping its alarm onto the
   `Workflow failure: run stuck in queued and never started` tracker
   through the `select-tracker` mode); the by-hand count below is the
   manual backstop between canary runs:
   ```bash
   REPOSITORY=kubestellar/kubestellar-mcp scripts/startup_failure_patrol.sh stuck-queued-count
   ```
   (the `stuck-queued-count` mode of the patrol script: counts runs
   still `queued` older than `STUCK_THRESHOLD_HOURS`, default 6, via
   the Actions API's server-computed `total_count`; a non-zero count is
   the alarm). The canary's stuck step now also carries the self-heal
   half (#1578, the owner-approved direction): before filing, it runs
   the `stuck-queued-cancel` mode of the patrol script, which cancels
   every run in the SAME server-side window that ALSO passes the
   class signature's zero-jobs check (#1598, the console #25788/
   #25790 port): each candidate is queried at
   `GET /actions/runs/<run-id>/jobs` before its cancel POST, and a run
   with any job is skipped with a `skipped=<id> jobs=<n>` line - a run
   still queued WITH jobs is a runner-capacity problem (a GitHub-side
   incident queueing hosted-runner jobs for hours), not the
   run-that-never-starts class, and cancelling it would destroy
   legitimate work in flight. A dead or unparsable jobs query is a
   failure that reds the sweep, never a skip. The cancel itself goes
   through the repository's
   own `GITHUB_TOKEN` (the canary job holds `actions: write`, a scope
   agent tokens are denied - the automation that detects the zombie is
   the one identity that can also clear it). The sweep is idempotent
   on a gone run (a 404 answer counts as done) and bounded per run
   (`STUCK_CANCEL_MAX_PAGES`, default 10 pages), so a partial sweep
   converges on later canary runs; the step re-measures after the
   sweep and only files the tracker when runs remain queued. A **409
   is not "already cancelled"** (#1599, the console #25804 sibling):
   this repository's first record-bearing sweep (2026-12-13 canary
   run
   [49085096806](https://github.com/kubestellar/kubestellar-mcp/actions/runs/49085096806))
   answered 409 on its one zombie minutes after the sweep's own
   first-ever cancel attempt - no other identity could have cancelled
   it first (agent tokens are 403 on the endpoint, and no earlier
   canary run carried the sweep) - and the run still read
   `status=queued, conclusion=null` with unchanged `updated_at`
   afterwards. A 409 on a run the server still lists `queued` is
   **terminal residue**: a zombie whose queued record the platform
   cannot transition, which the cancel endpoint refuses to move. The
   mode counts these on their own `refused=&lt;run-id&gt;` lines and
   `refused_count=&lt;N&gt;` leg (never as `cancelled_count`), and
   refused residue does not exit the mode non-zero - the re-measure
   is the caller's alarm. The manual cancel fallback cannot clear
   refused residue either (the same 409 comes back for a maintainer's
   cancel as for the sweep's), so this cohort clears only by
   GitHub-side expiry or a support request. Anything the sweep could
   not clear for a different reason (a `GITHUB_TOKEN` permission
   change shows as 403s, not 409s) still needs the manual cancel
   from the Actions UI or
   `gh api -X POST repos/kubestellar/kubestellar-mcp/actions/runs/<run-id>/cancel`,
   which only a maintainer can do.
   The post-sweep re-measure is its own mode,
   `stuck-queued-residue-count` (#1599, the console #25807 and docs
   #7947 sibling port): a re-measure that re-runs
   `stuck-queued-count` trusts the list endpoint's `status` field,
   which re-reads the pre-transition state by construction - the
   cancel POST is asynchronous, and #1599's terminal residue keeps
   `status=queued` forever, so the count-mode re-measure can never
   distinguish "still queued" from "refused forever" and the tracker
   it files has no end state the canary can reach (the 2026-12-13
   canary run
   [49085096806](https://github.com/kubestellar/kubestellar-mcp/actions/runs/49085096806)
   filed exactly that body: "cancelled 1 of them and 1 remain
   queued"). The residue mode reads the SAME server-side window but
   classifies each run by the sweep's own convergent semantics: a
   run with zero jobs whose cancel endpoint answers 409 (a refusal
   the server still lists queued) or 404 (gone) is **resolved
   residue** - printed as `resolved=<run-id> already_refused` /
   `resolved=<run-id> gone` and not counted; a run with jobs
   (`jobs_waiting=<run-id> jobs=<n>`, the runner-capacity wait that
   must not be cancelled), a live cancel path, or any query failure
   counts as remaining, so the alarm contract is unchanged for
   anything genuinely actionable. Prints `run_count=<N>` (the
   remaining count) and exits 0 whether N is zero or non-zero;
   exits 1 on a dead list query so a dead re-measure can never read
   as a resolved window. The mode and the sweep share one anchored
   409/404/other classification helper, so neither can read a
   cancel answer the other disagrees with. The by-hand backstop:
   ```bash
   REPOSITORY=kubestellar/kubestellar-mcp scripts/startup_failure_patrol.sh stuck-queued-residue-count
   ```
   The canary's stuck step re-measures with the residue mode
   (issue #1614, the workflow half of #1599's script landing:
   alert-canary.yml's `COUNT_AFTER` line invokes
   `stuck-queued-residue-count`, captured through the anchored
   line read `sed -n 's/^run_count=//p'` - issue #1618: the mode's
   stdout carries one classification line per run before the
   count, so a whole-stdout capture plus the count mode's prefix
   strip left a non-integer in `COUNT_AFTER` and redded the canary
   on the refused cohort the mode exists to stop redding on), so
   the refused cohort no longer reds the canary
   daily by design - the alarm contract is unchanged and correct
   for anything genuinely actionable; the end state the count-mode
   re-measure could never reach is exactly what the residue mode
   exists for.
13. **The alert canary's own run leaves no structured outcome record**
   (the homebrew-tap #978 / console-kb #4183 class, this
   repository's instance): one canary run measures five
   detector windows in sequence, each independently of the earlier
   detectors' verdicts (every detector step carries `if: always()`,
   #1590: a detected window that reds one step never suppresses a
   later step's measurement - before the guard, a detected stuck
   run skipped the notify-job window on every run a zombie stood) -
   the patrol-liveness window (its
   `Check startup-failure patrol ran in last 24h` step, #1536), the
   dependency-audit liveness window (its `Check dependency-audit
   ran in last 24h` step, #1575's wiring), the incident-label-ensure
   liveness window (its `Check incident-label-ensure ran in last
   24h` step, #1624's wiring), the stuck-queued window
   (its `Check for stuck queued runs` step, #1551/#1557's wiring)
   and the seven-workflow notify-job health
   window with its staleness leg (its `Check notify job health on
   recent scheduled runs` step) - but the run leaves only per-step
   echo lines behind, so a green window, a detected dead patrol /
   dead audit / dead label-ensure / stuck run / failing or overdue
   notify job (the
   alarm branches file issues and exit 1) and a dead query are
   distinguishable only
   by reading the whole job log. Both halves landed: the
   regression-tested `canary-summary` mode of
   `scripts/startup_failure_patrol.sh` (discovered by
   `scripts/run_shell_tests.sh` in build-test.yml) emits the
   single-line `CANARY_SUMMARY` record with one leg per detector
   window, the same two-half shape the patrol's own
   `PATROL_SUMMARY` record took, and **`alert-canary.yml` wires it
   through its `Write canary outcome record` step** (an
   `if: always()` final step): each detector step carries an
   `id:` (`patrol-liveness`, `audit-liveness`, `label-liveness`,
   `stuck`, `notify`),
   the liveness, stuck and notify steps all write their verdict
   (and count, where the window has one) to `$GITHUB_OUTPUT`
   before their alarm branches (one-pass capture: capture the
   mode's output once, strip the `run_count=` prefix, echo both
   the count and a derived status to `$GITHUB_OUTPUT`; the
   liveness step writes `live`/`dead` the same way, before its
   dead-patrol branch, so a dead query that exits before any
   output stays distinguishable from a detected dead patrol in the
   final step's derivation; the audit-liveness step needs no
   status output - its zero-run alarm branch is the only failure
   path after a successful query, so the final step binds its
   outcome verbatim; the label-liveness step needs no status
   output either - the same one-failure-path shape, #1624's
   wiring),
   and the final step binds every leg from its step's outcome or
   outputs, each with the `|| 'unknown'` absent-measurement
   default (the `PATROL_LIVENESS` binding derives `query_error`
   from a failed liveness step that wrote no status output, the
   same derivation the patrol workflow's own summary step
   performs). The by-hand record below stays the
   between-canary-runs backstop for a window the scheduled run
   has not covered yet:
   ```bash
   REPOSITORY=kubestellar/kubestellar-mcp \
     PATROL_LIVENESS=success AUDIT_LIVENESS=success \
     LABEL_LIVENESS=success FOLD_LIVENESS=success \
     STUCK_STATUS=clean STUCK_RUN_COUNT=0 STUCK_ACTION=none \
     NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 CANARY_ACTION=none \
     scripts/startup_failure_patrol.sh canary-summary
   ```
   (each leg takes its step's own outcome - `PATROL_LIVENESS` the
   liveness step's derived window verdict (`success` a measured live
   window, `failure` a detected dead patrol, `query_error` a failed
   query - the derivation the workflow's binding performs over the
   step's outcome plus its `status` output, because a dead query and
   a detected dead patrol both red the step and read the same step
   outcome), `AUDIT_LIVENESS` the audit-liveness step's outcome
   verbatim (`success` a measured live window, `failure` a detected
   dead audit - the step's zero-run alarm branch - or a failed
   query), `LABEL_LIVENESS` the label-liveness step's outcome
   verbatim (`success` a measured live window, `failure` a detected
   dead label-ensure - the step's zero-run alarm branch - or a
   failed query, #1624's wiring), `FOLD_LIVENESS` the
   fold-liveness step's outcome verbatim (the same
   no-status-output, one-failure-path shape as `AUDIT_LIVENESS` -
   the mode reads and validates it, vocabulary
   `unknown|success|failure|cancelled|skipped`, default `unknown`;
   wired with the fold workflow's own landing per
   [#1689](https://github.com/kubestellar/kubestellar-mcp/issues/1689):
   the `Check changelog-unreleased-fold ran in last 24h` step and
   its `Write canary outcome record` binding below),
   `STUCK_STATUS`/`STUCK_RUN_COUNT` the
   stuck step's `clean|stuck|query_error` verdict and count,
   `STUCK_ACTION` the stuck step's `none|issue|comment|cancel_clean`
   action (what the arm did about the window it measured;
   cross-checked against `STUCK_STATUS` - a clean window requires
   `none` or `cancel_clean`, a stuck window requires a filing or
   sweeping action, never `none`, and a dead query requires the
   literal `unknown`), an
   `UNVALIDATED_ACTION` binding the same way when an unvalidated
   arm lands,
   `NOTIFY_STATUS`/`NOTIFY_RUN_COUNT` the notify-job step's
   `pass|failed|stale|query_error` verdict and measured total - and
   an unbound leg defaults to the literal `unknown`, never
   `success`/`clean`/`pass`/`0`, so an absent measurement cannot
   read as a measured-clean window). The landed wiring, in
   `alert-canary.yml`: the `Write canary outcome record` step runs
   `if: always()` as the job's final step and binds every leg
   (`PATROL_LIVENESS` from the liveness step's outcome plus its
   `status` output (`live`/`dead`, written before its alarm branch,
   so a dead query that exits before any output maps to
   `query_error`, never to a detected state); `AUDIT_LIVENESS`
   from the audit-liveness step's outcome verbatim (its step has
   no status output to derive from, and its alarm branch is the
   only failure path after a successful query); `LABEL_LIVENESS`
   from the label-liveness step's outcome verbatim (the same
   no-status-output shape, #1624's wiring); `FOLD_LIVENESS` from
   the fold-liveness step's outcome verbatim (the same
   no-status-output shape, wired with the fold workflow's own
   landing per issue #1689);
   `CANARY_ACTION` from
   every filing step's outcome - the patrol-liveness,
   audit-liveness, label-liveness, fold-liveness, stuck and
   notify legs each file or comment on a tracker, so a run whose
   stuck, audit, label or patrol-liveness alarm fired while the
   notify
   window was clean still reads `issue`; extend it the same way
   the patrol
   workflow's `PATROL_ACTION` derivation reads its check/comment/
   issue steps if the alarm branches should distinguish `comment`
   from `issue`).
   **The action legs (the console #25766 / docs #7932 sibling
   class, this repository's instance): the record also names what
   the stuck arm DID, not only what it measured** -
   `STUCK_ACTION` (vocabulary `none|issue|comment|cancel_clean|
   unknown`, default `unknown` - never `none`: `none` is a
   MEASURED clean window that filed nothing) and
   `UNVALIDATED_ACTION` (vocabulary `none|issue|comment|unknown`,
   the same shape without `cancel_clean`, the sweep-only value;
   this repository has no unvalidated arm, so that leg reads its
   `unknown` default on every record until one lands). The mode
   reads and validates both legs fail-fast against the shared
   vocabulary constants and emits them after `notify_run_count`,
   before the run-wide `action`.
   **The event-caller legs (#1712's record half, the stuck legs'
   shape one window over): `EVENT_CALLER_STATUS` (vocabulary
   `unknown|clean|detected|query_error`), `EVENT_CALLER_RUN_COUNT`
   and `EVENT_CALLER_ACTION` (vocabulary
   `none|issue|comment|cancel_clean|unknown`, the shared arm-leg
   vocabulary; no sweep exists for this class, `cancel_clean` is
   reserved) ride the record after `unvalidated_action`, with the
   same absent-measurement `unknown` defaults (never `clean`, never
   `none`), the same fail-fast vocabulary validation, and the same
   status/count and status/action cross-checks the stuck legs
   carry (clean requires 0 and `none`; detected requires a positive
   integer and a filing action; `query_error` requires the literal
   `unknown` pair). The workflow half is wired the same way: the
   canary's `Check for event-caller startup failures` step
   publishes `count`/`status` to `$GITHUB_OUTPUT` before its alarm
   branch and its `event_caller_action` output on every non-error
   exit path, and the `Write canary outcome record` step binds
   `EVENT_CALLER_STATUS`/`EVENT_CALLER_RUN_COUNT`/
   `EVENT_CALLER_ACTION` from those outputs with the
   `|| 'unknown'` defaults; a `query_error` on the leg re-reds the
   summary step after emitting (the same rule every window's dead
   query carries).
   **The workflow half is wired: the canary's `Write canary
   outcome record` step binds the stuck arm's `STUCK_ACTION` from
   the stuck step's own `stuck_action` output**, with the
   `|| 'unknown'` absent-measurement default every leg carries
   (no `UNVALIDATED_ACTION` binding exists because no
   unvalidated arm does; the leg's vocabulary and polarity stay
   recorded above for the arm that lands one). The stuck step
   writes its action output on every non-error exit path, each
   write ahead of the exit it precedes (the
   one-pass-capture-before-the-alarm shape the measurement legs
   use): `stuck_action=none` on the measured-clean exit (before
   `exit 0`), `stuck_action=comment` before the alarm branch's
   comment on the existing tracker, `stuck_action=issue` before
   its new-issue branch - and, on the landed #1578 self-heal sweep
   (PR #1591), `stuck_action=cancel_clean` on the sweep's
   cleared re-read (the green exit), so a run that resolved a
   stuck window records the resolution instead of reading as a
   run that did nothing (the reviewer's info-level note on PR
   #1591: without the leg, a swept-clean run either records a
   false `stuck` window while green, or, if the outputs are
   merely re-emitted clean, an invisible sweep). An unvalidated
   step, if and when one lands in this repository (the sibling
   canaries' merged-without-validation arm), writes
   `unvalidated_action=none` on its clean exit and
   `unvalidated_action=comment`/`unvalidated_action=issue` on
   its alarm branches, the same placement, and the summary step
   gains the `UNVALIDATED_ACTION` binding beside the stuck one.
   The mode's exit contract: a detected window
   stays exit 0 (the alarm belongs to
   the step that filed it), any leg's `query_error` exits 1 after
   emitting (the wiring step runs `if: always()` and is the step
   that can wash a red out), and an out-of-vocabulary or
   cross-check-violating binding exits 1 before any emission. The
   wiring drift suite
   `scripts/__tests__/canary-summary-wiring-doc-drift.test.sh`
   holds this paragraph to the workflow's actual wiring state in
   both directions, the same shape the stuck-queued wiring suite
   holds item 12.
14. **Seven event-triggered reusable-caller workflows sat outside
   every startup-failure detector until the event-caller leg
   landed** (kubestellar-mcp#1712, widened to the seven-member
   class by kubestellar-mcp#1715 after the #1712 review's
   out-of-scope finding, the console-kb #4311 /
   kubestellar/console #26039 sibling class, the same finding
   family item 12's stuck-queued detector closed for the
   run-that-never-starts class): `add-help-wanted.yml`,
   `ai-fix.yml`, `assignment-helper.yml`, `copilot-dco.yml`,
   `feedback.yml`, `greetings.yml` and `label-helper.yml` fire on
   `issues`, `issue_comment` or `pull_request` events and
   delegate their entire job bodies to `kubestellar/infra`
   reusables at pinned SHA `220beeeb` - the
   same stale-pin shape that produced the recorded incident
   classes (the #567/#877 nonexistent-callee startup failures, the
   Dec 5-7 org-wide burst). No detector could see those EVENT runs
   fail at startup, four layers deep: the patrol's burst
   projection queries `status=startup_failure&event=pull_request_target`
   (a server-side filter, so the API itself drops an `issues`,
   `issue_comment` or `pull_request` run before any client sees
   it); the canary's liveness legs count runs of *scheduled*
   workflows over a 24h window (an event-triggered workflow has no
   cron to be late against); the notify-job health watch reads the
   `notify` job conclusions of the seven watched scheduled
   workflows (none of the seven has a `notify` job at all); and the
   stuck-queued detector counts runs still `queued` (a
   `startup_failure` run has *concluded*, so it is outside that
   window too). The #1715 widening corrected the class boundary,
   which #1712's own analysis had drawn by workflow rather than
   by event: `greetings.yml` and `ai-fix.yml` also carry a
   `pull_request_target` trigger, and the burst projection covers
   a workflow's `pull_request_target` runs only - never its
   `issues` runs, which the same server-side event filter drops -
   so excluding any workflow that carries `pull_request_target`
   at all left those two in the exact blindness this item files
   (their own confirmed instances: Greetings run
   [47900936443](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47900936443)
   and AI Fix with Copilot run
   [47900850232](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47900850232),
   both 2026-12-07T19:3xZ, `event=issues`, `startup_failure`).
   The class has a confirmed real-world instance in
   this repository: assignment-helper runs
   [47900382094](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47900382094)
   and
   [47900949422](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47900949422)
   (2026-12-07T19:24:15Z and 19:31:19Z, `issue_comment` on `main`)
   both concluded `startup_failure` with the zero-jobs signature,
   both created inside the org-wide burst window the Dec 5-7
   extension record documents, and nothing automated filed for
   either - they are visible today only because a person
   re-queried the API (the runbook's Dec 5-7 extension record
   carries the window; the Label Helper zombie 47900771092 that
   #1551 filed is the same workflow family's cousin, a run that
   never started at all rather than one that concluded
   `startup_failure`).
   **Both halves are wired** (#1712, the table widened to its
   seven members by #1715): the
   `event-caller-failure-count` mode of
   `scripts/startup_failure_patrol.sh` counts the window's
   `startup_failure` runs whose workflow name is in the script's
   `EVENT_CALLER_WATCH_TABLE` (one repository-wide runs query over
   the `EVENT_CALLER_WINDOW_HOURS` window, default 26, with the
   name filter riding in the `--jq` projection - the same split
   the burst class uses; `?workflow_id=` would need one call per
   watched workflow; BOTH window ends bounded server-side
   `created=<since>..<until>`, because an open-ended `..*` page
   serves the repository's *newest* matching runs and would count
   zero watched names on an old window, the exact false clean the
   mode exists to prevent), printing `run_count=<N>` plus
   `status=clean|detected`, exit 0 whether the count is zero or
   non-zero (a non-zero count is the detected state - the alarm
   branch belongs to the caller) and exit 1 on a failed or
   unparsable query, a malformed window, or a page-cap-exhausted
   walk (a truncated window must never read as a clean one, the
   #1515 contract). The workflow half is the canary's
   `Check for event-caller startup failures` step (between the
   fold-liveness leg and the stuck step, `if: always()` per the
   #1590 independence guard): it invokes the mode on every canary
   run, dedups onto the stable tracker title `Workflow failure:
   event-triggered workflow failing at startup` through the tested
   `select-tracker` mode, labels the tracker
   `workflow-failure,kind/bug,lifecycle/frozen` so stale.yml
   cannot auto-close it, and exits 1 on a detected window so a
   dead caller reds the canary run. The watch table is pinned in
   both directions by
   `scripts/__tests__/event-caller-watch-table-drift.test.sh`: a
   deleted workflow file leaves a stale entry, and an eighth
   event-triggered infra-delegating caller whose event runs no
   other detector covers lands un-enumerated. The canary's `CANARY_SUMMARY`
   record carries the window's verdict in its `event_caller_status`/
   `event_caller_run_count` legs and the arm's filing in its
   `event_caller_action` leg, bound by the `Write canary outcome
   record` step through the `EVENT_CALLER_STATUS`,
   `EVENT_CALLER_RUN_COUNT` and `EVENT_CALLER_ACTION` env legs
   (the stuck-legs shape one window over; see item 13's record
   paragraph). The by-hand backstop
   between canary runs:
   ```bash
   REPOSITORY=kubestellar/kubestellar-mcp scripts/startup_failure_patrol.sh event-caller-failure-count
   ```
   A non-zero count is the alarm: read the run's workflow name
   against `EVENT_CALLER_WATCH_TABLE`, open the run from
   `gh api "repos/kubestellar/kubestellar-mcp/actions/runs?status=startup_failure&created=<since>..<until>" --jq '.workflow_runs[] | select(.name as $n | ["Add Help Wanted Label","AI Fix with Copilot","Assignment Helper","Copilot DCO","Feedback Wanted","Greetings","Label Helper"] | index($n)) | [.id, .name, .created_at, .html_url] | @tsv'`,
   and fix the caller's `uses:` pin or its callee contract (the
   #567/#877 playbook: confirm the reusable exists at the pinned
   SHA before re-pinning). A `startup_failure` run has no jobs and
   no logs, so the evidence is the conclusion itself plus the
   caller's `uses:` line.

## Detecting a Broken PR-Gating Check (`pull_request_target` startup_failure)

**Current status:** fixed since `pr-verifier.yml` was restored to a
self-contained, fork-guarded check in
[#923](https://github.com/kubestellar/kubestellar-mcp/pull/923) (merged
2026-09-17), which removed the dependency on
`kubestellar/infra/.github/workflows/reusable-pr-verifier.yml` entirely —
the workflow no longer has a `uses:` reference that can go missing
upstream. Runs were `success`, not `startup_failure`, until the correlated
cross-repo incident class first hit this repository on 2026-12-04 (see the
[recurrence record](#the-day-did-not-stop-there-recurrence-record): 82 of
82 `pull_request_target` runs that day, all four workflows, zero
successes). This section is
kept because two distinct failure modes produce the same `startup_failure`
conclusion here: a repo-local one (the historical
[#567](https://github.com/kubestellar/kubestellar-mcp/issues/567) /
[#877](https://github.com/kubestellar/kubestellar-mcp/issues/877) class,
recurring if `pr-verifier.yml` is ever changed back to call a reusable
workflow) and a correlated cross-repo one (the
[incident class](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
first observed 2026-12-04). Triage must tell them apart before anything is
changed — see "Diagnosis steps" below.

**Symptom:** Every PR shows a red X on the **PR Verifier** check
(`.github/workflows/pr-verifier.yml`), but the failure is a
`startup_failure` — zero jobs actually run, so no title-format validation
happens at all. This is different from the scheduled-workflow gap above: it
fires on *every* PR (making it highly visible), yet because it fails before
any job starts, reviewers can misread the red X as "the check ran and the
title is wrong" when in fact the check never ran.

**Root cause (of the past repo-local occurrences):** `pr-verifier.yml`'s
only job called a reusable workflow —
`uses: kubestellar/infra/.github/workflows/reusable-pr-verifier.yml@<sha>` —
that did not exist in `kubestellar/infra` at the pinned SHA or at `main`.
This recurred at least twice: first reported and closed via
[#567](https://github.com/kubestellar/kubestellar-mcp/issues/567) (fixed by
re-pinning the `uses:` SHA), then found broken again by the same symptom in
[#877](https://github.com/kubestellar/kubestellar-mcp/issues/877) —
re-pinning the SHA did not help because the target file still didn't exist
at that revision in `infra`. [#923](https://github.com/kubestellar/kubestellar-mcp/pull/923)
resolved this by dropping the reusable-workflow dependency altogether
rather than re-pinning it again. A second, externally caused failure mode
produces the identical conclusion and is documented in the
[incident class](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
subsection below.

### Diagnosis steps

```bash
gh run list --repo kubestellar/kubestellar-mcp --workflow=pr-verifier.yml --limit 5
gh run view <run-id> --repo kubestellar/kubestellar-mcp --log-failed
```

A `startup_failure` conclusion (not `failure`) with "This run likely failed
because of a workflow file issue" means one of two things. **First, check
for the correlated burst class** (see
[Incident class: correlated `startup_failure` bursts across all `pull_request_target` workflows](#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows)
below): if sibling `kubestellar/*` repositories show the same signature in
the same window, the cause is external and no repository change is needed.
**Only if this repository is failing alone** does the repo-local
reusable-workflow explanation apply — but note `pr-verifier.yml` has called
no reusable workflow since #923, so that check only applies if it has since
been changed back; in that case check whether
`kubestellar/infra/.github/workflows/reusable-pr-verifier.yml` exists at
the SHA/ref `pr-verifier.yml` currently points to.

A further class of the same family sits outside this section's
burst detector too, and now has its own: the **event-triggered
reusable-caller class** - the seven workflows that fire on
`issues`, `issue_comment` or `pull_request` events and delegate to
`kubestellar/infra` reusables at pinned SHAs (add-help-wanted,
ai-fix, assignment-helper, copilot-dco, feedback, greetings,
label-helper; the #1715 widening added ai-fix and greetings, whose
`issues`-event runs the burst projection drops even though their
`pull_request_target` runs are counted there). Their
event-run startup failures are invisible to the burst patrol's
`event=pull_request_target` filter (a server-side filter, the API
itself drops those runs), to every liveness leg (they have no
cron), to the notify-job health watch (they have no `notify` job)
and to the stuck-queued detector (their runs CONCLUDED, they are
not queued) - the four-layer blindness recorded in manual
safeguard item 14 with the two Dec-7 assignment-helper runs that
landed in exactly that hole. The detector is the canary's
`Check for event-caller startup failures` step (issue #1712,
widened by #1715, the console-kb #4311 / console #26039 sibling
class); see item 14 for
the full record, the by-hand backstop and the watch table.

### Interim manual safeguards (if this recurs)

1. **Do not treat the red X as a title-format failure.** Open the run and
   confirm it is `startup_failure` with zero jobs executed before asking a
   contributor to "fix the title" — there may be nothing wrong with it.
2. **Manually validate the PR title** against the Conventional Commits
   pattern this check is supposed to enforce before merging:
   `^(\[(scanner|agent|ci-maintainer|quality|sec-check)\] )?(feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert)(\(.+\))?!?: .+`
3. **If `pr-verifier.yml` has been changed to call a reusable workflow
   again, do not re-pin the `uses:` SHA as a fix without first confirming
   the target file exists at that ref** (`gh api
   repos/kubestellar/infra/contents/.github/workflows/reusable-pr-verifier.yml?ref=<sha>`) —
   this is exactly how the #567 fix silently stopped working again. The
   more durable fix, applied in #923, is to keep the check self-contained
   instead of depending on `kubestellar/infra` at all.

### Incident class: correlated `startup_failure` bursts across all `pull_request_target` workflows

Added after the 2026-12-04 burst on PR
[#1379](https://github.com/kubestellar/kubestellar-mcp/pull/1379) (see
[#1380](https://github.com/kubestellar/kubestellar-mcp/issues/1380) for the
finding and evidence).

**Covered only by the scheduled patrol (`.github/workflows/startup-failure-patrol.yml`).**
The `notify` jobs in
`build-test.yml`, `release.yml`, `fuzz.yml`, `codeql.yml`, `scorecard.yml`,
and `stale.yml` gate on a `failure` conclusion of *scheduled* runs, and
`alert-canary.yml`'s notify-job health watch reads only those `notify`
jobs — none of the watched workflows triggers on `pull_request_target`
at all, so the patrol is the detector that sizes and files this class.
A run that GitHub
rejects before creating any job concludes `startup_failure`, not
`failure`, so this class is invisible to every `failure`-gated alert
in the repository and was, before the #1712/#1715 widening below,
found only by looking at the Actions tab. One scheduled canary arm
now sees part of it as a side effect: since #1715 the canary's
`Check for event-caller startup failures` step (#1712's detector,
widened to the seven-member class) counts `startup_failure` runs by
workflow NAME with no server-side event filter, so a burst's
`greetings.yml` and `ai-fix.yml` runs (two of the four) would redden
that step and file the event-caller tracker - a second signal for
those two workflows' prt runs, not a burst gate: it does not size
the burst, distinguish the four-workflow signature, or file the
burst tracker; `pr-verifier.yml` and `copilot-automation.yml` stay
invisible to it entirely. Four workflows
in this repository trigger on `pull_request_target`: `pr-verifier.yml`,
`greetings.yml`, `ai-fix.yml`, and `copilot-automation.yml` (the
`scripts/__tests__/pr-target-burst-doc-drift.test.sh` drift test pins this
list against the actual workflow files).

#### Observed instance (2026-12-04)

At 03:33:29-30Z on 2026-12-04, all four `pull_request_target` workflows
failed `startup_failure` simultaneously on PR
[#1379](https://github.com/kubestellar/kubestellar-mcp/pull/1379)'s head
`6d9b41a` (branch `telemetry/protocol-error-metrics-1378`):

| Run | Workflow | Created | Conclusion | Jobs |
|-----|----------|---------|------------|------|
| [47260084130](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260084130) | PR Verifier | 03:33:29Z | `startup_failure` | 0 |
| [47260085580](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260085580) | Greetings | 03:33:29Z | `startup_failure` | 0 |
| [47260086916](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260086916) | Copilot PR Automation | 03:33:30Z | `startup_failure` | 0 |
| [47260088221](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260088221) | AI Fix with Copilot | 03:33:30Z | `startup_failure` | 0 |

Every `pull_request`-triggered workflow on the identical head SHA in the
same minute was green: `build-test.yml`
([47260083621](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47260083621)),
`codeql.yml` (47260083485), `integration-test.yml` (47260083496),
`dashboard-alert-lint.yml` (47260083492); `copilot-dco.yml` (47260083881)
was skipped by its guard. All four failing runs share the burst signature:
zero jobs (`GET /actions/runs/<id>/jobs` is empty), zero check runs, and
404 on the run-logs endpoint — the run was rejected at parse/dispatch time,
not at a step.

Why this is external, not repo-local:

- `pr-verifier.yml` has been self-contained since #923 (no `uses:` at all),
  so the historical missing-reusable-workflow cause cannot explain its
  `startup_failure`.
- The `kubestellar/infra` pins used by the other three workflows
  (`220beeeb8dae67e2fd8e89338ada8144609fc6ef`) still resolve and still
  contain `reusable-greetings.yml`, `reusable-ai-fix.yml`, and
  `reusable-copilot-automation.yml` with `workflow_call:` triggers
  (verified 2026-12-04).
- The workflow files are byte-identical to the last known-good runs:
  `greetings.yml` last changed in `97a7d74` (#941, 2026-09-18),
  `ai-fix.yml` and `copilot-automation.yml` in `19a108d` (#1258,
  2026-10-11), and `pr-verifier.yml` in `b7caa1a` (#1363, 2026-11-11);
  PR Verifier run 46406463928 (2026-11-30) and Greetings run
  46548532340 (2026-12-01) were both `success` on those exact files.
- Sibling repositories showed the same class in the same window, including
  workflows with no `kubestellar/infra` pin at all: `kubestellar/docs` from
  02:54:36Z (five workflows), `kubestellar/console` from 03:09Z through at
  least 05:41Z (self-contained `hold-issue-guard.yml`,
  `tier-classifier.yml`, `new-contributor-pr-gate.yml`),
  `kubestellar/console-kb` from 02:55:46Z, and
  `kubestellar/console-marketplace` at 04:12:39Z. No `pull_request_target`
  run in any of the five affected repositories has succeeded since
  2026-12-02, while `pull_request`-triggered runs stayed green throughout.

The same incident class is documented for the sibling repositories in
[console-kb PR #3966](https://github.com/kubestellar/console-kb/pull/3966)
and [console-marketplace PR #1072](https://github.com/kubestellar/console-marketplace/pull/1072).

#### The day did not stop there (recurrence record)

Those four runs were the first 28 seconds of an **all-day outage**, not the
whole event. Every `pull_request_target` run in this repository on
2026-12-04 failed `startup_failure` — **82 of 82 runs, zero successes** —
across 16 branches, 03:33:29Z through at least 16:12:26Z (the last run
observed while writing this record; per-workflow totals re-verified from
each workflow's own run page, which paginates more reliably than the
combined all-runs page). Per workflow: PR Verifier 27/27,
Greetings 15/15, AI Fix with Copilot 15/15, Copilot PR Automation 25/25.
No PR event in this repository received a working title-format check,
greeting comment, or Copilot convenience at any point that day, including
the PRs that documented the outage itself — the four runs on the
recording PR's own branch at 16:12:23-26Z are part of the count.

The sharpest discrimination the day produced: **`greetings.yml` ran green
on every `issues` event and failed `startup_failure` on every
`pull_request_target` event, interleaved through the same hours, from the
same file** — 14/14 `success` on `issues` (runs
[47258538885](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47258538885)
through
[47372257304](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47372257304),
last green 16:06:38Z — the issue tracker path never stopped working —
while its 15 `pull_request_target` attempts that day all concluded
`startup_failure`, the last at 16:12:24Z). The same workflow, the same
repository, the same token, differing only in trigger event: whatever
rejected these runs did so on the privileged-trigger dispatch path, not on
anything the repository controls.

Per-branch windows (all runs `startup_failure`, all with the verified
zero-jobs / 404-logs signature):

| Branch | Runs | Window (UTC) |
|--------|------|--------------|
| `telemetry/protocol-error-metrics-1378` (PR #1379) | 4 | 03:33:29-03:33:30 |
| `ops/pr-target-startup-failure-triage` (PR #1381) | 8 | 06:04:42-07:17:23 |
| `outreach/marketplace-preset-count-readme` | 4 | 07:02:04-07:02:05 |
| `scanner/fix-1382-shellcheck-pin` (PR #1385) | 6 | 07:11:55-07:23:17 |
| `strategy/roadmap-v09-refresh` | 6 | 09:30:23-09:31:54 |
| `quality/workloads-error-arms-1389` (PR #1390) | 4 | 09:44:34-09:44:35 |
| `quality/upgrades-status-arms-1391` (PR #1392) | 4 | 09:51:41-09:51:43 |
| `architect/remove-gitops-deadvar` (PR #1395) | 4 | 10:22:53-10:22:54 |
| `quality/audit-error-ladder-1387` (PR #1388) | 15 | 09:39:06-11:11:00 |
| `scanner/fix-1393-rbac-arms` (PR #1396) | 4 | 11:45:53-11:45:54 |
| `telemetry/exec-fanout-metrics-1397` (PR #1398) | 4 | 12:46:04-12:46:05 |
| `guide/changelog-backfill-1401` (PR #1402) | 4 | 13:02:33-13:02:34 |
| `guide/homebrew-migration-fix-1400` (PR #1403) | 7 | 13:05:33-13:08:35 |
| `scanner/fix-1400-docs-gate` (PR #1404) | 4 | 16:03:31-16:03:34 |
| `ops/pr-target-burst-day-recurrence` (PR #1406) | 4 | 16:12:23-16:12:26 |

The burst **outlived the PR that documented it**: PR #1381 merged at
09:16:15Z, and 12 of the 16 affected branches failed after that merge,
most recently all four workflows on PR
[#1406](https://github.com/kubestellar/kubestellar-mcp/pull/1406) — the
PR carrying this very record — at 16:12:23-26Z (runs
[47373312528](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373312528),
[47373315052](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373315052),
[47373318312](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373318312),
[47373321614](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47373321614)),
and before that on PR
[#1404](https://github.com/kubestellar/kubestellar-mcp/pull/1404) at
16:03:31-34Z (runs
[47371670941](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371670941),
[47371674113](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371674113),
[47371676661](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371676661),
[47371680296](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47371680296)).
PR #1404's own status rollup at that moment carried 11 check runs, every
one from a `pull_request`-triggered workflow (`build`, `lint`,
`integration`, CodeQL, shellcheck, and the rest, green or in progress) and
**zero** from the four failed `pull_request_target` workflows — the
invisibility this section documents, concretely: a contributor or reviewer
looking at that PR page had no signal anything was missing.

Org-wide, the window the sibling bullet above cites ("through at least
05:41Z") was only the morning. Verified 2026-12-04 16:04Z: the burst
remained active **more than 40 hours** after the first org-wide failure
(2026-12-02T23:27:52Z, `Hold Issue Guard` in `kubestellar/console`), with
same-window failures on `kubestellar/console` PR #25242's branch
`scanner/fix-25236-triage-text` at 15:50:54Z, `kubestellar/console-kb` PR
#3993 at 15:40:43Z, `kubestellar/homebrew-tap` PR #821 at 15:40:33Z,
`kubestellar/console-marketplace` at 15:44:41Z, and this repository's PR
#1404 at 16:03:34Z and PR #1406 at 16:12:26Z. Every
`pull_request_target` run since 2026-12-02
23:27:52Z in every checked `kubestellar/*` repository concluded
`startup_failure`; the last successes predate the event (`kubestellar-mcp`
2026-12-01T00:50:46Z, `console` 2026-12-02T05:08:02Z, `docs`
2026-12-01T23:07:23Z, `console-kb` 2026-12-02T06:02:28Z,
`console-marketplace` 2026-12-01T06:28:15Z, `homebrew-tap`
2026-11-30T07:49:54Z), and no repository change anywhere cleared it. The
recalibration of the same event for a sibling repository is
[homebrew-tap issue #817](https://github.com/kubestellar/homebrew-tap/issues/817)
(closed by
[PR #818](https://github.com/kubestellar/homebrew-tap/pull/818)).

#### The burst did not stop there either (Dec 5-7 extension)

The 16:12:26Z bound above was the last run observed while writing the
2026-12-04 record, not the end of the outage. Re-verified 2026-12-07
~01:55 UTC with this repository's own
`scripts/startup_failure_patrol.sh list-runs` (76-hour lookback): the
burst ran on for **three more days**: 199 further `startup_failure` runs
across 33 branches, 2026-12-04T16:19:48Z through 2026-12-07T00:18:59Z
(the newest run observed in this repository; every one still carries the
zero-jobs / 404-logs signature, sampled on the four newest). Per day:
39 on 2026-12-04 after the bound, 68 on 2026-12-05, 88 on 2026-12-06,
4 on 2026-12-07. Per workflow: PR Verifier 72, Copilot PR Automation 63,
AI Fix with Copilot 32, Greetings 32. Still zero `pull_request_target`
successes in this repository since 2026-12-01T00:50:46Z, and the
org-wide condition held across all six `kubestellar/*` repositories
through at least 2026-12-07T01:55:52Z (`Hold Issue Guard` in
`kubestellar/console`), which pushes the org-wide duration to nearly
**100 hours** (98.5, measured from the 2026-12-02T23:27:52Z first
org-wide failure). The classification is unchanged (external,
sibling-correlated; same-minute correlation still true in every sibling,
`pull_request`-triggered checks still green on the affected heads, the
four workflow files still unchanged since `243ff3b`, #1370,
2026-11-16), so response step 2 still applies: no workflow churn. The
2026-12-05 recurrence was also recorded live in
[homebrew-tap issue #867](https://github.com/kubestellar/homebrew-tap/issues/867)
(the org-wide tracker), and this repository's own burst-tracking issue
carrying the 2026-12-07 window is
[#1463](https://github.com/kubestellar/kubestellar-mcp/issues/1463)
(closed by the PR that landed this extension, #1464); the patrol's
first firing then re-opened the tracker line as
[#1472](https://github.com/kubestellar/kubestellar-mcp/issues/1472),
which carried the 2026-12-07 window until its ninth close
(20:21:02Z, silent - see the Dec 7 evening section below); the
tracker line then re-opened as
[#1502](https://github.com/kubestellar/kubestellar-mcp/issues/1502),
which carries the 2026-12-08-and-later windows.

The per-branch windows of the extension, all runs `startup_failure`
(branches with 4 runs are a single PR event's four-workflow set):

| Branch | Runs | Window (UTC) |
|--------|------|--------------|
| `telemetry/startup-failure-patrol-1440` (PR #1443) | 22 | 2026-12-06T00:06:23Z..21:13:55Z |
| `telemetry/response-write-failure-metric-1425` | 14 | 2026-12-05T07:23:14Z..19:45:38Z |
| `ops/shellcheck-pin-record-guard2` (PR #1460) | 13 | 2026-12-06T16:40:11Z..21:45:56Z |
| `strategy/changelog-tag-containment-1457` | 8 | 2026-12-06T16:25:13Z..18:36:14Z |
| `telemetry/active-clusters-discovery-publish-1422` | 8 | 2026-12-05T01:10:12Z..01:51:34Z |
| `architect/canary-watch-arm-1444` (PR #1445) | 7 | 2026-12-06T01:55:34Z..06:29:33Z |
| `ops/actionlint-canary-gap-1425` | 7 | 2026-12-05T18:51:56Z..19:04:29Z |
| `ops/canary-staleness-doc-drift-1432` | 7 | 2026-12-05T13:01:00Z..17:46:25Z |
| `ops/goreleaser-skip-upload-1414` | 6 | 2026-12-04T22:39:27Z..23:00:04Z |
| `ops/scrape-down-job-drift-1420` | 6 | 2026-12-05T01:00:27Z..01:04:47Z |
| `ops/shellcheck-pin-drift-guard` | 6 | 2026-12-06T16:24:41Z..16:32:30Z |
| `quality/policy-lifecycle-error-arms` | 6 | 2026-12-05T23:10:14Z..23:17:09Z |
| `scanner/fix-1399-helm-version-timeout` | 6 | 2026-12-04T16:41:09Z..17:04:25Z |
| `sec/fix-argv-property-tests` | 6 | 2026-12-04T19:13:16Z..19:34:56Z |
| `sec/g204-exec-site-ledger` | 6 | 2026-12-04T19:43:29Z..20:38:31Z |
| `ops/pr-target-burst-day-recurrence` (PR #1406) | 3 | 2026-12-04T16:19:48Z..16:20:33Z |
| 17 further branches (4 runs each, one PR event per branch) | 68 | 2026-12-04T17:53:28Z..2026-12-07T00:18:59Z |

The last line's branches are single PR events (`architect/`,
`guide/`, `outreach/`, `quality/`, `scanner/`, `strategy/`, `telemetry/`,
`ci/fix-sc2337-regression` among them), the same four-workflow-per-event
shape the 2026-12-04 table records; they are grouped because a
per-branch row each adds no discrimination the count does not.

The patrol landed mid-extension (merged 2026-12-06T21:32:13Z, after that
day's 08:13 UTC cron slot), so its first scheduled run is
2026-12-07 08:13 UTC, and every run in this extension table predates the
patrol's first window and was found only by running the patrol's own
query manually. That is the coverage gap the patrol closes going
forward, not a retroactive record: the counts above are the API-verified
record of what the burst did while no detector existed.

#### The patrol's first firing (Dec 7, 08:13 UTC slot)

The patrol's first scheduled run did fire, and it worked end to end:
run [47779949761](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47779949761)
(2026-12-07T08:23 UTC, `success`) found the burst still in-window and
auto-filed
[#1472](https://github.com/kubestellar/kubestellar-mcp/issues/1472)
with all **83 in-window runs across 15 branches** (26-hour lookback
from 08:23 UTC, i.e. from 2026-12-06 ~06:23 UTC). Per day inside the
patrol's window: 65 on 2026-12-06, 18 on 2026-12-07, the newest
observed run being
[47777105791](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47777105791)
(AI Fix with Copilot, 2026-12-07T08:04:50Z, branch
`quality/workloads-integration-tools`), which extends the record's
last-observed bound past the 00:18:59Z the manual re-verification
above froze at. Per workflow inside the window: PR Verifier 31,
Copilot PR Automation 26, AI Fix with Copilot 13, Greetings 13 -
still zero `pull_request_target` successes in this repository since
2026-12-01T00:50:46Z, and still no change to the four workflow files.

The 2026-12-07 window also carried the burst's own documentation
efforts: the runbook-split PR (#1473, branch
`scanner/fix-1465`) and the extension-record PR (#1464, branch
`ops/burst-recurrence-record-1463`) both appear in the patrol issue's
run table, the same burst-outlived-the-recording-PR shape the
2026-12-04 recurrence record documents.

From this firing forward, the patrol is the running count record for
the class in this repository: each scheduled run during a burst
comments on the single open
`workflow-failure`-labeled tracker instead of filing duplicates, so
the per-day counts above (which pre-date the patrol) hand over to the
patrol's own dated comments in
[#1472](https://github.com/kubestellar/kubestellar-mcp/issues/1472)
for the Dec-7-and-later window. The classification is unchanged
(external, sibling-correlated; the same window produced
`startup_failure` runs in every sibling `kubestellar/*` repository -
console at 09:07Z, this repository at 09:42Z - while
`pull_request`-triggered checks stayed green on the affected heads),
so response step 2 still applies: no workflow churn.

#### The tracker was collateral-closed three times on Dec 7 and the burst kept running (17:16 UTC re-verification)

The burst did not stop at the patrol's first firing. A manual
re-verification at 2026-12-07T17:16 UTC (the patrol's own
`list-runs` query, 26-hour window) found **134 in-class runs across 24
branches** in this repository - 45 on 2026-12-06, 89 on
2026-12-07 through 17:08:38Z (PR Verifier 54, Copilot PR Automation 38,
AI Fix with Copilot 22, Greetings 20), the newest observed run being
[47875125700](https://github.com/kubestellar/kubestellar-mcp/actions/runs/47875125700)
(Copilot PR Automation, `architect/changelog-containment-carveout-25467mcp`,
still the zero-jobs/404-log signature, `pull_request`-triggered checks
green on the same head) - and still zero `pull_request_target`
successes on the repository's current runs page. The same window held
in-window runs in every sibling: console 1104 (of which the patrol
script's 10-page pagination reports only the newest 1000; the
`total_count` of the same server-side query is the true figure),
console-kb 93, homebrew-tap 92, console-marketplace 86, docs 75. The
classification is unchanged (external, sibling-correlated), so response
step 2 still applies: no workflow churn.

During that same window the tracker itself was collateral-closed three
times while the burst was live - the fourth, fifth and sixth closes of
this tracker line, and the last two not caused by a PR-body closing
keyword at all:

- PR [#1474](https://github.com/kubestellar/kubestellar-mcp/pull/1474)
  (the runbook record of the patrol's first firing, merged
  2026-12-07T11:22:14Z) closed
  [#1472](https://github.com/kubestellar/kubestellar-mcp/issues/1472)
  via its `Closes #1472` keyword at 11:22:16Z - the third
  keyword-misfire close of a live burst tracker in this repository
  (#1405 by #1406, #1463 twice by #1464, now #1472 by #1474; the class
  is filed as #1483).
- After the 12:19:26Z reopen that established the misfire, the hive's
  own PR-claim metadata sweep closed the tracker **again** at
  12:24:27Z ("Fixed by #1474 ... Closing because Hive's PR claim
  metadata says this PR was the full fix") - a second, independent
  close vector: the claim metadata can re-close a tracker over an
  explicit reopen. The tracker was reopened at 17:12 UTC with the
  counts above recorded as its dated comment.
- The sweep struck a third time at 17:26:29Z, one minute after PR
  #1488 opened with a deliberately non-closing `Refs #1472` reference
  in its body: GitHub connected the issue to the PR at 17:25:33Z
  (a plain mention, no closing keyword anywhere in the PR body), and
  the sweep closed the connected tracker anyway - this close vector
  fires on the connection itself, so the #1483 writing rule (choose
  `Refs` over `Closes`) cannot prevent it. The tracker was reopened
  again at 17:29:55Z. The automation-side fix is an operator/hive
  configuration change, outside this repository.

The operational consequence, and why the reopens are load-bearing
rather than housekeeping: the patrol dedups against one **open** issue
with this tracker's exact title. A closed tracker during a live burst
means the next patrol run (08:13 UTC daily) files a fresh issue and
splits the running count record this runbook hands off to the live
tracker (#1472 for the Dec-7 window, #1502 from 2026-12-08 forward -
the split itself happened: the patrol's Dec-8 run filed #1502 because
#1472 had been silently closed the evening before, see the next
section). Until a patrol window reports a clean
pass, the live tracker stays open; a PR that lands burst-record
documentation while the burst is live must say `Refs #1502` (the
tracker open when the PR lands), never `Closes #1502` (the #1483
convention, which prevents the keyword vector), and a maintainer
seeing the metadata sweep close the tracker again - with or without a
keyword, and silently or not - should reopen it (then re-check the
state several minutes later; see the next section) rather than let
the patrol orphan the record.

#### The tracker line closed seven more times, two of them silently, and the burst outran the week (Dec 7 evening through Dec 9)

The Dec-7 record above ended at the sixth close (17:26:29Z). The
timeline since then, verified from the issues' events API rather than
their comments (the discriminator for the silent shapes below):

- [#1472](https://github.com/kubestellar/kubestellar-mcp/issues/1472)
  closed three more times while the burst was live: at 17:47:59Z and
  19:28:35Z by the hive's PR-claim metadata sweep (the same vector as
  the fifth and sixth closes, over explicit reopens at 17:29:55Z and
  19:20:31Z), and at 20:21:02Z **silently** - no comment, no marker,
  no merged PR near it, the close event itself the only trace. That is
  the ninth and last close of #1472; nobody reopened it, because a
  comments-list read shows nothing to react to.
- The orphaned-record consequence this runbook predicted then played
  out on schedule: the patrol's second scheduled run
  ([48018763178](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48018763178),
  2026-12-08T08:21 UTC, `success`) found no open tracker with the
  dedup title and filed
  [#1502](https://github.com/kubestellar/kubestellar-mcp/issues/1502)
  with all **124 in-window runs across 22 branches** (26-hour lookback;
  newest observed run 48014778117 at 2026-12-08T07:55:08Z) - the count
  record now split across a second issue, exactly what a closed
  tracker during a live burst costs.
- [#1502](https://github.com/kubestellar/kubestellar-mcp/issues/1502)
  was itself closed four times while the burst was live: by PR #1505's
  `Fixes #1502` keyword at 10:30:17Z (the fifth keyword-misfire close
  in this repository), reopened by scanner-2 at 11:34:44Z; by the
  metadata sweep over the same merged PR at 11:43:45Z, reopened at
  11:45:15Z; **silently at 11:55:20Z** - again no comment, no marker -
  and that close held, because the next verification comment (scanner-2,
  12:22 UTC) reported the burst live and the unmet close condition
  against a tracker that was already closed. A 2026-12-09T03:18 UTC
  reopen by operations held; the first attempt (03:15 UTC, comment
  posted four seconds after the reopen) was re-closed silently 46
  seconds later - the sweep appears to key on the label churn the
  comment cycle triggers, so a reopen should be verified open several
  minutes later before moving on.
- The burst itself kept running through the week: 73 in-class runs
  across 14 branches in this repository on 2026-12-08 alone (the
  patrol's own `list-runs` query at 2026-12-09T03:15 UTC, 26-hour
  window, newest observed run
  [48190416711](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48190416711)
  at 2026-12-08T23:49:58Z, branch `telemetry/patrol-page-cap-fatal-1515`),
  still zero `pull_request_target` successes since 2026-12-01T00:50:46Z,
  and sibling correlation unchanged (all six `kubestellar/*`
  repositories firing within the same minutes on 2026-12-09: console
  03:07:13Z, console-kb 03:09:19Z, docs 02:55:51Z, console-marketplace
  03:06:57Z, homebrew-tap 02:27:37Z). The classification is unchanged
  (external, sibling-correlated), so response step 2 still applies: no
  workflow churn. (This bullet freezes the 03:15 UTC verification; the
  window ended later that day by owner action - the next subsection
  records the boundary runs, the policy, and the two close-condition
  clocks.)

The count-record hand-off this runbook makes above ("#1472 carries the
Dec-7-and-later window") is therefore stale as written: #1472 is
closed, and the live tracker carrying the running count record from
2026-12-08 forward is
[#1502](https://github.com/kubestellar/kubestellar-mcp/issues/1502).
The Refs-not-Closes rule and the reopen-on-sweep-close rule now point
at #1502. The silent-close shapes add one operational rule to both: a
close with no comment and no marker is invisible to any comments-list
read, so a re-verification of a burst tracker must read the issue's
**events** (or its state directly), not its comments - and a reopen
followed by a comment should be re-checked for the 03:16 UTC
close-after-comment shape before the session moves on.

#### The window ended by owner action, and the close condition runs on two clocks (2026-12-09 evening)

The burst ended today, and it ended the same way in every sibling:
by owner action, not by any repository change. Root cause (the
owner's 15:16 UTC comment on the tracker): GitHub's default Actions
event policy rejects `pull_request_target` on public repositories
(enforced since 2026-12-02), which is what produced the
zero-jobs/no-check-run `startup_failure` signature on every
`pull_request_target` workflow while the same workflows succeeded on
their other triggers at the same commits. The remedy (the owner's
15:41 UTC comment): a narrowly scoped repository Actions policy
allowing the event on exactly this repository's
`pull_request_target` workflow files (policy id 28096), the same fix
applied across the sibling repositories within the same minutes.

The boundary runs, verified from the Actions API:

- The last in-class run in this repository is Copilot PR Automation
  run [48253650433](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48253650433)
  at 2026-12-09T07:38:05Z (branch `scanner/fix-1520-comment-page-guard`),
  one of a four-run set that morning; 26 in-class runs on 2026-12-09
  in total (03:32:57Z through 07:38:05Z).
- The first healthy `pull_request_target` start after the policy is
  PR Verifier run [48349854285](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48349854285)
  at 2026-12-09T16:30:17Z (branch `guide/roadmap-registry-caveat-1522`;
  Greetings succeeded in the same second). From that start through
  the end of the day: 33 healthy `pull_request_target` starts, zero
  `startup_failure`, across 5 branches - the exact inversion of the
  burst's signature.
- Today's patrol run
  ([48260697136](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48260697136),
  08:25 UTC) predates the policy and correctly reported the burst
  (82 in-window runs, comment on the open tracker). That is not a
  defect: the window it queried still contained the pre-policy
  morning runs.

The close condition's two clocks, and the arithmetic a responder
needs before closing the tracker:

- The burst half is met as of 16:30:17Z (no in-class run after
  07:38:05Z and healthy starts observed).
- The clean-window half is **not** met by the 2026-12-10 08:13 UTC
  patrol slot, contrary to the residual note on the tracker (the
  18:30 UTC comment that said the Dec-10 run "should be the first
  with a fully post-fix window"): the patrol's 26-hour lookback from
  2026-12-10T08:13 reaches back only to 2026-12-09T06:13, which
  still contains the 07:38:05Z in-class runs, so the Dec-10 patrol
  will comment the burst count again - on an open tracker, per its
  dedup design, which is a continuation, not a regression. The first
  slot whose lookback reaches fully past the last in-class run is
  **2026-12-11 08:13 UTC** (edge 2026-12-10T06:13). A responder
  reading a Dec-10 burst comment should treat it as expected and
  wait one more day; the close evidence is the Dec-11 run's
  `PATROL_SUMMARY` reporting `run_count: "0"` plus the clean-window
  all-clear comment it posts on the open tracker.

The tracker itself stays open until then, and nothing in this
repository reopens or closes it: the owner applied the `hold` label
at 15:17 UTC and stated the close condition in the fix comment ("the
issue will be closed once the next pull request produces a normal
`pull_request_target` run" - satisfied at 16:30:17Z, recorded above).
Under the owner's stated clock the close is due; under the runbook's
contract it waits for the Dec-11 clean window. This record keeps
both readings and picks neither, the same shape the console-kb
record uses for its tenth close.

#### The Dec-10 patrol commented as predicted, and the tracker stayed open (2026-12-10 morning)

The predicted continuation arrived on schedule and did exactly what
the record above said it would. The Dec-10 patrol slot ran at
2026-12-10T08:26 UTC (run
[48504575784](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48504575784),
`success`; the cron is 08:13 with queue delay), and its 26-hour
lookback reached back to 2026-12-09T06:26:13Z - past the 06:13 edge
the prediction computed, still containing the last in-class morning
runs. `PATROL_SUMMARY` reported
`{"status":"burst","run_count":"4","lookback_hours":26,"action":"commented"}`:
the four 07:38:03-05Z runs on `scanner/fix-1520-comment-page-guard`
(the very set the boundary-run record names), zero other in-class
runs in the window. The dedup step found the open tracker (#1502,
`Found existing issue #1502` in the step log), so the patrol
commented the four-run table on it
([the comment](https://github.com/kubestellar/kubestellar-mcp/issues/1502#issuecomment-7579942564),
08:26:16Z) instead of filing a duplicate - the continuation the
prediction framed as "expected, not a regression". A responder who
had not read the two-clock record would read that comment as the
burst recurring; the record is what makes the comment legible as
residual window, so it stays pinned here.

Two facts beside the prediction, both re-verified from the Actions
API for this record:

- **The post-policy inversion held through the patrol moment**: 64
  `pull_request_target` runs from the first healthy start
  (16:30:17Z, run 48349854285) through 08:26 Dec 10 - 35 `success`,
  29 `skipped`, **zero** `startup_failure` - across 10 branches
  (`telemetry/audit-reopened-tracker-closes-1533`,
  `ci/ratchet-floors-1495`, `scanner/fix-coverage-total-single-source`,
  `scanner/fix-1536`, `ops/dec9-window-end-record-1502`,
  `sec/fix-25319-npx-pin`, `outreach/commands-doc-links`,
  `guide/generator-docstring-1524`, `guide/index-plugin-caveat-1526`,
  `guide/roadmap-registry-caveat-1522`). Queried as `event =
  pull_request_target, created >= 2026-12-09T16:30:17Z and <
  2026-12-10T08:26:30Z` (the first healthy start through the patrol
  run's own creation), so the count is re-derivable. The burst
  half of the close condition remains met; only the clean-window
  half is pending.
- **The widened close audit ran in the same job and reported the
  full history**: `BURST_TRACKER_CLOSE_AUDIT_SUMMARY`
  `{"trackers":3,"closes":14,"violations":14}` - the 3 trackers / 14
  close events / 14 verdicts shape the widening landed (#1533's
  port), including all four of #1502's own collateral closes
  (2026-12-08 10:30:17Z, 11:43:45Z, 11:55:20Z, and the
  2026-12-09T03:16:16Z close-after-comment close), each still a
  recorded VIOLATION because no clean-window all-clear has ever
  landed on the timeline. The audit step exiting `success` with
  violations recorded is the contract working: historical
  violations are recorded facts, not gate regressions.

The next slot (2026-12-11 08:13 UTC, lookback edge
2026-12-10T06:13) is the first that reaches fully past the 07:38:05Z
last in-class run. Its `PATROL_SUMMARY` reporting
`run_count: "0"` plus the clean-window all-clear the
`clean-window-body` mode renders on the open tracker is the close
evidence; the close itself stays a human act on the hold-labeled
tracker.

#### Closing the loop: the tracker's close condition

The auto-filed burst tracker closes when the burst clears **and** a
patrol window reports a clean pass, with the all-clear delivered as a
comment on the tracker and the close itself a human act (the patrol
never closes the issue it files, so ending an incident stays a person's
decision with the evidence in place). Both halves of that contract are
landed: `scripts/startup_failure_patrol.sh clean-window-body` (see
triage step 5 above) renders the resolution comment a clean window
posts on the still-open tracker, and the workflow half - the
clean-window resolution step that posts it, gated on
`run_count == 0` with the dedup check widened to run on a clean window
too (`always() && steps.list.outcome == 'success'`, so a failed query
still skips it) - is wired into
`.github/workflows/startup-failure-patrol.yml`, which ends with an
`if: always()` patrol-summary step so a clean window, a detected burst
and a dead query stay distinguishable in the job log.

The close event itself is audited, not just trusted. The tracker this
runbook tracks (#1502) was collateral-closed four times while the burst
was live (#1405 by #1406's keyword, #1463 twice by #1464, #1472 by
#1474, #1502 by #1505, then two further silent sweep closes the Dec-8
reopen comments document), and every close cost the count record
continuity the dedup design exists to keep. The landed observer is the
"**Audit closed burst trackers**" step in
`.github/workflows/startup-failure-patrol.yml` (after the
patrol-summary step, `if: always() && steps.list.outcome == 'success'`,
running `scripts/startup_failure_patrol.sh audit-tracker-closes`):
whatever closed a burst-tracking issue - a PR-body closing keyword, the
PR-claim metadata sweep, a Development-side connection, or the silent
no-comment close invisible to any comments-list read - the close is
compliant only when the issue's own comment timeline carries the
clean-window all-clear the `clean-window-body` mode renders. The audit
judges **every close a tracker's history carries, one verdict per close
event** (#1533, the console-kb #4131 contract): a collateral-closed
tracker that a lane reopens - the established remediation for the
class - returns to `state=open` and vanishes from a closed-only
listing, so the mode walks an open-state listing beside the closed one
(deduped by number) and reads each tracker's close-event history from
the events endpoint, the only read that carries past closes. Measured
2026-12-10, before the widening: the Dec-9 patrol run's audit step
reported 2 trackers / 2 verdicts while the API held 14 close events
across 3 trackers, 4 of them on the then-live reopened #1502 - the one
tracker the burst actually ran on; after the widening the same
repository reads 3 trackers / 14 closes / 14 violations. The summary
record counts `trackers` and `closes` separately so that collapse
cannot read as complete again. Historical
violations are reported per close (exit 0, recorded facts, not gate
regressions); only a failed query reds the job, because a dead or
truncated listing, comment or events read must never read as a clean
audit. A tracker
whose comment page comes back exactly full (100 comments) is refused
rather than judged - the all-clear can sit past page 1, so that
timeline must be walked by hand before the close is judged (console-kb
#4118's finding, landed there as #4119; #1520 carried the same refusal
into this port). A close-event history still full at the events walk's
page cap is refused the same way: a missed close event is a missed
verdict (#1533). Between patrol
runs the by-hand check is the same command with `REPOSITORY` set.

A maintainer
judging the close condition can still run the patrol's own query
manually (`scripts/startup_failure_patrol.sh list-runs` with
`REPOSITORY` set) as the independent check before closing the tracker
with the output as evidence. If the burst
recurs after a close, the patrol's next run files or comments on a
tracker again within its 26-hour window, so a premature close costs
one duplicated comment, not the record.

#### Triage and response

1. **Correlate across sibling repositories before changing anything.** The
   discriminator between this external class and the repo-local classes of
   #567/#877 (and the #940/#968 permission classes) is *same-minute
   correlation across repositories*, not duration or recurrence count:

   ```bash
   for repo in kubestellar-mcp docs console console-kb console-marketplace homebrew-tap; do
     gh api "repos/kubestellar/$repo/actions/runs?per_page=100" \
       --jq '.workflow_runs[] | select(.conclusion=="startup_failure") |
             [.name, .event, .created_at] | @tsv' | sed "s/^/$repo /"
   done
   ```

   Two or more repositories showing `startup_failure` on
   `pull_request_target` workflows in the same window means external:
   **do not churn `.github/workflows/` in response** — there is nothing
   repo-local to fix, and a repin/reguard would add real risk against a
   transient. The repo-local startup_failure classes this repository has
   hit before were permanent (every run for days) and repo-unique (no
   sibling showed the same signature at the same time); a cross-repo
   correlated burst is not that, and duration alone does not convert one
   into the other — the 2026-12-04 window ran for hours across five
   repositories and was still ongoing (no repository change made anywhere)
   at the time this section was written; the recurrence record above
   extends that lower bound to 16:12:26Z in this repository (82/82 runs)
   and past 40 hours org-wide, and the Dec 5-7 extension extends it to
   2026-12-07T00:18:59Z in this repository (199 further runs after the
   16:12:26Z bound, 280 in the patrol script's 76-hour window overall) and
   nearly 100 hours org-wide, which makes it an incident that outlasts a
   normal triage session but is still not evidence of a repo-local fault
   either way, per the same-minute correlation check.
2. **Verify the burst signature** on the failing runs: zero jobs, zero
   check runs, 404 on `gh run view <run-id> --log-failed`. A run with jobs
   and logs that failed at a step is a different problem (use the
   scheduled-workflow section above).
3. **Impact is limited to the privileged-trigger conveniences.** Merge
   safety is unaffected: every merge-gating check in this repository
   (`build-test.yml`, `codeql.yml`, `integration-test.yml`,
   `dashboard-alert-lint.yml`) runs on the `pull_request` event and was
   green on the affected head SHA. What is lost during a burst is the PR
   title-format gate's enforcement, the greeting comment on new PRs, and
   the Copilot PR-automation/ai-fix conveniences; the manual safeguards
   above cover the title gate, and the others re-run on the next matching
   PR event after the transient clears.
4. **Escalate as repo-local only if the sibling check is clean** and the
   same workflows keep failing `startup_failure` on later, different PRs
   while `pull_request`-triggered workflows stay green — then re-triage
   from the #567/#877 playbook (check that any `uses:` pin resolves and the
   caller file parses), or the #940/#968 playbook if the failure follows a
   permissions change.
5. If bursts recur at a rate that materially delays PR processing, an
   automated `startup_failure` detector would need a new workflow or an
   arm in an existing `.github/workflows/` monitor — both need the
   `workflows` permission to land, so park that with an issue rather than
   a direct edit. **The 2026-12-04 event crossed this criterion** (a full
   day at a 100% failure rate: the PR-title gate, greetings, and both
   Copilot conveniences ran on zero PR events, 82/82 runs), so a detection
   proposal is warranted for that day's class even though the response in
   step 2 (no workflow churn) remains correct. Be aware of the constraint
   proven in
   [kubestellar/console-kb#3980](https://github.com/kubestellar/console-kb/issues/3980):
   a `workflow_run`-triggered arm **cannot fire** for this class — GitHub
   never starts a `workflow_run`-triggered run for a source run that
   concluded `startup_failure` (22 post-merge exposures of that arm's
   watch list produced 81 downstream alert runs, all skipped, zero
   issues), so a watch-list-plus-arm edit to an existing monitor cannot
   work. The only viable detector is a scheduled Actions-API patrol (a
   `cron` workflow querying `gh api .../actions/runs?status=startup_failure`
   over a lookback window and filing a deduplicated issue), which also
   lives under `.github/workflows/` and needs the same permission to land.
   It has landed: `.github/workflows/startup-failure-patrol.yml` runs
   daily at 08:13 UTC (offset from build-test's 06:00 and the
   alert-canary's 08:00), delegating the query, window filter,
   pagination and body rendering to the regression-tested
   `scripts/startup_failure_patrol.sh` (`list-runs` and `patrol-body`
   modes; `scripts/__tests__/startup-failure-patrol.*.test.sh`), dedups
   against one open issue titled "Workflow failure: pull_request_target
   startup_failure burst", and labels the auto-filed issue
   `workflow-failure,kind/bug,lifecycle/frozen` so `stale.yml` cannot
   auto-close an unresolved burst tracker. It exits non-zero on a dead
   query so a broken patrol fails loudly rather than reporting a false
   all-clear. A cap-exhausted walk (10 full pages) is fatal the same
   way, not silent ([#1515](https://github.com/kubestellar/kubestellar-mcp/issues/1515),
   the [homebrew-tap #905](https://github.com/kubestellar/homebrew-tap/pull/905)
   contract ported): the API's own `total_count` for the window query
   is compared against the fetched total, and a window the cap cannot
   cover exits 1 with both numbers - re-run with a narrower
   `LOOKBACK_HOURS` after triage, or raise `MAX_PAGES` in the script -
   rather than reporting the newest 1000 runs as the whole burst while
   dropping the oldest half (the runs that establish burst duration).
   `list-runs` also drops every run created before the repository
   Actions policy that allows `pull_request_target` was created (the
   burst cutoff, the console [#25668](https://github.com/kubestellar/console/pull/25668)
   canonical fix this repository's shell copy ports): the earliest
   active enabling policy's `created_at` read from
   `repos/<owner>/<repo>/actions/policies`, falling back to the
   `POLICY_CUTOFF` override and then the recorded activation instant
   `2026-12-09T15:27:20Z`, so a resolved burst's pre-fix history can
   never count as current evidence and re-file a settled issue. The
   policies endpoint is not readable by the repository token the
   patrol runs with (a 403 is the expected live shape), so the
   fallback is loud on stderr, never silent. A window holding only
   pre-policy runs reads as a clean window: the 2026-12-10 08:13 UTC
   slot's re-filing across five sibling repositories (this one
   commented the four 07:38Z residual runs on the open tracker, the
   recorded continuation) was pre-policy history counted as current
   failure, exactly the class the cutoff removes.
   The script also carries two modes the workflow now wires
   (both landed with their regression tests first, via #1494, and wired
   into the workflow by the workflows-capable lane the folded finding
   on the closed
   [#1432](https://github.com/kubestellar/kubestellar-mcp/issues/1432)
   called for):
   `clean-window-body` renders the resolution comment a clean window
   owes the still-open burst tracker (without it, every patrol step is
   skipped on a clean window, so the tracker's close condition below
   waited forever for an all-clear the patrol never delivered), and
   `patrol-summary` emits the single-line
   `PATROL_SUMMARY: {"status","run_count","lookback_hours","action"}`
   outcome record that keeps a clean window, a detected burst and a
   dead query distinguishable in the job log. The workflow's dedup
   check runs on a clean window too (`always() &&` the list step's
   success), so a clean window with an open tracker posts its
   all-clear comment, and a dead query still skips it and reds the job
   through the summary step's `query_error` exit. The script's fourth
   mode, `audit-tracker-closes` (the console-kb spec 9 port, landed
   with its regression tests first via #1502's reopen ask, widened to
   the console-kb #4131 per-close-event contract by #1533), is wired
   in as the "Audit closed burst trackers" step after the
   patrol-summary step: it re-derives the tracker-state close contract
   post-hoc on every patrol run, judging every close each tracker's
   event history carries - including the past closes of a reopened
   tracker, which a closed-only listing cannot see - so the
   collateral closes that cost
   this tracker its count-record continuity four times are observed
   automatically, not only by a lane reading the tracker by hand (the
   Closing the loop section above carries the full contract). The
   script's sixth mode, `select-tracker`
   ([#1543](https://github.com/kubestellar/kubestellar-mcp/issues/1543),
   this repository's instance of the accepted
   console-marketplace#1245 ruling), is the search-then-reduce dedup
   selection the four alerting workflow sites pasted inline
   (this workflow's open-issue check and the alert canary's three
   legs), extracted once so the copies cannot drift: it reads
   `REPOSITORY`/`SEARCH_TITLE`/`LABEL` from the environment, prints
   the selected number on stdout, reduces a multi-match to the oldest
   open tracker with a warning naming every match, and exits 1 on a
   dead or unparseable query so a broken dedup never reads as
   no-open-issue. The mode is wired at every one of the four sites it
   extracted: this workflow's open-issue check (via its step env's
   `SEARCH_TITLE`), the alert canary's patrol-liveness leg (same
   shape), and the canary's notify-failure and staleness legs (whose
   step env carries `LABEL: alert-canary` and whose dynamic titles
   export `SEARCH_TITLE` at call time). Beside the rewiring, the
   copy-identity drift gate `scripts/check_workflow_inline_drift.py`
   (ported from console's #25601, warning-only per the
   console-marketplace#1200 ruling shape) runs in `build-test.yml` so
   a future fifth paste of the block is reported instead of drifting
   silently; its behavior suite is
   `scripts/__tests__/check-workflow-inline-drift.test.py`. The
   patrol's own liveness has its own leg now too
   ([#1536](https://github.com/kubestellar/kubestellar-mcp/issues/1536)):
   `alert-canary.yml`'s "Check startup-failure patrol ran in last 24h"
   step counts the patrol's own runs through the script's
   `patrol-liveness-count` mode and alarms on zero (see the
   Detecting a Failed Scheduled Workflow section's ninth-workflow
   paragraph for the full record). The
   manual check in
   item 2's `gh run list` plus the tracker's
   own dated comments remain the independent backstop for a clean
   window. The
   gap was tracked in
   [#1440](https://github.com/kubestellar/kubestellar-mcp/issues/1440)
   (which supersedes the collateral-closed
   [#1405](https://github.com/kubestellar/kubestellar-mcp/issues/1405),
   shut by PR #1406's closing keyword landing only the docs half).

## Escalation

| Condition | Action |
|-----------|--------|
| Server crashes repeatedly on startup | File a bug at https://github.com/kubestellar/kubestellar-mcp/issues |
| Cluster discovery returns wrong clusters | Verify kubeconfig; file a bug with kubeconfig excerpt (redact credentials) |
| Security concern (credential leak, RBAC bypass) | Follow https://github.com/kubestellar/kubestellar-mcp/blob/main/SECURITY.md |
| Data loss or incorrect drift detection | File a bug with reproducible steps |

**Issue tracker:** https://github.com/kubestellar/kubestellar-mcp/issues  
**Security policy:** https://github.com/kubestellar/kubestellar-mcp/blob/main/SECURITY.md
