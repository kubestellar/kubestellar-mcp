# Session: scanner — fold-liveness cron-move gap guard (issue #1769, PR #1770)

Branch `scanner/fix-1769-fold-canary-window`, heads `21b0fcf` → `1282bbe` (CI repair
commit). PR #1770.

## What was done

- Root-cause triage (already on the issue from the prior cycle, re-verified here from
  the Actions API): the fold workflow is active, its `schedule:` block intact, cron
  moved 06:43 → 04:12 by `408f8ec` landing 04:14:17Z Dec 21 - 2 min after the new slot,
  ~90 min before the old - so the Dec 21 24h window held zero runs by construction and
  the canary's 08:04 firing filed the false alarm.
- Fix: migration-gap guard in `alert-canary.yml`'s fold-liveness step - before alarming
  on zero, compare newest scheduled run's `createdAt` against the fold workflow file's
  last change on main (path-scoped commits API); newest-run-predates-change =
  informational exit 0 (the staleness leg's predates-landing shape); postdates = real
  stop, alarm. Both queries unguarded under `set -euo pipefail` (dead query reds the
  run).
- New suite `scripts/__tests__/fold-liveness-migration-gap-drift.test.sh` (5 checks):
  guard's three parts, informational exit, guard-before-alarm ordering, dead-query
  convention, runbook record. Red-first verified (fails checks 1-3 on pristine main).
- Runbook twelfth-workflow paragraph documents the class; CHANGELOG `[Unreleased]` >
  `Fixed` entry added.

## CI repair on this branch

- shellcheck SC2337 (printf | grep -q under pipefail): moved the suite's six greps to
  the sibling suites' `<<< "$VAR"` here-string form; no assertion changes (5/5).
- `check-contributing-count-drift` Case 7: adding the suite moved the tree to 48
  `*.test.sh` files vs CONTRIBUTING.md's 47; carried the count to 48 in the same PR
  (the gate's own rule).

## Not done / left open

- Issue #1769 stays open until #1770 merges (the close conditions: merged PR +
  default-branch evidence + no open PR referencing it).
- Tomorrow's 04:12 UTC slot restores the fold cadence; the next canary run (08:04 UTC)
  reads count >= 1. With the guard, the same migration-day shape stays green.
- The other three liveness legs (patrol, audit, label-ensure) could carry the same
  guard shape if a cron move ever hits them; not done speculatively (their crons have
  not moved, and the guard's queries cost two API calls per leg per day).
