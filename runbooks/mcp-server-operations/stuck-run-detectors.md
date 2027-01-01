# Stuck-run detectors and the canary outcome record

> Part of the [MCP Server Operations Runbook](README.md). This file
> carries the manual-safeguard items for the stuck-run detector
> family and the canary's outcome record; the parent
> [CI-incidents runbook](ci-incidents-and-escalation.md) keeps the
> scheduled-workflow and notification safeguards.

The manual-safeguard items covering the stuck-run detector family
and the alert canary's outcome record, split from
`ci-incidents-and-escalation.md`'s manual safeguards list (the
file-size ratchet's split rule: the landing that added the family's
fourth detector item grew the parent runbook past its seeded
ceiling, so the detector family's items move together, the same
shape the pr-target-burst-chronology split took). The parent list
keeps items 1-11 (the scheduled-workflow and notification
safeguards); this file carries the detector family:

1. **A run that enters `queued` and never starts is invisible to every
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
2. **The alert canary's own run leaves no structured outcome record**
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
     NOTIFY_STATUS=pass NOTIFY_RUN_COUNT=7 \
     STUCK_INPROGRESS_STATUS=clean STUCK_INPROGRESS_RUN_COUNT=0 \
     STUCK_INPROGRESS_ACTION=none CANARY_ACTION=none \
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
   audit-liveness, label-liveness, fold-liveness, stuck,
   event-caller, fold-outcome, stuck-inprogress and
   notify legs each file or comment on a tracker, so a run whose
   stuck, audit, label, event-caller, fold-outcome,
   stuck-inprogress or
   patrol-liveness alarm fired while the
   notify
   window was clean still reads `issue`; extend it the same way
   the patrol
   workflow's `PATROL_ACTION` derivation reads its check/comment/
   issue steps if the alarm branches should distinguish `comment`
   from `issue`). The fold-outcome term is the one this
   paragraph named ahead of its workflow half (kubestellar-mcp#1830):
   the `Check the fold reached main (no armed pre-flight gate)`
   step PR #1822 landed with files-or-comments-on-a-tracker
   semantics but without its `steps.fold-outcome.outcome` term in
   the derivation, so the 2026-12-26 08:03 UTC run filed #1826
   while its record read `"action":"none"` - the invisible-action
   shape this record exists to prevent, in live firing. That term
   landed with kubestellar-mcp#1866, so the derivation now reads
   the fold-outcome step's outcome like every other filing arm's).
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
   **The fold-outcome legs (kubestellar-mcp#1830, the stuck and
   event-caller legs' shape for the fold-outcome window PR #1822
   landed the step for): `FOLD_OUTCOME_STATUS` (vocabulary
   `unknown|clean|pending`, mirroring the fold script's own
   `UNRELEASED_FOLD_SUMMARY` status field - `clean` the gate is
   not armed, `pending` bullets remain under `[Unreleased]` with
   a staged section present, the state the weekly stable's
   Changelog pre-flight reds on) and `FOLD_OUTCOME_ACTION`
   (vocabulary `none|issue|comment|cancel_clean|unknown`, the
   shared arm-leg vocabulary; no sweep exists for the armed-gate
   class, `cancel_clean` is reserved) ride the record after
   `event_caller_action`, before the run-wide `action`, with the
   same absent-measurement `unknown` defaults (never `clean`,
   never `none`), the same fail-fast vocabulary validation, and
   the same status/action cross-checks the sibling pairs carry
   (clean requires `none`; pending requires a filing action,
   never `none` - a pending gate with no action is the
   invisible-action shape this record exists to prevent, and the
   exact shape the 2026-12-26 08:03 UTC run took run-wide when
   its fold-outcome step filed #1826 while the record read
   `"action":"none"`). The status leg has no `query_error`
   member: the fold script's `--check` is offline and
   deterministic (tag existence is probed from the local ref
   store), so the step's only two exit paths are the measured
   clean gate and the pending alarm branch. Both halves are
   wired (this paragraph records it): the mode half reads,
   validates and cross-checks both legs, and the workflow half -
   the `Check the fold reached main (no armed pre-flight gate)`
   step publishing `status`/`fold_outcome_action` outputs on
   every non-error exit path and the `Write canary outcome
   record` step binding `FOLD_OUTCOME_STATUS`/
   `FOLD_OUTCOME_ACTION` from them with `|| 'unknown'`
   defaults - landed with kubestellar-mcp#1870, so every real
   record reads the legs' measured verdicts (clean/none on a
   clean gate, pending plus the filing action on an armed one);
   the absent-measurement `unknown` pair survives only on an
   error path that exits the step before its outputs write.
   **The stuck-inprogress legs (issue [#1865](https://github.com/kubestellar/kubestellar-mcp/issues/1865),
   the fold-outcome legs' shape one window over; the record half
   of the stuck-inprogress window's workflow wiring, refiled
   there after PR #1854's closing keyword orphaned #1853's spec):
   `STUCK_INPROGRESS_STATUS` (vocabulary
   `unknown|clean|detected|query_error` - the count mode's own
   two-line stdout contract, plus the dead-query mapping a failed
   step with no status output derives), `STUCK_INPROGRESS_RUN_COUNT`
   (the anchored `run_count=` line the mode prints) and
   `STUCK_INPROGRESS_ACTION` (vocabulary
   `none|issue|comment|unknown` - no `cancel_clean`: the class has
   no self-heal sweep, because a run whose jobs still run is a
   runner-capacity wait and must not be cancelled, the runbook
   item's own jobs-endpoint discriminator, so no automation-side
   clear exists to record and a mis-binding that tries
   `cancel_clean` fails vocabulary validation instead of passing
   silently) ride the record after `fold_outcome_action`, before
   the run-wide `action`, with the same absent-measurement
   `unknown` defaults (never `clean`, never `0`, never `none`),
   the same fail-fast vocabulary validation, and the same
   status/action and status/count cross-checks the sibling pairs
   carry (clean requires `none` and 0; detected requires a filing
   action, never `none`, and a positive integer; `query_error`
   requires the literal `unknown` pair). The mode half is wired
   (this paragraph records it): the canary-summary mode reads and
   validates all three legs, and the shared
   `STUCK_INPROGRESS_*_VOCABULARY` constants live in
   `patrol-common.sh` beside their siblings. The workflow half -
   the `Check for stuck in_progress runs` step publishing
   `count`/`status`/`stuck_inprogress_action` outputs on every
   non-error exit path and the `Write canary outcome record`
   step binding the three `STUCK_INPROGRESS_*` legs from them
   with `|| 'unknown'` defaults, plus its
   `steps.stuck-inprogress.outcome` term in the `CANARY_ACTION`
   derivation - is wired (landed from
   [#1865](https://github.com/kubestellar/kubestellar-mcp/issues/1865)
   by a workflows-capable lane), so every real record reads a
   measured triple on this window, never the `unknown`
   defaults (an absent measurement, never an all-clear).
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
   holds item 1.
3. **Eight event-triggered reusable-caller workflows sat outside
   every startup-failure detector until the event-caller leg
   landed** (kubestellar-mcp#1712, widened to the seven-member
   class by kubestellar-mcp#1715 after the #1712 review's
   out-of-scope finding and to eight by the tap-#1294-ported
   dispatch widening, the console-kb #4311 /
   kubestellar/console #26039 sibling class, the same finding
   family item 1's stuck-queued detector closed for the
   run-that-never-starts class): `add-help-wanted.yml`,
   `ai-fix.yml`, `assignment-helper.yml`, `copilot-dco.yml`,
   `feedback.yml`, `greetings.yml`, `label-helper.yml` and (since
   the dispatch widening) `copilot-automation.yml` fire on
   `issues`, `issue_comment`, `pull_request` or `workflow_dispatch`
   events and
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
   **Both halves are wired** (#1712, the table widened to seven
   members by #1715 and to eight by the tap-#1294-ported dispatch
   widening): the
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
   (the stuck-legs shape one window over; see item 2's record
   paragraph). The by-hand backstop
   between canary runs:
   ```bash
   REPOSITORY=kubestellar/kubestellar-mcp scripts/startup_failure_patrol.sh event-caller-failure-count
   ```
   A non-zero count is the alarm: read the run's workflow name
   against `EVENT_CALLER_WATCH_TABLE`, open the run from
   `gh api "repos/kubestellar/kubestellar-mcp/actions/runs?status=startup_failure&created=<since>..<until>" --jq '.workflow_runs[] | select(.name as $n | ["Add Help Wanted Label","AI Fix with Copilot","Assignment Helper","Copilot PR Automation","Copilot DCO","Feedback Wanted","Greetings","Label Helper"] | index($n)) | [.id, .name, .created_at, .html_url] | @tsv'`,
   and fix the caller's `uses:` pin or its callee contract (the
   #567/#877 playbook: confirm the reusable exists at the pinned
   SHA before re-pinning). A `startup_failure` run has no jobs and
   no logs, so the evidence is the conclusion itself plus the
   caller's `uses:` line.
4. **A run whose jobs completed while the run-level record never
   closed (`status=in_progress`, `conclusion=null`, forever) is
   invisible to every detector above** (kubestellar-mcp#1865, the
   finished-jobs residue class - the sibling of item 1's
   run-that-never-starts class one status value over, and the
   org-proven instance of it): the canary reads the newest
   scheduled run's `notify` job conclusion, the patrol reads runs
   that *concluded* `startup_failure`, every `notify` job fires on
   a failure conclusion, and item 1's stuck-queued detector
   queries `status=queued` - a run stuck `in_progress` never
   concludes at all and is outside every one of those windows,
   while the liveness legs read each watched workflow's NEWEST
   run's `created_at`, which a stuck `in_progress` run UPDATES, so
   a workflow whose runs stick reads as *alive* to the liveness
   leg. The class is proven real in the org:
   kubestellar/console's Label Helper run
   [30165202220](https://github.com/kubestellar/console/actions/runs/30165202220)
   has sat `status=in_progress`, `conclusion=null` since
   2026-07-25T16:13:43Z while its one and only job completed
   `success` seven seconds after the run was created (jobs
   endpoint: 1 job, started 16:13:45Z, completed 16:13:50Z) - five
   months invisible to every layer of console's own hourly patrol,
   which queries the runs endpoint WITHOUT the status filter and so
   only ever inspects the newest 30 runs (console #26612); a run
   that stops producing newer entries sinks below the default page
   within hours. The class matters most for a PR-gating workflow:
   the check sits in progress forever with green jobs behind it,
   silently blocking the merge with no failure to alert on - and
   unlike the queued zombie it shows a non-null job history, so a
   responder who finds it must read the jobs endpoint before doing
   anything: `GET /actions/runs/RUN-ID/jobs` distinguishes the
   class (jobs completed, often green) from a runner-capacity wait
   (jobs still running), and a run whose jobs are still running
   must NOT be cancelled - that is legitimate work in flight.
   This repository held zero `in_progress` zombies at the mode's
   landing (verified 2026-12-28 against the same server-side
   query), so the coverage is preventive, the same reasoning item
   12's detector and the liveness job used. The detector mode
   (kubestellar-mcp#1865's script half, landed): the
   `stuck-inprogress-count` mode of
   `scripts/startup_failure_patrol.sh` counts runs still
   `in_progress` older than `STUCK_INPROGRESS_THRESHOLD_HOURS`
   (default 6) via the Actions API's server-computed
   `total_count` at `per_page=1` (the window is stated once,
   server-side, in the `created=*..<before>` parameter, so a young
   run legitimately still executing is excluded by the API, not a
   client-side filter; the count is the server's total, so a
   residue set larger than any client page still counts exactly),
   printing `run_count=<N>` plus `status=clean|detected` and
   exiting 0 whether N is zero or non-zero - a non-zero count is
   the detected state and the alarm branch belongs to the caller -
   with exit 1 on a dead query, an unparsable count or a malformed
   threshold, so a dead query can never read as a clean window.
   The by-hand backstop between canary runs:
   ```bash
   REPOSITORY=kubestellar/kubestellar-mcp scripts/startup_failure_patrol.sh stuck-inprogress-count
   ```
   (a non-zero count is the alarm; for each found run, read
   `gh api repos/kubestellar/kubestellar-mcp/actions/runs/RUN-ID/jobs`
   - jobs completed is this class, jobs still running is a
   runner-capacity wait, not this class - and a run confirmed
   stuck can be cancelled by a maintainer with
   `gh api -X POST repos/kubestellar/kubestellar-mcp/actions/runs/RUN-ID/cancel`,
   the one remediation the queued zombie's 409-refused cohort
   cannot reach, because a stuck `in_progress` run's cancel
   endpoint has never been observed to refuse). The canary wires
   the detector mode: the `Check for stuck in_progress runs`
   step in `alert-canary.yml`, between the stuck-queued step and
   the notify-job health step, `if: always()` per the #1590
   independence guard, invokes the mode on every canary run,
   dedups its alarm onto the stable tracker title `Workflow
   failure: run stuck in_progress after its jobs completed`
   through the tested `select-tracker` mode, publishes the
   record's `count`/`status`/`stuck_inprogress_action` outputs
   before any alarm branch, and exits 1 on a detected window
   (the record's `STUCK_INPROGRESS_*` legs, item 13 above, read
   the outputs; PR #1854's closing keyword had orphaned #1853's
   spec, and #1865 refiled and landed the whole wiring), and
   `stuck-inprogress-wiring-doc-drift.test.sh` holds this
   paragraph's caveat to the workflow's actual wiring state in
   both directions (a flipped caveat without the step, or a
   landed step without the flip, reddens the suite).
