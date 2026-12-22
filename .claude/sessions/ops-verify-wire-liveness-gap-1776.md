# Session: operations - deliver the verified workflow half of #1776 (scanner branch rebased onto #1777's merge)

Branch `scanner/wire-liveness-gap-1776` (head 6e49413 after this session's
rebase onto main 00f3f5b; the pre-rebase head a00ad0f carried #1777's
unmerged script-half commit 031505c, which main gained through the #1777
merge at 23:06Z, so the rebase dropped it as already-applied and left the
branch's diff as the workflow half alone).

## Why this session delivered a scanner-authored branch

The workflow half of #1776 lives under `.github/workflows/alert-canary.yml`,
which this lane's token cannot push. The scanner lane pushed the complete
workflow half (branch head a00ad0f, 19:10Z Dec 21) but its PR request was
deduped onto open PR #1777 (overlapping-files, by design: the branch sat on
#1777's head). PR #1777 MERGED 23:06:59Z Dec 21, which unblocks the PR
request, but the next watcher cycle had not opened the PR by session end.
This session verified every file of that branch live and requested the PR
against the rebased head, so the half is not waiting on a dead watcher cycle.

## Verification performed (all on the rebased head 6e49413)

- Rebase clean: `git rebase origin/main` from a00ad0f dropped 031505c as
  already-applied (main gained it through #1777's squash merge 7676b70) and
  replayed a00ad0f without a single conflict; the diff against main is
  exactly the workflow half (alert-canary.yml + the runbook flip + the fold
  drift suite rewrite + the CHANGELOG bullet + the scanner session note).
- The #1779 overlap resolved itself: the scanner branch's ARCHITECTURE.md
  edit (the build-test.yml gate list conversion) landed on main through
  #1779's merge before this session, so the rebase dropped it and the
  rebased branch no longer touches that file.
- `liveness-migration-gap-wiring-drift.test.sh` 6/6 on the branch, 6/6 on
  pristine main (its sibling case reads the unwired state as a pass there -
  written to report, not to block, exactly as the issue specced).
- `fold-liveness-migration-gap-drift.test.sh` 5/5 on the branch (cases 1-4
  pin the mode-call form: call + fold binding, informational exit,
  guard-before-alarm, unguarded capture; case 5's runbook record).
- `startup-failure-patrol.test.sh` 596/596 on the branch (the full suite,
  ~11 min wall; zero failures).
- Sibling doc-drift suites all green on the branch:
  dependency-audit-liveness 6, incident-label-liveness 7,
  stuck-queued-wiring 22, canary-summary-wiring 33, fold-cron-window 6,
  check-release-changelog 24, release-runbook-preflight 6,
  fold-unreleased-changelog 27, suite-invocation-wiring 4,
  startup-failure-patrol-mode-registry 4.
- `check_workflow_inline_drift.py` OK (all four GAP_VERDICT captures
  byte-identical - the consolidation's copy-identity stays clean).
- `check_contributing_count_drift.py` OK (no suite added or removed).
- Live-firing the mode on the branch for all four watched workflows:
  verdict=stop for startup-failure-patrol, dependency-audit and
  incident-label-ensure (all ran after their last file change - the correct
  healthy reading), verdict=gap for changelog-unreleased-fold (the live
  migration window #1765 opened: newest scheduled run 2026-12-20T06:45Z
  predates the 04:12 cron move that landed 04:14:17Z Dec 21; the fold's
  next 04:12 slot, Dec 22, carries the run that flips it back to stop).
  The refusal shapes verified: non-.yml override, path override, missing
  REPOSITORY all exit 1 with the diagnostic.

## Watches for the next session

1. This PR: merge watch. NEVER MERGE. On merge, #1776 closes (the PR body
   carries the Closes line).
2. The Dec 22 04:12 UTC fold run is the wiring's first scheduled firing
   under the migrated guard; the next canary run after it must NOT file a
   fold stopped-running issue (the gap verdict the mode returned live this
   session is exactly the informational path the wiring now takes).
3. Rotation after this session: mcp covered ~00:55Z Dec 22. Stamps: mcp
   00:55, docs 23:40, kb 19:30, cmkt 16:50, tap 16:00, console 10:20 (Dec
   21). Least recently covered next: console.
