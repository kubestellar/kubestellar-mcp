#!/bin/bash
# scripts/startup_failure_patrol.sh - the tested half of the scheduled
# Actions-API patrol for the correlated `pull_request_target`
# `startup_failure` burst class (runbooks/mcp-server-operations/ci-incidents-and-escalation.md,
# "Incident class: correlated startup_failure bursts across all
# pull_request_target workflows", response step 5).
#
# Why this exists: a `workflow_run`-triggered arm can never observe a
# source run that concluded `startup_failure` - GitHub does not start
# the downstream run for such a source (kubestellar/console-kb#3980;
# in this repository, 22 post-merge exposures of the alert watch list
# produced 81 downstream alert runs, all skipped, zero issues) - so no
# watch-list addition to an existing monitor can detect this class.
# The only viable detector is a scheduled workflow querying the Actions
# API over a lookback window, which is what
# .github/workflows/startup-failure-patrol.yml runs. This script is
# its tested half: the query, the window filter and the body rendering live
# here, not inline in the workflow, mirroring how the landed sibling
# implementations in kubestellar/homebrew-tap and
# kubestellar/console-marketplace structure theirs.
#
# Modes:
#   startup_failure_patrol.sh list-runs
#     Queries the Actions API for runs concluded `startup_failure` in
#     this repository, filters to the documented burst class (event
#     `pull_request_target`), to the last LOOKBACK_HOURS hours
#     (default 26, slightly more than a day so a daily patrol never
#     misses a burst that straddles two patrol runs), and to runs
#     created after the repository Actions policy allowing
#     `pull_request_target` was created (the burst cutoff: the
#     earliest active enabling policy's created_at from
#     repos/<owner>/<repo>/actions/policies, falling back to the
#     POLICY_CUTOFF override and then a recorded activation instant,
#     so a resolved burst's pre-fix history can never count as
#     current evidence and re-file a settled issue - the 2026-12-10
#     re-filing of five repositories, the console #25668 canonical
#     fix ported), and prints one TSV line per run:
#     `<run-id>\t<workflow-name>\t<created-at>\t<branch>`.
#     Prints nothing (exit 0) when the window is clean.
#   startup_failure_patrol.sh patrol-body
#     Renders the markdown body for the burst issue from the TSV on
#     stdin (the output of list-runs): the lookback window, the run
#     count, the run table, and the runbook link.
#   startup_failure_patrol.sh clean-window-body
#     Renders the single resolution comment body the workflow posts on
#     the still-open burst-tracking issue when a patrol window comes
#     back clean (run_count == 0): the burst-tracking issue's close
#     condition ("the burst clears and a patrol window reports a clean
#     pass", runbooks/mcp-server-operations/ci-incidents-and-
#     escalation.md's collateral-close section) has no detector without
#     this mode - on a clean window every patrol step is skipped, so
#     the patrol goes silent exactly when the issue is waiting for its
#     all-clear. The body names the clean window, the close condition
#     and this run; closing the issue stays a human act, so an incident
#     is never ended by automation alone.
#   startup_failure_patrol.sh patrol-liveness-count
#     The liveness half of the patrol's own observability (#1536): the
#     patrol is the only detector for the burst class, and every mode
#     above only runs when the patrol itself runs - a patrol that never
#     runs again (GitHub's 60-day scheduled-workflow inactivity
#     auto-disable, a dropped or renamed `schedule:` block, a manual
#     disable in the Actions UI, a cron-parsing regression) leaves the
#     burst class undetected forever while every merge gate stays green,
#     because zero runs produce zero `workflow_run` events, zero gate
#     evaluations and zero signal (the runbook's "self-signaling" claim
#     covers a patrol run that fails, not one that never happens). This
#     mode queries the Actions API for the PATROL WORKFLOW'S OWN runs
#     over a server-side window and prints one `run_count=<N>` line,
#     where N is the API's server-computed `total_count` (the exact
#     total the list-runs cap check reads since #1515 - counting a
#     fetched page can only produce a page count). gh's stderr is kept
#     out of that line (captured to a scratch file and passed back to
#     stderr on success): a gh that exits 0 while warning (rate-limit
#     notices, deprecation warnings) must not make the count
#     multi-line, or the caller's numeric guard reads a healthy patrol
#     as an unparsable total. Any conclusion
#     counts: the patrol's job is to run, whatever it finds. Exit
#     contract: 0 on a successful query whether the count is zero or
#     non-zero (a zero count is the detected state; the alarm branch
#     belongs to the caller), exit 1 on a failed or unparsable query so
#     a dead query can never read as a clean window - the same
#     dead-query-reds-the-detector polarity list-runs, the canary and
#     the close audit all carry. Mirrors the landed sibling modes
#     (homebrew-tap's patrol-canary-run-count #872, console-kb's
#     patrol-canary-run-count #4136); this repository keeps the bash
#     one-file convention, so the mode lives here beside the patrol
#     family it observes. Since #1575 the counted workflow is the
#     LIVENESS_WORKFLOW env var (default the patrol's own file), so
#     the dependency-audit gate - another self-signaling detector
#     whose self-signaling covers a run that fails but not one that
#     never happens - can take the same never-runs watch from the
#     same regression-tested mode.
#   startup_failure_patrol.sh liveness-migration-gap
#     The cron-migration gap observer for the zero-count liveness
#     alarm (issue #1771, the guard #1769 landed inline on the fold
#     leg factored once for all four liveness legs): a zero-count
#     liveness reading is either a real never-runs stop or the
#     one-day gap a cron move leaves when it lands after the day's
#     old slot has passed and before the new slot arrives, and the
#     alarm branch cannot tell them apart on the count alone. This
#     mode compares the LIVENESS_WORKFLOW's newest SCHEDULED run
#     (createdAt) against that workflow file's last change on main
#     (the path-scoped commits API) and prints one
#     `verdict=<gap|stop>` line: gap when the newest run predates
#     the file's last change by LESS than LIVENESS_GAP_MAX_HOURS
#     (default 48; the migration window is one day wide, and issue
#     #1791 bounded it so a workflow whose schedule died at its
#     last file edit cannot read gap forever - the ordering alone
#     disarms the only never-runs detector it has), informational
#     until the next slot carries a run; stop otherwise (the newest
#     run predates the change by the bound or more, the schedule
#     had a window after the change and did not fire, or the
#     workflow has no scheduled run at all). Exit 0 on a
#     successful query with either verdict - the alarm branch
#     belongs to the caller - and exit 1 on a failed or unparsable
#     query or a missing last-change read, so a dead query can never
#     read as a gap (a permanent false informational) or a stop (a
#     swallowed never-runs): the same dead-query-reds-the-detector
#     polarity every mode here carries, applied to the guard.
#   startup_failure_patrol.sh stuck-queued-count
#     The stuck-run observer (#1551, the run-that-never-starts class):
#     counts the repository's workflow runs that are STILL `queued`
#     older than a threshold. No existing detector can see this class -
#     alert-canary reads the newest scheduled run's `notify` job
#     conclusion, list-runs queries runs that CONCLUDED
#     `startup_failure`, patrol-liveness-count counts the patrol's own
#     runs, and every notify job fires on a failure conclusion - a run
#     that never starts has no conclusion, no jobs and no events, so it
#     sits invisible in the Actions tab forever while a PR-gating
#     workflow stuck this way would block its merge with a pending
#     check no gate can red. The live instance: Label Helper run
#     47900771092, created 2026-12-07T19:29:27Z, still `queued` with
#     zero jobs days later (the only non-completed run in this
#     repository's history). This mode queries
#     `repos/<repo>/actions/runs?status=queued&created=*..<before>`
#     (the server-side window excludes legitimately-queued young runs:
#     this repository's queue latency is ~0s, `run_started_at ==
#     created_at` on every recent run, so `STUCK_THRESHOLD_HOURS`
#     defaults to 6, far above any legitimate delay) and prints one
#     `run_count=<N>` line, where N is the API's server-computed
#     `total_count` (the #1515 exact-total mechanism, `per_page=1`).
#     gh's stderr is kept out of that line the same way
#     patrol-liveness-count keeps it (captured to a scratch file,
#     passed back to stderr on success). Exit contract: 0 on a
#     successful query whether the count is zero or non-zero (a
#     non-zero count is the detected state; the alarm branch belongs
#     to the caller), exit 1 on a failed or unparsable query or a
#     non-numeric STUCK_THRESHOLD_HOURS so a dead query can never read
#     as a clean window - the same dead-query-reds-the-detector
#     polarity every patrol mode carries.
#   startup_failure_patrol.sh stuck-queued-cancel
#     The remediation half of the run-that-never-starts class (#1578,
#     the owner-approved self-heal): lists the repository's runs still
#     `queued` older than STUCK_THRESHOLD_HOURS over the SAME
#     server-side created=*..<before> window stuck-queued-count reads
#     (so the detector and the remedy can never disagree about which
#     runs are stuck) and cancels each through the Actions cancel
#     endpoint, printing one `cancelled=<run-id>` line per accepted
#     cancel, one `refused=<run-id>` line per 409 refusal, and a
#     final `cancelled_count=<N>` plus `refused_count=<M>` pair. Only
#     a run with zero jobs is
#     cancelled (#1598, the console #25788/#25790 port): the zero-jobs
#     predicate is the class signature the runbook documents, verified
#     through `actions/runs/<id>/jobs` before each cancel POST, and a
#     run queued with jobs (a runner-capacity problem, not the
#     run-that-never-starts class) is skipped with a
#     `skipped=<run-id> jobs=<n>` line instead; the
#     mode exists because the cancel endpoint is denied to agent
#     tokens (HTTP 403 mode_denied, re-verified on #1578) while the
#     repository's own GITHUB_TOKEN in the scheduled canary job
#     carries actions:write - the automation that detects the zombie
#     is the one identity that can also clear it, which is what the
#     owner's approved direction on #1578 asked for. Idempotent on a
#     gone run (404 counts as done); a 409 is a refusal the server
#     still lists queued (#1599, the console #25804 sibling: the
#     2026-12-13 first record-bearing sweep answered 409 on its one
#     zombie nobody else could have cancelled), counted on its own
#     refused_count leg, never as cancelled.
#     Exit contract: 0 on a clean sweep whether or not anything was
#     cancelled (a non-zero cancelled_count is the self-heal working,
#     a non-zero refused_count is terminal residue the endpoint
#     cannot move - neither is a mode failure), 1 on a failed list query (a dead query must
#     never read as a clean queue), a non-numeric
#     STUCK_THRESHOLD_HOURS or STUCK_CANCEL_MAX_PAGES, any cancel
#     that failed outright, or any jobs pre-check that failed or
#     answered a non-numeric value (a dead measurement is never a
#     skip) - the canary run stays red until every
#     zombie is gone. The page walk is bounded by
#     STUCK_CANCEL_MAX_PAGES (default 10 pages, 100 runs per page);
#     a count beyond the walk is cancelled by later runs, so a
#     partial sweep converges.
#   startup_failure_patrol.sh stuck-queued-residue-count
#     The post-sweep re-measure (issue #1599, the console #25807 and
#     docs #7947 sibling port; the defect the 2026-12-13 canary run
#     49085096806 exposed): the sweep's cancel POST is asynchronous
#     on GitHub's side - a run keeps status=queued until the cancel
#     LANDS, and for runs that never started (zero jobs) the
#     transition can take arbitrarily long or never complete, because
#     the run sits in a terminal-but-immutable state the list
#     endpoint keeps reporting as queued (measured live: this
#     repository's one zombie, Label Helper run 47900771092, answered
#     409 on every sweep attempt yet still read status=queued days
#     later). A re-measure that re-runs stuck-queued-count therefore
#     re-reads the pre-transition state by construction: the sweep
#     refuses the zombie, the count mode re-reads 1, and the tracker
#     body it files is self-contradictory ("cancelled 1 of them and 1
#     remain queued") daily with no end state the canary can reach.
#     This mode reads the SAME server-side window and the SAME
#     bounded page walk the cancel mode reads (so the sweep and the
#     re-measure can never disagree about which runs are in the
#     window) but classifies each run by the sweep's own convergent
#     semantics instead of by the list endpoint's stale status field:
#     a run with zero jobs whose cancel endpoint answers 409 (a
#     refusal the server still lists queued, #1599's terminal-residue
#     class) or 404 (gone) is RESOLVED RESIDUE - printed as
#     `resolved=<run-id> already_refused` / `resolved=<run-id> gone`,
#     not counted; a run with jobs prints `jobs_waiting=<run-id>
#     jobs=<n>` and counts as remaining (the runner-capacity wait
#     #1598 exists to protect, which the tracker body's manual
#     fallback addresses); a live cancel path (any other status) or
#     any query failure counts as remaining too, so the alarm
#     contract is unchanged for anything genuinely actionable. The
#     status rails are anchored to the HTTP status line gh prints
#     (`gh: Conflict (HTTP 409)`), never bare substrings, the same
#     anchoring the cancel mode's #1599 correction carries. Exit
#     contract: prints one `run_count=<N>` line where N is the
#     REMAINING count, exits 0 on a successful walk whether N is zero
#     or non-zero (a resolved window and a detected window are both
#     measured outcomes; the alarm branch belongs to the caller),
#     exits 1 on a failed or unparsable list query, a non-numeric
#     STUCK_THRESHOLD_HOURS or STUCK_CANCEL_MAX_PAGES so a dead
#     re-measure can never read as a resolved window.
#   startup_failure_patrol.sh event-caller-failure-count
#     The event-triggered reusable-caller observer (#1712, widened
#     to the seven-member class by #1715, the console-kb #4311 /
#     console #26039 sibling class, this repository's instance):
#     counts the window's startup_failure runs whose workflow name
#     is in EVENT_CALLER_WATCH_TABLE - the seven workflows
#     (add-help-wanted, ai-fix, assignment-helper, copilot-dco,
#     feedback, greetings, label-helper) that fire on `issues`,
#     `issue_comment` or `pull_request` events and delegate their
#     job bodies to kubestellar/infra reusables at pinned SHAs, so
#     no startup-failure detector this repository runs can see
#     those EVENT-TRIGGERED runs fail at startup: the patrol's
#     burst projection filters to `pull_request_target` (a
#     server-side event filter, the API itself drops an `issues`,
#     `issue_comment` or `pull_request` run before any client sees
#     it), the liveness legs count only scheduled workflows, the
#     notify-job health watch reads only the seven watched
#     scheduled workflows, and the stuck-queued detector counts
#     runs still `queued` (a startup_failure run has CONCLUDED, so
#     it is outside that window too). The class boundary keys on
#     the EVENT, not the workflow's whole trigger set: a workflow
#     that also carries `pull_request_target` (ai-fix, greetings)
#     has those runs counted by the burst projection, but its
#     `issues`-event runs are dropped by the same server-side
#     filter - the #1715 correction, with its own confirmed
#     instances (Greetings run 47900936443 and AI Fix with Copilot
#     run 47900850232, both 2026-12-07T19:3xZ, event=issues,
#     conclusion=startup_failure). A `workflow_run`-triggered arm
#     can never observe a startup_failure source at all (GitHub
#     never starts the downstream run - the console-kb #3980
#     evidence that forced the patrol shape). The class has a
#     confirmed instance here on the original five-member side:
#     assignment-helper runs 47900382094 and 47900949422 (Dec 7
#     19:2xZ, inside the burst window's run), both startup_failure
#     with the zero-jobs signature, found only because a person
#     re-queried the API.
#     One repository-wide runs query over the window with the watch
#     table's name filter riding in the --jq projection (the same
#     split the burst class uses; `?workflow_id=` would need one
#     call per watched workflow), both window ends bounded
#     server-side (`created=<since>..<until>` - an open-ended
#     `created=<since>..*` page serves the repository's NEWEST
#     matching runs, which with hundreds of startup_failure runs on
#     record would serve December Greetings runs on page 1 of a
#     June-window by-hand query and count zero watched names, the
#     exact false clean the mode exists to prevent), prints one
#     `run_count=<N>` line plus one `status=clean|detected` line. A
#     non-zero count is the DETECTED state and still exits 0 (the
#     alarm branch belongs to the caller); exit 1 on a failed or
#     unparsable query, a malformed EVENT_CALLER_WINDOW_HOURS, or a
#     page-cap-exhausted walk (a truncated window must never read
#     as a clean one - the #1515 contract), so a dead query can
#     never read as a clean window. The bounded page walk is the
#     list-runs shape: per_page=100, a partial page ends the walk,
#     and MAX_EVENT_CALLER_PAGES (default 10) full pages with more
#     runs behind them (the API's total_count for the same window)
#     is fatal with both numbers.
#   startup_failure_patrol.sh ensure-label
#     The incident-template labeling half (#1581, #886's unheld
#     follow-up): creates the `kind/incident` label when missing and
#     verifies it is present, printing one
#     `label=kind/incident status=present|absent` line. The Incident
#     Report issue template binds the label in its front matter, and
#     GitHub silently drops a front-matter label that does not exist
#     (the phantom-label defect #886 filed); the drift suite
#     incident-template-label-drift.test.sh holds the template and the
#     label together in both directions, and this mode is the half a
#     workflow token can do - label creation is denied to agent
#     tokens (POST /repos/<repo>/labels is 403 mode_denied) while the
#     repository's own GITHUB_TOKEN in the incident-label-ensure
#     workflow's job (issues: write) is not. Idempotent: the create
#     fails harmlessly when the label already exists and the verify
#     re-read decides the reported state. Exit contract: 0 when the
#     label is present after the attempt (created or already there),
#     1 when it is still absent (check the token's issues: write
#     permission) or the label-list read failed (a dead query must
#     never read as label-present). Optional env: ENSURE_LABEL_NAME
#     (default kind/incident), ENSURE_LABEL_DESCRIPTION (default the
#     docs/severity-levels.md wording), ENSURE_LABEL_COLOR (default
#     d93f0b) - the values #1581's issue body specced.
#   startup_failure_patrol.sh patrol-summary
#     Emits the single-line, machine-readable outcome record for the
#     patrol run itself: `PATROL_SUMMARY:
#     {"status":"pass|burst|query_error","run_count":"0|N|unknown",
#     "lookback_hours":26,"action":"none|issue|comment|clean_window|
#     skipped"}` plus the generic $GITHUB_STEP_SUMMARY table when that
#     variable is set (the same convention check-g204-ledger.sh and
#     check-fuzz-matrix-completeness.sh already use in this repo). The
#     patrol is the only detector for the burst class, so its own
#     outcome record is the one place a silently skipped or failing
#     patrol would otherwise leave nothing grep-able behind: without it
#     a clean window, a detected burst and a dead query are
#     indistinguishable in the job log.
#   startup_failure_patrol.sh canary-summary
#     Emits the single-line, machine-readable outcome record for the
#     ALERT CANARY run itself (#1572, the homebrew-tap #978 /
#     console-kb #4183 class, this repository's instance):
#     `CANARY_SUMMARY:
#     {"patrol_liveness":"unknown|success|failure|cancelled|skipped|
#     query_error","stuck_status":"unknown|clean|stuck|query_error",
#     "stuck_run_count":"unknown|0|N","notify_status":"unknown|pass|
#     failed|stale|query_error","notify_run_count":"unknown|N",
#     "action":"<what the run did>"}` plus the generic
#     $GITHUB_STEP_SUMMARY table when that variable is set (the same
#     convention patrol-summary and check-g204-ledger.sh use here).
#     One canary run measures three detector windows (the
#     patrol-liveness step #1536, the stuck-queued step #1551/#1557
#     and the seven-workflow notify-job health step with its
#     staleness leg), and without this record their outcomes are
#     distinguishable only by reading the whole job log: the alarm
#     branches file issues and exit 1, but a red job with no record
#     still leaves nothing grep-able for a log query or a close
#     audit to consume, and a green run leaves nothing at all. Each
#     leg is an optional env var bound by the workflow half (the
#     `Write canary outcome record` step in alert-canary.yml, which
#     binds every leg from its detector step's outcome or outputs
#     with the `|| 'unknown'` absent-measurement default), defaulting
#     to the literal "unknown" - never "success"/"clean"/"pass"/"0" -
#     so an absent measurement cannot read as a measured-clean
#     window (the tap #978 / kb #4183 absent-measurement polarity).
#     A detected window (a failed patrol-liveness step, a stuck run,
#     a failing or overdue notify job) is the canary DETECTING its
#     class, not a record error: the record carries it and the mode
#     exits 0, because the alarm belongs to the step that filed it -
#     the same polarity patrol-summary's "burst" status carries. A
#     dead query on any leg (the literal "query_error") exits 1
#     after emitting, because the workflow's summary step runs if:
#     always() and is the step that can wash a red out. An
#     out-of-vocabulary bound value exits 1 BEFORE any emission (a
#     partial record is worse than none).
#   startup_failure_patrol.sh audit-tracker-closes
#     The post-hoc close-event observer for the burst-tracking issue's
#     close contract (runbooks/mcp-server-operations/ci-incidents-
#     and-escalation.md's collateral-close section; the console-kb
#     spec 9 port, landed there as #4107/#4120 and in
#     console-marketplace #1250): a closed burst-tracking issue is
#     compliant only when its comment timeline carries the
#     clean-window all-clear the clean-window-body mode renders.
#     Whatever closed the tracker - a PR-body closing keyword, the
#     PR-claim metadata sweep over a merged PR, a Development-side
#     connection, or the silent close with no comment at all (the
#     shape that closed #1472 at 20:21:02Z Dec 7 and #1502 at 11:55:20Z
#     Dec 8, invisible to any comments-list read) - the audit prints
#     one verdict line per close event, `burst-tracker close
#     audit: #<n> closed <at>: OK|VIOLATION - <reason>`, plus the
#     BURST_TRACKER_CLOSE_AUDIT_SUMMARY record. The audit judges every
#     close a tracker's history carries, not only the finally-closed
#     state (#1533, the console-kb #4131 contract): a
#     collateral-closed tracker that a lane reopens returns to
#     state=open and vanishes from the closed-only listing, so an
#     open-state listing is walked beside the closed one (deduped by
#     number) and each tracker's close-event history
#     (repos/{repo}/issues/{n}/events) supplies the close list; a
#     state=closed tracker whose history returns no close events
#     falls back to the listing's closed_at. Both listing walks and
#     the events walk page to their ends with loud page caps (the
#     #1515 polarity rule: a truncated read must never read as a
#     clean audit). Historical violations are reported and exit 0 (recorded
#     facts, not gate regressions); only a failed query exits 1, so a
#     dead query can never read as a clean audit.
#
# Required env vars:
#   REPOSITORY        - e.g. "kubestellar/kubestellar-mcp" (list-runs,
#                       patrol-body, clean-window-body, patrol-summary,
#                       canary-summary, audit-tracker-closes,
#                       patrol-liveness-count, stuck-queued-count,
#                       event-caller-failure-count)
#   PATROL_STATUS     - patrol-summary only: "pass" (query succeeded,
#                       zero in-window runs - a clean window), "burst"
#                       (query succeeded, one or more runs), or
#                       "query_error" (the list step's query failed;
#                       run_count is unknown, never zero - a dead query
#                       must not read as a clean window)
#   RUN_COUNT         - patrol-summary only: the list step's run_count
#                       output (0 for a clean window; for query_error
#                       pass the literal "unknown" so the record cannot
#                       be mistaken for a clean zero)
# Optional:
#   LOOKBACK_HOURS    - lookback window for list-runs / window line in
#                       the body / lookback_hours field in the summary
#                       (default 26)
#   LIVENESS_WINDOW_HOURS - patrol-liveness-count only: the liveness
#                       window in hours (default 24; the patrol is
#                       daily, so 24h is one full slot plus
#                       schedule-jitter slack). A non-numeric value
#                       fails loudly exactly like LOOKBACK_HOURS, for
#                       the same false-all-clear reason: a broken
#                       window computation must not read as a clean
#                       window.
#   LIVENESS_WORKFLOW   - patrol-liveness-count only: the workflow
#                       file whose runs the mode counts (default
#                       startup-failure-patrol.yml, the #1536 shape;
#                       #1575 generalized it so the dependency-audit
#                       gate can take the same never-runs watch
#                       without a second mode). The value must be a
#                       bare `.yml` file name (a path or a non-.yml
#                       name is refused loudly, so a typo'd override
#                       cannot silently count some other workflow).
#   LIVENESS_GAP_MAX_HOURS - liveness-migration-gap only: how far
#                       the newest scheduled run may predate the
#                       workflow file's last change and still read
#                       as the migration gap (default 48; the
#                       migration window is one day wide by
#                       construction, so 48h covers the whole class
#                       with the next slot's jitter). A predating
#                       run older than the bound reads stop - the
#                       never-runs class, issue #1791's bound: the
#                       ordering alone would read gap forever on a
#                       workflow whose schedule died at its last
#                       file edit. A non-numeric value fails loudly
#                       exactly like LIVENESS_WINDOW_HOURS, for the
#                       same false-all-clear reason.
#   STUCK_THRESHOLD_HOURS - stuck-queued-count and stuck-queued-cancel:
#                       how old a run still in `queued` must be before
#                       it counts as stuck (default 6; this
#                       repository's queue latency is ~0s, so 6h is
#                       far above any legitimate delay while still
#                       catching a same-day zombie). A non-numeric
#                       value fails loudly exactly like LOOKBACK_HOURS,
#                       for the same false-all-clear reason.
#   STUCK_CANCEL_MAX_PAGES - stuck-queued-cancel only: the page-walk
#                       bound on the cancel sweep's run listing
#                       (default 10 pages at per_page=100, 1000 runs;
#                       a count beyond the walk is cancelled by later
#                       canary runs, so a partial sweep converges).
#                       A non-numeric value fails loudly exactly like
#                       LOOKBACK_HOURS.
#   EVENT_CALLER_WINDOW_HOURS - event-caller-failure-count only: the
#                       lookback window over the watched workflows'
#                       startup_failure runs (default 26, the same
#                       one-daily-slot-plus-slack shape LOOKBACK_HOURS
#                       uses, so a daily patrol never misses a window
#                       that straddles two patrol runs; independent of
#                       the stuck threshold and the liveness window so
#                       either can move without dragging this one).
#                       A non-numeric value fails loudly exactly like
#                       LOOKBACK_HOURS, for the same false-all-clear
#                       reason: a broken window computation must not
#                       read as a clean window.
#   EVENT_CALLER_MAX_PAGES - event-caller-failure-count only: the
#                       page-walk bound (default 10 pages at
#                       per_page=100). A non-numeric value fails
#                       loudly exactly like LOOKBACK_HOURS.
#   EVENT_CALLER_STATUS - canary-summary only: the canary's
#                       event-caller step's verdict (the
#                       event-caller-failure-count mode's status line
#                       read by the step, or the literal query_error
#                       when the step's query died before any output);
#                       vocabulary unknown|clean|detected|query_error,
#                       default "unknown" - never "clean" (an absent
#                       measurement must not read as a measured-clean
#                       window). Cross-checked against
#                       EVENT_CALLER_RUN_COUNT (clean requires 0,
#                       detected requires a positive integer,
#                       query_error requires the literal "unknown"),
#                       the same pair rule STUCK_STATUS carries.
#   EVENT_CALLER_RUN_COUNT - canary-summary only: the event-caller
#                       step's run count; default "unknown".
#   EVENT_CALLER_ACTION - canary-summary only: what the event-caller
#                       arm did about its window ("none" a measured
#                       clean window that filed nothing, "issue"/
#                       "comment" the alarm branch's filings; no
#                       cancel_clean arm exists - the class has no
#                       sweep, but the word stays in the vocabulary
#                       so the shared arm-leg shape is identical);
#                       vocabulary none|issue|comment|cancel_clean|
#                       unknown, default "unknown" - never "none".
#                       Cross-checked against EVENT_CALLER_STATUS the
#                       same way STUCK_ACTION is against STUCK_STATUS.
#   POLICY_CUTOFF     - list-runs only: ISO-8601 instant used as the
#                       burst cutoff when the repository Actions policy
#                       lookup gives none (the "configurable date"
#                       fallback; unset means the recorded activation
#                       instant 2026-12-09T15:27:20Z). A malformed value
#                       fails the patrol (never silently widens it).
#                       Epoch 0 (1970-01-01T00:00:00Z) legitimately
#                       disables the cutoff for the window-filter tests.
#   GH                - override the gh binary (used by tests)
#   NOW               - override the timestamp line (used by tests)
#   PATROL_RUN_URL    - link to the patrol run itself, appended to the
#                       body when set (used by the workflow)
#   PATROL_ACTION     - patrol-summary only: what the workflow did
#                       about the window ("none" for a clean window
#                       with no open tracking issue, "issue" or
#                       "comment" when a burst issue was filed or
#                       commented on, "clean_window" when the
#                       resolution comment was posted on a still-open
#                       tracking issue, "skipped" when a later step was
#                       skipped after a query error); defaults to
#                       "unknown"
#   PATROL_LIVENESS   - canary-summary only: the canary's
#                       patrol-liveness window (its own run count of
#                       the patrol workflow over a 24h window,
#                       #1536), derived by the workflow half from the
#                       step's outcome plus its status output
#                       (success a measured live window, failure a
#                       detected dead patrol, query_error a failed
#                       query - the derivation the patrol workflow's
#                       own summary step uses); vocabulary
#                       unknown|success|failure|cancelled|skipped|
#                       query_error, default "unknown" -
#                       never "success", so an absent measurement
#                       cannot read as a measured-clean window. An
#                       out-of-vocabulary value exits 1 before any
#                       emission.
#   AUDIT_LIVENESS    - canary-summary only: the canary's
#                       dependency-audit liveness window (its run
#                       count of the dependency-audit workflow over a
#                       24h window, #1575's wiring - the audit-liveness
#                       step binds LIVENESS_WORKFLOW to the audit's
#                       file through the same patrol-liveness-count
#                       mode), read from the step's outcome verbatim
#                       (success a measured live window, failure a
#                       detected dead audit - the step's zero-run
#                       alarm branch - or a failed query, cancelled/
#                       skipped their step outcomes); vocabulary
#                       unknown|success|failure|cancelled|skipped,
#                       default "unknown" - never "success", so an
#                       absent measurement cannot read as a
#                       measured-clean window. An out-of-vocabulary
#                       value exits 1 before any emission.
#   LABEL_LIVENESS    - canary-summary only: the canary's
#                       incident-label-ensure liveness window (its run
#                       count of the incident-label-ensure workflow
#                       over a 24h window, #1624's wiring - the
#                       label-liveness step binds LIVENESS_WORKFLOW to
#                       the label-ensure workflow's file through the
#                       same patrol-liveness-count mode), read from the
#                       step's outcome verbatim (success a measured
#                       live window, failure a detected dead
#                       label-ensure - the step's zero-run alarm
#                       branch - or a failed query, cancelled/skipped
#                       their step outcomes); vocabulary
#                       unknown|success|failure|cancelled|skipped,
#                       default "unknown" - never "success", so an
#                       absent measurement cannot read as a
#                       measured-clean window. An out-of-vocabulary
#                       value exits 1 before any emission.
#   STUCK_STATUS      - canary-summary only: the canary's stuck-queued
#                       step's verdict; vocabulary
#                       unknown|clean|stuck|query_error, default
#                       "unknown" - never "clean"/"0".
#   STUCK_RUN_COUNT   - canary-summary only: the stuck step's run
#                       count; cross-checked against STUCK_STATUS
#                       (clean requires 0, stuck requires a positive
#                       integer, query_error requires the literal
#                       "unknown"), default "unknown".
#   NOTIFY_STATUS     - canary-summary only: the canary's notify-job
#                       health step's derived verdict over the seven
#                       watched workflows (including the staleness
#                       leg); vocabulary unknown|pass|failed|stale|
#                       query_error, default "unknown" - never "pass".
#   NOTIFY_RUN_COUNT  - canary-summary only: the notify-job step's
#                       count of watched workflows it measured (the
#                       seven-workflow watch's healthy pass total);
#                       cross-checked against NOTIFY_STATUS (pass
#                       requires an integer, query_error requires the
#                       literal "unknown"), default "unknown".
#   CANARY_ACTION     - canary-summary only: what the canary run did
#                       about its windows ("none" when every measured
#                       window was clean and no tracker was filed,
#                       "issue" or "comment" when an alarm branch
#                       filed or commented on a tracker - any detector
#                       step's alarm branch, not only the notify leg's
#                       - "skipped" when a later step was skipped
#                       after a query error); defaults to "unknown"
#   STUCK_ACTION       - canary-summary only: what the stuck step's
#                       arm did about its window ("none" a measured
#                       clean window that filed nothing, "issue"/
#                       "comment" the alarm branch's filing,
#                       "cancel_clean" the self-heal sweep's cleared
#                       exit - detected, swept, re-measured zero,
#                       exited green); vocabulary none|issue|comment|
#                       cancel_clean|unknown, default "unknown" -
#                       never "none" (an unbound leg is unmeasured,
#                       not clean). Cross-checked against STUCK_STATUS
#                       (clean requires none or cancel_clean, stuck
#                       requires a filing or sweeping action - never
#                       none - and query_error requires the literal
#                       "unknown"), the same pair rule the counts
#                       carry.
#   UNVALIDATED_ACTION - canary-summary only: what the unvalidated
#                       arm did about its window ("none"/"issue"/
#                       "comment" as above; the unvalidated class has
#                       no sweep - the PR already merged, the runs
#                       cannot start now, so no "cancel_clean");
#                       vocabulary none|issue|comment|unknown,
#                       default "unknown" - never "none".
#
# list-runs exit status: 0 on a successful query whether or not any runs
# were found (an empty window is a clean window, not a failure), 1 on a
# failed query so a dead patrol never reports a false all-clear.
# patrol-body exit status: 0 on success, 1 on missing env var.
# clean-window-body exit status: 0 on success, 1 on missing env var.
# patrol-summary exit status: 0 when PATROL_STATUS is "pass" or
# "burst", 1 on "query_error" or any other value (the record is emitted
# first so the failure is still grep-able, then the exit status carries
# it to the job conclusion for an if: always() step).
# canary-summary exit status: 0 when every bound leg carries a measured
# or detected outcome (the detected states - a failed patrol-liveness
# step, a stuck run, a failing or overdue notify job - are the canary
# detecting its class, not record errors; the alarm belongs to the step
# that filed it), 1 on any leg's "query_error" (the record is emitted
# first so the failure is still grep-able, then the exit status carries
# it to the job conclusion for an if: always() step, which is the step
# that can wash a red out), and 1 on any out-of-vocabulary or
# cross-check-violating binding BEFORE any emission (a partial record
# is worse than none).
# patrol-liveness-count exit status: 0 on a successful query whether the
# count is zero or non-zero (a zero count is the detected state, the
# alarm branch belongs to the caller), 1 on a failed or unparsable query
# or a non-numeric LIVENESS_WINDOW_HOURS, so a dead query can never read
# as a clean window.
# stuck-queued-count exit status: 0 on a successful query whether the
# count is zero or non-zero (a non-zero count is the detected state, the
# alarm branch belongs to the caller), 1 on a failed or unparsable query
# or a non-numeric STUCK_THRESHOLD_HOURS, so a dead query can never read
# as a clean window.
# event-caller-failure-count exit status: 0 on a successful query
# whether the count is zero or non-zero (a non-zero count is the
# detected state, the alarm branch belongs to the caller), 1 on a
# failed or unparsable query, a non-numeric EVENT_CALLER_WINDOW_HOURS
# or EVENT_CALLER_MAX_PAGES, or a page-cap-exhausted walk, so a dead
# or truncated query can never read as a clean window.
# audit-tracker-closes exit status: 0 on a successful audit (clean or
# with historical violations - both are recorded facts), 1 on a failed
# listing, comments or events query, on an unparsable page, on a page
# cap the closed-issue or open-issue listing still fills, on a
# close-event history still full at the events page cap, or on a
# comment page that comes back exactly full (a truncated or
# possibly-truncated read must never read as a clean audit; the #1520
# full-page refusal and the #1533 events-walk extension of it).
#
# Pagination: pages are fetched until one returns fewer than PER_PAGE
# runs (that partial page is the last), capped at MAX_PAGES so a
# pathological result set cannot loop a scheduled job forever. The
# 2026-12-04 burst put 82 in-window runs in this repository and the
# 2026-12-05 recurrence more than that org-wide; a single per_page=100
# page is not a safe ceiling, and the window is ALSO passed server-side
# (created=<since>..*) so a page is bounded to the window by the API
# rather than by newest-first ordering.
#
# A cap-exhausted walk (MAX_PAGES full pages) is FATAL, not silent
# (kubestellar-mcp#1515, the port of homebrew-tap#905): the API's own
# total_count for the same window query is compared against the fetched
# total, and a window the cap cannot cover fails the mode (exit 1) with
# both numbers rather than reporting a truncated burst as the whole
# window - the dropped runs are the oldest ones, which establish burst
# duration. A response carrying no total_count cannot be verified
# either way, so the walk is reported unverified rather than assumed
# complete; no silent path remains.
#
# Stdout-only structured output: no exporter, metrics backend, or
# off-box data flow is added.

