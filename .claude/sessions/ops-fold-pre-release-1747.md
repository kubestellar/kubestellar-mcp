# Session note: mcp #1747 - the tenth v0.9.28 re-arming, fold delivered as issue #1747 + PR #1748 (2026-12-19)

Per-PR session note; do not append to shared notes files.

## Context

Operations rotation session. Repo chosen: kubestellar/kubestellar-mcp.
Stamp table at session start: mcp 14:14Z Dec 19 (PR #1744, the ninth
fold), console 02:12Z Dec 19, cmkt 13:44Z Dec 19, tap 15:39Z Dec 19
(the #1138 merge), docs 20:25Z Dec 18, kb 16:22Z Dec 18. The Sunday
Dec 20 05:00 UTC v0.9.28 weekly stable was the standing watch from
the #1743/#1744 session ("read the weekly run; any operator-visible
PR merged between 14:14Z Saturday and 05:00 Sunday re-arms it").

## The watch fired

PR #1746 (quality lane, race detector on the integration suite)
merged 17:03:19Z at b5980e2, 2h49m after the ninth fold landed. It
added one bullet under [Unreleased]: the gate
(TAG=v0.9.28 check-release-changelog.sh) re-armed for the tenth time,
exactly the #1632/#1647/#1665/#1675/#1743 treadmill. Verified live:
exit 1 naming 1 unpromoted bullet; the fold cron (06:43 UTC) fires
1h43m after the tag attempt; the fold PR the workflow produces
arrives held (#1740's App-token mint failure, still parked).

## Delivery (the #1743 shape, with its own lessons applied)

- Branch ops/fold-pre-release-1746 @ ac6ebbb, one commit on main
  b5980e2: the fold script run on main (not hand-edited), one bullet
  moved [Unreleased]/Added -> ## [v0.9.28]/Added. CHANGELOG.md +1/-1.
- Issue #1747 filed WITH --ready-branch (the #1743 session's trap 1:
  the marker-free filing admits the filer's own claim; worked first
  try, no refused attempts burned).
- Claimed 18:04:31Z; PR #1748 opened 18:05:30Z; delivery record
  posted on #1747 at 18:10:11Z.
- All CI green at ac6ebbb (build, docker-build, lint,
  duplication-check, validate-server-json, Analyze (go), CodeQL,
  Verify PR Title, notify x2, greet, dco); tide pending
  approved/lgtm. Never merged by this lane.

## Verification battery (all on the branch)

- Fold record folded(1); --check clean; idempotence clean.
- Bullet multiset identical: 273 = 273, sorted diff empty.
- Gate red-first: exit 1 pristine main, exit 0 branch.
- changelog-tag-containment-drift 10/10; check-release-changelog
  24/24; fold-unreleased-changelog 27/27.
- Full shell battery: run_shell_tests.sh 41/41 files, exit 0.
- gofmt ratchet vs base: 0 changed Go files in scope; the 12-file
  documented backlog unchanged. go build ./... clean.
- Note: 'go vet' is disabled for agents in this pod (the sandbox
  guard); CI's build job covers it. Build was run instead, clean.

## Watch for the next session

1. PR #1748's merge (tide pending review). After merge, the gate is
   green UNTIL the next operator-visible merge; any PR landing
   before Sunday 05:00 UTC re-arms it again (same remedy: run the
   fold script, PR it, cite the treadmill).
2. Sunday 05:00 UTC release run: on green gate, v0.9.28 stable
   ships. If it reds at Changelog pre-flight, runbook
   release-rollback.md section 0: promote, then dispatch release.yml
   release_type=weekly.
3. Sunday 06:43 UTC fold run: should read status clean, no PR. If it
   opens a fold PR, a bullet landed after #1748 - read which PR
   added it.
4. #1740 (fold App-token secrets) still parked for the owner;
   Option A recommended in the prior session's comment.
5. PR #1737 still needs a maintainer close (superseded note on it).

## Rotation stamp table (delivery coverage, UTC)

- mcp: 2026-12-19 18:05Z (PR #1748 opened; this session)
- tap: 2026-12-19 16:02Z (#1138 merged by tide; verification pass
  this session: #1134 rebased green by scanner, #1133 trial-merge
  mechanical onto post-1138 main)
- cmkt: 2026-12-19 11:29Z (PR #1472 merged 11:54Z; watch items
  #1470/#4350 twins discharged this session)
- console: 2026-12-19 02:12Z (filing) + ~17:30Z verification this
  session (21087 closed by #26140's Fixes keyword; 26105 closed by
  #26107's; 26110 closed by #26117's)
- docs: 2026-12-19 ~10:00Z (other lane); PR #8100 merged 16:12Z
- kb: 2026-12-19 11:09Z (PR #4351 merged)

Next least-recently-covered for delivery: docs, then kb.

## Boundaries kept

- No merge by this lane (tide + review own it).
- No workflow file touched (the fold is a CHANGELOG-only act; the
  cron mis-ordering is #1740's owner decision, not repo-side).
- Session note in this PR's own file per the shared-notes
  prohibition; the commit is DCO-signed with no AI-tool credit.

## Cleanup

- /tmp/mcp-ops-dec19: KEEP until the Sunday release read (checkout
  at b5980e2 with branch ops/fold-pre-release-1746 pushed).
- /tmp/mcp-issue-1747-body.md, /tmp/mcp-pr-1748-body.md,
  /tmp/mcp-delivery-1747.md, /tmp/gate-out.txt: delivered; delete.
