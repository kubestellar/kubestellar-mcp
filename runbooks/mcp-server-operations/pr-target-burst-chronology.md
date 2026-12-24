# PR-Target Burst Chronology — the dated record of the 2026-12 incident class

> Part of the [MCP Server Operations Runbook](README.md). This file
> carries the dated, event-by-event record of the `pull_request_target`
> `startup_failure` burst class documented in
> [ci-incidents-and-escalation.md](ci-incidents-and-escalation.md)'s
> "Incident class" section: every `####` section below is a dated
> observation, true as of its date, kept so the class description it
> hangs from stays falsifiable against what actually happened (the
> #1440/#1405 lesson: closed issues and rewritten prose are not
> durable homes for an incident's evidence). The split out of
> ci-incidents-and-escalation.md keeps that file inside its
> file-size-ratchet ceiling while the chronology keeps growing one
> dated record per landing - the growth shape the ratchet exists to
> make deliberate.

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
#### The owner closed the tracker ahead of the clean window, and the all-clear half never fired (2026-12-11, the terminal record)

The two-clock record above waited for the Dec-11 slot; the owner did
not. The owner closed #1502 at 2026-12-11T04:46:23Z with an evidence
comment six seconds earlier
([04:46:17Z](https://github.com/kubestellar/kubestellar-mcp/issues/1502#issuecomment-7610159800),
`clubanderson`:
the burst resolved, the Actions policy gate open, current runs
`success`/`skipped` with zero `startup_failure`, "this issue was held
pending a clean window, which the runs above satisfy") - 3h38m22s
BEFORE the first patrol slot whose lookback reached fully past the
last in-class run. The Dec-11 slot then ran at 2026-12-11T08:24:45 UTC
(run
[48744585630](https://github.com/kubestellar/kubestellar-mcp/actions/runs/48744585630),
`success`) and read exactly the predicted clean window:
`PATROL_SUMMARY`
`{"status":"pass","run_count":"0","lookback_hours":26,"action":"clean-window-no-tracker"}`.
The `clean-window-no-tracker` action is the half of the prediction
that did not survive contact: the "Post clean-window all-clear on the
open tracker" step is gated on `steps.check.outputs.exists == 'true'`,
and the tracker was already closed when the clean window arrived, so
the select-tracker step found no open issue and the all-clear comment
the close contract names was never posted. The incident ended with
the owner's own evidence comment as the only resolution record on the
timeline - which is exactly why the close audit reads the terminal
close as its fifteenth VIOLATION
(`BURST_TRACKER_CLOSE_AUDIT_SUMMARY`
`{"trackers":3,"closes":15,"violations":15}` since the Dec-11 run,
re-verified on the 2026-12-24 slot): the audit accepts only the
`clean-window-body` comment as close evidence, and an owner closing
ahead of the clean window forecloses the comment the contract waits
for. Both clocks in the two-clock record were therefore satisfied in
substance - the burst half by 16:30:17Z Dec 9, the clean-window half
by 08:24:45Z Dec 11 - but only the burst half left the audit-visible
evidence the contract names, because the close landed between them.

**Triage rule for the steady state**: every patrol run since reads
`closes:15,violations:15` at `level:warn` with the audit step exiting
`success`. Fourteen of the fifteen verdicts are the collateral-close
history the Dec-10 record names; the fifteenth (`#1502 closed
2026-12-11T04:46:23Z`) is the terminal owner close this subsection
records. A future responder reading the audit output cannot tell the
terminal close from the collateral ones on the verdict line alone -
the distinguishing evidence is the close's actor and its preceding
comment (an owner evidence comment seconds before, versus a PR-body
keyword or a silent sweep close with no comment) - which is what this
subsection exists to carry. Nothing here weakens the close contract:
the audit is right that the all-clear comment is absent, and right to
keep recording it; the record here is the explanation a responder
needs before acting on a `warn`-level audit that will never clear.
A tracker deliberately closed ahead of its clean window keeps its
terminal verdict for the life of the audit, and that is the contract
working on the facts as they are, not a regression to repair.