# shellcheck disable=SC2016  # literal backtick/markdown strings in single quotes, not variable expansion
set -uo pipefail

mode="${1:-}"
now="${NOW:-$(date -u '+%Y-%m-%d %H:%M UTC')}"
lookback_hours="${LOOKBACK_HOURS:-26}"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=scripts/md_escape.sh
. "$repo_root/scripts/md_escape.sh"

require() {
  local var_name="$1"
  if [ -z "${!var_name:-}" ]; then
    echo "startup_failure_patrol.sh: missing required env var $var_name" >&2
    exit 1
  fi
}

# classify_cancel_status <gh-stderr-text>
# The shared 409/404/other classification behind the cancel mode's
# status rails (issue #1599) and the residue re-measure's cancel probe
# (the console #25807 / docs #7947 sibling port): both modes must read
# the SAME cancel-endpoint answer the same way, or the sweep could
# refuse a run the re-measure reads as still actionable (or vice
# versa), splitting the tracker's record from its own alarm. The rails
# are anchored to the HTTP status line gh prints (`gh: Conflict (HTTP
# 409)`), not bare substrings (the console #25788 optional step 4, the
# docs #7947 port): an unanchored /409|Conflict|already/ shape counted
# ANY error text mentioning "Conflict" - including a live 500 whose
# hint carries the word - as a refusal, silently dropping a failed
# cancel from the sweep's failure count. Only a 409 answer classifies
# as `refused` (a refusal the server still lists queued: terminal
# residue the endpoint cannot move), only a 404 as `gone`, and every
# other answer as `other` (a live cancel path or an outright failure -
# the CALLER owns what that means: the sweep reds, the re-measure
# counts the run as remaining).
classify_cancel_status() {
  case "$1" in
    *"HTTP 409"*)
      printf 'refused\n'
      ;;
    *"HTTP 404"*)
      printf 'gone\n'
      ;;
    *)
      printf 'other\n'
      ;;
  esac
}

