// Package metrics provides bounded Prometheus metrics for the MCP server's
// tool-dispatch request path (see pkg/mcp/server).
//
// Metrics are always recorded in-process using closed, bounded label sets
// (tool names come from the fixed tool registry; error kinds are a short
// enum; cluster names are capped by the discovered cluster set). No raw
// error messages or unbounded values are ever used as label values.
// The cluster-name half of that invariant is enforced at the recording
// boundary itself (kubestellar-mcp#1634): the cluster-labeled Record*
// functions below map any name outside the set registered via
// SetDiscoveredClusters to the fixed "other" label, so a recording site
// cannot bypass the bound by forgetting a per-caller helper.
//
// The /metrics HTTP endpoint is only served when an operator explicitly
// configures --metrics-addr. When no address is configured, no listener is
// started and no data is exposed - metrics are collected in memory only.
package metrics

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"sync"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	apierrors "k8s.io/apimachinery/pkg/api/errors"

	"github.com/kubestellar/kubestellar-mcp/pkg/security/netguard"
)

// ErrorKind is a closed enum used to classify tool-call failures without
// leaking raw error text into metric labels.
type ErrorKind string

// Recognized error kinds. Keep this list short and closed - never derive an
// ErrorKind from a raw error string.
const (
	ErrorKindMarshal   ErrorKind = "marshal"
	ErrorKindK8sAPI    ErrorKind = "k8s_api"
	ErrorKindTimeout   ErrorKind = "timeout"
	ErrorKindBlockedIP ErrorKind = "blocked_ip"
	// ErrorKindAuthForbidden classifies an API-server authorization
	// rejection (403 Forbidden / 401 Unauthorized) distinctly from the
	// generic k8s_api kind: a locked-down kubeconfig denied the read the
	// analysis itself needs, which routes triage to the credential and
	// the server's authorization mode rather than to a tool defect
	// (kubestellar-mcp#1570).
	ErrorKindAuthForbidden ErrorKind = "auth_forbidden"
	// ErrorKindAIAPI classifies a non-2xx response from an AI provider API
	// (e.g. rate limiting, auth failure, server error) distinctly from a
	// local marshal/timeout failure, via the ErrAIAPIResponse sentinel the
	// provider clients wrap into their errors (pkg/ai/claude keeps
	// ErrAPIResponse as an alias of it, so existing errors.Is callers keep
	// working).
	ErrorKindAIAPI   ErrorKind = "ai_api"
	ErrorKindUnknown ErrorKind = "unknown"
)

// ErrAIAPIResponse is the sentinel wrapped into the error an AI provider
// client returns when the provider API answers with a non-2xx status (e.g.
// rate limiting, auth failure, server error). It lives in this package -
// below the classifier - so ClassifyError can name it and produce the
// ai_api error kind itself, instead of each provider client hand-inlining
// a cross-package bridge at its recording site (kubestellar-mcp#1786).
// Provider clients may alias it under their own exported name
// (pkg/ai/claude's ErrAPIResponse) for errors.Is compatibility.
var ErrAIAPIResponse = errors.New("ai provider api error")

// unknownCluster is the label value used when a tool call is not scoped to
// a specific cluster, keeping the "cluster" label bounded.
const unknownCluster = "none"

// otherCluster is the bounded label value recorded in place of a cluster
// name that is not in the registered discovered-cluster set (see
// SetDiscoveredClusters). It reuses the "other" value the per-caller
// bounding helpers already emit (pkg/mcp/server's boundedClusterLabel,
// pkg/deploy/mcp/gitops's boundedGitOpsClusterLabel,
// pkg/multicluster's RecordInBandMutationFailure), so collapsing those
// sites' unknown-name series and the boundary's unknown-name series onto
// one label value changes no series shape (kubestellar-mcp#1634).
const otherCluster = "other"

// discoveredClusters is the registered discovered-cluster name set that
// bounds the "cluster" label on the multicluster-operation and exec-fanout
// series. nil means no registration has happened yet; every name then maps
// to otherCluster (the conservative fallback, matching what
// pkg/mcp/server's boundedClusterLabel does when discovery fails). Guarded
// by discoveredClustersMu.
var discoveredClusters map[string]struct{}

// discoveredClustersMu guards discoveredClusters. RWMutex: recordings take
// the read lock on every observation, registrations the write lock on
// every discovery.
var discoveredClustersMu sync.RWMutex

// SetDiscoveredClusters registers the discovered-cluster name set that
// bounds the "cluster" label at the recording boundary (kubestellar-mcp
// #1634). It is fed from ClientManager.DiscoverClusters - the single
// discovery choke point both binaries share - so every recording site in
// the process bounds against the same set the mcpserver_active_clusters
// gauge counts. Re-registering replaces the set (discovery results are
// whole snapshots, not increments). An empty or never-issued registration
// maps every non-empty name to otherCluster rather than passing names
// through, so an unregistered process cannot grow the label space.
func SetDiscoveredClusters(names []string) {
	set := make(map[string]struct{}, len(names))
	for _, name := range names {
		if name != "" {
			set[name] = struct{}{}
		}
	}

	discoveredClustersMu.Lock()
	discoveredClusters = set
	discoveredClustersMu.Unlock()
}

// boundedClusterLabel maps a cluster name to its recorded label value at
// the recording boundary: "" normalizes to unknownCluster ("none"), a name
// in the registered discovered set passes through, and everything else -
// including every name when no set is registered - maps to otherCluster
// ("other"). This is the enforcement point for the package doc's "cluster
// names are capped by the discovered cluster set" invariant: no caller of
// the Record* functions below can mint a per-name series by forgetting a
// per-caller bounding helper (kubestellar-mcp#1634).
func boundedClusterLabel(cluster string) string {
	if cluster == "" {
		return unknownCluster
	}

	discoveredClustersMu.RLock()
	defer discoveredClustersMu.RUnlock()
	if _, ok := discoveredClusters[cluster]; !ok {
		return otherCluster
	}
	return cluster
}

