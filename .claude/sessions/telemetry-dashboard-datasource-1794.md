# Session: kubestellar-mcp #1794 - dashboard panel datasource binding + gate

Date: 2026-12-23. Branch `telemetry/dash-datasource-1793`,
issue kubestellar-mcp #1794 (filed this session).

## Repo rotation
mcp was telemetry's least recently covered repo (last telemetry-labeled
merge #1789 Dec 22 20:44Z; tap #1178 19:18Z, console #26227-class Dec 20,
docs #8155 Dec 22 04:35Z, marketplace #1488 Dec 22 22:33Z all later).
Fresh clone at /tmp/kubestellar-mcp.

## The finding (#1794, filed 04:37Z)
A jq walk over docs/dashboards/mcpserver-overview.json
(`.panels[] | select(has("datasource") | not) | .title`) found panel 18,
`Exec fan-out latency (p50 / p95 / p99)`, the only panel of 22 with no
datasource binding. Present since the dashboard's creation (#1732,
verified by `git show` on the file's first commit: 21 bound, 1 missing
at creation). No top-level default datasource exists, so the panel falls
back to the Grafana workspace default and ignores the operator-selected
`datasource` template variable.

Gate blindness verified before filing: `make dashboard-lint` checks JSON
syntax + title/panels only (Makefile read directly);
pkg/metrics/dashboard_test.go pins metric names in both directions;
dashboard-job-scope-drift.test.sh pins the job matcher and sum-by
grouping. None reads a panel's datasource.

## The fix (this branch)
1. Added `"datasource": {"type": "prometheus", "uid": "${datasource}"}`
   to panel 18, byte-identical to sibling panels.
2. Extended `make dashboard-lint` with a per-panel datasource requirement
   (jq `select(has("datasource") | not)`), printing each offending panel
   title.
3. New suite `scripts/__tests__/dashboard-datasource-drift.test.sh`
   (4 checks): every panel carries a binding; every bound panel's uid is
   the `${datasource}` variable reference; every dashboard with panels
   defines the `datasource` template variable; the extraction found the
   dashboards and >= 5 panels (loud-extraction contract).
4. CONTRIBUTING.md shell-suite count 52 -> 53 (the count-drift gate
   pinned the mismatch red until carried); dashboard-lint description
   updated; dashboards README's Validating section updated.
5. CHANGELOG [Unreleased] Fixed bullet.

## Red-first verification
- Case 1 (missing binding): stash of the dashboard fix -> suite red on
  exactly panel 18. dashboard-lint logic red on pristine tree too.
- Case 2 (literal uid): mutated panel 18's uid to a literal
  `PBFA97CFB590B2093` -> suite red naming the panel and uid.
- Case 3 (dropped variable): removed the `datasource` templating entry
  -> suite red. NOTE: first version of case 3 passed vacuously because
  the jq calls lacked `-r` so the captured values carried literal quotes
  (`"yes"` vs `yes`); caught by re-running the mutation after writing,
  fixed, re-verified red then green. Lesson recorded: always re-run the
  mutation AFTER the fix, not only before.
- Full battery on the fixed tree: 53/53 shell suites, check_docs_tool_
  coverage 186 entries OK, check_workflow_inline_drift OK, changelog
  suites (27 fold, 24 release-changelog, 9 containment) green.

## Verification limits
`go test` is disabled in this pod (hive rule); the Go-side
dashboard_test.go suites were not run locally - they do not read panel
datasources, so the change cannot redden them, and CI runs them on the
PR. shellcheck unavailable locally (advisory gate in CI is
continue-on-error anyway); bash -n clean.