# The burst tracker's stable title (the patrol's own dedup key) and the
# clean-window all-clear heading the clean-window-body mode renders.
# Both live here, beside the only two modes that read them, so the
# audit's classification key and the renderer it validates against
# cannot drift apart (the console-kb spec 9 rule: one shared constant,
# cross-pinned by the test suite).
BURST_TRACKER_TITLE="Workflow failure: pull_request_target startup_failure burst"
CLEAN_WINDOW_HEADING="## Clean window: pull_request_target startup_failure burst"

# The canary-summary record's action-leg vocabularies (the mcp #1595
# class, the same shape the patrol-summary mode's PATROL_ACTION
# derivation carries): the record must name what each alarm arm DID,
# not only what it measured. STUCK_ACTION keys on the stuck step's
# outcome; `none` is a MEASURED clean window (the step ran, found
# zero, filed nothing), `issue`/`comment` are the alarm branch's
# filings, `cancel_clean` is the self-heal sweep's cleared exit (the
# step detected, swept, re-measured zero and exited green - a
# measured action, not an absent one), and `unknown` is the unbound
# default. `cancel_clean` is stuck-only: the unvalidated class has no
# sweep (the PR already merged, the runs cannot start now). The
# polarity rule every leg carries applies: `none` is never the
# absent-binding default - an unbound leg reads `unknown`, so a
# dropped binding surfaces as unmeasured, not as an all-clear.
STUCK_ACTION_VOCABULARY="none|issue|comment|cancel_clean|unknown"
UNVALIDATED_ACTION_VOCABULARY="none|issue|comment|unknown"
# The event-caller arm's action leg (#1712, the kb #4311 port, the
# #1595 shape one window over): the same closed vocabulary the stuck
# arm carries, including `cancel_clean` - the class has no sweep, but
# the reserved word keeps the arm's vocabulary identical to the
# shared STUCK_ACTION_VOCABULARY shape the stuck step's binding
# writes, so a future wiring edit cannot mis-bind one for the other
# and pass validation. `none` is a MEASURED clean window (the step
# ran, found zero, filed nothing), `issue`/`comment` the alarm
# branch's filings, `unknown` the unbound default - never `none`.
EVENT_CALLER_ACTION_VOCABULARY="none|issue|comment|cancel_clean|unknown"

# The watch table for the event-caller-failure-count mode (#1712,
# the kb #4311 port, widened to the seven-member class by #1715):
# the seven event-triggered workflows that delegate their entire
# job body to kubestellar/infra reusables at pinned SHAs and whose
# EVENT-TRIGGERED runs sit outside every startup-failure detector
# this repository runs. Two columns, both load-bearing:
#   file - the .github/workflows/<file> the drift suite joins on
#          (a deleted workflow file leaves a stale entry);
#   name - the workflow's top-level `name:` value, the field the
#          Actions API's runs endpoint reports and the mode's --jq
#          projection filters on (NOT the file name: the projection
#          keys on API names, the same split the burst class's
#          server-side event filter established; `?workflow_id=`
#          would need one call per watched workflow).
# Why these seven and not pr-verifier or copilot-automation (the
# other two pull_request_target infra callers): the class boundary
# keys on the EVENT a run fired on, not on the workflow's whole
# trigger set. A workflow whose only event triggers are
# `pull_request_target` (pr-verifier, copilot-automation) has every
# event-driven run inside the patrol's burst projection
# (PATROL_EVENT, event=pull_request_target) and its 26-hour window,
# so list-runs already counts them. But a workflow that ALSO fires
# on `issues` (greetings, ai-fix - both added by #1715) has those
# runs dropped by the same server-side event filter: the burst
# projection's claim over them covers only their
# pull_request_target runs, never their `issues` ones, and the
# notify-job health watch reads only scheduled workflows while the
# liveness legs count the same - the exact four-layer blindness
# #1712 files, which #1712's own analysis originally scoped too
# narrowly by excluding any workflow carrying a
# pull_request_target trigger at all (#1715, the #1712 review's
# out-of-scope finding). The class has confirmed instances in this
# repository on both sides of the widening: assignment-helper runs
# 47900382094 and 47900949422 (2026-12-07T19:2xZ, inside the Dec
# 5-7 burst window's run) both concluded startup_failure with the
# zero-jobs signature and nothing automated filed for either, and
# the #1715 widening's own: Greetings run 47900936443 and AI Fix
# with Copilot run 47900850232 (both 2026-12-07T19:3xZ,
# event=issues, conclusion=startup_failure) sat in the same hole.
# Pinned in BOTH directions by the drift suite
# scripts/__tests__/event-caller-watch-table-drift.test.sh: an
# entry whose file or name no longer matches the workflow tree
# fails, and an eighth event-triggered infra-delegating caller
# whose event runs no other detector covers lands un-enumerated.
EVENT_CALLER_WATCH_TABLE="add-help-wanted.yml|Add Help Wanted Label
ai-fix.yml|AI Fix with Copilot
assignment-helper.yml|Assignment Helper
copilot-dco.yml|Copilot DCO
feedback.yml|Feedback Wanted
greetings.yml|Greetings
label-helper.yml|Label Helper"

# The watch table's name column as a jq JSON array literal, built
# from the table itself (not hand-copied) so the projection's
# membership set cannot drift from the table the drift suite pins.
# The mode inlines this literal into its --jq projection.
EVENT_CALLER_WATCH_NAMES_JQ="$(printf '%s\n' "$EVENT_CALLER_WATCH_TABLE" | awk -F'|' '{printf "%s\"%s\"", (NR>1 ? "," : ""), $2}' | sed 's/^/[/; s/$/]/')"

# The burst class the patrol scopes to (the cutoff's event).
PATROL_EVENT="pull_request_target"
# Fallback burst cutoff (ISO-8601, whole seconds UTC), used only when
# neither the repository's Actions policy API nor POLICY_CUTOFF yields
# an instant: the earliest activation instant recorded for the fleet's
# "Allow pull_request_target for PR automation workflows" policies
# (2026-12-09T15:27:20Z), so a run created before the remediation can
# never re-file a settled burst even on a runner whose token cannot
# read the policies endpoint (this lane's token cannot: the endpoint
# needs an admin-scoped read the repository GITHUB_TOKEN lacks, which
# is why the fallback is loud, not silent).
DEFAULT_POLICY_CUTOFF_ISO="2026-12-09T15:27:20Z"