// latencyBucketsAbove10s extends prometheus.DefBuckets with buckets above
// its 10s top finite bound, for the duration histograms whose companion
// alert thresholds sit at 10s
// (MCPServerHighGitOpsSyncLatencyP95/Drift/MulticlusterOperation/ExecFanout
// in docs/alerts/mcpserver-rules.yaml). Prometheus's histogram_quantile
// cannot return a value above a histogram's highest finite bucket bound:
// every observation above the last bound lands in the +Inf bucket, and a
// rank falling there is clamped to that bound. With DefBuckets alone the
// four 10s-threshold alerts therefore compared a value that can never
// exceed 10 against > 10 and could not fire (kubestellar-mcp#1645). The
// 2s-threshold histograms (tool/AI/discovery) keep plain DefBuckets: 2
// sits inside DefBuckets' finite range, so their alerts can fire.
// test HistogramQuantileAlertThresholdsAreBelowTopBucket (alert_rules_test.go)
// fails if an alert's threshold is not strictly below its metric's top
// finite bound, so the bucket sets and the alert thresholds cannot drift
// apart again.
var latencyBucketsAbove10s = append(append([]float64(nil), prometheus.DefBuckets...), 20, 30, 60, 120, 300)

// Registry is the Prometheus registry used for MCP server metrics. It is
// intentionally separate from prometheus.DefaultRegisterer so that this
// package can be wired in without pulling in default Go-runtime collectors.
var Registry = prometheus.NewRegistry()

