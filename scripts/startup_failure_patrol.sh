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
#     "lookback_hours":26,"action":"unknown|skipped|commented|filed|
#     clean-window-all-clear|clean-window-no-tracker"}` plus the
#     generic $GITHUB_STEP_SUMMARY table when that variable is set
#     (the same convention check-g204-ledger.sh and
#     check-fuzz-matrix-completeness.sh already use in this repo). The
#     patrol is the only detector for the burst class, so its own
#     outcome record is the one place a silently skipped or failing
#     patrol would otherwise leave nothing grep-able behind: without it
#     a clean window, a detected burst and a dead query are
#     indistinguishable in the job log. The action leg is VALIDATED
#     (mcp #1818): an out-of-vocabulary PATROL_ACTION exits 1 before
#     any emission (a partial record is worse than none), and the
#     status/action pair is cross-checked the same way canary-summary
#     checks its legs - query_error requires skipped|unknown, pass a
#     clean-window action, burst a filing action (commented|filed,
#     comment kept for the documented by-hand command). The vocabulary
#     is the workflow's actual binding set, pinned in both directions
#     by the patrol-summary-wiring drift suite.
#   startup_failure_patrol.sh canary-summary
#     Emits the single-line, machine-readable outcome record for the
#     ALERT CANARY run itself (#1572, the homebrew-tap #978 /
#     console-kb #4183 class, this repository's instance):
#     `CANARY_SUMMARY:
#     {"patrol_liveness":"unknown|success|failure|cancelled|skipped|
#     query_error","audit_liveness":"unknown|success|failure|
#     cancelled|skipped","label_liveness":"unknown|success|failure|
#     cancelled|skipped","fold_liveness":"unknown|success|failure|
#     cancelled|skipped","stuck_status":"unknown|clean|stuck|
#     query_error","stuck_run_count":"unknown|0|N","notify_status":
#     "unknown|pass|failed|stale|query_error","notify_run_count":
#     "unknown|N","stuck_action":"none|issue|comment|cancel_clean|
#     unknown","unvalidated_action":"none|issue|comment|unknown",
#     "event_caller_status":"unknown|clean|detected|query_error",
#     "event_caller_run_count":"unknown|0|N","event_caller_action":
#     "none|issue|comment|cancel_clean|unknown","fold_outcome_status":
#     "unknown|clean|pending","fold_outcome_action":"none|issue|
#     comment|cancel_clean|unknown","action":"<what the run did>"}
#     ` plus the generic
#     $GITHUB_STEP_SUMMARY table when that variable is set (the same
#     convention patrol-summary and check-g204-ledger.sh use here).
#     One canary run measures eight detector windows (the
#     patrol-liveness step #1536, the audit-liveness step #1575, the
#     label-liveness step #1624, the fold-liveness step #1689, the
#     stuck-queued step #1551/#1557, the event-caller step #1712, the
#     fold-outcome step #1822 and the seven-workflow notify-job
#     health step with its staleness leg), and without this record
#     their outcomes are distinguishable only by reading the whole
#     job log: the alarm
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
#     A detected window (a failed patrol-liveness, audit-liveness,
#     label-liveness or fold-liveness step, a stuck run, a detected
#     event-caller window, an armed fold-outcome gate, or a failing
#     or overdue notify job) is the canary DETECTING its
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
#                       about the window ("clean-window-no-tracker"
#                       for a clean window with no open tracking
#                       issue, "commented" or "filed" when a burst
#                       issue was commented on or filed,
#                       "clean-window-all-clear" when the resolution
#                       comment was posted on a still-open tracking
#                       issue, "skipped" when a later step was skipped
#                       after a query error; "comment" is also
#                       accepted on a burst window for the documented
#                       by-hand command). Validated against the closed
#                       vocabulary above (mcp #1818): an
#                       out-of-vocabulary value exits 1 before any
#                       emission; defaults to "unknown"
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
#   FOLD_LIVENESS     - canary-summary only: the canary's
#                       changelog-unreleased-fold liveness window (its
#                       run count of the fold workflow over a 24h
#                       window, #1689's wiring - the fold-liveness step
#                       binds LIVENESS_WORKFLOW to the fold workflow's
#                       file through the same patrol-liveness-count
#                       mode), read from the step's outcome verbatim
#                       (success a measured live window, failure a
#                       detected dead fold - the step's zero-run alarm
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
#   FOLD_OUTCOME_STATUS - canary-summary only: the fold-outcome
#                       step's verdict over the armed pre-flight gate
#                       (kubestellar-mcp#1830, PR #1822's step):
#                       "clean" the gate is not armed (no bullets
#                       remain under [Unreleased] with a staged
#                       section present), "pending" the armed state
#                       the weekly stable's Changelog pre-flight
#                       reds on; vocabulary unknown|clean|pending,
#                       default "unknown" - never "clean".
#                       Cross-checked against FOLD_OUTCOME_ACTION
#                       (clean requires none, pending requires a
#                       filing action - never none), the same pair
#                       rule the sibling legs carry.
#   FOLD_OUTCOME_ACTION - canary-summary only: what the fold-outcome
#                       arm did about its window ("none"/"issue"/
#                       "comment" as above; the armed-gate class has
#                       no sweep - the remedy is a fold PR, not a
#                       cancel, so "cancel_clean" is reserved in the
#                       vocabulary the sibling arm legs share);
#                       vocabulary none|issue|comment|cancel_clean|
#                       unknown, default "unknown" - never "none".
#                       Cross-checked against FOLD_OUTCOME_STATUS the
#                       same way STUCK_ACTION is against STUCK_STATUS.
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
# or detected outcome (the detected states - a failed patrol-liveness,
# audit-liveness, label-liveness or fold-liveness step, a stuck run, a
# detected event-caller window, an armed fold-outcome gate, or a
# failing or overdue notify job - are the canary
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
# SC2034: now/lookback_hours are assigned here and read by the
# sourced mode modules (one shell instance - the #1796 split's
# sourcing contract); shellcheck sees each file standalone.
# shellcheck disable=SC2034
set -uo pipefail

