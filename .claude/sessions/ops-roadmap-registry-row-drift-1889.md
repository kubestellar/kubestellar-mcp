# Session: ops/roadmap-registry-row-drift-1889 (issue #1889)

- Finding: ROADMAP.md's MCP Registry row one stable behind (Status stamp 2026-12-23,
  "stables listed through 0.9.28", "eleven stables v0.9.17-v0.9.28") while v0.9.29
  shipped Dec 27 and the registry lists it (limit=100: twelve stables 0.9.17-0.9.29).
  Fourth instance of the #1801 class; the #1815 cadence suite guards the cadence row
  only and declines the registry count, leaving this row unguarded.
- Fix: row refresh + new scripts/__tests__/roadmap-registry-row-drift.test.sh (8 checks)
  pinning the two tag-derivable claims (stables-listed-through == newest stable tag;
  Status stamp >= that tag's creator date). Count and nightly parenthetical stay
  unpinned (the #1331 v0.9.20 reason). Red-first: real-tree arm fails both claims on
  the pristine row. Battery 78/78, shellcheck 0.12.0 clean, ratchet strict green.
- Landing note: the issue was filed with --needs-decision (my error: no real risk
  category here), which parked it and put the filed-for-help marker on; the PR relay
  refuses to claim a marked issue. Branch 8c45843 pushed; the diff is documented in
  the issue comment. LESSON: when filing an issue I intend to work immediately, do
  not pass --needs-decision and do not embed the hive:filed-for-help marker in the
  body - either makes the issue unclaimable by me and blocks the PR relay.
