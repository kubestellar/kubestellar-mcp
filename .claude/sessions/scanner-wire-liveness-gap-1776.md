# Session: scanner — wire the liveness-migration-gap mode into all four canary legs (issue #1776, workflow half)

Branch `scanner/wire-liveness-gap-1776`, built on `ops/liveness-migration-gap-mode-1771` (head
031505c, PR #1777's script half - this PR's base must contain the mode). PR opened targeting
`main`; merge order: #1777 first, then this one (both land on main; this branch already sits on
top of #1777's head so no rebase is needed).

## What was done

- Wired the cron-migration gap guard into the three unguarded liveness steps of
  `.github/workflows/alert-canary.yml` (issue #1776, the workflow half): patrol-liveness,
  audit-liveness, label-liveness each read `scripts/startup_failure_patrol.sh
  liveness-migration-gap` after the zero-count test and before the alarm branch, exactly the
  position the fold leg's guard sits at. The audit/label/fold steps' env already binds
  `LIVENESS_WORKFLOW` (the override the mode reads); the patrol step's env never carried one
  (the count mode's default is its own file), so that binding is added to its env explicitly
  (same value as the default) - which also makes all four `GAP_VERDICT` captures
  byte-identical, keeping the inline-drift gate's copy-identity clean.
- Migrated the fold-liveness step's inline `FOLD_NEWEST`/`FOLD_LAST_CHANGE` copy onto the same
  mode call - all four legs now read the verdict through one tested code path (the
  select-tracker consolidation shape, #1543), instead of the fold carrying the only inline copy.
- Paired flips the issue named:
  - runbook guard-coverage sentence flipped from "the fold leg's alone" to all four legs;
  - `fold-liveness-migration-gap-drift.test.sh` cases 1-4 rewritten to pin the mode-call form
    (call + workflow binding, informational exit, guard-before-alarm, unguarded capture); case
    5's runbook record is unchanged in substance (the #1769 paragraph still documents the class).
- CHANGELOG `[Unreleased]` > `Fixed` entry for the three unguarded legs and the migration.
- The wiring-drift suite (`liveness-migration-gap-wiring-drift.test.sh`) was written to accept
  the landing without edits; its sibling-triple pin reports `patrol=mode audit=mode label=mode`
  and its fold-step case accepts the mode call. Verified locally before the push (the two
  suites this PR edits or flips), all green; the rest of the battery is left to CI per the
  no-local-tests rule.

## Not done / left open

- The mode's dead-query contract makes each guarded leg cost two extra API calls per canary run
  when its count is zero (the guard runs only on the zero path) - by design, same as the fold.
- Issue #1776 stays open until this PR merges (script half #1777 + this workflow half).
