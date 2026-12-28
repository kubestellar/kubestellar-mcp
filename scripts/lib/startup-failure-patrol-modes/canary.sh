#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/canary.sh
#
# The canary-summary mode: the alert canary run's own outcome
# record, one JSON line over every detector leg the canary measured
# (#1572 and its extensions). Moved verbatim from the pre-split
# `case "$mode"` dispatch (issue #1796, the patrol split).
#
# Sourced, never executed: the arm runs in the entry script's own
# shell, so the record's stdout contract and its emit-then-exit
# polarity are unchanged by the split.

patrol_run_canary_summary() {
    # The single-line, machine-readable outcome record for the ALERT
    # CANARY run itself (#1572, the homebrew-tap #978 / console-kb
    # #4183 class, this repository's instance): the canary measures
    # nine detector windows a run - the patrol-liveness window (its
    # `Check startup-failure patrol ran in last 24h` step, #1536), the
    # audit-liveness window (its `Check dependency-audit ran in last
    # 24h` step, #1575's wiring), the label-liveness window (its
    # `Check incident-label-ensure ran in last 24h` step, #1624's
    # wiring), the fold-liveness window (its
    # `Check changelog-unreleased-fold ran in last 24h` step,
    # #1689's wiring), the stuck-queued window (its
    # `Check for stuck queued runs` step, #1551/#1557's wiring), the
    # event-caller window (its
    # `Check for event-caller startup failures` step, #1712's
    # wiring), the fold-outcome window (its
    # `Check the fold reached main (no armed pre-flight gate)`
    # step, #1822's wiring), the stuck-inprogress window (its
    # `Check for stuck in_progress runs` step, issue #1865's
    # specced wiring) and the notify-job window (its
    # `Check notify job health on recent scheduled runs` step, the
    # seven-workflow watch with the staleness leg) - but a run leaves
    # only its per-step echo lines behind, so a green window, a
    # detected dead patrol / dead audit / dead label-ensure / dead
    # fold / stuck run / failing event-caller sweep / failing notify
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
    #     (label_liveness "failure"), a dead fold workflow
    #     (fold_liveness "failure"), a stuck run
    #     (stuck_status "stuck"), a detected event-caller failure
    #     (event_caller_status "detected"), an armed fold gate
    #     (fold_outcome_status "pending") or a failing/overdue notify
    #     job (notify_status "failed" or "stale") is the canary
    #     DETECTING
    #     its class (that step files its own tracker and exits 1
    #     itself); the record carries it at info level and this mode
    #     exits 0 - the alarm belongs to the step that filed it, the
    #     same polarity patrol-summary's own "burst" status carries;
    #   - a DEAD QUERY on any leg (any <leg>_status/
    #     <leg>_liveness "query_error") is the one recorded error: the
    #     record is emitted first (so the failure is still
    #     grep-able), then the exit status carries it to the job
    #     conclusion for an if: always() step - a step that runs
    #     after a red alarm branch must not wash that red out;
    #   - an OUT-OF-VOCABULARY bound value fails BEFORE any emission
    #     (a partial record is worse than none - it reads as a run
    #     that happened), the same fail-fast contract the required-env
    #     guard carries.
    #
    # The leg vocabularies are the step-outcome sets their workflow
    # steps produce: patrol_liveness reads a DERIVATION over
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
    # after a successful query); fold_liveness reads its step's
    # outcome verbatim (the same shape, #1689's wiring); stuck_status
    # reads the stuck step's own status output
    # (clean|stuck|query_error); event_caller_status reads the
    # event-caller step's derived verdict (clean|detected|
    # query_error); fold_outcome_status reads the fold-outcome
    # step's derived verdict (clean|pending|query_error);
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
    canary_fold_outcome_status="${FOLD_OUTCOME_STATUS:-unknown}"
    canary_fold_outcome_action="${FOLD_OUTCOME_ACTION:-unknown}"
    # The stuck-inprogress window's legs (issue #1865, the #1830 fold-
    # outcome shape one window over; the record half of the workflow
    # wiring specced there after #1854's closing keyword orphaned
    # #1853's spec): the status and count legs read the
    # stuck-inprogress-count mode's own two-line stdout contract, and
    # the action leg reads the shared arm vocabulary without
    # cancel_clean (no sweep exists for this class, by the runbook's
    # own do-not-cancel discriminator). Unbound legs read unknown -
    # never clean, never 0, never none - until the workflow half
    # lands its bindings.
    canary_stuck_inprogress_status="${STUCK_INPROGRESS_STATUS:-unknown}"
    canary_stuck_inprogress_run_count="${STUCK_INPROGRESS_RUN_COUNT:-unknown}"
    canary_stuck_inprogress_action="${STUCK_INPROGRESS_ACTION:-unknown}"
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
    # The fold-outcome window's legs (kubestellar-mcp#1830, the
    # #1712 shape one window over; the record half of the
    # fold-outcome step PR #1822 landed without): the status leg
    # reads the fold script's own status vocabulary (clean gate vs
    # the pending armed gate the alarm branch files on), and the
    # action leg reads the shared arm vocabulary. The vocabulary is
    # the shared constants plus the unknown default - never a
    # second silent default, the same fail-fast contract every leg
    # above carries.
    # The two error arms below echo the raw env value into a
    # single-quoted stderr line, so the value is flattened first
    # (newline and carriage return to space, PR #1831's review
    # follow-up): a multi-line binding must not forge additional
    # log lines on the exit-1 path.
    canary_fold_outcome_status_flat="${canary_fold_outcome_status//$'\n'/ }"
    canary_fold_outcome_status_flat="${canary_fold_outcome_status_flat//$'\r'/ }"
    canary_fold_outcome_action_flat="${canary_fold_outcome_action//$'\n'/ }"
    canary_fold_outcome_action_flat="${canary_fold_outcome_action_flat//$'\r'/ }"
    case "$canary_fold_outcome_status" in
      unknown|clean|pending) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: FOLD_OUTCOME_STATUS must be one of ${FOLD_OUTCOME_STATUS_VOCABULARY} (got '${canary_fold_outcome_status_flat}')" >&2
        exit 1
        ;;
    esac
    case "$canary_fold_outcome_action" in
      unknown|none|issue|comment|cancel_clean) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: FOLD_OUTCOME_ACTION must be one of ${FOLD_OUTCOME_ACTION_VOCABULARY} (got '${canary_fold_outcome_action_flat}')" >&2
        exit 1
        ;;
    esac
    # The stuck-inprogress window's legs (issue #1865): the same
    # fail-fast contract, with the flattened-value guard the
    # fold-outcome pair carries (a multi-line binding must not forge
    # log lines on the exit-1 path) and vocabularies from the shared
    # STUCK_INPROGRESS_*_VOCABULARY constants. The action vocabulary
    # carries no cancel_clean member by design: the class has no
    # self-heal sweep (the runbook's jobs-endpoint discriminator - a
    # run whose jobs still run is a runner-capacity wait and must not
    # be cancelled), so the case spelling has no cancel_clean arm and
    # a mis-binding that tries it fails here.
    canary_stuck_inprogress_status_flat="${canary_stuck_inprogress_status//$'\n'/ }"
    canary_stuck_inprogress_status_flat="${canary_stuck_inprogress_status_flat//$'\r'/ }"
    canary_stuck_inprogress_action_flat="${canary_stuck_inprogress_action//$'\n'/ }"
    canary_stuck_inprogress_action_flat="${canary_stuck_inprogress_action_flat//$'\r'/ }"
    case "$canary_stuck_inprogress_status" in
      unknown|clean|detected|query_error) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: STUCK_INPROGRESS_STATUS must be one of ${STUCK_INPROGRESS_STATUS_VOCABULARY} (got '${canary_stuck_inprogress_status_flat}')" >&2
        exit 1
        ;;
    esac
    case "$canary_stuck_inprogress_action" in
      unknown|none|issue|comment) ;;
      *)
        echo "startup_failure_patrol.sh: canary-summary: STUCK_INPROGRESS_ACTION must be one of ${STUCK_INPROGRESS_ACTION_VOCABULARY} (got '${canary_stuck_inprogress_action_flat}')" >&2
        exit 1
        ;;
    esac
    # The stuck-inprogress status/action pair coherence (the same
    # broken-hand-off guard the sibling pairs carry): a clean window
    # only reaches the arm that filed nothing (none); a detected
    # window always reaches a filing arm (never none - a detected
    # residue window with no action is the invisible-action shape
    # this record exists to prevent); a dead query cannot have filed
    # anything (unknown). An unknown status keeps any action (the
    # unbound-measurement case until the workflow half lands its
    # STUCK_INPROGRESS_* bindings, the spec on issue #1865), the same
    # one-sided rule every sibling pair carries.
    if [ "$canary_stuck_inprogress_status" = "clean" ]; then
      case "$canary_stuck_inprogress_action" in
        unknown|none) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean STUCK_INPROGRESS_STATUS requires STUCK_INPROGRESS_ACTION none (got '${canary_stuck_inprogress_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_stuck_inprogress_status" = "detected" ]; then
      case "$canary_stuck_inprogress_action" in
        unknown|issue|comment) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a detected STUCK_INPROGRESS_STATUS requires a filing STUCK_INPROGRESS_ACTION, not none (got '${canary_stuck_inprogress_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_stuck_inprogress_status" = "query_error" ]; then
      if [ "$canary_stuck_inprogress_action" != "unknown" ]; then
        echo "startup_failure_patrol.sh: canary-summary: a query_error STUCK_INPROGRESS_STATUS requires the STUCK_INPROGRESS_ACTION literal unknown (got '${canary_stuck_inprogress_action}')" >&2
        exit 1
      fi
    fi
    # The stuck-inprogress status/count cross-checks, the same shape
    # the stuck-queued and event-caller pairs carry: a bound verdict
    # implies its count, so a binding pair that disagrees is a broken
    # hand-off, rejected before emission. A count is only validated
    # when its status is bound to a measured vocabulary value; an
    # unknown status keeps the unknown count (the absent measurement)
    # and rejects a numeric one - a successful query prints
    # clean|detected, so an unknown status riding a numeric count
    # cannot have come from the mode.
    if [ "$canary_stuck_inprogress_status" = "clean" ]; then
      case "$canary_stuck_inprogress_run_count" in
        0) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean STUCK_INPROGRESS_STATUS requires STUCK_INPROGRESS_RUN_COUNT 0 (got '${canary_stuck_inprogress_run_count}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_stuck_inprogress_status" = "detected" ]; then
      case "$canary_stuck_inprogress_run_count" in
        ''|*[!0-9]*|0)
          echo "startup_failure_patrol.sh: canary-summary: a detected STUCK_INPROGRESS_STATUS requires a positive-integer STUCK_INPROGRESS_RUN_COUNT (got '${canary_stuck_inprogress_run_count}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_stuck_inprogress_status" = "query_error" ] && [ "$canary_stuck_inprogress_run_count" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: a query_error STUCK_INPROGRESS_STATUS requires the STUCK_INPROGRESS_RUN_COUNT literal unknown (got '${canary_stuck_inprogress_run_count}')" >&2
      exit 1
    fi
    if [ "$canary_stuck_inprogress_status" = "unknown" ] && [ "$canary_stuck_inprogress_run_count" != "unknown" ]; then
      echo "startup_failure_patrol.sh: canary-summary: an unknown STUCK_INPROGRESS_STATUS requires the STUCK_INPROGRESS_RUN_COUNT literal unknown (got '${canary_stuck_inprogress_run_count}')" >&2
      exit 1
    fi
    # The fold-outcome status/action pair coherence (the same
    # broken-hand-off guard the event-caller and stuck pairs
    # carry): a measured status pins what its arm's action leg may
    # say. A clean gate only reaches the arm that filed nothing
    # (none); a pending gate always reaches a filing arm (never
    # none - a pending window with no action is the invisible-
    # action shape this record exists to prevent, and the exact
    # shape the 2026-12-26 run took when its fold-outcome step
    # filed #1826 while the run-wide action read none, the finding
    # kubestellar-mcp#1830 records). An unknown status keeps any
    # action (the unbound-measurement case until the workflow half
    # lands its FOLD_OUTCOME_* bindings), the same one-sided rule
    # the sibling pairs carry.
    if [ "$canary_fold_outcome_status" = "clean" ]; then
      case "$canary_fold_outcome_action" in
        unknown|none) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a clean FOLD_OUTCOME_STATUS requires FOLD_OUTCOME_ACTION none (got '${canary_fold_outcome_action}')" >&2
          exit 1
          ;;
      esac
    fi
    if [ "$canary_fold_outcome_status" = "pending" ]; then
      case "$canary_fold_outcome_action" in
        unknown|issue|comment) ;;
        *)
          echo "startup_failure_patrol.sh: canary-summary: a pending FOLD_OUTCOME_STATUS requires a filing FOLD_OUTCOME_ACTION, not none (got '${canary_fold_outcome_action}')" >&2
          exit 1
          ;;
      esac
    fi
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
    printf 'CANARY_SUMMARY: {"patrol_liveness":"%s","audit_liveness":"%s","label_liveness":"%s","fold_liveness":"%s","stuck_status":"%s","stuck_run_count":"%s","notify_status":"%s","notify_run_count":"%s","stuck_action":"%s","unvalidated_action":"%s","event_caller_status":"%s","event_caller_run_count":"%s","event_caller_action":"%s","fold_outcome_status":"%s","fold_outcome_action":"%s","stuck_inprogress_status":"%s","stuck_inprogress_run_count":"%s","stuck_inprogress_action":"%s","action":"%s"}\n' \
      "$canary_patrol_liveness" "$canary_audit_liveness" "$canary_label_liveness" "$canary_fold_liveness" "$canary_stuck_status" "$canary_stuck_run_count" \
      "$canary_notify_status" "$canary_notify_run_count" "$canary_stuck_action" "$canary_unvalidated_action" \
      "$canary_event_caller_status" "$canary_event_caller_run_count" "$canary_event_caller_action" \
      "$canary_fold_outcome_status" "$canary_fold_outcome_action" \
      "$canary_stuck_inprogress_status" "$canary_stuck_inprogress_run_count" "$canary_stuck_inprogress_action" "${CANARY_ACTION:-unknown}"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Canary summary\n\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| patrol_liveness | audit_liveness | label_liveness | fold_liveness | stuck_status | stuck_run_count | notify_status | notify_run_count | stuck_action | unvalidated_action | event_caller_status | event_caller_run_count | event_caller_action | fold_outcome_status | fold_outcome_action | stuck_inprogress_status | stuck_inprogress_run_count | stuck_inprogress_action | action |\n' >> "$GITHUB_STEP_SUMMARY"
      printf '|-----------------|----------------|----------------|--------------|-----------------|---------------|------------------|--------------|--------------------|-------------------|---------------------|--------------------|-------------------|-------------------|----------------------|------------------------|-----------------------|-------|--------|\n' >> "$GITHUB_STEP_SUMMARY"
      printf '| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |\n' \
        "$canary_patrol_liveness" "$canary_audit_liveness" "$canary_label_liveness" "$canary_fold_liveness" "$canary_stuck_status" "$canary_stuck_run_count" \
        "$canary_notify_status" "$canary_notify_run_count" "$canary_stuck_action" "$canary_unvalidated_action" \
        "$canary_event_caller_status" "$canary_event_caller_run_count" "$canary_event_caller_action" \
        "$canary_fold_outcome_status" "$canary_fold_outcome_action" \
        "$canary_stuck_inprogress_status" "$canary_stuck_inprogress_run_count" "$canary_stuck_inprogress_action" "${CANARY_ACTION:-unknown}" \
        >> "$GITHUB_STEP_SUMMARY"
    fi
    # A dead query on any leg must not read as a passing canary: the
    # record is emitted first, then the exit status carries it to the
    # job conclusion (a detected window above stays exit 0 - the
    # alarm belongs to the step that filed it).
    if [ "$canary_patrol_liveness" = "query_error" ] || \
       [ "$canary_stuck_status" = "query_error" ] || \
       [ "$canary_notify_status" = "query_error" ] || \
       [ "$canary_event_caller_status" = "query_error" ] || \
       [ "$canary_stuck_inprogress_status" = "query_error" ]; then
      exit 1
    fi
}
