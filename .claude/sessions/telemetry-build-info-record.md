# telemetry session 2026-12-18: kubestellar-mcp (mcpserver_build_info)

Repo: kubestellar/kubestellar-mcp (rotation: mcp was telemetry's least
recently covered repo - last telemetry merge #1707 Dec 17, while docs
#8071 open, tap #1113 branch parked Dec 18, console #26048 Dec 17,
marketplace #1440-era Dec 18, kb #4307 Dec 17). Clone: /tmp/kubestellar-mcp
(fresh).

## Prior-session carryover handled first

docs PR #8071 (telemetry/event-caller-record-legs-8067) went CONFLICTING
after PR #8072 merged (CHANGELOG [Unreleased] Added block: both PRs
appended at the same point). Rebased in /tmp/docsrepo onto main 52c7872,
keeping both bullets; 257 patrol/step-summary tests and 23 doc-drift
tests pass at the new head 3010fdc; force-pushed with lease and posted
the rebase note. Mergeable again.

## The finding (kubestellar-mcp)

`mcpserver_*` series are version-blind: internal/version.Version /
BuildDate / GitCommit are populated by ldflags (Makefile + goreleaser)
but surface only in --version, the MCP initialize handshake, and release
tooling. An operator scraping /metrics cannot tell which build a target
runs; a mixed fleet scrapes into indistinguishable series. No prior
finding (gh search: zero hits for build_info / version metric).

## What shipped (branch telemetry/build-info-record)

- pkg/metrics: BuildInfo GaugeVec (mcpserver_build_info, labels
  version/commit/builddate, constant 1) + SetBuildInfo(version, commit,
  buildDate) which refuses an empty version (fatal-to-metrics-startup
  contract, StartServer's bind-failure shape), records verbatim
  "unknown" defaults for missing commit/date, replaces on re-record.
- Both binaries' startup paths (pkg/cmd/root.go, pkg/deploy/cmd/root.go):
  a setBuildInfo seam var beside startMetricsServer; recorded before the
  listener starts; refusal exits 1 (ops) / returns the error (deploy)
  before any listener starts. Deploy root gains the internal/version
  import.
- Dashboard: "Build info" stat panel (Active clusters shape, one cell
  beside it, job matcher present, legend job - version (commit)).
- Docs: runbook inventory row (read first: the triage anchor),
  docs/slo.md Prometheus enumeration sentence, dashboards README panel
  row, CHANGELOG [Unreleased] Added entry.
- Tests: pkg/metrics/build_info_test.go (5 cases: record, verbatim
  defaults, empty-version refusal leaves no series, replace-not-
  accumulate, absent-until-recorded); pkg/cmd/root_build_info_test.go
  and pkg/deploy/cmd/root_build_info_test.go (recorded-before-start
  ordering from internal/version's real values via the real
  metrics.SetBuildInfo seam, refusal path never starts the listener).

## Constraints hit

- go test / go vet are blocked in the hive pod; go build of the three
  touched packages passes and CI (build-test.yml) is the verifier.
- No alert rule added: TestEveryCounterHasAlertCoverage covers
  _total counters only, and build_info is an identity label, not an
  outcome; a threshold alert on it would be the wrong shape (the
  metricsWithoutAlertCoverage exemption pattern is for counters).