# policy_cutoff_epoch_ms <gh_bin> <repository>
# Resolves the burst cutoff, in epoch seconds, that list-runs filters
# the window against (the console #25668 canonical fix, ported to this
# shell copy). Resolution order:
#   1. Policy activation (primary): read
#      repos/<owner>/<repo>/actions/policies, then each policy's detail
#      for its allowed_events, and take the EARLIEST created_at among
#      active policies that allow $PATROL_EVENT. Earliest, not latest,
#      so a later enabling policy cannot push the cutoff past genuine
#      post-activation failures.
#   2. POLICY_CUTOFF env (fallback 1): an ISO-8601 instant. A malformed
#      value fails the patrol (exit 1) instead of widening the window -
#      reading it as "no cutoff" would re-open the re-filing bug, the
#      same contract LOOKBACK_HOURS carries.
#   3. DEFAULT_POLICY_CUTOFF_ISO (fallback 2), logged on stderr because
#      a silent fallback would hide a token-permission change that
#      quietly pins the cutoff to the built-in default.
# The policy lookup is best-effort BY DESIGN: the policies endpoint is
# not readable by the repository token the patrol runs with (a 403 is
# the expected live shape), so a failed lookup falls back loudly and
# the patrol still runs with the recorded instant - it never widens the
# window and never dies on the 403.
policy_cutoff_epoch_ms() {
  local gh_bin="$1" repository="$2" policy_ids detail_tsv earliest_ms ms
  earliest_ms=""
  # The list projection emits one line per policy: `id\tcreated_at`.
  # A failed or unparsable lookup is NOT fatal here (the policies
  # endpoint needs an admin-scoped read the repository token lacks, so
  # a 403 is the expected live shape on the runner): the fallbacks
  # below carry the window, loudly.
  if policy_ids="$("$gh_bin" api "repos/${repository}/actions/policies" \
      --jq '(.policies // []) | map([(.id | tostring), (.created_at // "")] | @tsv) | .[]' 2>/dev/null)"; then
    # Walk each policy's detail for its allowed_events (the list
    # endpoint omits the rules array, where the allow-list lives). The
    # detail projection emits one line per rule that allows the event:
    # `created_at\tenforcement` - so a policy without an allowing
    # restrict_action_events rule contributes no line at all.
    while IFS="$(printf '\t')" read -r policy_id _list_created; do
      [ -n "$policy_id" ] || continue
      # One detail read per policy: the projection emits exactly one
      # `created_at	enforcement	allows` line, where the third field
      # is the event name ONLY when a restrict_action_events rule's
      # allow-list names it (the collected stream is empty otherwise,
      # and join of an empty array is the empty string), so a policy
      # that does not allow the event still yields a parseable line
      # with an empty third field.
      detail_tsv="$("$gh_bin" api \
        "repos/${repository}/actions/policies/${policy_id}" \
        --jq "[.created_at, .enforcement, ([(.rules // []) | map(select(.type == \"restrict_action_events\") | (.parameters.allowed_events // []) | .[]) | .[] | select(. == \"${PATROL_EVENT}\")] | join(\"\"))] | @tsv" 2>/dev/null || true)"
      if [ -n "$detail_tsv" ]; then
        local pol_created pol_enforcement allows
        pol_created="$(printf '%s' "$detail_tsv" | cut -f1)"
        pol_enforcement="$(printf '%s' "$detail_tsv" | cut -f2)"
        allows="$(printf '%s' "$detail_tsv" | cut -f3)"
        if [ "$pol_enforcement" = "active" ] && [ "$allows" = "$PATROL_EVENT" ]; then
          ms="$(date -u -d "$pol_created" +%s 2>/dev/null)" || ms=""
          if [ -n "$ms" ] && [ "$ms" -gt 0 ] 2>/dev/null; then
            if [ -z "$earliest_ms" ] || [ "$ms" -lt "$earliest_ms" ]; then
              earliest_ms="$ms"
            fi
          fi
        fi
      fi
    done <<EOF3
$(printf '%s\n' "$policy_ids")
EOF3
  else
    echo "startup_failure_patrol.sh: list-runs: policy lookup failed for repo=${repository}; falling back to POLICY_CUTOFF / ${DEFAULT_POLICY_CUTOFF_ISO}" >&2
  fi
  if [ -n "$earliest_ms" ]; then
    printf '%s\n' "$earliest_ms"
    return 0
  fi
  # Loud in both fallback arms: a silent one would hide a token change
  # or a policy edit that quietly pins the cutoff to the fallback.
  if [ -z "${POLICY_CUTOFF:-}" ]; then
    echo "startup_failure_patrol.sh: list-runs: no active policy allows ${PATROL_EVENT} in repo=${repository}; using the recorded activation instant ${DEFAULT_POLICY_CUTOFF_ISO}" >&2
  else
    echo "startup_failure_patrol.sh: list-runs: no active policy allows ${PATROL_EVENT} in repo=${repository}; falling back to POLICY_CUTOFF / ${DEFAULT_POLICY_CUTOFF_ISO}" >&2
  fi
  if [ -n "${POLICY_CUTOFF:-}" ]; then
    # A parse failure is the only invalid shape: epoch 0 (1970-01-01) is
    # a legitimate "disable the cutoff" value the window-filter tests
    # use, so emptiness (not smallness) is the refusal condition.
    ms="$(date -u -d "${POLICY_CUTOFF}" +%s 2>/dev/null)" || ms=""
    case "$ms" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: invalid POLICY_CUTOFF '${POLICY_CUTOFF}' (expected an ISO-8601 instant)" >&2
        printf 'invalid\n'
        return 0
        ;;
    esac
    printf '%s\n' "$ms"
    return 0
  fi
  date -u -d "${DEFAULT_POLICY_CUTOFF_ISO}" +%s
}

case "$mode" in
  list-runs)
    require REPOSITORY
    # A non-numeric LOOKBACK_HOURS makes both `date -u -d` calls fail
    # silently (since_iso/since_epoch come back empty), the API answers
    # the empty `created=..*` window with total_count: 0, and the patrol
    # reports a clean window it never checked: a false all-clear, the
    # exact failure the exit-1 contract exists to prevent. Fail loudly
    # instead.
    case "$lookback_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: LOOKBACK_HOURS must be a positive integer (got '${lookback_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    PER_PAGE=100
    MAX_PAGES=10
    since_iso="$(date -u -d "${lookback_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"

    # The burst cutoff (the console #25668 canonical fix, ported): a run
    # created before the repository Actions policy that allows
    # `pull_request_target` existed cannot evidence a current failure
    # and must not count toward a burst. The 2026-12-10 re-filing was
    # exactly this shape: each sibling's patrol re-filed a settled burst
    # because its 26-hour lookback still held runs created 15:01-15:14Z
    # Dec 9, before the policy (ids 28092-28097) existed at 15:27Z.
    # Pre-fix history was being counted as current failure. Resolution
    # order (see policy_cutoff_epoch_ms above): the policy API's earliest
    # active enabling created_at; then POLICY_CUTOFF; then the recorded
    # activation instant. Resolved BEFORE the walk so the policy reads
    # do not interleave with the run pages. Every burst step downstream
    # is gated on run_count != '0', so filtering the runs in the loop
    # below makes "at least one post-policy startup_failure before
    # filing" hold by construction - a window of only pre-policy runs
    # reads as a clean window.
    # The malformed-POLICY_CUTOFF exit inside the helper cannot cross
    # the command substitution, so the helper prints the literal
    # "invalid" marker for that case and the caller fails the mode.
    cutoff_epoch="$(policy_cutoff_epoch_ms "$gh_bin" "$REPOSITORY")"
    if [ "$cutoff_epoch" = "invalid" ]; then
      exit 1
    fi
    runs_json=""
    page=1
    window_total=""
    fetched_total=0
    while [ "$page" -le "$MAX_PAGES" ]; do
      page_json=""
      # No quotes around the command substitution, and 2>&1 inside it so a
      # failed query's error text is captured in page_json. A failure is
      # fatal: the patrol must not report a false all-clear.
      #
      # The projection emits the page's own bookkeeping before the run
      # lines: `# page_runs <n>` (this page's in-class run count, after
      # the server-side event filter, so the stop condition compares
      # like with like) and, when the API response carries it,
      # `# window_total <n>` (the server-computed total_count for the
      # same window query, read by the cap check below). Both are
      # stripped from the page before the runs are appended.
      if ! page_json="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=startup_failure&event=pull_request_target&created=${since_iso}..*&per_page=${PER_PAGE}&page=${page}" \
        --jq '(if .total_count then "# window_total " + (.total_count | tostring) else empty end),
              (.workflow_runs
              | (. | length | "# page_runs " + tostring),
                (map([(.id | tostring), .name, .created_at, .head_branch // ""] | @tsv)
                | .[]))' 2>&1)"; then
        echo "startup_failure_patrol.sh: list-runs: gh api failed for repo=${REPOSITORY} page=${page}: ${page_json}" >&2
        exit 1
      fi
      # Marker lines are pagination bookkeeping, not runs: read them,
      # then strip them from the page before appending.
      page_lines="$(printf '%s\n' "$page_json" | sed -n 's/^# page_runs //p')"
      page_window_total="$(printf '%s\n' "$page_json" | sed -n 's/^# window_total //p')"
      if [ -n "$page_window_total" ]; then
        window_total="$page_window_total"
      fi
      # In-class runs collected so far, summed per page (page_lines is
      # the current page's in-class count): this is the number the cap
      # check below compares against the API's total_count, so it must
      # count every fetched page exactly once.
      fetched_total=$(( fetched_total + ${page_lines:-0} ))
      runs_json="${runs_json}$(printf '%s\n' "$page_json" | grep -v '^# \(page_runs\|window_total\) ')
"
      if [ "${page_lines:-0}" -lt "$PER_PAGE" ]; then
        break
      fi
      page=$((page + 1))
    done
    # The cap must not truncate silently (kubestellar-mcp#1515, the
    # port of homebrew-tap#905): when the walk consumed MAX_PAGES full
    # pages without a partial one, the window may hold more runs than
    # were fetched. The API's total_count (the same server-computed
    # field the tap's canary-run-count mode reads since its #903) is
    # the exact in-window in-class total, so when it exceeds the
    # fetched total the mode fails loudly with both numbers instead of
    # reporting a truncated window as complete - the burst body's
    # counts, the workflow's run_count and the PATROL_SUMMARY record
    # would all otherwise carry a ceiling as if it were the window. A
    # stub or API variant that omits total_count cannot be checked
    # this way; the walk is then reported unverified rather than
    # assumed complete, so no silent path remains either way.
    if [ "$page" -gt "$MAX_PAGES" ]; then
      # A non-numeric total_count marker (corrupt response, stub drift)
      # must not crash the comparison: treat it as absent so the
      # unverified-capped branch below reports it rather than a bash
      # arithmetic error mid-diagnostic.
      case "$window_total" in
        ''|*[!0-9]*) window_total="" ;;
      esac
      if [ -n "$window_total" ] && [ "$window_total" -gt "$fetched_total" ]; then
        echo "startup_failure_patrol.sh: list-runs: page cap truncated the window for repo=${REPOSITORY}: the API reports ${window_total} startup_failure pull_request_target runs since ${since_iso} but the ${MAX_PAGES}-page walk fetched only ${fetched_total}; raise MAX_PAGES (currently ${MAX_PAGES} pages x ${PER_PAGE} runs) so the patrol reports the whole window - the burst class's oldest runs, which establish burst duration, are the ones a cap drops first (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
      if [ -z "$window_total" ]; then
        echo "startup_failure_patrol.sh: list-runs: page cap reached for repo=${REPOSITORY} and the API response carried no total_count to verify the window against: fetched ${fetched_total} runs in ${MAX_PAGES} full pages; raise MAX_PAGES (currently ${MAX_PAGES} pages x ${PER_PAGE} runs) or verify the window total by hand - a capped walk must not report a truncated window as complete (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
    fi
    # Defense-in-depth window filter: the created= parameter already
    # bounds the server-side result, but the client-side datediff loop
    # keeps LOOKBACK_HOURS exactly authoritative (tests override it
    # without their fixtures caring) and guards against clock skew
    # between the runner and the API's created timestamps.
    since_epoch="$(date -u -d "${lookback_hours} hours ago" +%s)"
    while IFS="$(printf '\t')" read -r run_id wf_name created_at branch; do
      [ -n "$run_id" ] || continue
      created_epoch="$(date -u -d "$created_at" +%s 2>/dev/null)" || continue
      if [ "$created_epoch" -ge "$since_epoch" ] && \
         [ "$created_epoch" -ge "$cutoff_epoch" ]; then
        printf '%s\t%s\t%s\t%s\n' "$run_id" "$wf_name" "$created_at" "$branch"
      fi
    done <<EOF2
$runs_json
EOF2
    ;;
  patrol-body)
    require REPOSITORY
    printf '## pull_request_target startup_failure burst\n\n'
    printf 'The scheduled Actions-API patrol found `pull_request_target` workflow runs that concluded `startup_failure` in the last %s hours.\n\n' "$lookback_hours"
    printf '| Detail | Value |\n'
    printf '|--------|-------|\n'
    printf '| **Repository** | `%s` |\n' "$REPOSITORY"
    printf '| **Detected** | %s |\n' "$now"
    if [ -n "${PATROL_RUN_URL:-}" ]; then
      printf '| **Patrol run** | %s |\n' "$PATROL_RUN_URL"
    fi
    printf '\n'
    run_count=0
    branch_summary=""
    while IFS="$(printf '\t')" read -r run_id wf_name created_at branch; do
      [ -n "$run_id" ] || continue
      if [ "$run_count" -eq 0 ]; then
        printf '| Run | Workflow | Created | Branch |\n'
        printf '|-----|----------|---------|--------|\n'
      fi
      # wf_name and branch are escaped: both can carry markdown
      # metacharacters, and branch is attacker-chosen via a PR source
      # branch (Git ref-name rules allow backticks, pipes, brackets,
      # <, > and &). run_id and created_at come from the API and are
      # inert.
      printf '| [%s](https://github.com/%s/actions/runs/%s) | %s | %s | `%s` |\n' \
        "$run_id" "$REPOSITORY" "$run_id" "$(md_escape_field "$wf_name")" \
        "$created_at" "$(md_escape_field "$branch")"
      run_count=$((run_count + 1))
      if ! grep -qxF "$branch" <<< "$branch_summary"; then
        branch_summary="${branch_summary}${branch}
"
      fi
    done
    branch_count="$(printf '%s' "$branch_summary" | grep -c .)"
    printf '\n**%s run(s) across %s branch(es).**\n\n' \
      "$run_count" "$branch_count"
    printf 'Follow the incident-class section of the MCP Server Operations runbook (https://github.com/%s/blob/main/runbooks/mcp-server-operations/ci-incidents-and-escalation.md#incident-class-correlated-startup_failure-bursts-across-all-pull_request_target-workflows): correlate across sibling repositories before changing anything, verify the burst signature, and do not change any `.github/workflows/` file in response to a sibling-correlated burst.\n\n' "$REPOSITORY"
    printf -- '---\n'
    printf '*This issue was automatically created by the startup-failure patrol workflow.*\n'
    ;;
  clean-window-body)
    # The resolution half of the burst-tracking issue's close condition:
    # the burst half was always covered (the steps above), but "and a
    # patrol window reports a clean pass" (the runbook's
    # collateral-close section) had no detector - on a clean window
    # every one of those steps is skipped, so the issue waited forever
    # for an all-clear the patrol never delivered. The workflow calls
    # this mode from its clean-window resolution step (run_count == 0 &&
    # an open dedup issue exists) and posts the body as one comment.
    # The issue is not closed here: a human closes it with this
    # evidence, keeping a person in the loop on ending an incident.
    # Mirrors the landed kubestellar/homebrew-tap implementation
    # (clean-window-body mode, PR #879), the hardened sibling this
    # patrol's script half was cut from.
    require REPOSITORY
    printf '## Clean window: pull_request_target startup_failure burst\n\n'
    printf 'The scheduled Actions-API patrol found **zero** `pull_request_target` workflow runs that concluded `startup_failure` in the last %s hours.\n\n' "$lookback_hours"
    printf '| Detail | Value |\n'
    printf '|--------|-------|\n'
    printf '| **Repository** | `%s` |\n' "$REPOSITORY"
    printf '| **Clean window reported** | %s |\n' "$now"
    if [ -n "${PATROL_RUN_URL:-}" ]; then
      printf '| **Patrol run** | %s |\n' "$PATROL_RUN_URL"
    fi
    printf '\n'
    printf "This is the close condition this issue was waiting on: the runbook's collateral-close section keeps the auto-filed burst issue open until the burst clears **and** a patrol window reports a clean pass. Both halves now hold: the burst steps of the patrol stopped firing, and this run's %s-hour lookback found no in-class run.\n\n" "$lookback_hours"
    printf "A maintainer can close this issue with this comment as the evidence (the patrol deliberately does not close it itself, so ending an incident stays a human act). If the burst recurs, the patrol files or comments on this issue again within its next %s-hour window.\n\n" "$lookback_hours"
    printf -- '---\n'
    printf '*This comment was automatically created by the startup-failure patrol workflow.*\n'
    ;;
  patrol-summary)
    # The single-line, machine-readable outcome record for the patrol
    # run itself, emitted on every exit path (the workflow calls this
    # from an if: always() final step). Without it a clean window, a
    # detected burst and a dead query are indistinguishable in the job
    # log: the patrol is the ONLY detector for this burst class (see
    # the workflow header), so its own outcome record is the one place
    # a silently skipped or failing patrol would otherwise leave
    # nothing grep-able behind. run_count keeps its caller-given form -
    # 0 for a clean window, N for a burst, or the literal "unknown"
    # after a failed query - and is forced through the string type so
    # "unknown" cannot be read as a clean zero by anything parsing the
    # record numerically. The key order is the stable grep marker.
    # A query_error (or an unexpected status value) must not read as a
    # passing patrol: the record is emitted first (so the failure is
    # still grep-able), then the exit status carries it to the job
    # conclusion. Mirrors the landed kubestellar/homebrew-tap
    # implementation (patrol-summary mode via its lib_emit_summary.sh,
    # PR #845); this repository has no shared emit-summary lib, so this
    # mode owns its one-line JSON emission itself.
    require REPOSITORY
    require PATROL_STATUS
    require RUN_COUNT
    printf 'PATROL_SUMMARY: {"status":"%s","run_count":"%s","lookback_hours":%s,"action":"%s"}\n' \
      "$PATROL_STATUS" "$RUN_COUNT" "$lookback_hours" "${PATROL_ACTION:-unknown}"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Patrol summary\n\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| status | run_count | lookback_hours | action |\n' >> "$GITHUB_STEP_SUMMARY"
      printf '|--------|-----------|----------------|--------|\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| %s | %s | %s | %s |\n' \
        "$PATROL_STATUS" "$RUN_COUNT" "$lookback_hours" "${PATROL_ACTION:-unknown}" \
        >> "$GITHUB_STEP_SUMMARY"
    fi
    if [ "$PATROL_STATUS" != "pass" ] && [ "$PATROL_STATUS" != "burst" ]; then
      exit 1
    fi
    ;;
  canary-summary)
    # The single-line, machine-readable outcome record for the ALERT
    # CANARY run itself (#1572, the homebrew-tap #978 / console-kb
    # #4183 class, this repository's instance): the canary measures
    # five detector windows a run - the patrol-liveness window (its
    # `Check startup-failure patrol ran in last 24h` step, #1536), the
    # audit-liveness window (its `Check dependency-audit ran in last
    # 24h` step, #1575's wiring), the label-liveness window (its
    # `Check incident-label-ensure ran in last 24h` step, #1624's
    # wiring), the stuck-queued window (its
    # `Check for stuck queued runs` step, #1551/#1557's wiring) and
    # the notify-job window (its
    # `Check notify job health on recent scheduled runs` step, the
    # seven-workflow watch with the staleness leg) - but a run leaves
    # only its per-step echo lines behind, so a green window, a
    # detected dead patrol / dead audit / dead label-ensure / stuck
    # run / failing notify
    # job (the alarm branches file issues and exit 1) and a dead
    # query are distinguishable only by reading the whole job log.
    # This mode is the script half of the canary's matching record,
    # the same two-half shape the patrol's own patrol-summary mode
    # took; the workflow half landed on the same branch:
    # alert-canary.yml's `Write canary outcome record` step (an
    # `if: always()` final step) invokes this mode with each detector
    # window's outcome or outputs bound from its step, and the
    # runbook's canary section (manual safeguard item 13) records the
    # landed wiring. The PATROL_LIVENESS binding derives query_error
    # from the liveness step's outcome plus its status output (see
    # below), and CANARY_ACTION keys on every filing step's outcome,
    # not only the notify step's.
    #
    # The polarity rules (the tap #978 / kb #4183 shape, the same
    # rules patrol-summary carries applied to every leg):
    #   - an UNBOUND leg defaults to the literal "unknown", never
    #     "pass"/"clean"/"0" - an absent measurement must not read as
    #     a measured-clean window (a future workflow edit that drops
    #     an env binding must surface as unknown, not as an
    #     all-clear; run_count and notify_run_count keep the string
    #     type so "unknown" cannot be read as a clean zero by
    #     anything parsing the record numerically);
    #   - a DETECTED window is not a canary-record error: a dead
    #     patrol (patrol_liveness "failure"), a dead audit
    #     (audit_liveness "failure"), a dead label-ensure
    #     (label_liveness "failure"), a stuck run
    #     (stuck_status "stuck") or a failing/overdue notify job
    #     (notify_status "failed" or "stale") is the canary DETECTING
    #     its class (that step files its own tracker and exits 1
    #     itself); the record carries it at info level and this mode
    #     exits 0 - the alarm belongs to the step that filed it, the
    #     same polarity patrol-summary's own "burst" status carries;
    #   - a DEAD QUERY on any leg (patrol_liveness/stuck_status/
    #     notify_status "query_error") is the one recorded error: the
    #     record is emitted first (so the failure is still
    #     grep-able), then the exit status carries it to the job
    #     conclusion for an if: always() step - a step that runs
    #     after a red alarm branch must not wash that red out;
    #   - an OUT-OF-VOCABULARY bound value fails BEFORE any emission
    #     (a partial record is worse than none - it reads as a run
    #     that happened), the same fail-fast contract the required-env
    #     guard carries.
    #
    # The five leg vocabularies are the step-outcome sets their
    # workflow steps produce: patrol_liveness reads a DERIVATION over
    # steps.<patrol-liveness>.outcome and its status output
    # (success|failure|cancelled|skipped are GitHub Actions step
    # outcomes, and the workflow half derives query_error the same
    # way the patrol workflow's summary step derives it from
    # steps.list.outcome - a failed liveness step with no status
    # output is a dead query, with status dead a detected dead
    # patrol); audit_liveness reads its step's outcome verbatim
    # (success|failure|cancelled|skipped - the audit-liveness step
    # has no status output to derive from, and its alarm branch is
    # the only failure path after a successful query); label_liveness
    # reads its step's outcome verbatim too (the same shape, #1624's
    # wiring - the label-liveness step has no status output to derive
    # from, and its zero-run alarm branch is the only failure path
    # after a successful query); stuck_status
    # reads the stuck step's own status output
    # (clean|stuck|query_error);
    # notify_status reads the notify-job step's derived verdict
    # (pass|failed|stale|query_error). The key order is the stable
    # grep marker. Mirrors the landed sibling implementations
    # (homebrew-tap's canary-summary mode via its lib_emit_summary.sh,
    # PR #839 script half / #972 wiring, extended by #979; this
    # repository has no shared emit-summary lib, so the mode owns its
    # one-line JSON emission itself, the same as patrol-summary).
    require REPOSITORY
    canary_patrol_liveness="${PATROL_LIVENESS:-unknown}"
    canary_audit_liveness="${AUDIT_LIVENESS:-unknown}"
    canary_label_liveness="${LABEL_LIVENESS:-unknown}"
    canary_fold_liveness="${FOLD_LIVENESS:-unknown}"
    canary_stuck_status="${STUCK_STATUS:-unknown}"
    canary_stuck_run_count="${STUCK_RUN_COUNT:-unknown}"
    canary_notify_status="${NOTIFY_STATUS:-unknown}"
    canary_notify_run_count="${NOTIFY_RUN_COUNT:-unknown}"
    canary_stuck_action="${STUCK_ACTION:-unknown}"
    canary_unvalidated_action="${UNVALIDATED_ACTION:-unknown}"
    canary_event_caller_status="${EVENT_CALLER_STATUS:-unknown}"
    canary_event_caller_run_count="${EVENT_CALLER_RUN_COUNT:-unknown}"
    canary_event_caller_action="${EVENT_CALLER_ACTION:-unknown}"
    # Fail-fast vocabulary validation, before any emission: a
    # mis-bound value must not print a record that reads as a run
    # that happened. Each leg's vocabulary is the union of its
    # workflow step's own outcome vocabulary plus the "unknown"
    # default (an unbound leg) - never a second silent default.
    case "$canary_patrol_liveness" in
      unknown|success|failure|cancelled|skipped|query_error) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: PATROL_LIVENESS must be one of unknown|success|failure|cancelled|skipped|query_error (got '${canary_patrol_liveness}')" >&2
        exit 1
        ;;
    esac
    # The audit-liveness leg (#1575's record half): its step has no
    # status output to derive query_error from (the patrol-liveness
    # step's derivation reads its own status output; the audit step's
    # zero-run alarm is the only failure path after a successful
    # query, so the step outcome alone separates the measured window
    # from the detected one, and a dead query that reds the step
    # reads failure here exactly as the step-outcome vocabulary
    # carries it). The vocabulary is the GitHub Actions step-outcome
    # set plus the unknown default, the same set the patrol leg's
    # non-derived members carry.
    case "$canary_audit_liveness" in
      unknown|success|failure|cancelled|skipped) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: AUDIT_LIVENESS must be one of unknown|success|failure|cancelled|skipped (got '${canary_audit_liveness}')" >&2
        exit 1
        ;;
    esac
    # The label-liveness leg (#1624's record half): the same shape as
    # the audit-liveness leg above - its step has no status output to
    # derive query_error from, and its zero-run alarm is the only
    # failure path after a successful query, so the step outcome
    # alone separates the measured window from the detected one. The
    # vocabulary is the GitHub Actions step-outcome set plus the
    # unknown default, the same set the audit leg carries.
    case "$canary_label_liveness" in
      unknown|success|failure|cancelled|skipped) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: LABEL_LIVENESS must be one of unknown|success|failure|cancelled|skipped (got '${canary_label_liveness}')" >&2
        exit 1
        ;;
    esac
    # The fold-liveness leg (#1676's workflow half record): the same
    # shape as the label-liveness leg above - its step has no status
    # output to derive query_error from, and its zero-run alarm is
    # the only failure path after a successful query, so the step
    # outcome alone separates the measured window from the detected
    # one. The vocabulary is the GitHub Actions step-outcome set plus
    # the unknown default, the same set the label leg carries.
    case "$canary_fold_liveness" in
      unknown|success|failure|cancelled|skipped) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: FOLD_LIVENESS must be one of unknown|success|failure|cancelled|skipped (got '${canary_fold_liveness}')" >&2
        exit 1
        ;;
    esac
    case "$canary_stuck_status" in
      unknown|clean|stuck|query_error) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: STUCK_STATUS must be one of unknown|clean|stuck|query_error (got '${canary_stuck_status}')" >&2
        exit 1
        ;;
    esac
    case "$canary_notify_status" in
      unknown|pass|failed|stale|query_error) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: NOTIFY_STATUS must be one of unknown|pass|failed|stale|query_error (got '${canary_notify_status}')" >&2
        exit 1
        ;;
    esac
    # The stuck arm's action leg (mcp #1595, the console #25766 / docs
    # #7932 sibling class): the record names what the arm DID, not
    # only what it measured. `none` is a measured clean window, never
    # the unbound default - the absent-binding polarity every leg
    # carries, so a dropped binding surfaces as unknown. The
    # vocabulary is the shared STUCK_ACTION_VOCABULARY constant above
    # (one shared constant, cross-pinned by the test suite, the same
    # rule BURST_TRACKER_TITLE follows): the arm's four measured
    # actions plus unknown. The case spelling mirrors the constant's
    # members exactly.
    case "$canary_stuck_action" in
      unknown|none|issue|comment|cancel_clean) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: STUCK_ACTION must be one of ${STUCK_ACTION_VOCABULARY} (got '${canary_stuck_action}')" >&2
        exit 1
        ;;
    esac
    # The unvalidated arm's action leg: the same shape without
    # cancel_clean (the unvalidated class has no sweep - the PR
    # already merged, the runs cannot start now, so there is no
    # cleared-exit action the arm could take).
    case "$canary_unvalidated_action" in
      unknown|none|issue|comment) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: UNVALIDATED_ACTION must be one of ${UNVALIDATED_ACTION_VOCABULARY} (got '${canary_unvalidated_action}')" >&2
        exit 1
        ;;
    esac
    # The event-caller window's legs (#1712, the #1595 shape one
    # window over): the status leg reads the event-caller step's own
    # status line (clean|detected, written after a successful query)
    # or the query_error a dead query maps to; the vocabulary is the
    # count modes' status set plus the unknown default - never clean
    # on an unbound leg, so a dropped binding surfaces as unmeasured
    # rather than as an all-clear.
    case "$canary_event_caller_status" in
      unknown|clean|detected|query_error) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: EVENT_CALLER_STATUS must be one of unknown|clean|detected|query_error (got '${canary_event_caller_status}')" >&2
        exit 1
        ;;
    esac
    # The event-caller arm's action leg: the same closed vocabulary
    # the stuck arm carries (the shared arm-leg shape, cancel_clean
    # reserved), validated against the shared
    # EVENT_CALLER_ACTION_VOCABULARY constant.
    case "$canary_event_caller_action" in
      unknown|none|issue|comment|cancel_clean) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: EVENT_CALLER_ACTION must be one of ${EVENT_CALLER_ACTION_VOCABULARY} (got '${canary_event_caller_action}')" >&2
        exit 1
        ;;
    esac
    # The status/action pair coherence (the same broken-hand-off
    # guard the stuck pair carries): a measured event_caller status
    # pins what its arm's action leg may say - a clean window only
    # reaches the arm that filed nothing (none), a detected window
    # always reaches a filing arm (never none), and a dead query
    # cannot have filed anything (unknown). An unknown status keeps
    # any action (the unbound-measurement case the fallback arms
    # deliver), the same one-sided rule the stuck pair carries.
    if [ "$canary_event_caller_status" = "clean" ]; then
      case "$canary_event_caller_action" in
        unknown|none) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean EVENT_CALLER_STATUS requires EVENT_CALLER_ACTION none (got '${canary_event_caller_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_event_caller_status" = "detected" ]; then
      case "$canary_event_caller_action" in
        unknown|issue|comment) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a detected EVENT_CALLER_STATUS requires a filing EVENT_CALLER_ACTION, not none (got '${canary_event_caller_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_event_caller_status" = "query_error" ]; then
      if [ "$canary_event_caller_action" != "unknown" ]; then
        echo "startup_failure_patrol.sh: canary-summary: a query_error EVENT_CALLER_STATUS requires the EVENT_CALLER_ACTION literal unknown (got '${canary_event_caller_action}')" >&2
        exit 1
      fi
    fi
    # The status/count cross-checks, the same shape the stuck legs
    # carry: a bound verdict implies its count, so a binding pair
    # that disagrees is a broken hand-off, rejected before emission.
    # A count is only validated when its status is bound to a
    # measured vocabulary value.
    if [ "$canary_event_caller_status" = "clean" ]; then
      case "$canary_event_caller_run_count" in
        0) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean EVENT_CALLER_STATUS requires EVENT_CALLER_RUN_COUNT 0 (got '${canary_event_caller_run_count}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_event_caller_status" = "detected" ]; then
      case "$canary_event_caller_run_count" in
        ''|*[!0-9]*|0)
          echo "startup_failure_patrol.sh: canary-summary: a detected EVENT_CALLER_STATUS requires a positive-integer EVENT_CALLER_RUN_COUNT (got '${canary_event_caller_run_count}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_event_caller_status" = "query_error" ] && [ "$canary_event_caller_run_count" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: a query_error EVENT_CALLER_STATUS requires the EVENT_CALLER_RUN_COUNT literal unknown (got '${canary_event_caller_run_count}')" >&2
      exit 1
    fi
    # An unknown status may carry any count EXCEPT a measured pair
    # reading as one (the one-sided rule): an unknown status with a
    # bound count is a broken binding, the same shape the stuck
    # legs' cross-check rejects (only the fallback pair
    # unknown/unknown reads as the absent measurement - a successful
    # query prints clean|detected, so an unknown status riding a
    # numeric count cannot have come from the mode).
    if [ "$canary_event_caller_status" = "unknown" ] && [ "$canary_event_caller_run_count" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: an unknown EVENT_CALLER_STATUS requires the EVENT_CALLER_RUN_COUNT literal unknown (got '${canary_event_caller_run_count}')" >&2
      exit 1
    fi
    # The status/action pair coherence (the #1595 half's own guard,
    # the same broken-hand-off class the status/count cross-checks
    # below reject): a measured stuck_status pins what its arm's
    # action leg may say, because the workflow writes stuck_action on
    # the exit path its measurement selected - a clean window only
    # reaches the arm that filed nothing (none) or the sweep that
    # cleared it (cancel_clean), and a stuck window always reaches a
    # filing or sweeping arm (never none: the arm that measured a
    # stuck window and did nothing about it is the invisible-action
    # shape this record exists to prevent). An unknown status keeps
    # any action (the unbound-measurement case the fallback arms
    # deliver), the same one-sided rule the count checks carry.
    if [ "$canary_stuck_status" = "clean" ]; then
      case "$canary_stuck_action" in
        unknown|none|cancel_clean) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean STUCK_STATUS requires STUCK_ACTION none or cancel_clean (got '${canary_stuck_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_stuck_status" = "stuck" ]; then
      case "$canary_stuck_action" in
        unknown|issue|comment|cancel_clean) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a stuck STUCK_STATUS requires a filing or sweeping STUCK_ACTION, not none (got '${canary_stuck_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_stuck_status" = "query_error" ] && [ "$canary_stuck_action" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: a query_error STUCK_STATUS requires the STUCK_ACTION literal unknown (got '${canary_stuck_action}')" >&2
      exit 1
    fi
    # The status/count cross-checks, the same shape the sibling legs
    # carry: a bound verdict implies its count, so a binding pair
    # that disagrees is a broken hand-off, rejected before emission.
    # A count is only validated when its status is bound to a
    # measured vocabulary value (an "unknown" status may carry any
    # count the workflow half has not learned to bind yet).
    if [ "$canary_stuck_status" = "clean" ]; then
      case "$canary_stuck_run_count" in
        0) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean STUCK_STATUS requires STUCK_RUN_COUNT 0 (got '${canary_stuck_run_count}')" >&2
          exit 1
          ;;
      esac
    fi
    case "$canary_stuck_status" in
      stuck)
        case "$canary_stuck_run_count" in
          ''|*[!0-9]*|0)
            echo "startup_failure_patrol.sh: canary-summary: a stuck STUCK_STATUS requires a positive-integer STUCK_RUN_COUNT (got '${canary_stuck_run_count}')" >&2
            exit 1
            ;;
        esac
        ;;
    esac
    if [ "$canary_stuck_status" = "query_error" ] && [ "$canary_stuck_run_count" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: a query_error STUCK_STATUS requires the STUCK_RUN_COUNT literal unknown (got '${canary_stuck_run_count}')" >&2
      exit 1
    fi
    if [ "$canary_notify_status" = "pass" ]; then
      case "$canary_notify_run_count" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: canary-summary: a pass NOTIFY_STATUS requires an integer NOTIFY_RUN_COUNT (got '${canary_notify_run_count}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_notify_status" = "query_error" ] && [ "$canary_notify_run_count" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: a query_error NOTIFY_STATUS requires the NOTIFY_RUN_COUNT literal unknown (got '${canary_notify_run_count}')" >&2
      exit 1
    fi
    # run_count and notify_run_count keep the string type (the
    # patrol-summary RUN_COUNT rule) so "unknown" cannot be read as a
    # clean zero; stuck_run_count carries the same rule for the same
    # reason. The two action legs (mcp #1595) are additive fields
    # after notify_run_count, before the run-wide action - the same
    # additive-not-rename shape every prior record extension took, so
    # an existing grep over the record's earlier keys cannot break.
    printf 'CANARY_SUMMARY: {"patrol_liveness":"%s","audit_liveness":"%s","label_liveness":"%s","fold_liveness":"%s","stuck_status":"%s","stuck_run_count":"%s","notify_status":"%s","notify_run_count":"%s","stuck_action":"%s","unvalidated_action":"%s","event_caller_status":"%s","event_caller_run_count":"%s","event_caller_action":"%s","action":"%s"}\n' \
      "$canary_patrol_liveness" "$canary_audit_liveness" "$canary_label_liveness" "$canary_fold_liveness" "$canary_stuck_status" "$canary_stuck_run_count" \
      "$canary_notify_status" "$canary_notify_run_count" "$canary_stuck_action" "$canary_unvalidated_action" \
      "$canary_event_caller_status" "$canary_event_caller_run_count" "$canary_event_caller_action" "${CANARY_ACTION:-unknown}"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Canary summary\n\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| patrol_liveness | audit_liveness | label_liveness | fold_liveness | stuck_status | stuck_run_count | notify_status | notify_run_count | stuck_action | unvalidated_action | event_caller_status | event_caller_run_count | event_caller_action | action |\n' >> "$GITHUB_STEP_SUMMARY"
      printf '|-----------------|----------------|----------------|--------------|-----------------|---------------|------------------|--------------|--------------------|-------------------|---------------------|--------------------|--------|\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |\n' \
        "$canary_patrol_liveness" "$canary_audit_liveness" "$canary_label_liveness" "$canary_fold_liveness" "$canary_stuck_status" "$canary_stuck_run_count" \
        "$canary_notify_status" "$canary_notify_run_count" "$canary_stuck_action" "$canary_unvalidated_action" \
        "$canary_event_caller_status" "$canary_event_caller_run_count" "$canary_event_caller_action" "${CANARY_ACTION:-unknown}" \
        >> "$GITHUB_STEP_SUMMARY"
    fi
    # A dead query on any leg must not read as a passing canary: the
    # record is emitted first, then the exit status carries it to the
    # job conclusion (a detected window above stays exit 0 - the
    # alarm belongs to the step that filed it).
    if [ "$canary_patrol_liveness" = "query_error" ] || \
       [ "$canary_stuck_status" = "query_error" ] || \
       [ "$canary_notify_status" = "query_error" ] || \
       [ "$canary_event_caller_status" = "query_error" ]; then
      exit 1
    fi
    ;;
  patrol-liveness-count)
    # The liveness observer for the patrol itself (#1536): counts the
    # PATROL WORKFLOW'S OWN runs over a server-side window. Every other
    # mode in this file runs only when the patrol runs, so none of them
    # can observe the patrol's absence - and the alert canary cannot
    # either, because its per-entry check reads a `notify` job
    # conclusion the patrol does not have (adding the patrol to
    # WATCHED as-is would fire a false no-notify-job alarm daily).
    # The count is the API's server-computed total_count for the same
    # window query (the #1515 mechanism), read with per_page=1: a
    # fetched-page count is capped by whatever limit fetched it, so the
    # exact total must come from the API, not from a page. The window is
    # stated once, server-side, in the created= parameter - the same
    # single-source-of-truth shape list-runs uses.
    require REPOSITORY
    # A non-numeric LIVENESS_WINDOW_HOURS would make `date -u -d` fail
    # silently, the API would answer the empty `created=..*` window with
    # total_count: 0, and the mode would report a clean liveness window
    # it never checked - the exact false all-clear the exit-1 contract
    # exists to prevent (the LOOKBACK_HOURS guard above, applied here).
    liveness_window_hours="${LIVENESS_WINDOW_HOURS:-24}"
    case "$liveness_window_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: LIVENESS_WINDOW_HOURS must be a positive integer (got '${liveness_window_hours}')" >&2
        exit 1
        ;;
    esac
    # The workflow file whose runs are counted (#1575): the mode was
    # born hardcoded to the patrol's own file (#1536), and the
    # dependency-audit gate needs the same never-runs watch (the
    # runbook documents it as self-signaling "the same way the patrol
    # is", but that self-signaling covers a run that fails, not one
    # that never happens - the exact hole #1536 closed for the patrol).
    # The default keeps every existing caller (the canary's
    # Check startup-failure patrol ran in last 24h step) and test
    # stub argv assertions byte-identical, so the override is purely
    # additive. A value with no `.yml` suffix or containing a `/` is
    # refused rather than queried: a typo'd override would otherwise
    # count some other workflow's runs (or 404 into the failed-query
    # exit) while the caller believes it counted its own - the same
    # false-all-clear class the numeric guards above exist to prevent.
    liveness_workflow="${LIVENESS_WORKFLOW:-startup-failure-patrol.yml}"
    case "$liveness_workflow" in
      *.yml)
        ;;
      *)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a workflow file name ending in .yml (got '${liveness_workflow}')" >&2
        exit 1
        ;;
    esac
    case "$liveness_workflow" in
      */*)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a bare file name, not a path (got '${liveness_workflow}'); the mode queries .github/workflows/<name> itself" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    liveness_since="$(date -u -d "${liveness_window_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # A failed query is fatal: a dead query must never read as a clean
    # liveness window. gh's stderr goes to a scratch file, NOT into the
    # captured count: gh can exit 0 while warning on stderr (rate-limit
    # notices, deprecation warnings), and merging the streams (2>&1
    # inside the substitution) made the captured value multi-line, so
    # the numeric guard below read a healthy patrol as an unparsable
    # total and the canary's set -euo pipefail reded a healthy window -
    # the exact failure the landed sibling mode hit in practice and
    # hardened against (homebrew-tap's patrol-canary-run-count,
    # scripts/workflow_failure_notify.sh: canary-run-count, whose
    # comment block documents the multi-line false-alarm). The scratch
    # file keeps the diagnostic exact too: the failure message below
    # shows gh's own error text, not the count interleaved with it.
    # The trap removes the scratch file, so no cleanup on the success
    # path is needed.
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    if ! liveness_runs="$("$gh_bin" api \
      "repos/${REPOSITORY}/actions/workflows/${liveness_workflow}/runs?created=${liveness_since}..*&per_page=1" \
      --jq '.total_count' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: patrol-liveness-count: gh api failed for repo=${REPOSITORY} workflow=${liveness_workflow} window=${liveness_since}..*: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    # gh warned but succeeded: keep the warning visible in the canary
    # job's log (stderr passes through untouched by command
    # substitution) while the stdout contract stays one clean line.
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    # An unparsable response must not print as a count: total_count is a
    # JSON number, so anything non-numeric is a corrupt or stub-drifted
    # response and fails loudly rather than reading as a clean window.
    case "$liveness_runs" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: patrol-liveness-count: unparsable total_count for repo=${REPOSITORY} workflow=${liveness_workflow} (got '${liveness_runs}')" >&2
        exit 1
        ;;
    esac
    printf 'run_count=%s\n' "$liveness_runs"
    ;;
  liveness-migration-gap)
    # The cron-migration gap observer (issue #1771, generalizing the
    # guard #1769 landed inline on the canary's fold-liveness step):
    # a zero-count liveness reading is a real never-runs stop OR the
    # one-day gap a cron move leaves when it lands after the day's
    # old slot has passed and before the new slot arrives - the live
    # instance being 408f8ec (moving the fold from 06:43 to 04:12
    # UTC) landing at 04:14:17Z Dec 21 2026, two minutes after the
    # new slot and ~90 minutes before the old one, so the canary's
    # 08:04 firing filed 'changelog-unreleased-fold stopped running'
    # for a workflow that was active with its schedule block intact.
    # #1769's guard answered that for the fold leg only; the other
    # three zero-count liveness legs (the patrol's own, the
    # dependency-audit's, the incident-label-ensure's) carry the same
    # alarm branch with no guard, so the next cron move on any of
    # their workflows repeats the false alarm exactly once. This mode
    # is the guard factored once, so all four legs read the same
    # verdict through the same regression-tested code instead of
    # four inline copies of the ordering comparison.
    #
    # Contract: LIVENESS_WORKFLOW names the watched workflow file
    # (the same override patrol-liveness-count reads, same refusal
    # shapes). The verdict is the ordering between the workflow's
    # NEWEST scheduled run (createdAt, from the runs endpoint, event
    # filter schedule) and the workflow FILE's last change on main
    # (committer date, from the path-scoped commits API), BOUNDED in
    # time (issue #1791's class: the gap is one day wide by
    # construction - a cron move lands after the day's old slot and
    # before the new one - so an ordering alone would read
    # verdict=gap forever on a workflow whose schedule died at its
    # last file edit, disarming the only never-runs detector it
    # has; any later unrelated edit to the file resets the false
    # gap for another unbounded window):
    #   - newest run PREDATES the file's last change by LESS than
    #     the gap bound (LIVENESS_GAP_MAX_HOURS, default 48 - the
    #     migration window is at most one day, so 48h covers the
    #     whole class with the next slot's jitter) -> gap: the
    #     zero count is the migration window, informational until
    #     the next scheduled slot carries a run (exit 0,
    #     verdict=gap). The same shape the staleness leg uses for a
    #     notify job that predates its landing.
    #   - newest run predates the change by the bound OR MORE ->
    #     stop: the schedule has had far more than the migration
    #     window to fire after the last file change and did not,
    #     which is the never-runs class (a dropped or renamed
    #     schedule: block in that same edit, a manual disable, the
    #     60-day inactivity auto-disable), not a migration gap -
    #     the alarm branch belongs to the caller.
    #   - newest run POSTDATES the change (or equals it) -> stop:
    #     the schedule had a full window to fire after the last file
    #     change and did not (exit 0, verdict=stop). The alarm
    #     branch belongs to the caller, as with the count modes.
    #   - a workflow whose runs endpoint holds NO scheduled run at
    #     all is also stop: with no newest run to compare, the file
    #     has never had a scheduled firing after its last change,
    #     which is the never-runs class the liveness legs exist to
    #     catch (an empty newest-run read on an unchanged file says
    #     the same thing - there is no run postdating the change).
    #   - a failed or unparsable query is fatal (exit 1, no verdict
    #     line): a dead query must never read as either verdict -
    #     the dead-query-reds-the-detector convention every mode
    #     here carries, applied to the guard itself, because a guard
    #     whose queries are silently swallowed converts a dead API
    #     into a permanent false gap (the exact false-all-clear class
    #     the exit-1 contract exists to prevent).
    # Output: exactly one 'verdict=<gap|stop>' line on stdout.
    require REPOSITORY
    # The same override contract patrol-liveness-count reads: a bare
    # .yml file name, refused rather than queried when malformed, so
    # a typo'd override cannot count some other workflow's runs (or
    # 404 into the failed-query exit) while the caller believes it
    # judged its own.
    gap_workflow="${LIVENESS_WORKFLOW:-startup-failure-patrol.yml}"
    case "$gap_workflow" in
      *.yml)
        ;;
      *)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a workflow file name ending in .yml (got '${gap_workflow}')" >&2
        exit 1
        ;;
    esac
    case "$gap_workflow" in
      */*)
        echo "startup_failure_patrol.sh: LIVENESS_WORKFLOW must be a bare file name, not a path (got '${gap_workflow}'); the mode queries .github/workflows/<name> itself" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    # The newest scheduled run's createdAt. gh's stderr goes to a
    # scratch file, not into the captured value (the #1538 shape
    # patrol-liveness-count carries: gh can exit 0 while warning, and
    # a merged stream would make the timestamp multi-line).
    gap_run_stderr="$(mktemp)"
    gap_commits_stderr="$(mktemp)"
    trap 'rm -f "$gap_run_stderr" "$gap_commits_stderr"' EXIT
    if ! gap_newest_run="$("$gh_bin" run list \
      --repo "$REPOSITORY" \
      --workflow "$gap_workflow" \
      --event schedule \
      --limit 1 \
      --json createdAt \
      --jq '.[0].createdAt // empty' 2>"$gap_run_stderr")"; then
      echo "startup_failure_patrol.sh: liveness-migration-gap: gh run list failed for repo=${REPOSITORY} workflow=${gap_workflow}: $(cat "$gap_run_stderr")" >&2
      exit 1
    fi
    if [ -s "$gap_run_stderr" ]; then
      cat "$gap_run_stderr" >&2
    fi
    # The workflow file's last change on main, path-scoped. The run
    # list above reads the default branch's schedule; the commits
    # query must read the same branch, so ref=main is explicit (a
    # repository whose default branch is renamed carries its own
    # drift, loudly, rather than silently comparing against another
    # branch's history).
    if ! gap_last_change="$("$gh_bin" api \
      "repos/${REPOSITORY}/commits?path=.github/workflows/${gap_workflow}&ref=main&per_page=1" \
      --jq '.[0].commit.committer.date // empty' 2>"$gap_commits_stderr")"; then
      echo "startup_failure_patrol.sh: liveness-migration-gap: gh api commits failed for repo=${REPOSITORY} workflow=${gap_workflow}: $(cat "$gap_commits_stderr")" >&2
      exit 1
    fi
    if [ -s "$gap_commits_stderr" ]; then
      cat "$gap_commits_stderr" >&2
    fi
    # Both reads must carry a timestamp, or the verdict is not
    # derivable and the mode fails loudly rather than guessing: a
    # missing committer date (an API change, a squash with no
    # committer metadata) is a corrupt read, not a gap and not a
    # stop. An empty newest-run read is the no-scheduled-run-at-all
    # arm documented above (stop), so only the change side is
    # required here.
    case "$gap_last_change" in
      '')
        echo "startup_failure_patrol.sh: liveness-migration-gap: no last-change commit returned for .github/workflows/${gap_workflow} on main (repo=${REPOSITORY}); cannot derive the verdict" >&2
        exit 1
        ;;
    esac
    # A malformed timestamp must not compare silently: the ISO-8601
    # shape is what the lexicographic ordering below relies on (both
    # sides are GitHub-API createdAt/committer-date strings in the
    # same format), so anything else is a corrupt read.
    for gap_ts_name in gap_newest_run gap_last_change; do
      gap_ts="${!gap_ts_name}"
      if [ -n "$gap_ts" ]; then
        case "$gap_ts" in
          [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]*Z)
            ;;
          *)
            echo "startup_failure_patrol.sh: liveness-migration-gap: unparsable timestamp for ${gap_ts_name} (got '${gap_ts}'); expected the GitHub API's ISO-8601 shape" >&2
            exit 1
            ;;
        esac
      fi
    done
    # The gap bound (issue #1791): the migration window is one day
    # wide by construction, so a newest run predating the file's
    # last change by the bound or more is not the migration window
    # - the schedule has had far longer than one slot to fire after
    # the change and did not, which is the never-runs class the
    # liveness legs exist to catch. Without the bound the ordering
    # alone reads verdict=gap forever on exactly that class (no new
    # run can ever postdate the change, so nothing re-arms the
    # alarm), and any later unrelated edit to the workflow file
    # resets the false gap for another unbounded window. A
    # non-numeric override fails loudly exactly like
    # LIVENESS_WINDOW_HOURS, for the same false-all-clear reason: a
    # broken bound computation must not read as a bounded gap.
    gap_max_hours="${LIVENESS_GAP_MAX_HOURS:-48}"
    case "$gap_max_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: liveness-migration-gap: LIVENESS_GAP_MAX_HOURS must be a positive integer (got '${gap_max_hours}')" >&2
        exit 1
        ;;
    esac
    # The bound's cutoff on the run side: a newest run older than
    # (last change minus the bound) is beyond the migration window
    # even though it predates the change. date -u -d reads the
    # GitHub-API ISO-8601 timestamps the validation above pinned,
    # and a malformed date expression (not a corrupt read - the
    # timestamps are already validated) fails loudly rather than
    # reading as either verdict.
    gap_bound_cutoff="$(date -u -d "${gap_last_change} ${gap_max_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" || {
      echo "startup_failure_patrol.sh: liveness-migration-gap: could not compute the gap bound (last change '${gap_last_change}', LIVENESS_GAP_MAX_HOURS '${gap_max_hours}')" >&2
      exit 1
    }
    if [ -n "$gap_newest_run" ] \
       && [ "$gap_newest_run" \< "$gap_last_change" ] \
       && [ "$gap_newest_run" \> "$gap_bound_cutoff" ]; then
      printf 'verdict=gap\n'
    else
      printf 'verdict=stop\n'
    fi
    ;;
  stuck-queued-count)
    # The stuck-run observer (#1551, the run-that-never-starts class):
    # counts the repository's workflow runs that are STILL `queued`
    # older than STUCK_THRESHOLD_HOURS. No existing detector can see
    # this class - the canary reads scheduled runs' notify-job
    # conclusions, list-runs reads runs that CONCLUDED
    # `startup_failure`, patrol-liveness-count counts the patrol's own
    # runs, and every notify job fires on a failure conclusion - a run
    # that never starts has no conclusion, no jobs and no events. The
    # live instance: Label Helper run 47900771092, created
    # 2026-12-07T19:29:27Z, still `queued` with zero jobs days later.
    # The threshold window is stated once, server-side, in the
    # `created=*..<before>` parameter (the same single-source-of-truth
    # shape list-runs and patrol-liveness-count use), so a young run
    # legitimately waiting in queue is excluded by the API, not by a
    # client-side filter that could drift from the query.
    require REPOSITORY
    # A non-numeric STUCK_THRESHOLD_HOURS would make `date -u -d` fail
    # silently, the API would answer the empty window with
    # total_count: 0, and the mode would report a clean queue it never
    # checked - the exact false all-clear the exit-1 contract exists to
    # prevent (the LOOKBACK_HOURS guard above, applied here, the same
    # way patrol-liveness-count applies it to LIVENESS_WINDOW_HOURS).
    stuck_threshold_hours="${STUCK_THRESHOLD_HOURS:-6}"
    case "$stuck_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: STUCK_THRESHOLD_HOURS must be a positive integer (got '${stuck_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    stuck_before="$(date -u -d "${stuck_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # A failed query is fatal: a dead query must never read as a clean
    # queue. gh's stderr goes to a scratch file, NOT into the captured
    # count, for the same reason patrol-liveness-count documents above:
    # gh can exit 0 while warning on stderr, and merging the streams
    # made the landed sibling mode's captured value multi-line (the
    # #1538 review finding, homebrew-tap's patrol-canary-run-count
    # false-alarm). The scratch file also keeps the failure diagnostic
    # exact: it shows gh's own error text.
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    if ! stuck_runs="$("$gh_bin" api \
      "repos/${REPOSITORY}/actions/runs?status=queued&created=*..${stuck_before}&per_page=1" \
      --jq '.total_count' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: stuck-queued-count: gh api failed for repo=${REPOSITORY} status=queued window=*..${stuck_before}: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    # gh warned but succeeded: keep the warning visible in the job log
    # while the stdout contract stays one clean line.
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    # An unparsable response must not print as a count: total_count is
    # a JSON number, so anything non-numeric is a corrupt or
    # stub-drifted response and fails loudly rather than reading as a
    # clean queue.
    case "$stuck_runs" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-count: unparsable total_count for repo=${REPOSITORY} status=queued (got '${stuck_runs}')" >&2
        exit 1
        ;;
    esac
    printf 'run_count=%s\n' "$stuck_runs"
    ;;
  event-caller-failure-count)
    # The event-triggered reusable-caller observer (#1712, widened
    # to the seven-member class by #1715, the console-kb #4311 /
    # console #26039 sibling class): counts the window's
    # startup_failure runs whose workflow name is in
    # EVENT_CALLER_WATCH_TABLE. No other detector can see this
    # class - the four-layer blindness the mode's header comment
    # documents - so the count is the only signal a stale infra pin
    # or a callee contract change on one of the seven callers can
    # produce. The query is ONE repository-wide runs call (the
    # `?workflow_id=` form would need seven), with the name filter
    # riding in the --jq projection (the same split the burst class
    # established) and BOTH window ends bounded server-side:
    # `created=<since>..<until>` (an open-ended `..*` page serves
    # the repository's newest matching runs, which would serve
    # December Greetings runs on page 1 of a June-window by-hand
    # query and count zero watched names - the exact false clean
    # this mode exists to prevent; Greetings is itself a watched
    # name since #1715, so a stale page cannot skip it either).
    require REPOSITORY
    # A non-numeric EVENT_CALLER_WINDOW_HOURS would make `date -u -d`
    # fail silently, the API would answer the empty window with
    # total_count: 0, and the mode would report a clean window it
    # never checked - the exact false all-clear the exit-1 contract
    # exists to prevent (the LOOKBACK_HOURS guard, applied here the
    # same way stuck-queued-count applies it to STUCK_THRESHOLD_HOURS).
    event_caller_window_hours="${EVENT_CALLER_WINDOW_HOURS:-26}"
    case "$event_caller_window_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: event-caller-failure-count: EVENT_CALLER_WINDOW_HOURS must be a positive integer (got '${event_caller_window_hours}')" >&2
        exit 1
        ;;
    esac
    event_caller_max_pages="${EVENT_CALLER_MAX_PAGES:-10}"
    case "$event_caller_max_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: event-caller-failure-count: EVENT_CALLER_MAX_PAGES must be a positive integer (got '${event_caller_max_pages}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    event_caller_since="$(date -u -d "${event_caller_window_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    # The window's upper bound is NOW: the same `date -u` the lower
    # bound reads, so both ends come from one clock (a runner clock
    # skewed ahead of the API's created timestamps would otherwise
    # leave a sliver the server-side window cuts off at <until>).
    event_caller_until="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    # The page walk is the list-runs shape: per_page=100, a partial
    # page is the last, MAX pages bounds the loop, and a
    # cap-exhausted walk is FATAL (the #1515 polarity: a truncated
    # window must never read as a clean one) when the API's own
    # total_count for the same window query exceeds the fetched
    # total. The projection counts each page's watched-name runs
    # client-side (the API exposes no server-side name filter), so
    # the count is the SUM of the walked pages, verified against
    # the server-computed total the same way list-runs verifies its
    # window.
    event_caller_count=0
    event_caller_page=1
    event_caller_window_total=""
    event_caller_fetched_total=0
    while [ "$event_caller_page" -le "$event_caller_max_pages" ]; do
      # The projection emits the page's bookkeeping before the
      # count line: `# window_total <n>` (the server-computed
      # total_count, when the response carries it) and `# page_runs
      # <n>` (this page's in-window run count, so the stop condition
      # compares like with like), then the page's watched-name
      # count. No quotes around the command substitution, and 2>&1
      # inside it so a failed query's error text is captured in the
      # output (the list-runs capture shape); a failure is fatal
      # (a dead query must never read as a clean window). gh's
      # stderr warnings merge into the same capture, so the marker
      # reads below take only their own lines.
      if ! event_caller_page_out="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=startup_failure&created=${event_caller_since}..${event_caller_until}&per_page=100&page=${event_caller_page}" \
        --jq "(if .total_count then \"# window_total \" + (.total_count | tostring) else empty end),
              (.workflow_runs | (length | \"# page_runs \" + tostring),
                ([.[] | select(.name as \$n | ${EVENT_CALLER_WATCH_NAMES_JQ} | index(\$n))] | length | tostring))" 2>&1)"; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: gh api failed for repo=${REPOSITORY} status=startup_failure window=${event_caller_since}..${event_caller_until} page=${event_caller_page}: ${event_caller_page_out}" >&2
        exit 1
      fi
      event_caller_page_total="$(printf '%s\n' "$event_caller_page_out" | sed -n 's/^# window_total //p' | tail -1)"
      if [ -n "$event_caller_page_total" ]; then
        event_caller_window_total="$event_caller_page_total"
      fi
      event_caller_page_runs="$(printf '%s\n' "$event_caller_page_out" | sed -n 's/^# page_runs //p' | tail -1)"
      event_caller_page_count="$(printf '%s\n' "$event_caller_page_out" | sed -n '/^# /d; /^[0-9][0-9]*$/p' | tail -1)"
      # An unparsable page must not silently truncate the window:
      # fail loudly instead (the same polarity the cancel mode's
      # unparsable-id guard carries).
      case "$event_caller_page_runs" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: event-caller-failure-count: unparsable page_runs marker for repo=${REPOSITORY} status=startup_failure (got '${event_caller_page_runs}')" >&2
          exit 1
          ;;
      esac
      case "$event_caller_page_count" in
        ''|*[!0-9]*)
          echo "startup_failure_patrol.sh: event-caller-failure-count: unparsable watched-name count for repo=${REPOSITORY} status=startup_failure (got '${event_caller_page_count}')" >&2
          exit 1
          ;;
      esac
      event_caller_count=$((event_caller_count + event_caller_page_count))
      event_caller_fetched_total=$((event_caller_fetched_total + event_caller_page_runs))
      if [ "$event_caller_page_runs" -lt 100 ]; then
        break
      fi
      event_caller_page=$((event_caller_page + 1))
    done
    # The cap check (the #1515 contract, the list-runs port): a walk
    # that consumed every allowed page without a partial one may
    # have left runs behind, and the API's total_count is the exact
    # in-window total, so when it exceeds the fetched total the mode
    # fails loudly with both numbers instead of reporting a
    # truncated window as clean. A response with no total_count
    # cannot be verified either way: the walk is reported unverified
    # rather than assumed complete, so no silent path remains.
    if [ "$event_caller_page" -gt "$event_caller_max_pages" ]; then
      case "$event_caller_window_total" in
        ''|*[!0-9]*) event_caller_window_total="" ;;
      esac
      if [ -n "$event_caller_window_total" ] && [ "$event_caller_window_total" -gt "$event_caller_fetched_total" ]; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: page cap truncated the window for repo=${REPOSITORY}: the API reports ${event_caller_window_total} startup_failure runs in ${event_caller_since}..${event_caller_until} but the ${event_caller_max_pages}-page walk fetched only ${event_caller_fetched_total}; raise EVENT_CALLER_MAX_PAGES so the mode counts the whole window - a truncated window must never read as a clean one (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
      if [ -z "$event_caller_window_total" ]; then
        echo "startup_failure_patrol.sh: event-caller-failure-count: page cap reached for repo=${REPOSITORY} and the API response carried no total_count to verify the window against: fetched ${event_caller_fetched_total} runs in ${event_caller_max_pages} full pages; raise EVENT_CALLER_MAX_PAGES or verify the window total by hand - a capped walk must not report a truncated window as complete (#1515, the homebrew-tap#905 contract ported)" >&2
        exit 1
      fi
    fi
    # A non-zero count is the DETECTED state and still exits 0 (the
    # alarm branch - filing the event-caller tracker - belongs to
    # the caller, the same polarity every count mode carries for its
    # window).
    printf 'run_count=%s\n' "$event_caller_count"
    if [ "$event_caller_count" -eq 0 ]; then
      printf 'status=clean\n'
    else
      printf 'status=detected\n'
    fi
    ;;
  stuck-queued-cancel)
    # The remediation half of the run-that-never-starts class (#1578,
    # the owner-approved self-heal): lists the repository's runs still
    # `queued` older than STUCK_THRESHOLD_HOURS (the same
    # server-side window stuck-queued-count reads, so the two modes
    # can never disagree about which runs are stuck) and cancels each
    # one through the Actions cancel endpoint, printing one
    # `cancelled=<run-id>` line per run plus a final
    # `cancelled_count=<N>` line. Only a run that is still `queued`
    # past the threshold AND has zero jobs is cancelled: the zero-jobs
    # predicate is the class signature the runbook documents (the
    # burst signature), verified per run through
    # `actions/runs/<id>/jobs` before each cancel POST (#1598, the
    # console #25788/#25790 port - #1551's census measured 0 jobs on
    # every zombie it saw, but that is an observation about the
    # dispatch-rejected cohort, not a property of the API window; a
    # run queued with jobs under a GitHub-side capacity incident is
    # legitimate work in flight, and the sweep skips it with a
    # `skipped=<id> jobs=<n>` line instead of cancelling it). The
    # mode exists
    # because the cancel endpoint is denied to agent tokens
    # (HTTP 403 mode_denied, re-verified on #1578) while the
    # repository's own GITHUB_TOKEN in the scheduled canary job
    # carries actions:write - the automation that detects the zombie
    # is the one identity that can also clear it, which is what the
    # owner's approved direction on #1578 asked for: the queue heals
    # itself instead of waiting for a maintainer's manual sweep.
    # Safety rails, all borrowed from the count mode's contract:
    #   - the run list comes from the SAME server-side
    #     created=*..<before> window (a young, legitimately-queued
    #     run is excluded by the API, never by a client-side filter);
    #   - pagination is per_page=100 with a page walk bounded by
    #     MAX_CANCEL_PAGES (a count beyond the walk is cancelled in
    #     later canary runs; the window is the same each day, so a
    #     partial sweep converges);
    #   - a failed LIST query exits 1 before any cancel (a dead
    #     query must never read as a clean queue);
    #   - a failed CANCEL of one run is reported on stderr and
    #     counted in failed_count, but does not abort the sweep (the
    #     remaining zombies still get their cancel), and any
    #     failed_count > 0 exits 1 so the canary run stays red until
    #     every zombie is gone;
    #   - a run with jobs is skipped, never cancelled (#1598): the
    #     jobs pre-check answers total_count, and any value > 0 means
    #     the run is not of this class. A dead or unparsable jobs
    #     query is a failure (the run is not cancelled, the sweep
    #     reds), never a skip - the same polarity a failed cancel
    #     carries;
    #   - the mode is idempotent on a GONE run (404 counts as done,
    #     under cancelled_count), and a 409 is a refusal counted on
    #     its own refused_count leg (#1599): terminal residue the
    #     endpoint cannot move, never read as cancelled - the alarm
    #     branch is the caller's re-measure;
    require REPOSITORY
    stuck_threshold_hours="${STUCK_THRESHOLD_HOURS:-6}"
    case "$stuck_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-cancel: STUCK_THRESHOLD_HOURS must be a positive integer (got '${stuck_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    cancel_before="$(date -u -d "${stuck_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    max_cancel_pages="${STUCK_CANCEL_MAX_PAGES:-10}"
    case "$max_cancel_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-cancel: STUCK_CANCEL_MAX_PAGES must be a positive integer (got '${max_cancel_pages}')" >&2
        exit 1
        ;;
    esac
    # The run list: same window as stuck-queued-count, but the ids are
    # needed (not the total), so per_page=100 and a bounded page walk.
    # A dead list query is fatal before any cancel attempt.
    cancel_ids=""
    cancel_page=1
    while [ "$cancel_page" -le "$max_cancel_pages" ]; do
      if ! cancel_page_runs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=queued&created=*..${cancel_before}&per_page=100&page=${cancel_page}" \
        --jq '.workflow_runs[].id' 2>"$gh_stderr")"; then
        echo "startup_failure_patrol.sh: stuck-queued-cancel: gh api failed for repo=${REPOSITORY} status=queued window=*..${cancel_before}: $(cat "$gh_stderr")" >&2
        exit 1
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      # An unparsable page (an id that is not a number) must not
      # silently truncate the sweep: fail loudly instead.
      case "$cancel_page_runs" in
        *[!0-9[:space:]]*)
          echo "startup_failure_patrol.sh: stuck-queued-cancel: unparsable run id page for repo=${REPOSITORY} status=queued (got '${cancel_page_runs}')" >&2
          exit 1
          ;;
      esac
      if [ -z "$cancel_page_runs" ]; then
        break
      fi
      cancel_ids="${cancel_ids}${cancel_page_runs}"$'\n'
      cancel_page_count="$(printf '%s\n' "$cancel_page_runs" | grep -c . || true)"
      if [ "$cancel_page_count" -lt 100 ]; then
        break
      fi
      cancel_page=$((cancel_page + 1))
    done
    # Cancel each stuck run. Only a 404 answer is already-done (the
    # idempotence rail above); a 409 answer is a refusal the server
    # still lists queued (terminal residue, counted on its own
    # refused_count leg, #1599), and any other failure counts to
    # failed_count and reds the canary run after the sweep.
    # The zero-jobs guard (#1598, the console #25788/#25790 port):
    # age alone does not define this class - the runbook's burst
    # signature is "zero jobs (`GET /actions/runs/<id>/jobs` is
    # empty), zero check runs, and 404 on the run-logs endpoint", so
    # the sweep must apply the class signature it documents before
    # each destructive POST. A run still queued past the threshold
    # WITH jobs is a runner-capacity problem (a GitHub-side incident
    # queueing hosted-runner jobs for hours), not the run-that-never-
    # starts class: it is skipped with a `skipped=<id> jobs=<n>` line
    # (so the sweep's output shows why it did not act) and never
    # counted as cancelled. A jobs query that fails or answers a
    # non-numeric value is NOT a skip (a dead query must never read
    # as a measured-clean window): it counts to failed_count, the run
    # is not cancelled, and the sweep reds after it finishes - the
    # same polarity a failed cancel carries. The canary job's
    # actions:write subsumes the jobs read, so no new permission.
    # A 409 is NOT "already cancelled" (#1599, the console #25804
    # sibling): this repository's first record-bearing sweep
    # (2026-12-13 canary run 49085096806) answered 409 on its one
    # zombie minutes after the sweep's own first-ever cancel attempt
    # (no other identity could have cancelled it: agent tokens are
    # 403 on the endpoint, and no earlier canary run carried the
    # sweep), and the run still read queued with unchanged
    # updated_at afterwards. A 409 on a run the server still lists
    # queued is terminal residue the endpoint cannot move, counted
    # on its own refused_count leg so it can never read as
    # cancelled; the re-measure that follows is the caller's alarm.
    cancelled_count=0
    refused_count=0
    failed_count=0
    while IFS= read -r cancel_run_id; do
      [ -z "$cancel_run_id" ] && continue
      if ! cancel_jobs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs/${cancel_run_id}/jobs?per_page=1" \
        --jq '.total_count' 2>"$gh_stderr")"; then
        failed_count=$((failed_count + 1))
        echo "startup_failure_patrol.sh: stuck-queued-cancel: jobs query failed for run ${cancel_run_id}: $(cat "$gh_stderr")" >&2
        continue
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      case "$cancel_jobs" in
        ''|*[!0-9]*)
          failed_count=$((failed_count + 1))
          echo "startup_failure_patrol.sh: stuck-queued-cancel: unparsable job count for run ${cancel_run_id} (got '${cancel_jobs}')" >&2
          continue
          ;;
      esac
      if [ "$cancel_jobs" -gt 0 ]; then
        printf 'skipped=%s jobs=%s\n' "$cancel_run_id" "$cancel_jobs"
        continue
      fi
      if "$gh_bin" api -X POST "repos/${REPOSITORY}/actions/runs/${cancel_run_id}/cancel" >/dev/null 2>"$gh_stderr"; then
        cancelled_count=$((cancelled_count + 1))
        printf 'cancelled=%s\n' "$cancel_run_id"
      else
        cancel_err="$(cat "$gh_stderr")"
        # The rails are anchored to the HTTP status line gh prints
        # through the shared classify_cancel_status helper (the same
        # classification the residue re-measure's probe carries, so
        # the sweep and the re-measure cannot disagree), never bare
        # substrings (the console #25788 optional step 4): an
        # unanchored /409|Conflict|already/ shape counted ANY error
        # text mentioning "Conflict" or "Not Found" - including a
        # live 500 whose hint carries the words - as a refusal or a
        # gone, silently dropping a failed cancel from the sweep's
        # failure count. Only 409 carries the refusal leg, only 404
        # counts as gone, and every other failure still reds the
        # canary run.
        case "$(classify_cancel_status "$cancel_err")" in
          refused)
            refused_count=$((refused_count + 1))
            printf 'refused=%s\n' "$cancel_run_id"
            echo "startup_failure_patrol.sh: stuck-queued-cancel: run ${cancel_run_id} cancel refused (409), server still lists it queued" >&2
            ;;
          gone)
            cancelled_count=$((cancelled_count + 1))
            printf 'cancelled=%s\n' "$cancel_run_id"
            echo "startup_failure_patrol.sh: stuck-queued-cancel: run ${cancel_run_id} gone (404), counted as done" >&2
            ;;
          *)
            failed_count=$((failed_count + 1))
            echo "startup_failure_patrol.sh: stuck-queued-cancel: cancel failed for run ${cancel_run_id}: ${cancel_err}" >&2
            ;;
        esac
      fi
    done <<< "$cancel_ids"
    printf 'cancelled_count=%s\n' "$cancelled_count"
    printf 'refused_count=%s\n' "$refused_count"
    if [ "$failed_count" -gt 0 ]; then
      echo "startup_failure_patrol.sh: stuck-queued-cancel: ${failed_count} cancel(s) failed for repo=${REPOSITORY} window=*..${cancel_before}" >&2
      exit 1
    fi
    ;;
  stuck-queued-residue-count)
    # The post-sweep re-measure (issue #1599, the console #25807 and
    # docs #7947 sibling port; the re-measure defect canary run
    # 49085096806 exposed): the sweep's cancel POST is asynchronous on
    # GitHub's side - a run keeps status=queued until the cancel
    # LANDS, and for runs that never started (zero jobs) the
    # transition can take arbitrarily long or never complete, because
    # the run sits in a terminal-but-immutable state the list
    # endpoint keeps reporting as queued. Measured live: this
    # repository's one zombie (Label Helper run 47900771092) answered
    # 409 on every sweep attempt yet still read status=queued days
    # later, so the pre-#1605 re-measure with stuck-queued-count
    # re-read the pre-transition state by construction and filed a
    # self-contradictory tracker body ("cancelled 1 of them and 1
    # remain queued") daily with no end state.
    #
    # This mode reads the SAME server-side window and the SAME
    # bounded page walk the cancel mode reads (so the sweep and the
    # re-measure can never disagree about which runs are in the
    # window) but classifies each run by the sweep's own convergent
    # semantics instead of by the list endpoint's stale status field:
    # a run counts as RESOLVED RESIDUE when it has zero jobs AND its
    # cancel endpoint answers 409 (a refusal the server still lists
    # queued, the terminal-residue class #1599 named) or 404 (gone) -
    # the exact statuses stuck-queued-cancel counts as done or
    # refused forever. A run still queued with a live cancel path
    # (any other status, or any query failure) counts as remaining:
    # the alarm contract is unchanged for anything the sweep could
    # not clear. A run with jobs is counted as remaining too - a
    # runner-capacity wait is not this class (#1598's distinction),
    # and the tracker body's manual fallback addresses it.
    #
    # Exit and output contract mirror stuck-queued-count: prints
    # run_count=<N> where N is the count of runs still needing
    # action, exits 0 on a successful walk whether N is zero or
    # non-zero (the alarm branch belongs to the caller), exits 1 on a
    # dead list query so a dead re-measure can never read as a
    # resolved window.
    require REPOSITORY
    stuck_threshold_hours="${STUCK_THRESHOLD_HOURS:-6}"
    case "$stuck_threshold_hours" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: STUCK_THRESHOLD_HOURS must be a positive integer (got '${stuck_threshold_hours}')" >&2
        exit 1
        ;;
    esac
    gh_bin="${GH:-gh}"
    residue_before="$(date -u -d "${stuck_threshold_hours} hours ago" '+%Y-%m-%dT%H:%M:%SZ')"
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    max_residue_pages="${STUCK_CANCEL_MAX_PAGES:-10}"
    case "$max_residue_pages" in
      ''|*[!0-9]*)
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: STUCK_CANCEL_MAX_PAGES must be a positive integer (got '${max_residue_pages}')" >&2
        exit 1
        ;;
    esac
    # The run list: same window and same bounded page walk the cancel
    # mode reads (the ids are needed for the per-run classification).
    # A dead list query is fatal before any classification.
    residue_ids=""
    residue_page=1
    while [ "$residue_page" -le "$max_residue_pages" ]; do
      if ! residue_page_runs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs?status=queued&created=*..${residue_before}&per_page=100&page=${residue_page}" \
        --jq '.workflow_runs[].id' 2>"$gh_stderr")"; then
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: gh api failed for repo=${REPOSITORY} status=queued window=*..${residue_before}: $(cat "$gh_stderr")" >&2
        exit 1
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      case "$residue_page_runs" in
        *[!0-9[:space:]]*)
          echo "startup_failure_patrol.sh: stuck-queued-residue-count: unparsable run id page for repo=${REPOSITORY} status=queued (got '${residue_page_runs}')" >&2
          exit 1
          ;;
      esac
      if [ -z "$residue_page_runs" ]; then
        break
      fi
      residue_ids="${residue_ids}${residue_page_runs}"$'\n'
      residue_page_count="$(printf '%s\n' "$residue_page_runs" | grep -c . || true)"
      if [ "$residue_page_count" -lt 100 ]; then
        break
      fi
      residue_page=$((residue_page + 1))
    done
    # Classify each run: resolved residue (zero jobs + 409/404 on the
    # cancel probe) no longer needs action; everything else (jobs
    # present, live cancel path, or any query failure) counts as
    # remaining. A per-run jobs query failure counts the run as
    # remaining, never resolved (the same polarity the cancel mode's
    # class guard carries: an unmeasured run must never read as
    # resolved).
    residue_remaining=0
    while IFS= read -r residue_run_id; do
      [ -z "$residue_run_id" ] && continue
      if ! residue_jobs="$("$gh_bin" api \
        "repos/${REPOSITORY}/actions/runs/${residue_run_id}/jobs?per_page=1" \
        --jq '.total_count' 2>"$gh_stderr")"; then
        residue_remaining=$((residue_remaining + 1))
        echo "startup_failure_patrol.sh: stuck-queued-residue-count: jobs query failed for run ${residue_run_id}, counted as remaining: $(cat "$gh_stderr")" >&2
        continue
      fi
      if [ -s "$gh_stderr" ]; then
        cat "$gh_stderr" >&2
      fi
      case "$residue_jobs" in
        ''|*[!0-9]*)
          residue_remaining=$((residue_remaining + 1))
          echo "startup_failure_patrol.sh: stuck-queued-residue-count: unparsable job count for run ${residue_run_id} (got '${residue_jobs}'), counted as remaining" >&2
          continue
          ;;
      esac
      if [ "$residue_jobs" -gt 0 ]; then
        # A runner-capacity wait, not this class: it stays counted so
        # the tracker's manual fallback (find it a free runner) still
        # fires.
        residue_remaining=$((residue_remaining + 1))
        printf 'jobs_waiting=%s jobs=%s\n' "$residue_run_id" "$residue_jobs"
        continue
      fi
      # Zero jobs: probe the cancel endpoint the same way the sweep
      # does, through the same anchored classification helper, so the
      # sweep and the re-measure can never disagree about what a 409,
      # a 404 or any other answer means (a drift here would let the
      # sweep refuse a run the re-measure reads as still actionable,
      # or vice versa). A 2xx answer means the cancel just landed
      # (the run transitioned between the list read and this probe):
      # it is resolved, not remaining. 409 (a refusal the server
      # still lists queued) and 404 (gone) are the convergent
      # statuses - resolved residue, not remaining. Any other answer
      # (a live cancel path the sweep could not clear) keeps the run
      # counted: the alarm contract is unchanged.
      if "$gh_bin" api -X POST "repos/${REPOSITORY}/actions/runs/${residue_run_id}/cancel" >/dev/null 2>"$gh_stderr"; then
        printf 'resolved=%s cancel_accepted\n' "$residue_run_id"
      else
        residue_err="$(cat "$gh_stderr")"
        case "$(classify_cancel_status "$residue_err")" in
          refused)
            printf 'resolved=%s already_refused\n' "$residue_run_id"
            ;;
          gone)
            printf 'resolved=%s gone\n' "$residue_run_id"
            ;;
          *)
            residue_remaining=$((residue_remaining + 1))
            echo "startup_failure_patrol.sh: stuck-queued-residue-count: run ${residue_run_id} still actionable (cancel probe answered: ${residue_err})" >&2
            ;;
        esac
      fi
    done <<< "$residue_ids"
    printf 'run_count=%s\n' "$residue_remaining"
    ;;
  audit-tracker-closes)
    # The post-hoc close-event observer for the tracker-state contract
    # (the console-kb spec 9 port, #1502's reopen ask): a closed
    # burst-tracking issue is compliant only when its comment timeline
    # carries the clean-window all-clear the clean-window-body mode
    # renders. Whatever closed it - a PR-body closing keyword, the
    # PR-claim metadata sweep over a merged PR, a Development-side
    # connection, or the silent no-comment close the runbook's Dec-7/8
    # record documents (three instances on this tracker line alone) -
    # the audit reports the violation, so the collateral-close war is
    # observable by more than a lane reading the tracker by hand.
    #
    # The audit judges EVERY close a tracker's history carries, not
    # only the finally-closed state (#1533, the console-kb #4131
    # contract ported): a collateral-closed tracker that a lane
    # reopens - the established remediation for the class, and what
    # happened to this tracker line all week - returns to
    # state=open, vanishes from the closed-only listing, and takes its
    # past closes with it, while the events endpoint still carries
    # every one of them. Measured 2026-12-10 on this repository: the
    # Dec-9 patrol run audited 2 finally-closed trackers (2 verdicts)
    # while the API's event history held 14 close events across 3
    # trackers - including all 4 on the then-live, reopened #1502,
    # the one tracker the burst actually ran on. The audit therefore
    # walks an open listing beside the closed one (deduped by number,
    # closed walk first, so a close landing between the two reads
    # judges a tracker once) and reads each tracker's close-event
    # history, emitting one verdict per close event; a state=closed
    # tracker whose event history returns no close events (endpoint
    # lag) falls back to the listing's closed_at so the
    # finally-closed verdicts cannot silently disappear.
    #
    # Every walk pages to its end with a loud page cap (the #1515
    # polarity rule: a truncated read must never read as a clean
    # audit). Historical violations are reported and exit 0 -
    # recorded facts, not gate regressions; only a failed query exits
    # 1, so a dead query can never read as a clean audit.
    require REPOSITORY
    gh_bin="${GH:-gh}"
    LISTING_PAGE_SIZE=100
    LISTING_PAGE_CAP=50
    # Per-tracker comment read page size (the #1520 fix, console-kb
    # #4118's contract applied to this port): a page that comes back
    # exactly full can hold more comments past page 1, and the
    # all-clear the classification keys on can be among them, so a
    # possibly truncated timeline is refused below instead of judged -
    # the same truncation-polarity rule the listing walk's cap and the
    # list-runs window cap (#1515) carry. Measured 2026-12-08 on this
    # repository's closed tracker chain: 5-15 comments per tracker,
    # far below the page size.
    COMMENTS_PAGE_SIZE=100
    # Per-tracker close-event history page size and cap (the #1533
    # walk): the events endpoint carries every label churn,
    # cross-reference and timeline event, not only closes (measured
    # 2026-12-10: 46 events on #1502, 28 on #1472, 21 on #1463, and
    # the burst days churned faster), so the history is walked with a
    # loud cap rather than assumed short. A missed close event is a
    # missed verdict, so a history still full at the cap fails loudly
    # instead of auditing a possibly-truncated read - the same
    # polarity the listing walk's cap carries.
    EVENTS_PAGE_SIZE=100
    EVENTS_PAGE_CAP=20
    trackers_found=0
    closes_judged=0
    violations=0
    audit_records=""
    # The tracker accumulator, one TSV line per tracker:
    # <number>\t<closed_at-or-empty>\t<state>. Both listing walks
    # append to it; the per-tracker dedup below skips a number already
    # seen, so a close landing between the closed and open reads (the
    # tracker appears in both) is judged once, on its closed-listing
    # state.
    all_trackers=""
    walk_state() {
      # Walks one listing state (closed or open) to its end and
      # appends this repository's burst trackers to all_trackers.
      local state="$1"
      local page=1
      local page_json page_trackers page_count
      while [ "$page" -le "$LISTING_PAGE_CAP" ]; do
        # Server-side projection (#1515's shape applied to the audit's
        # own read): only the four fields the audit consumes cross the
        # pipe. 2>&1 inside the substitution captures the error text;
        # a failed query is fatal so a dead query can never read as a
        # clean audit.
        if ! page_json="$("$gh_bin" api \
          "repos/${REPOSITORY}/issues?state=${state}&per_page=${LISTING_PAGE_SIZE}&page=${page}" \
          --jq 'map({number, title, closed_at, state})' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: gh api failed for repo=${REPOSITORY} state=${state} page=${page}: ${page_json}" >&2
          exit 1
        fi
        # Select this page's burst trackers by the exact title (the
        # same dedup key the workflow's dedup step searches for). A
        # failed parse of the projected JSON is fatal for the same
        # reason as a failed query.
        page_trackers="$(printf '%s\n' "$page_json" | jq -r --arg title "$BURST_TRACKER_TITLE" \
          '.[] | select(.title == $title) | [.number, (.closed_at // ""), .state] | @tsv' 2>&1)" || {
          echo "startup_failure_patrol.sh: audit-tracker-closes: listing parse failed for state=${state} page=${page}: ${page_trackers}" >&2
          exit 1
        }
        all_trackers="${all_trackers}${page_trackers}
"
        # A short page is the listing's end; a full page at the cap is
        # a truncated read and must fail loudly, never audit as
        # clean. An unparsable page count is fatal for the same
        # reason as a failed query: reading it as a short page would
        # audit a truncated listing as complete.
        if ! page_count="$(printf '%s\n' "$page_json" | jq 'length' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: page count parse failed for state=${state} page=${page}: ${page_count}" >&2
          exit 1
        fi
        if [ "$page_count" -lt "$LISTING_PAGE_SIZE" ]; then
          break
        fi
        if [ "$page" -ge "$LISTING_PAGE_CAP" ]; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: ${state} issue listing for ${REPOSITORY} still full at page ${page} (> $(( (LISTING_PAGE_CAP - 1) * LISTING_PAGE_SIZE )) items); refusing to audit a truncated read" >&2
          exit 1
        fi
        page=$((page + 1))
      done
    }
    walk_state closed
    walk_state open
    seen_numbers=""
    while IFS="$(printf '\t')" read -r tracker_number closed_at tracker_state; do
      [ -n "$tracker_number" ] || continue
      # The per-tracker dedup between the two listing walks: a tracker
      # that appears in both (a close landing between the reads, or a
      # listing race) is judged once, on its first appearance.
      if grep -qxF "$tracker_number" <<< "$seen_numbers"; then
        continue
      fi
      seen_numbers="${seen_numbers}${tracker_number}