var (
	// ToolCallsTotal counts completed tool invocations by tool, cluster, and
	// outcome status.
	ToolCallsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_tool_calls_total",
		Help: "Total number of MCP tool invocations.",
	}, []string{"tool", "cluster", "status"})

	// ToolDurationSeconds observes end-to-end latency per tool call.
	ToolDurationSeconds = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "mcpserver_tool_duration_seconds",
		Help:    "End-to-end latency of MCP tool calls, in seconds.",
		Buckets: prometheus.DefBuckets,
	}, []string{"tool", "cluster"})

	// ToolErrorsTotal counts tool call errors, classified by a closed
	// error-kind enum (never raw error messages).
	ToolErrorsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_tool_errors_total",
		Help: "Total number of MCP tool call errors, by error kind.",
	}, []string{"tool", "cluster", "error_kind"})

	// BuildInfo identifies the build a target is running, by version,
	// commit and build date (the standard *_build_info shape: a constant-1
	// gauge whose labels carry the identity). Those values exist in the
	// process already - internal/version.Version/BuildDate/GitCommit,
	// populated at build time by ldflags (Makefile and .goreleaser.yaml)
	// - but before this metric they surfaced only in the CLI --version
	// flag, the MCP initialize handshake's serverInfo.version, and the
	// release tooling, none of which a Prometheus reader can reach. An
	// operator scraping /metrics therefore could not tell which build a
	// target runs: a mixed fleet (a nightly, a stable, a locally built
	// `dev`) scrapes into indistinguishable series, and an alert firing
	// on one target is triaged with no version anchor on any of them.
	// Set once at startup by each binary's startup path via
	// SetBuildInfo, never written again; an unrecorded process exposes
	// no series at all rather than a misleading "dev"-defaulted one
	// (SetBuildInfo with an empty version refuses, so a wiring drop
	// fails loudly in CI's startup tests instead of publishing a silent
	// wrong identity).
	BuildInfo = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "mcpserver_build_info",
		Help: "Build identity of the running process (constant 1), by version, commit and build date.",
	}, []string{"version", "commit", "builddate"})

	// ActiveClusters reports the number of clusters reachable in the most
	// recent multi-cluster discovery. Published by every
	// multicluster.Executor entry point that resolves cluster names
	// (all-clusters fan-out, explicit-cluster fan-out, and single-cluster
	// leg), so explicit-cluster-only sessions keep it current
	// (kubestellar-mcp#1422).
	ActiveClusters = prometheus.NewGauge(prometheus.GaugeOpts{
		Name: "mcpserver_active_clusters",
		Help: "Number of clusters reachable in the most recent multi-cluster discovery.",
	})

	// AIQueryTotal counts completed AI-provider queries by provider and
	// outcome status. "provider" must be a short, closed identifier (e.g.
	// "claude") - never a raw model name or error string.
	AIQueryTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_ai_query_total",
		Help: "Total number of AI provider queries, by provider and status.",
	}, []string{"provider", "status"})

	// AIQueryDurationSeconds observes end-to-end latency of AI provider
	// queries, from request send to response parse.
	AIQueryDurationSeconds = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "mcpserver_ai_query_duration_seconds",
		Help:    "End-to-end latency of AI provider queries, in seconds.",
		Buckets: prometheus.DefBuckets,
	}, []string{"provider"})

	// AIQueryErrorsTotal counts AI provider query errors, classified by the
	// same closed error-kind enum used for mcpserver_tool_errors_total
	// (never raw error messages), mirroring that metric's pattern for the
	// tool-dispatch path.
	AIQueryErrorsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_ai_query_errors_total",
		Help: "Total number of AI provider query errors, by provider and error kind.",
	}, []string{"provider", "error_kind"})

	// AIQueryErrorStatusTotal subdivides the ai_api slice of
	// AIQueryErrorsTotal by why the provider rejected the request
	// (kubestellar-mcp#1848): a
	// closed status_class enum derived from the HTTP status code, never
	// the raw code, body, or error text. Every class maps to a distinct
	// triage action (see RecordAIQueryErrorStatus below for the enum and
	// the action each routes to), which error_kind="ai_api" alone cannot
	// express: a 429 rate limit and a 401 auth failure both classify as
	// ai_api, but one is waited out or retried while the other needs a
	// credential fix, and a 5xx is a provider outage to read against the
	// provider's status page - the three branches the AI-provider triage
	// section names with no series to branch on. Recorded only on the
	// non-2xx arm of the provider clients (the population that carries
	// error_kind="ai_api"): transport and decode failures have no status
	// code and stay classified by error_kind alone.
	AIQueryErrorStatusTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_ai_query_error_status_total",
		Help: "Total number of AI provider query errors rejected with an HTTP response, by provider and status class.",
	}, []string{"provider", "status_class"})

	// GitOpsSyncTotal counts GitOps sync resource outcomes by cluster and
	// action. action is a short, closed enum (created/updated/unchanged/
	// failed/skipped) - never a raw message.
	GitOpsSyncTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_gitops_sync_total",
		Help: "Total number of GitOps sync resource outcomes, by cluster and action.",
	}, []string{"cluster", "action"})

	// GitOpsSyncDurationSeconds observes end-to-end latency of a GitOps
	// sync operation (all manifests synced to one cluster in one call).
	// latencyBucketsAbove10s, not DefBuckets: its
	// MCPServerHighGitOpsSyncLatencyP95 alert threshold is 10s, and a
	// histogram_quantile over DefBuckets is clamped to DefBuckets' 10s
	// top finite bound, which makes that alert unable to fire
	// (kubestellar-mcp#1645).
	GitOpsSyncDurationSeconds = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "mcpserver_gitops_sync_duration_seconds",
		Help:    "End-to-end latency of GitOps sync operations, in seconds.",
		Buckets: latencyBucketsAbove10s,
	}, []string{"cluster"})

	// GitOpsDriftTotal counts detected GitOps drifts by cluster and drift
	// type. drift_type is a short, closed enum (missing/modified/error):
	// missing and modified are real drift, error is a resource whose check
	// could not be completed (API error, RBAC denial, mapper failure) -
	// recorded distinctly since kubestellar-mcp#1490 so an operator can
	// tell "genuinely absent" from "we could not look", the condition the
	// MCPServerGitOpsDriftCheckErrors alert fires on.
	GitOpsDriftTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_gitops_drift_total",
		Help: "Total number of GitOps drifts detected, by cluster and drift type.",
	}, []string{"cluster", "drift_type"})

	// GitOpsDriftDurationSeconds observes end-to-end latency of a GitOps
	// drift-detection operation (all manifests checked against one cluster
	// in one call). latencyBucketsAbove10s for the same reason as
	// GitOpsSyncDurationSeconds above: MCPServerHighGitOpsDriftLatencyP95's
	// 10s threshold cannot fire over DefBuckets' clamped
	// histogram_quantile (kubestellar-mcp#1645).
	GitOpsDriftDurationSeconds = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "mcpserver_gitops_drift_duration_seconds",
		Help:    "End-to-end latency of GitOps drift-detection operations, in seconds.",
		Buckets: latencyBucketsAbove10s,
	}, []string{"cluster"})

	// MulticlusterOperationTotal counts per-cluster outcomes of a
	// multi-cluster fan-out operation (pkg/multicluster.Executor's
	// executeAcrossClusters). cluster is bounded by the same discovered/
	// kubeconfig-context cluster set as every other cluster label in this
	// package; a fan-out tool call's overall mcpserver_tool_calls_total
	// entry is recorded separately with cluster="none", so this is the
	// only place per-cluster success/failure is observable for those
	// calls.
	MulticlusterOperationTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_multicluster_operation_total",
		Help: "Total number of per-cluster outcomes from multi-cluster fan-out operations, by cluster and status.",
	}, []string{"cluster", "status"})

	// MulticlusterOperationDurationSeconds observes per-cluster latency of
	// the operation run by a multi-cluster fan-out (the fn call in
	// pkg/multicluster.Executor's executeAcrossClusters). Same cluster
	// label bounds as MulticlusterOperationTotal. Surfaces slow-but-
	// eventually-successful clusters that the outcome counter cannot.
	// latencyBucketsAbove10s for the same reason as
	// GitOpsSyncDurationSeconds above:
	// MCPServerHighMulticlusterOperationLatencyP95's 10s threshold cannot
	// fire over DefBuckets' clamped histogram_quantile
	// (kubestellar-mcp#1645).
	MulticlusterOperationDurationSeconds = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "mcpserver_multicluster_operation_duration_seconds",
		Help:    "Per-cluster latency of multi-cluster fan-out operations, in seconds.",
		Buckets: latencyBucketsAbove10s,
	}, []string{"cluster"})

	// ExecFanoutTotal counts per-cluster outcomes of the exec-based
	// fan-out tool families that do NOT run through
	// multicluster.Executor: the helm release operations
	// (helm_install/helm_uninstall/helm_rollback, pkg/deploy/mcp/helm)
	// and kustomize_apply/kustomize_delete (pkg/deploy/mcp/kustomize),
	// which loop over target clusters and shell out to the helm/kubectl
	// binaries themselves. domain is a short, closed enum (helm/
	// kustomize) identifying the tool family; cluster is bounded by the
	// same discovered/kubeconfig-context cluster set as every other
	// cluster label in this package (both domains validate cluster names
	// before fan-out). These tools report per-cluster failures inside a
	// successful tool response (HelmResult/KustomizeResult
	// Status="failed"), so a fully-failing fan-out still records
	// mcpserver_tool_calls_total{status="success"} for the overall call
	// and this is the only metrics-visible per-cluster outcome for it.
	// Dry-run outcomes (would-* statuses) count as success, matching
	// aggregateHelmResults'/handleKustomizeOperation's success tallies.
	ExecFanoutTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_exec_fanout_total",
		Help: "Total number of per-cluster outcomes from exec-based fan-out tools (helm, kustomize), by domain, cluster and status.",
	}, []string{"domain", "cluster", "status"})

	// ExecFanoutDurationSeconds observes per-cluster latency of the
	// exec-based fan-out operations counted by ExecFanoutTotal (one helm
	// or kubectl subprocess per cluster). Same domain/cluster label
	// bounds as ExecFanoutTotal. Mirrors
	// MulticlusterOperationDurationSeconds's slow-but-eventually-
	// successful-cluster signal for the fan-out paths that bypass
	// multicluster.Executor. latencyBucketsAbove10s for the same reason
	// as GitOpsSyncDurationSeconds above:
	// MCPServerHighExecFanoutLatencyP95's 10s threshold cannot fire over
	// DefBuckets' clamped histogram_quantile (kubestellar-mcp#1645), and
	// a hung helm/kubectl subprocess is exactly an above-10s observation.
	// Observation scope: only the operations ExecFanoutTotal counts
	// observe here. On the helm side execHelm's observe flag separates
	// the three release operations (which observe) from the read-only
	// probes (helmList's `helm list`, helmReleaseExists's `helm status`,
	// which do not), so a slow release-discovery sweep cannot blend into
	// or dilute the operation latency MCPServerHighExecFanoutLatencyP95
	// and the Exec fan-out latency dashboard panel read
	// (kubestellar-mcp#1657). The kustomize side needs no such flag: its
	// observation site sits in handleKustomizeOperation's per-cluster
	// loop, around the same action call whose outcome the counter
	// records. One conservative exclusion remains: a dry-run
	// helmUninstall is counted by ExecFanoutTotal (its would-uninstall
	// outcome reaches aggregateHelmResults) but observes no duration,
	// because helmUninstall returns before execHelm without running a
	// subprocess - the inverse asymmetry of the probe one (a counted
	// operation without an observation, never an observation without a
	// count), so it cannot blend foreign latency into the histogram or
	// dilute it. helmInstall/helmRollback dry-runs run their subprocess
	// under --dry-run and observe; handleKustomizeOperation observes
	// around its would-apply/would-delete actions.
	ExecFanoutDurationSeconds = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "mcpserver_exec_fanout_duration_seconds",
		Help:    "Per-cluster latency of exec-based fan-out operations (helm, kustomize), in seconds.",
		Buckets: latencyBucketsAbove10s,
	}, []string{"domain", "cluster"})

	// DiscoveryLatencySeconds observes the time from a server's "initialize"
	// request receipt to its first "tools/list" response - the SLO 2
	// (Cluster Discovery Latency, docs/slo.md) SLI directly, unlike
	// ToolDurationSeconds which aggregates every tool call and only
	// approximates SLO 2 as a reference threshold. Recorded once per
	// connection by pkg/mcp/rpcloop.DiscoveryTimer; a client that calls
	// "tools/list" again later in the same session does not produce a
	// second observation.
	DiscoveryLatencySeconds = prometheus.NewHistogram(prometheus.HistogramOpts{
		Name:    "mcpserver_discovery_latency_seconds",
		Help:    "Time from an MCP 'initialize' request to the first 'tools/list' response, in seconds.",
		Buckets: prometheus.DefBuckets,
	})

	// ProtocolErrorsTotal counts JSON-RPC protocol-layer errors that end
	// in a wire error reply before any tool dispatch happens, by kind.
	// kind is a short, closed enum (parse_error/unknown_method/
	// invalid_params/unknown_tool) - never a raw method name, tool name,
	// or error string.
	//
	// These requests are invisible to ToolCallsTotal by construction: a
	// malformed line, an unrecognized method, an undecodable params
	// object, or a tools/call naming an unregistered tool never reaches
	// RecordToolCall, so a client stuck in any of those states produces
	// zero mcpserver_tool_* series while the process and its /metrics
	// endpoint stay healthy - the exact blind spot this counter closes
	// (see docs/slo.md "Alerting Guidance" for how to use it alongside
	// the tool-call error rate).
	ProtocolErrorsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_protocol_errors_total",
		Help: "Total number of JSON-RPC protocol errors replied before tool dispatch, by kind.",
	}, []string{"kind"})

	// ResponseWriteFailuresTotal counts JSON-RPC responses that could
	// not be written to the transport. Counted by rpcloop.SendResponse
	// itself (the single shared write point every response in both
	// binaries passes through) on every write error - a closed pipe after
	// the MCP client exits, EPIPE from a crashed client, or a
	// transport-level write failure.
	//
	// This is the only metrics-visible signal of a broken stdio
	// transport: the server keeps reading and dispatching requests, so
	// every mcpserver_tool_calls_total series keeps recording
	// status="success" while each response is silently lost, and SLO 1's
	// ratio-based alerts stay silent by construction (the numerator
	// never moves). A single series per process, no labels: the
	// transport is stdio-only and per-server, so there is nothing
	// bounded to subdivide by (kubestellar-mcp#1425).
	ResponseWriteFailuresTotal = prometheus.NewCounter(prometheus.CounterOpts{
		Name: "mcpserver_response_write_failures_total",
		Help: "Total number of JSON-RPC responses that failed to write to the transport.",
	})

	// DeprecatedToolCallsTotal counts tool invocations dispatched through
	// a deprecated alias rather than the tool's current name, by tool
	// (the alias's old name - the name the client actually sent, which
	// is what a migration effort needs to count). tool stays bounded the
	// same way mcpserver_tool_calls_total's does: aliases come from the
	// fixed registry, never from client input. Recorded by
	// rpcloop.InstrumentToolCall's deprecation leg in both servers, so
	// the sunset of a renamed tool is data-driven: the deprecation
	// policy (docs/ARCHITECTURE.md) removes an alias once this counter
	// shows its clients have migrated, instead of guessing a date
	// (kubestellar-mcp#1469).
	DeprecatedToolCallsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "mcpserver_deprecated_tool_calls_total",
		Help: "Total number of MCP tool invocations dispatched through a deprecated alias, by tool.",
	}, []string{"tool"})

	// DiscoveryFailuresTotal counts failed cluster-discovery runs, once
	// per failed run (not per failed tool call). Recorded at the two
	// discovery choke points' error arms: pkg/cluster.Discoverer.
	// DiscoverClusters (kubestellar-ops - the kubeconfig-load failure,
	// the not-yet-implemented source, and the unsupported source) and
	// pkg/multicluster.ClientManager.DiscoverClusters (kubestellar-deploy
	// - the shared choke point both binaries' fan-out paths funnel
	// through; its error return is intentionally never non-nil today, so
	// the recording is wired before the first real failure mode lands
	// there, the same "land before the next instance" posture the class
	// carries).
	//
	// This is the counterpart signal to mcpserver_active_clusters's
	// silent-by-design failure rule ("a failed discovery publishes
	// nothing, leaving the last value in place" - right for the gauge: a
	// transient kubeconfig error must not page, and
	// MCPServerActiveClustersDroppedToZero must keep firing only after a
	// discovery that succeeds with zero contexts). Without a counter,
	// the permanent-failure case rides the same silence as the transient
	// one: on a kubestellar-ops process whose kubeconfig becomes
	// unreadable after the startup discovery succeeded, every
	// cluster-labeled tool call fails in-band, the gauge holds its
	// startup value forever, no alert fires, and
	// mcpserver_tool_errors_total records the failures only as
	// error_kind="unknown" (ClassifyError maps a kubeconfig load failure
	// to no known kind), indistinguishable from any other unclassified
	// failure. The fifth member of the repo's "the only metrics-visible
	// signal of X" class (#1425 broken transport, #1410/#1643
	// pre-dispatch rejections, #1548 whole-cluster gitops failures,
	// #1467 executeSingle operation records), and the only one that had
	// no counter. A single series per process, no labels: the reason
	// strings come from fmt.Errorf wrapping and would be unbounded as a
	// label, the same shape ResponseWriteFailuresTotal is label-free for
	// (kubestellar-mcp#1736).
	DiscoveryFailuresTotal = prometheus.NewCounter(prometheus.CounterOpts{
		Name: "mcpserver_discovery_failures_total",
		Help: "Total number of failed cluster-discovery runs.",
	})
)