mode="${1:-}"
now="${NOW:-$(date -u '+%Y-%m-%d %H:%M UTC')}"
lookback_hours="${LOOKBACK_HOURS:-26}"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=scripts/md_escape.sh
. "$repo_root/scripts/md_escape.sh"

# ─────────────────────────────────────────────────────────────────────────────
# The dispatch (issue #1796, the patrol split): one case arm per mode,
# generated over PATROL_MODES, each body sourced from its family
# module under scripts/lib/startup-failure-patrol-modes/. The mode
# registry lives once in modes.sh; this case block stays the dispatch
# surface the mode-registry drift suite derives its arm set from, and
# the unknown-mode error string below renders from the same registry
# (patrol_modes_list), so no landing can edit one site without the
# other. Each family module is sourced BEFORE the dispatch (sourcing
# is idempotent and cheap; the arms are one-line dispatches), and the
# arms themselves delegate by sourcing the family module's arm block,
# which runs in THIS shell: one process, one stdout/stderr, one exit
# status - every workflow capture and suite assertion is unchanged.
# ─────────────────────────────────────────────────────────────────────────────

# shellcheck source=scripts/lib/startup-failure-patrol-modes/patrol-common.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/patrol-common.sh"
# shellcheck source=scripts/lib/startup-failure-patrol-modes/modes.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/modes.sh"
# shellcheck source=scripts/lib/startup-failure-patrol-modes/burst.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/burst.sh"
# shellcheck source=scripts/lib/startup-failure-patrol-modes/canary.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/canary.sh"
# shellcheck source=scripts/lib/startup-failure-patrol-modes/liveness.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/liveness.sh"
# shellcheck source=scripts/lib/startup-failure-patrol-modes/stuck.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/stuck.sh"
# shellcheck source=scripts/lib/startup-failure-patrol-modes/dedup.sh
. "$repo_root/scripts/lib/startup-failure-patrol-modes/dedup.sh"

case "$mode" in
  list-runs)
    patrol_run_list_runs
    ;;
  patrol-body)
    patrol_run_patrol_body
    ;;
  clean-window-body)
    patrol_run_clean_window_body
    ;;
  patrol-summary)
    patrol_run_patrol_summary
    ;;
  canary-summary)
    patrol_run_canary_summary
    ;;
  patrol-liveness-count)
    patrol_run_patrol_liveness_count
    ;;
  liveness-migration-gap)
    patrol_run_liveness_migration_gap
    ;;
  stuck-queued-count)
    patrol_run_stuck_queued_count
    ;;
  event-caller-failure-count)
    patrol_run_event_caller_failure_count
    ;;
  stuck-queued-cancel)
    patrol_run_stuck_queued_cancel
    ;;
  stuck-queued-residue-count)
    patrol_run_stuck_queued_residue_count
    ;;
  audit-tracker-closes)
    patrol_run_audit_tracker_closes
    ;;
  ensure-label)
    patrol_run_ensure_label
    ;;
  select-tracker)
    patrol_run_select_tracker
    ;;
  __registry-list)
    # Tooling-only escape hatch (the mode-registry drift suite reads
    # the rendered list from the registry through it); never invoked
    # by any workflow and not part of the diagnostic's render order.
    patrol_registry_list
    ;;
  *)
    echo "startup_failure_patrol.sh: unknown mode '$mode' (expected $(patrol_modes_list))" >&2
    exit 1
    ;;
esac