"
      trackers_found=$((trackers_found + 1))
      # The tracker's comment timeline, projected to body+created_at
      # (the two fields the classification reads). A possibly-
      # truncated timeline is not judged: the comments listing caps
      # at COMMENTS_PAGE_SIZE per page here, and a page that comes
      # back exactly full is refused loudly below rather than
      # audited (the #1515 polarity rule applied to the timeline
      # read; console-kb #4118 found the same gap in its audit and
      # landed the refusal as #4119 - the all-clear the
      # classification keys on is the LAST comment on a correctly
      # closed tracker, the one most likely past page 1).
      if ! comments_json="$("$gh_bin" api \
        "repos/${REPOSITORY}/issues/${tracker_number}/comments?per_page=${COMMENTS_PAGE_SIZE}" \
        --jq 'map({body, created_at})' 2>&1)"; then
        echo "startup_failure_patrol.sh: audit-tracker-closes: gh api failed for issue=${tracker_number}: ${comments_json}" >&2
        exit 1
      fi
      # The full-page refusal the comment block above states
      # (#1520: the claim existed, the code did not): a page that
      # returns exactly COMMENTS_PAGE_SIZE items may hold the
      # all-clear past page 1, so the audit refuses to judge it
      # rather than reporting a compliant close as a VIOLATION (or
      # the reverse) on a read it cannot see the end of. A short
      # page audits as below.
      comments_count="$(printf '%s\n' "$comments_json" | jq 'length' 2>&1)" || {
        echo "startup_failure_patrol.sh: audit-tracker-closes: comments count parse failed for issue=${tracker_number}: ${comments_count}" >&2
        exit 1
      }
      if [ "$comments_count" -ge "$COMMENTS_PAGE_SIZE" ]; then
        echo "startup_failure_patrol.sh: audit-tracker-closes: comment timeline for #${tracker_number} possibly truncated: the page returned exactly ${COMMENTS_PAGE_SIZE} comments, so the timeline may hold more past page 1 and the all-clear can be among them; walk the timeline by hand (or raise COMMENTS_PAGE_SIZE) before judging this close (#1520, the console-kb #4118/#4119 contract)" >&2
        exit 1
      fi
      # The tracker's close-event history, projected to
      # event+created_at (the two fields the per-close classification
      # reads), walked to its end with the loud cap the block on
      # EVENTS_PAGE_CAP states (#1533). The events endpoint is the
      # only read that carries a tracker's PAST closes - the issue
      # object and the listings expose only the current state - so a
      # reopened tracker's violations are here or nowhere.
      close_events=""
      events_page=1
      while [ "$events_page" -le "$EVENTS_PAGE_CAP" ]; do
        if ! events_json="$("$gh_bin" api \
          "repos/${REPOSITORY}/issues/${tracker_number}/events?per_page=${EVENTS_PAGE_SIZE}&page=${events_page}" \
          --jq 'map({event, created_at})' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: gh api failed for issue=${tracker_number} events page=${events_page}: ${events_json}" >&2
          exit 1
        fi
        page_events="$(printf '%s\n' "$events_json" | jq -r \
          '.[] | select(.event == "closed") | [.created_at] | @tsv' 2>&1)" || {
          echo "startup_failure_patrol.sh: audit-tracker-closes: events parse failed for issue=${tracker_number} page=${events_page}: ${page_events}" >&2
          exit 1
        }
        close_events="${close_events}${page_events}