func init() {
	Registry.MustRegister(
		BuildInfo,
		ToolCallsTotal,
		ToolDurationSeconds,
		ToolErrorsTotal,
		ActiveClusters,
		AIQueryTotal,
		AIQueryDurationSeconds,
		AIQueryErrorsTotal,
		AIQueryErrorStatusTotal,
		GitOpsSyncTotal,
		GitOpsSyncDurationSeconds,
		GitOpsDriftTotal,
		GitOpsDriftDurationSeconds,
		MulticlusterOperationTotal,
		MulticlusterOperationDurationSeconds,
		ExecFanoutTotal,
		ExecFanoutDurationSeconds,
		DiscoveryLatencySeconds,
		ProtocolErrorsTotal,
		ResponseWriteFailuresTotal,
		DeprecatedToolCallsTotal,
		DiscoveryFailuresTotal,
	)
}

// RecordToolCall records a completed tool invocation. cluster may be empty
// for tools that are not scoped to a single cluster; it is normalized to
// "none" to keep the label bounded. When isError is true and errKind is
// empty, ErrorKindUnknown is recorded.
//
// cluster is bounded at this recording boundary (kubestellar-mcp#1634,
// extended here) exactly as the multicluster, exec-fanout and gitops pairs
// are: a name not in the registered discovered set (SetDiscoveredClusters)
// maps to "other", so a recording site that forgets a per-caller bounding
// helper cannot mint a per-name series on the tool-call family - the exact
// bypass the ops server's Decode closure would open if its
// boundedClusterLabel call were dropped (#794/#816), and the only
// cluster-labeled family the #1634/#1697 boundary passes had left to the
// per-caller helpers alone.
func RecordToolCall(tool, cluster string, duration time.Duration, isError bool, errKind ErrorKind) {
	cluster = boundedClusterLabel(cluster)

	status := "success"
	if isError {
		status = "error"
		if errKind == "" {
			errKind = ErrorKindUnknown
		}
		ToolErrorsTotal.WithLabelValues(tool, cluster, string(errKind)).Inc()
	}

	ToolCallsTotal.WithLabelValues(tool, cluster, status).Inc()
	ToolDurationSeconds.WithLabelValues(tool, cluster).Observe(duration.Seconds())
}

