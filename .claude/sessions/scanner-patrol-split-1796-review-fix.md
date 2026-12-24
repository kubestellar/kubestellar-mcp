# Session: review-fix pass on PR #1806 (patrol split, issue #1796)

Attempt 3 of 6 (Hive-Fix-Attempt: 3/6), 2026-12-24.

## Review finding addressed this pass

1. (medium) The attempt-2 lib-walk change made the documented-form
   case (issue #1808's `<manifest> --strict` form, no explicit root)
   stale: `build_fixture` plants an 810-line
   `scripts/lib/patrol-modes/hot_module.sh` in every fixture, but
   that case's manifest listed only three of the four fixture files,
   so the new recursive scripts/lib strict walk correctly failed the
   case's clean-fixture expectation - the one red check in the build
   job (CI run 51501446993, `check-file-size-ratchet.test.sh` 1/15).
   Fixed by adding the `hot_module.sh 850` row to that case's
   manifest, exactly as the fully-listed case at the top of the
   strict block already does. No SUT change: the checker behaved
   correctly; the fixture's manifest was incomplete. Suite back to
   15/15, full battery 63/63.

Attempt 2 of 6 (Hive-Fix-Attempt: 2/6), 2026-12-23.

## Review findings addressed

1. (medium) `patrol_run_event_caller_failure_count` defined twice,
   byte-identical, in `stuck.sh` (lines 82 and 224 at the review head):
   deleted the dead first copy (726 -> 585 lines). Verified both copies
   were byte-identical before deleting (diff of extracted bodies).
2. (medium) The size ratchet's strict walk did not reach
   `scripts/lib` (recursively), leaving the split's 2331 moved lines
   un-watched: added a `find scripts/lib -type f` arm to the strict
   walk in `scripts/check-file-size-ratchet.sh`, extended
   `check-file-size-ratchet.test.sh`'s fixture with an 810-line module
   under `scripts/lib/patrol-modes/` plus a red-first behavior check
   (suite now 13 checks, was 12), seeded manifest rows for the seven
   family modules at their current sizes, and verified the reviewer's
   probe red-first: a planted 900-line module fails strict with a
   named error (rc=1).
3. (low) The three repointed suites' `PATROL_SUITE` existence pin
   checked one part of nine and the failure message named the retired
   `startup-failure-patrol.test.sh`: switched
   stuck-queued/canary-summary/event-caller wiring suites to the
   pr-target-burst `ls <glob>` shape with the glob in the message.
   Also fixed the stale message in pr-target-burst itself.
4. (info) `pr-target-burst-doc-drift.test.sh` built `PATROL_TEXT` by
   glob while seven sibling suites hard-list the sourced modules:
   switched it to the hard-listed brace expansion of the seven module
   names the entry sources (kept the file at its 898-line ceiling by
   compressing the construction to one line and folding two blank
   lines).

## Verification

- Full battery: `./scripts/run_shell_tests.sh` 63/63 files pass.
- Ratchet strict on the real tree: OK (12 rows).
- pr-target-burst stays at exactly 898 lines (its manifest ceiling).
- changelog gates pass after adding the Unreleased/Fixed entry.

## Notes for the next pass

- The stuck suite part (974 lines) needed no seed change: the
  duplication was in the module, not the test part (verified by
  diffing the part against the pre-split monolith's stuck-family
  range: no duplicated sections).
- shellcheck is not installed in this sandbox; the edits use only
  constructs already present in the repo (quoted literal glob in `ls`,
  brace expansion in `cat`), which pass `--severity=warning` shapes
  elsewhere in the tree.
