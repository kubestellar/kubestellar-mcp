# Session: review-fix pass on PR #1914 (event-caller widening, tap-#1294 port)

Attempt 1 of 6 (Hive-Fix-Attempt: 1/6), 2026-12-31.

## Review findings addressed this pass

All six aggregated findings, on the review head 4bf3fa2:

1. (correctness/medium) Canary tracker BODY listed seven members
   (alert-canary.yml:558): inserted `copilot-automation.yml` into
   the BODY string's name list, so a detection of the new member
   files a tracker that names the workflow that fired (the same
   one-line edit #1715's commit bd14faf made for its own widening).
2. (correctness/medium) ci-incidents runbook class paragraph stale
   and one sentence false: the class paragraph (line 555) now says
   "the eight workflows", lists copilot-automation in the member
   list, names `workflow_dispatch` in the trigger set, and credits
   the #1294-ported widening; line 613's "seven-member class" now
   records both widenings; lines 619-620's false claim that
   copilot-automation "stay[s] invisible to it entirely" is
   corrected to name pr-verifier as the only one left invisible,
   with copilot-automation's dispatched runs now reddening the
   event-caller step as a third side-effect signal (still not a
   burst gate).
3. (correctness/medium) By-hand backstop jq array had seven names
   (stuck-run-detectors.md:527): added "Copilot PR Automation" to
   the documented by-hand query's membership array, so the manual
   half of the detector finds the eighth member's runs.
4. (correctness/medium) Case 2 admission gate not widened: the
   drift suite's unlisted-caller arm still required
   has_class_trigger before anything else, so a prt+dispatch-only
   infra-delegating workflow (copilot-automation's exact shape)
   never entered the walk. The gate now admits a file that carries
   a class trigger OR (workflow_dispatch AND pull_request_target),
   via a new has_dispatch_trigger arm - the same boundary
   prt_only_events enforces - and the fail message and header
   bullet describe the widened boundary. Verified red-first both
   ways: a simulated workflow_dispatch+pull_request_target
   infra-delegating file passes 6/6 on the pre-fix gate (reproduced
   the reviewer's simulation) and fails Case 2 on the widened gate;
   the real tree stays 6/6 green.
5. (correctness/info, style/info) Suite header comments still said
   seven-member: startup-failure-patrol.ecaller.test.sh:17-25,
   event-caller-watch-table-drift.test.sh:4-8 and
   event-caller-wiring-doc-drift.test.sh:10-12 now describe the
   eight-member class with the #1294-ported widening credited.
6. (intent-alignment/medium) Body's exhaustive-completeness claim
   had three exceptions: all three named sites plus the two
   straggler comment sites in the same defect class that the claim
   also covers - the watch table's own header comment in
   patrol-common.sh ("the seven event-triggered workflows" one
   comment block above the eight-row table), the mode body comment
   in stuck.sh ("one of the seven callers", "would need seven"),
   and the stuck-run-detectors item-3 "Both halves are wired"
   paragraph ("widened to its seven members") - now all carry the
   widened set, and the CHANGELOG entry's record-site sentence
   documents the review-fix pass.

## Constraint surfaces

- The file-size ratchet: the ci-incidents runbook (911->918),
  stuck-run-detectors.md (614->615), patrol-common.sh (345->346)
  and stuck.sh (585->586) each grew past their seeds; all four rows
  re-seeded at landed size under one reseed note naming the
  review-fix pass, following the manifest's own
  one-landing-one-reseed rule.
- No suite pins the changed prose (verified by grepping every
  suite that reads the runbooks, the canary or PATROL_TEXT for the
  edited strings); the wiring suite's item-14 slice anchor was
  already widened by the original PR.

## Verification

Full battery 80/80 files green at the fix head; the widened
Case 2 gate red-first on the simulated prt+dispatch file; ratchet
strict-mode green; actionlint-equivalent yaml parse OK; module and
suite syntax OK.