// ClassifyError maps a typed error into the closed ErrorKind enum using only
// errors.Is/errors.As and typed API checks - never err.Error() text matching
// - so the error_kind label stays bounded and independent of message
// wording. It returns ErrorKindUnknown for nil or unrecognized errors, and
// RecordToolCall additionally normalizes an empty ErrorKind to
// ErrorKindUnknown so callers may also pass "" directly.
func ClassifyError(err error) ErrorKind {
	if err == nil {
		return ErrorKindUnknown
	}

	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		return ErrorKindTimeout
	}

	if errors.Is(err, netguard.ErrBlockedIP) {
		return ErrorKindBlockedIP
	}

	// The AI-provider rejection arm: a wrapped ErrAIAPIResponse is a
	// provider-side non-2xx answer, classified ahead of the generic
	// fallback so the ai_api kind is produced by this single classifier
	// like every other enum value (kubestellar-mcp#1786).
	if errors.Is(err, ErrAIAPIResponse) {
		return ErrorKindAIAPI
	}

	// The authorization rejection must be classified ahead of the generic
	// APIStatus arm: a Forbidden/Unauthorized error also satisfies
	// apierrors.APIStatus, so the ordering is what keeps the two kinds
	// distinct (#1570).
	if apierrors.IsForbidden(err) || apierrors.IsUnauthorized(err) {
		return ErrorKindAuthForbidden
	}

	var apiStatus apierrors.APIStatus
	if errors.As(err, &apiStatus) {
		return ErrorKindK8sAPI
	}

	var syntaxErr *json.SyntaxError
	var unmarshalTypeErr *json.UnmarshalTypeError
	if errors.As(err, &syntaxErr) || errors.As(err, &unmarshalTypeErr) {
		return ErrorKindMarshal
	}

	return ErrorKindUnknown
}

