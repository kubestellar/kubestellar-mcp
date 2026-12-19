# Session: kubestellar-mcp #1745 - race detector on the integration suite

Date: 2026-12-19. Branch `quality/integration-race-1745`. Issue
kubestellar/kubestellar-mcp#1745.

## Repo rotation
mcp was quality's least recently covered repo (last quality issue there
#1720, Dec 18; every sibling covered later).

## The finding (#1745)
build-test.yml's unit suite runs `go test -race` but the Makefile's
test-integration target never has, and the integration suite is the only
place the two servers' concurrent wire compositions run (rpcloop.Loop.Run
+ shared writeMu, deploy's os.Pipe stdio swap with drain goroutine, the
real multicluster fan-out behind the wire tests) plus gitops.Syncer
round-trips against a live apiserver. Both production races in repo
history (#631, #857) were caught by -race in the unit suite only because
a unit test happened to hit the interleaving. CI evidence: integration
run 50465442626 completes in 16.3s inside a 20-min timeout, so the
detector's 2-5x cost fits easily.

## What shipped (this branch)
- Makefile: test-integration gains -race, with a comment naming #1745
  and the CGO/gcc requirement.
- scripts/__tests__/integration-race-detector.test.sh (3 checks): pins
  the Makefile recipe's -race, build-test.yml's unit -race, and no
  unraced go test over test/integration at either invocation site.
  Red-first verified in all three arms (Makefile reverted -> case 1 red;
  -race stripped from a copy of build-test.yml -> case 2 red; a
  copy-pasted unraced integration invocation appended to
  integration-test.yml -> case 3 red).
- CONTRIBUTING.md: the test-integration line names -race; a new bullet
  documents the parity, the drift suite, and WARNING: DATA RACE as a
  release blocker.
- test/integration/README.md: running-locally section names -race and
  why (the concurrent compositions only this suite runs).
- CHANGELOG.md: [Unreleased]/Added bullet.
- This session note.

## Local verification
- New suite: 3/3 green on the branch; red in each tampered arm.
- Full shell battery: 41/41 files pass (my suite included; the tree had
  40 before, CONTRIBUTING already said 41 - now accurate).
- shellcheck v0.12.0 (the CI pin) at --severity=warning: clean on the
  new suite (downloaded to /tmp/shellcheck-v0.12.0 since the sandbox has
  no shellcheck or xz; python lzma extracted the tarball).
- No .go files touched: the gofmt ratchet and coverage ratchets are
  unaffected; integration coverage profile shape is unchanged (same
  -coverprofile/-coverpkg flags).

## Gotchas
- The Makefile recipe line is tab-indented: `grep -E '^go test...'`
  matches nothing; anchor with `^[[:space:]]*` or `^\s*`.
- No gate pins CONTRIBUTING's suite count in this repo (unlike
  homebrew-tap's check_contributing_count_drift.py), so the 41 count is
  documentation only.
- go test cannot run in the sandbox (hive blocks it; #9845), and CGO
  gcc is absent anyway: CI is the authority for the -race run itself.
