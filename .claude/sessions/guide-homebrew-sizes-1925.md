# Session note: mcp #1925 - HOMEBREW.md binary-size freshness, third recurrence (2027-01-01)

Per-PR session note; do not append to shared notes files.

## Context

Guide rotation session. Repo chosen: kubestellar/kubestellar-mcp (least
recently guide-covered; last full session 2026-12-26, while homebrew-tap
ran 2026-12-31, console-kb 12-29, docs/console 12-30).

## Finding

`docs/HOMEBREW.md` line 46 cites the v0.9.28 linux/amd64 binary sizes
while the stable train and the tap formulas are on v0.9.29 (tagged
2026-12-27). Third recurrence of the one-release-behind freshness class:
#1726 (v0.9.25 -> 27), #1758 (v0.9.27 -> 28), now 28 -> 29. No gate
covers the page: `check_docs_tool_coverage.py` reads README.md and
docs/index.md only (by #1400 design).

## What shipped

- Issue #1925 filed (documentation, help wanted).
- Fix branch `guide/docs-homebrew-sizes-v0.9.29` @ 894f6d0 pushed as
  spec: version token swap plus one Unreleased Changed changelog bullet.
  Sizes measured live from the v0.9.29 release assets (ops 30,375,152 B
  uncompressed / 11,011,790 B tarball; deploy 29,312,768 B /
  10,368,990 B; both binaries print version 0.9.29).
- Gates on the branch: docs coverage 186 entries, contributing count,
  anchor drift 4/4, file-size ratchet 15/15, release-changelog 24/24,
  containment drift, fold --check pending-state unchanged from main.
- The filed-for-help marker reserves the PR for outside contributors;
  handoff comment posted per the #1899/#1291 precedent.

## Verified-not-a-gap (kept out of the issue queue)

- The Jan-1 alert-canary red is the designed fold-armed alarm: it filed
  #1921 and closed when fold PR #1920 merged the same morning.
- The stuck-queued zombie 47900771092 is documented terminal residue
  (runbook stuck-run-detectors.md, the #1599 class); the canary's
  residue mode resolves it `already_refused` on green days.
- README OpenCode curl one-liner re-verified live (VER=0.9.29, asset
  URL 200). Markdown relative-link walk: 0 broken repo-wide.