// SetActiveClusters updates the active-cluster gauge.
func SetActiveClusters(n int) {
	ActiveClusters.Set(float64(n))
}

// SetBuildInfo records the build identity a process is running, as the
// constant-1 mcpserver_build_info series. version/commit/buildDate come
// from internal/version (populated at build time by ldflags); each
// binary's startup path records them once, immediately before the
// optional /metrics listener starts, so the series is present on a target
// from its first scrape. An empty version refuses with an error rather
// than recording a series labeled version="": the ldflags default for a
// plain `go build` is the literal "dev", so an empty value means the
// caller wired the wrong variable, and a silent empty-labeled series
// would read as a recorded identity while carrying none. Callers treat
// the error as fatal-to-metrics-startup (the same contract
// StartServer's bind failure carries): a wrong wiring must fail loudly,
// not publish a wrong identity.
//
// commit/buildDate may be empty (a build without those ldflags); those
// label values then record as the internal/version defaults verbatim
// ("unknown"), keeping the series shape stable while still carrying the
// version, which is the identity an operator triages on.
func SetBuildInfo(version, commit, buildDate string) error {
	if version == "" {
		return errors.New("metrics: SetBuildInfo requires a non-empty version")
	}

	// Reset before recording so a re-record replaces rather than
	// accumulates: each distinct label set is its own series in a
	// GaugeVec, so without this a second call would leave both the old
	// and the new identity live - two series answering "which build is
	// THIS process", a question with one answer. The reset is safe here
	// because this function is the family's only writer (the startup
	// path calls it once before the listener starts), so nothing else's
	// series can be dropped by it.
	BuildInfo.Reset()
	BuildInfo.WithLabelValues(version, commit, buildDate).Set(1)
	return nil
}

// RecordMulticlusterOperation records a single cluster's outcome from a
// multi-cluster fan-out operation. cluster is bounded at this recording
// boundary (kubestellar-mcp#1634): "" normalizes to "none" and a name not
// in the registered discovered set (SetDiscoveredClusters) maps to
// "other", so a caller-supplied fan-out target can grow the label space by
// at most {"other"} no matter how many distinct strings it sends.
func RecordMulticlusterOperation(cluster string, err error) {
	cluster = boundedClusterLabel(cluster)

	status := "success"
	if err != nil {
		status = "error"
	}

	MulticlusterOperationTotal.WithLabelValues(cluster, status).Inc()
}

// RecordMulticlusterOperationDuration records how long a single cluster's
// operation took within a multi-cluster fan-out. cluster is bounded at
// this recording boundary exactly as RecordMulticlusterOperation bounds
// it, so the counter and its duration twin can never disagree on the
// label value for the same observation.
func RecordMulticlusterOperationDuration(cluster string, duration time.Duration) {
	cluster = boundedClusterLabel(cluster)

	MulticlusterOperationDurationSeconds.WithLabelValues(cluster).Observe(duration.Seconds())
}

// ExecFanoutDomain is a closed enum of the exec-based fan-out tool
// families recorded by RecordExecFanout. It exists so call sites (and
// tests) can reference the exact label value the metric exposes rather
// than re-typing the string literal at every wire path, mirroring
// ProtocolErrorKind.
type ExecFanoutDomain string

// Recognized exec fan-out domains. Keep this list short and closed -
// never derive a domain from a raw tool name or error string.
const (
	// ExecFanoutHelm covers the helm release operations
	// (helm_install/helm_uninstall/helm_rollback) recorded by
	// pkg/deploy/mcp/helm.
	ExecFanoutHelm ExecFanoutDomain = "helm"
	// ExecFanoutKustomize covers kustomize_apply/kustomize_delete,
	// recorded by pkg/deploy/mcp/kustomize.
	ExecFanoutKustomize ExecFanoutDomain = "kustomize"
)

// RecordExecFanout records a single cluster's outcome from an exec-based
// fan-out operation (a helm or kubectl subprocess run against one
// cluster). cluster is bounded at this recording boundary
// (kubestellar-mcp#1634) exactly as RecordMulticlusterOperation bounds it:
// "" normalizes to "none" and a name not in the registered discovered set
// (SetDiscoveredClusters) maps to "other". domain must be one of the
// closed ExecFanoutDomain values; an empty domain is rejected rather than
// silently widening the label space, mirroring RecordProtocolError.
func RecordExecFanout(domain ExecFanoutDomain, cluster string, err error) {
	if domain == "" {
		return
	}
	cluster = boundedClusterLabel(cluster)

	status := "success"
	if err != nil {
		status = "error"
	}

	ExecFanoutTotal.WithLabelValues(string(domain), cluster, status).Inc()
}

// RecordExecFanoutDuration records how long a single cluster's exec-based
// fan-out operation took (one helm or kubectl subprocess). domain and
// cluster are normalized exactly as in RecordExecFanout.
func RecordExecFanoutDuration(domain ExecFanoutDomain, cluster string, duration time.Duration) {
	if domain == "" {
		return
	}
	cluster = boundedClusterLabel(cluster)

	ExecFanoutDurationSeconds.WithLabelValues(string(domain), cluster).Observe(duration.Seconds())
}

// healthzHandler is a minimal liveness probe: it reports 200 OK as soon as
// the HTTP listener is serving requests. It intentionally does not check
// any downstream dependency (this listener has no fixed one to check) - it
// only confirms the process/listener is alive. It is not a substitute for
// the tool-level and per-cluster diagnostics in
// runbooks/mcp-server-operations/README.md.
func healthzHandler(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte("ok"))
}

// RecordAIQuery records a completed AI provider query. provider must be a
// short, closed identifier (e.g. "claude") - never a raw model name or
// error string, to keep the label bounded. When err is non-nil and errKind
// is empty, ErrorKindUnknown is recorded, mirroring RecordToolCall.
func RecordAIQuery(provider string, duration time.Duration, err error, errKind ErrorKind) {
	status := "success"
	if err != nil {
		status = "error"
		if errKind == "" {
			errKind = ErrorKindUnknown
		}
		AIQueryErrorsTotal.WithLabelValues(provider, string(errKind)).Inc()
	}

	AIQueryTotal.WithLabelValues(provider, status).Inc()
	AIQueryDurationSeconds.WithLabelValues(provider).Observe(duration.Seconds())
}