"
        if ! events_count="$(printf '%s\n' "$events_json" | jq 'length' 2>&1)"; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: events count parse failed for issue=${tracker_number} page=${events_page}: ${events_count}" >&2
          exit 1
        fi
        if [ "$events_count" -lt "$EVENTS_PAGE_SIZE" ]; then
          break
        fi
        if [ "$events_page" -ge "$EVENTS_PAGE_CAP" ]; then
          echo "startup_failure_patrol.sh: audit-tracker-closes: close-event history for #${tracker_number} still full at page ${events_page} (> $(( (EVENTS_PAGE_CAP - 1) * EVENTS_PAGE_SIZE )) events); refusing to audit a possibly truncated read - a missed close event is a missed verdict (#1533)" >&2
          exit 1
        fi
        events_page=$((events_page + 1))
      done
      close_event_count="$(printf '%s' "$close_events" | grep -c . || true)"
      # Classification: only a comment whose body STARTS with the
      # clean-window heading (after leading whitespace) counts as
      # the all-clear - prose describing the close condition, the
      # shape every collateral close's reopen comment took, does
      # not. The all-clear is not time-ordered against the close:
      # the contract is "closed WITH that comment as the evidence",
      # so an all-clear present on the timeline is the evidence
      # regardless of which second each event landed in.
      if ! compliant="$(printf '%s\n' "$comments_json" | jq -r --arg heading "$CLEAN_WINDOW_HEADING" \
        '[.[] | select(((.body // "") | sub("^\\s+"; "") | startswith($heading)))] | if any then "true" else "false" end' 2>&1)"; then
        echo "startup_failure_patrol.sh: audit-tracker-closes: comments parse failed for issue=${tracker_number}: ${compliant}" >&2
        exit 1
      fi
      # One verdict per close event (#1533, the console-kb #4131
      # rule): a collateral-closed tracker that was reopened carries
      # its violations in its PAST closes, and each close is judged
      # by the same all-clear rule. The fallback: a state=closed
      # tracker whose event history returns no close events (the
      # events endpoint can lag or page oddly) is still judged once,
      # on the listing's closed_at, so the finally-closed verdicts
      # cannot silently disappear; a state=open tracker with no
      # close events has nothing to judge (it is compliant by being
      # open - the reopen is the remediation, not the violation).
      if [ "$close_event_count" -eq 0 ]; then
        if [ "$tracker_state" != "closed" ]; then
          continue
        fi
        close_events="${closed_at}
