# Session: kubestellar-mcp #1754 - CONTRIBUTING shell-suite count gate

Date: 2026-12-20. Branch `quality/contributing-count-drift-1754`,
issue kubestellar/kubestellar-mcp#1754.

## Repo rotation
mcp was quality's least recently covered repo (last quality merge
#1746 for #1745, Dec 19 17:03Z; every sibling covered later: docs
#8111 Dec 19, console-kb #4353, tap, console-marketplace #1466).

## The finding (#1754, filed 03:32Z)
CONTRIBUTING.md line 32's "Shell tests" bullet stated the suite size
by hand: "(41 files)" while the tree held 42 and CI's own Build and
Test log printed "42 / 42 files passed" (run 50560684826,
2026-12-20T00:45Z). Timeline: the sentence landed in c2fb69e
(2026-12-18, PR #1734) while the tree held 40; PR #1746's
integration-race suite made it 41-correct for hours; 186de09 (PR
#1751, Dec 19 16:09) added the 42nd with no doc touch. This is the
count-drift class accepted as kubestellar/console#25685 option A
(ruling 2026-12-11), adopted in homebrew-tap as
scripts/check_contributing_count_drift.py (PR #970); mcp had no
instance of the gate.

## What shipped (this branch)
- scripts/check_contributing_count_drift.py (new, stdlib-only):
  derives the count the way run_shell_tests.sh does (maxdepth-1
  *.test.sh under scripts/__tests__) and compares it to the integer in
  the claim sentence. Exit 1 names both numbers; exit 2 on a
  missing/rewritten claim line (a rewrite must update CLAIM_RE in the
  same PR). --root DIR for fixtures.
- scripts/__tests__/check-contributing-count-drift.test.sh (new,
  8 cases): agree/overstate/understate/missing-claim/missing-doc/
  missing-dir/decoy-files/real-repo, over synthetic mktemp fixtures
  plus the real tree. Red-first: case 7 failed on the pre-fix tree
  naming "CONTRIBUTING.md says 41 files, the suite holds 43" (the new
  suite itself is the 43rd file).
- CONTRIBUTING.md: count corrected 41 -> 43 (42 at filing + this
  suite), and the bullet now names the gate that enforces it.
- CHANGELOG.md: bullet folded into the staged v0.9.28 section via
  fold-unreleased-changelog.sh (the repo's standing mechanism;
  Unreleased left empty, release gate green for v0.9.28).
- Wiring: auto-discovery only - the suite lands under
  scripts/__tests__/*.test.sh, so run_shell_tests.sh picks it up and
  build-test.yml runs it on every PR + the daily 06:00 UTC schedule.
  No .github/workflows/** change.

## Relay pitfalls (same as telemetry's #1750 note)
1. hive-open-issue created #1754 with the auto-stamped
   `<!-- hive:filed-for-help quality -->` marker (no --ready-branch
   was passed because the branch was not pushed yet), so
   `hive-open-issue claim` was refused ("filed for outside help").
   Recovery per the telemetry #1750 session note: push the branch
   first, then `gh api -X PATCH repos/kubestellar/kubestellar-mcp/
   issues/1754 -F body=...` swapping the marker to
   `<!-- hive:ready-branch quality/contributing-count-drift-1754 -->`,
   then the claim is admitted and hive-open-pr's --issues flow works.
2. The gate's case-5b fixture needs a CONTRIBUTING with the claim
   line present, else the claim error (exit 2, different message)
   fires before the missing-dir error; first run had that arm wrong.
3. The doc count to write is 43, not 42: the new suite itself joins
   the discovered set, and the gate would flag 42 in the same PR.

## Verification
- New suite 8/8 green on the branch; red-first case 7 on pristine
  main (41 vs 43 after adding the suite; 41 vs 42 at filing).
- Full shell battery: 43/43 files pass (was 42).
- check_workflow_inline_drift.py OK; its py suite 28/28 OK;
  check_docs_tool_coverage.py 186 OK.
- Changelog suites green after fold; check-release-changelog.sh
  v0.9.28 OK (release-ready staged state).
- go test / lint / dco run in CI per repo policy (no local go).