// AIStatusClass is a closed enum classifying why an AI provider rejected a
// request, derived from the HTTP status code (never the raw code, body, or
// error text, so the label stays bounded). It exists so call sites (and
// tests) can reference the exact label value the metric exposes, mirroring
// ProtocolErrorKind and ExecFanoutDomain.
type AIStatusClass string

// Recognized AI provider status classes. Keep this list short and closed -
// never derive a class from a response body or error string. Each value
// maps to one triage action, the branches the AI-provider runbook section
// already names:
const (
	// AIStatusRateLimited classifies HTTP 429: the provider is throttling
	// this client. Triage: back off / retry, check the client's request
	// volume and the provider's rate limits. Not an outage on either
	// side.
	AIStatusRateLimited AIStatusClass = "rate_limited"
	// AIStatusAuth classifies HTTP 401/403: the provider rejected the
	// credential. Triage: fix the API key (rotation, env var, account
	// standing) - retrying cannot succeed until the credential changes.
	AIStatusAuth AIStatusClass = "auth"
	// AIStatusClientError classifies every other 4xx (e.g. 400/404/422):
	// the provider understood the request and refused it. Triage: the
	// request itself is defective - schema, model name, or payload - so
	// check the client's request construction, not the provider's health.
	AIStatusClientError AIStatusClass = "client_error"
	// AIStatusServerError classifies HTTP 5xx: the provider failed on its
	// own side. Triage: check the provider's status page; a sustained
	// concentration here is a provider outage, not a client defect.
	AIStatusServerError AIStatusClass = "server_error"
	// AIStatusOther classifies any other non-2xx status (1xx, 3xx, or an
	// unmapped code): the closed enum's fallback, the same role
	// ErrorKindUnknown plays for error_kind. A non-empty concentration
	// here means a new status shape landed worth its own class - a
	// classification gap to file, not a mystery.
	AIStatusOther AIStatusClass = "other"
)

// ClassifyAIStatus maps an HTTP status code to the closed AIStatusClass
// enum. It takes the numeric status the provider client already holds
// (resp.StatusCode at the non-2xx arm), never a string, so no raw response
// text can reach a label. 0 (no response - the transport-error arm) maps
// to the empty class, which RecordAIQueryErrorStatus rejects: this counter
// subdivides the ai_api population only, and a failure with no HTTP
// response is already classified by error_kind (timeout/marshal/unknown)
// with no status to subdivide by.
func ClassifyAIStatus(statusCode int) AIStatusClass {
	switch {
	case statusCode == 0:
		return ""
	case statusCode == http.StatusTooManyRequests:
		return AIStatusRateLimited
	case statusCode == http.StatusUnauthorized || statusCode == http.StatusForbidden:
		return AIStatusAuth
	case statusCode >= 400 && statusCode < 500:
		return AIStatusClientError
	case statusCode >= 500 && statusCode < 600:
		return AIStatusServerError
	default:
		return AIStatusOther
	}
}

// RecordAIQueryErrorStatus records one AI provider query rejection that
// carried an HTTP response, subdividing the error_kind="ai_api"
// population of mcpserver_ai_query_errors_total by why the provider
// rejected the request. Called by the provider clients' non-2xx arms with
// the response's status code; provider must be the same bounded, closed
// identifier RecordAIQuery takes. A status classifying to "" (no response)
// is rejected rather than widening the label space, mirroring
// RecordProtocolError.
func RecordAIQueryErrorStatus(provider string, statusCode int) {
	class := ClassifyAIStatus(statusCode)
	if class == "" {
		return
	}
	AIQueryErrorStatusTotal.WithLabelValues(provider, string(class)).Inc()
}

// RecordGitOpsSync records the per-action outcome counts and total duration
// of a completed GitOps sync operation. counts keys must be one of the
// closed SyncAction string values (created/updated/unchanged/failed/
// skipped); zero-valued or absent actions are not recorded. cluster is
// bounded at this recording boundary (kubestellar-mcp#1634) exactly as
// RecordMulticlusterOperation bounds it: "" normalizes to "none" and a name
// not in the registered discovered set (SetDiscoveredClusters) maps to
// "other" - the gitops callers run after GetConfig resolved the name
// against the kubeconfig, but this is the boundary that keeps the
// invariant true even for a future caller that forgets that ordering.
func RecordGitOpsSync(cluster string, duration time.Duration, counts map[string]int) {
	cluster = boundedClusterLabel(cluster)

	for action, n := range counts {
		if n > 0 {
			GitOpsSyncTotal.WithLabelValues(cluster, action).Add(float64(n))
		}
	}
	GitOpsSyncDurationSeconds.WithLabelValues(cluster).Observe(duration.Seconds())
}

// RecordGitOpsDrift records the per-type drift counts and total duration of
// a completed GitOps drift-detection operation. counts keys must be one of
// the closed DriftType string values (missing/modified/error); zero-valued or
// absent types are not recorded. cluster is bounded at this recording
// boundary (kubestellar-mcp#1634) exactly as RecordGitOpsSync bounds it.
func RecordGitOpsDrift(cluster string, duration time.Duration, counts map[string]int) {
	cluster = boundedClusterLabel(cluster)

	for driftType, n := range counts {
		if n > 0 {
			GitOpsDriftTotal.WithLabelValues(cluster, driftType).Add(float64(n))
		}
	}
	GitOpsDriftDurationSeconds.WithLabelValues(cluster).Observe(duration.Seconds())
}