"
        close_event_count=1
      fi
      while IFS="$(printf '\t')" read -r close_at; do
        [ -n "$close_at" ] || continue
        closes_judged=$((closes_judged + 1))
        if [ "$compliant" = "true" ]; then
          audit_records="${audit_records}burst-tracker close audit: #${tracker_number} closed ${close_at}: OK - clean-window all-clear present on the timeline
"
        else
          violations=$((violations + 1))
          audit_records="${audit_records}burst-tracker close audit: #${tracker_number} closed ${close_at}: VIOLATION - closed with no clean-window all-clear comment on its timeline (the clean-window-body mode is the only evidence the close contract accepts)
"
        fi
      done <<EOF6
$close_events
EOF6
    done <<EOF5
$all_trackers
EOF5
    if [ "$trackers_found" -eq 0 ]; then
      printf 'burst-tracker close audit: no %s issues found\n' "$BURST_TRACKER_TITLE"
    fi
    printf '%s' "$audit_records"
    if [ "$violations" -gt 0 ]; then
      audit_status='violations'
      audit_level='warn'
    else
      audit_status='pass'
      audit_level='info'
    fi
    # The closes field (distinct from trackers: a reopened tracker
    # can carry several) keeps "N trackers, M closes" distinguishable
    # from "N trackers, N closes" - the under-judging this mode fixed
    # (#1533) was exactly that collapse, read as complete.
    printf 'BURST_TRACKER_CLOSE_AUDIT_SUMMARY: {"level":"%s","status":"%s","trackers":%s,"closes":%s,"violations":%s}\n' \
      "$audit_level" "$audit_status" "$trackers_found" "$closes_judged" "$violations"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Burst tracker close audit\n\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| status | trackers | close events judged | violations |\n' >> "$GITHUB_STEP_SUMMARY"
      printf '|--------|----------|--------------------|------------|\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| %s | %s | %s | %s |\n' \
        "$audit_status" "$trackers_found" "$closes_judged" "$violations" \
        >> "$GITHUB_STEP_SUMMARY"
    fi
    ;;
  ensure-label)
    # The incident-template labeling half (#1581, #886's unheld
    # follow-up): creates the `kind/incident` label when missing and
    # verifies it is present, printing one `label=kind/incident
    # status=present|absent|created` line. The Incident Report issue
    # template binds the label in its front matter, and GitHub
    # silently drops a front-matter label that does not exist (the
    # phantom-label defect #886 filed) - the drift suite
    # incident-template-label-drift.test.sh holds the template and the
    # label together in both directions, and this mode is the half a
    # workflow token can do: label creation is denied to agent tokens
    # (POST /repos/<repo>/labels is 403 mode_denied) while the
    # repository's own GITHUB_TOKEN in the incident-label-ensure
    # workflow's job (issues: write) is not - the same
    # repository-token-over-agent-token shape the stuck-queued-cancel
    # sweep (#1578) carries. The label's name, description and color
    # are the ones #1581's issue body specced. Idempotent: the create
    # fails harmlessly when the label already exists, and the verify
    # re-read always decides the reported state, so a delete between
    # runs is caught by the next run (a present-then-absent flip reds
    # the workflow job). Exit contract: 0 when the label is present
    # after the attempt (created or already there), 1 when it is
    # still absent (a permissions change on the token) or the
    # label-list read failed (a dead query must never read as
    # label-present).
    require REPOSITORY
    gh_bin="${GH:-gh}"
    label_name="${ENSURE_LABEL_NAME:-kind/incident}"
    label_description="${ENSURE_LABEL_DESCRIPTION:-Service-impacting incident per docs/severity-levels.md}"
    label_color="${ENSURE_LABEL_COLOR:-d93f0b}"
    gh_stderr="$(mktemp)"
    trap 'rm -f "$gh_stderr"' EXIT
    # The create: idempotent by the API's own duplicate-label failure,
    # which the || true arm absorbs (the patrol's Ensure-label step
    # uses the same shape for workflow-failure). The create's stderr
    # is captured to a scratch file and shown when the verify reads
    # absent, so a permission or validation failure names its own
    # error instead of only the generic absent diagnostic.
    create_stderr="$(mktemp)"
    "$gh_bin" label create "$label_name" \
      --repo "$REPOSITORY" \
      --description "$label_description" \
      --color "$label_color" \
      2>"$create_stderr" || true
    # The verify: re-read the live list and decide the state from it,
    # never from the create's exit code (a duplicate-label failure is
    # the healthy already-exists path, so only the list can tell the
    # two apart). The list read uses --limit 1000, gh label list's own
    # pagination bound (its default is 30 and this repository crossed
    # that count long ago: kind/* sorts after agent/*, ai-*,
    # alert-canary, ..., so a default read never reaches kind/* and
    # would report the just-created label absent - the exact
    # false-absent the first CI run of the ensure workflow red on).
    # A dead list query is fatal: an unknown label state must never
    # read as present.
    if ! label_list="$("$gh_bin" label list --repo "$REPOSITORY" \
      --limit 1000 --json name --jq '.[].name' 2>"$gh_stderr")"; then
      echo "startup_failure_patrol.sh: ensure-label: gh label list failed for repo=${REPOSITORY}: $(cat "$gh_stderr")" >&2
      exit 1
    fi
    if [ -s "$gh_stderr" ]; then
      cat "$gh_stderr" >&2
    fi
    if grep -qx "$label_name" <<< "$label_list"; then
      printf 'label=%s status=present\n' "$label_name"
      exit 0
    fi
    printf 'label=%s status=absent\n' "$label_name"
    echo "startup_failure_patrol.sh: ensure-label: label '${label_name}' still absent after the create attempt for repo=${REPOSITORY} (check the token's issues: write permission; the create's own error, if any, follows)" >&2
    if [ -s "$create_stderr" ]; then
      cat "$create_stderr" >&2
    fi
    rm -f "$create_stderr"
    exit 1
    ;;
  select-tracker)
    # The dedup-selection leg (issue #1543, the accepted
    # console-marketplace#1245 class, this repository's instance): the
    # search-then-reduce block four alerting workflow sites each
    # pasted inline (startup-failure-patrol.yml's open-issue check and
    # alert-canary.yml's liveness, notify-failure and staleness legs)
    # lives once here instead, so the copies cannot drift - the class
    # already fired in three sibling repositories (console-marketplace
    # #1244's four copies drifted between two commits of one PR,
    # homebrew-tap's #577/#912 lineage, console's five-site #25598),
    # and three of this repository's four sites landed within 72
    # hours of each other, each re-pasting rather than invoking a
    # shared mode. Contract: the selected number on stdout, exit 1 on
    # a dead query (a broken dedup must never read as no-open-issue -
    # the same exit-1 shape every other mode here carries), and a
    # multi-match reduced to the OLDEST open tracker with a warning on
    # stderr: a same-titled pair reaching a comment step breaks its
    # single-issue assumption, and this repository's own flap history
    # (the tracker collateral-closed and reopened nine times during
    # the Dec 7-9 burst, splitting the count record across #1472 and
    # #1502) is exactly what a second open tracker costs. The env
    # binding, not --arg, is deliberate and load-bearing: gh's --jq
    # rejects the external jq binary's --arg flag, so any port of an
    # inline jq pipeline into a gh --jq invocation must rebind
    # variables to env.VAR and export them to the gh child (the
    # docs#7861 porting rule); the title can interpolate workflow
    # names or other repo-controlled text, and the env form is the
    # shell-injection hardening console's #13720 fix established for
    # this same query.
    require REPOSITORY
    require SEARCH_TITLE
    gh_bin="${GH:-gh}"
    label="${LABEL:-workflow-failure}"
    export SEARCH_TITLE
    # The reduce-to-one projection: the jq program is a constant, the
    # title crosses via env.SEARCH_TITLE, and a multi-match emits a
    # [number, warning] pair whose warning names every match and
    # cites the runbook section documenting why a second open tracker
    # is load-bearing (the reopens record). 2>&1 inside the command
    # substitution captures a failed query's error text; a failure is
    # fatal (exit 1) with the exact gh diagnostic.
    if ! matches="$("$gh_bin" issue list \
      --repo "$REPOSITORY" \
      --state open \
      --label "$label" \
      --search "in:title \"${SEARCH_TITLE}\"" \
      --json number,title \
      --jq '[.[] | select(.title == env.SEARCH_TITLE) | .number] | if length > 1 then [ (sort | .[0]), ("::warning::title dedup matched " + (length | tostring) + " open issues (" + (sort | map(tostring) | join(", ")) + "); acting on the oldest only - see runbooks/mcp-server-operations/ci-incidents-and-escalation.md, the tracker-line reopens record, on why a second open tracker splits the burst record") ] elif length == 1 then [ .[0] ] else [] end' 2>&1)"; then
      echo "startup_failure_patrol.sh: select-tracker: gh issue list failed for repo=${REPOSITORY} title=\"${SEARCH_TITLE}\": ${matches}" >&2
      exit 1
    fi
    # Split the [number, warning] pair: the warning goes to stderr
    # (the run log), only the number to stdout, so a caller's
    # single-number assumption cannot be broken by output mixing.
    # An unparsable shape (a bare number, an object, a plain error
    # string) reads as a corrupt response and fails loudly rather
    # than printing as a selection - the same total-parser contract
    # patrol-liveness-count carries.
    existing="$(printf '%s\n' "$matches" | jq -r 'if type == "array" then (if length == 2 then .[1], (.[0] | tostring) elif length == 1 then (.[0] | tostring) else empty end) else error("unparsable select result") end' 2>&1)" || {
      echo "startup_failure_patrol.sh: select-tracker: unparseable gh issue list result for repo=${REPOSITORY} title=\"${SEARCH_TITLE}\": ${existing}" >&2
      exit 1
    }
    if grep -q '^::warning::' <<< "$existing"; then
      printf '%s\n' "$existing" | sed -n 's/^::warning:://p' >&2
      existing="$(printf '%s\n' "$existing" | grep -v '^::warning::')"
    fi
    if [ -n "$existing" ]; then
      printf '%s\n' "$existing"
    fi
    ;;
  *)
    echo "startup_failure_patrol.sh: unknown mode '$mode' (expected list-runs|patrol-body|clean-window-body|patrol-summary|canary-summary|patrol-liveness-count|liveness-migration-gap|stuck-queued-count|event-caller-failure-count|stuck-queued-cancel|stuck-queued-residue-count|audit-tracker-closes|ensure-label|select-tracker)" >&2
    exit 1
    ;;
esac