// RecordDiscoveryLatency observes the SLO 2 discovery-latency SLI: the time
// from a connection's "initialize" request to its first "tools/list"
// response. Callers (pkg/mcp/rpcloop.DiscoveryTimer) are responsible for
// ensuring this is only invoked once per connection.
func RecordDiscoveryLatency(duration time.Duration) {
	DiscoveryLatencySeconds.Observe(duration.Seconds())
}

// ProtocolErrorKind is a closed enum of the JSON-RPC protocol-layer error
// conditions recorded by RecordProtocolError. It exists so call sites (and
// tests) can reference the exact label values the metric exposes, rather
// than re-typing the string literals at every wire path.
type ProtocolErrorKind string

// Recognized protocol-error kinds, matching the JSON-RPC error codes that
// trigger them: -32700 (parse), -32601 (unknown method), -32602 (invalid
// params), plus the registry-miss arm of a decoded "tools/call". Keep this
// list short and closed - never derive a kind from a raw method name, tool
// name, or error string.
const (
	// ProtocolErrorParse records a request line that failed JSON decoding
	// (JSON-RPC -32700, "Parse error"), wired in rpcloop.Loop.Run.
	ProtocolErrorParse ProtocolErrorKind = "parse_error"
	// ProtocolErrorUnknownMethod records a request whose method matches
	// no known MCP method (JSON-RPC -32601, "Method not found"), wired in
	// rpcloop.Dispatch's default arm.
	ProtocolErrorUnknownMethod ProtocolErrorKind = "unknown_method"
	// ProtocolErrorInvalidParams records a "tools/call" whose params
	// failed decoding (JSON-RPC -32602, "Invalid params"), wired at both
	// servers' handleToolsCall entry before InstrumentToolCall runs.
	ProtocolErrorInvalidParams ProtocolErrorKind = "invalid_params"
	// ProtocolErrorUnknownTool records a decoded "tools/call" whose name
	// matched no registered tool (both servers reply the single shared
	// -32602 "Unknown tool" code since kubestellar-mcp#1643's
	// rpcloop.ToolsCall skeleton; until #1643 kubestellar-deploy replied
	// -32601 for the identical condition), wired in
	// rpcloop.InstrumentToolCall's Found=false arm so both servers share
	// one wire point. Like the other kinds this request never reaches
	// the tool-call counters, so without it a client stuck calling a
	// renamed/removed/hallucinated tool name is invisible to every
	// mcpserver_* series (see kubestellar-mcp#1410).
	ProtocolErrorUnknownTool ProtocolErrorKind = "unknown_tool"
)

// RecordProtocolError records a JSON-RPC protocol-layer error that was
// replied to the client before any tool dispatch ran. kind must be one of
// the closed ProtocolErrorKind values; an empty kind is rejected rather
// than silently widening the label space.
func RecordProtocolError(kind ProtocolErrorKind) {
	if kind == "" {
		return
	}
	ProtocolErrorsTotal.WithLabelValues(string(kind)).Inc()
}

// RecordResponseWriteFailure records that a JSON-RPC response could not be
// written to the transport. Called by rpcloop.SendResponse itself, the
// single shared write point every response in both binaries passes through,
// so a server whose stdio client has exited (closed pipe, EPIPE) remains
// visible in metrics instead of looking healthy in every mcpserver_tool_*
// series while losing each response (kubestellar-mcp#1425). No labels: one
// series per process.
func RecordResponseWriteFailure() {
	ResponseWriteFailuresTotal.Inc()
}

// RecordDeprecatedToolCall records that a tool call was dispatched through
// a deprecated alias rather than the tool's current name (the v1.0
// deprecation cycle, kubestellar-mcp#1469). tool must be the alias's old
// name - the registered alias the call resolved through, never a raw
// client-supplied string - so the label stays bounded; an empty tool is
// rejected rather than silently widening the label space, mirroring
// RecordProtocolError.
func RecordDeprecatedToolCall(tool string) {
	if tool == "" {
		return
	}
	DeprecatedToolCallsTotal.WithLabelValues(tool).Inc()
}

// RecordDiscoveryFailure records that a cluster-discovery run failed.
// Called by the two discovery choke points' error arms -
// pkg/cluster.Discoverer.DiscoverClusters (kubestellar-ops) and
// pkg/multicluster.ClientManager.DiscoverClusters (kubestellar-deploy,
// whose error return is intentionally never non-nil today; the recording
// is wired there before the first real failure mode lands) - so a
// permanently-failing discovery stays visible in metrics instead of
// riding mcpserver_active_clusters's by-design silence ("a failed
// discovery publishes nothing, leaving the last value in place" keeps
// the gauge from paging on transient kubeconfig errors, but without this
// counter the permanent case was indistinguishable from the transient
// one in every mcpserver_* series; kubestellar-mcp#1736). Once per
// failed run, not per failed tool call. No labels: one series per
// process, the same shape RecordResponseWriteFailure carries.
func RecordDiscoveryFailure() {
	DiscoveryFailuresTotal.Inc()
}

// StartServer starts an HTTP server exposing the /metrics endpoint on addr
// and returns it so the caller can shut it down gracefully. It must only be
// called when an operator has explicitly configured a metrics address.
func StartServer(addr string) (*http.Server, error) {
	if addr == "" {
		return nil, errors.New("metrics: addr must not be empty")
	}

	mux := http.NewServeMux()
	mux.Handle("/metrics", promhttp.HandlerFor(Registry, promhttp.HandlerOpts{}))
	mux.HandleFunc("/healthz", healthzHandler)
	srv := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	errCh := make(chan error, 1)
	go func() {
		errCh <- srv.ListenAndServe()
	}()

	// Surface immediate bind failures (e.g. address already in use) to the
	// caller instead of only logging them from the goroutine.
	select {
	case err := <-errCh:
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			return nil, err
		}
	case <-time.After(50 * time.Millisecond):
	}

	return srv, nil
}

// Shutdown gracefully stops a metrics server started by StartServer.
func Shutdown(ctx context.Context, srv *http.Server) error {
	if srv == nil {
		return nil
	}
	return srv.Shutdown(ctx)
}
