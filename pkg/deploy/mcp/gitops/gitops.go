// Package gitops implements the detect_drift/sync_from_git/reconcile/
// preview_changes MCP tools for the kubestellar-deploy server. It was
// extracted from pkg/deploy/mcp (tools_gitops.go) as part of the per-domain
// decomposition tracked by epic #983; behavior is unchanged.
package gitops

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	upstreamgitops "github.com/kubestellar/kubestellar-mcp/pkg/gitops"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
	"k8s.io/client-go/rest"
)

// maxConcurrentClusters bounds how many clusters are processed concurrently
// by runClusterTasks.
const maxConcurrentClusters = 20

// otherGitOpsClusterLabel is the bounded label value used in place of a
// caller-supplied cluster name that does not match any cluster known to
// this server's kubeconfig (the gitops twin of pkg/mcp/server's
// otherClusterLabel).
const otherGitOpsClusterLabel = "other"

// ClusterAccess is the narrow slice of *multicluster.ClientManager that the
// gitops handlers need: discovering clusters and resolving per-cluster
// kubeconfigs.
type ClusterAccess interface {
	DiscoverClusters() ([]multicluster.ClusterInfo, error)
	GetConfig(clusterName string) (*rest.Config, error)
}

// ManifestSyncer applies manifests to a cluster.
type ManifestSyncer interface {
	Sync(ctx context.Context, manifests []upstreamgitops.Manifest, clusterName string, opts upstreamgitops.SyncOptions) (*upstreamgitops.SyncSummary, error)
}

// DriftDetector detects drift between git manifests and cluster state.
type DriftDetector interface {
	DetectDrift(ctx context.Context, manifests []upstreamgitops.Manifest, clusterName string) ([]upstreamgitops.DriftResult, error)
}

// Server holds the dependencies the gitops tool handlers need. It is built
// by the root package's thin adapter (gitops_adapter.go), which wires Access
// and the factories to *deploy/mcp.Server's manager and factory fields.
type Server struct {
	Access ClusterAccess
	// NewManifestReader is a factory for creating manifest readers.
	NewManifestReader func() *upstreamgitops.ManifestReader
	// NewManifestSyncer is a factory for creating manifest syncers.
	NewManifestSyncer func(*rest.Config) (ManifestSyncer, error)
	// NewDriftDetector is a factory for creating drift detectors.
	NewDriftDetector func(*rest.Config) (DriftDetector, error)
}

// DiscoverClusterNames maps the ClusterAccess discovery result to the
// names-only shape the canonical fanout.Deps interface declares
// (kubestellar-mcp#1639, child 3 of 3 decomposing kubestellar-mcp#1635).
// With this and AsFanout below, the concrete gitops.Server shape satisfies
// fanout.Deps with no change to its fields, so the handlers' re-inlined
// target-resolution prologues collapse to one fanout.ResolveTargets call
// each.
func (s *Server) DiscoverClusterNames() ([]string, error) {
	clusters, err := s.Access.DiscoverClusters()
	if err != nil {
		return nil, err
	}
	return clusterNames(clusters), nil
}

// discoverOnce runs one ClusterAccess discovery and returns both shapes the
// handlers need from it: the names-only target list (the fanout.Deps half)
// and the bounded label set (the knownGitOpsClusters half). Both handlers
// previously ran discovery twice per call - once through
// fanout.ResolveTargets's fallback and once inside knownGitOpsClusters for
// the failure arms' label bounding (kubestellar-mcp#1790) - while the two
// walks always observe the same Access and therefore produce the same set.
// A discovery failure propagates to the caller as an error, matching
// ResolveTargets's contract on the fallback path; the explicit-cluster path
// never needs the names, so handlers call this only when the caller passed
// no clusters (the one case where both halves need the walk).
func (s *Server) discoverOnce() (names []string, known map[string]bool, err error) {
	if s.Access == nil {
		return nil, nil, fmt.Errorf("gitops server has no cluster access")
	}
	clusters, err := s.Access.DiscoverClusters()
	if err != nil {
		return nil, nil, err
	}
	return clusterNames(clusters), clusterNameSet(clusters), nil
}

// clusterNames projects a discovery result into the names-only list
// DiscoverClusterNames returns, preserving the empty-but-non-nil shape the
// JSON response contract keeps (`targetClusters: []`, not null, when
// discovery finds nothing).
func clusterNames(clusters []multicluster.ClusterInfo) []string {
	names := make([]string, 0, len(clusters))
	for _, c := range clusters {
		names = append(names, c.Name)
	}
	return names
}

// resolveTargetsAndKnownClusters is the gitops handlers' single-walk
// replacement for the fanout.ResolveTargets + knownGitOpsClusters pair the
// two handlers each ran as two separate discovery walks per call
// (kubestellar-mcp#1790). It preserves fanout.ResolveTargets's observable
// contract exactly: an explicit cluster list is returned as-is with NO
// discovery for the targets (the append-preservation means a caller passing
// no clusters while discovery reports none still gets a nil slice, so the
// tools' JSON response keeps rendering `targetClusters: null`
// byte-identically), and the bounded label set comes from the same walk the
// fallback targets came from - one DiscoverClusters call per handler
// invocation either way. The label-set half keeps knownGitOpsClusters's
// conservative fallback (nil on discovery failure or empty discovery), so
// the failure arms' bounding degrades exactly as before.
func (s *Server) resolveTargetsAndKnownClusters(clusters []string) (targetClusters []string, known map[string]bool, err error) {
	if len(clusters) > 0 {
		// Explicit targets need no discovery walk; the label set still
		// needs one, exactly as the pre-#1790 knownGitOpsClusters call
		// did on this path.
		return clusters, s.knownGitOpsClusters(), nil
	}
	names, known, err := s.discoverOnce()
	if err != nil {
		return nil, nil, err
	}
	// append (not a fresh make) preserves the exact nil-ness semantics of
	// fanout.ResolveTargets over the caller's slice.
	return append(clusters, names...), known, nil
}

// gitopsFanoutDeps adapts the concrete *Server to the fanout.Deps
// interface. The gitops domain fans out through its own runClusterTasks
// worker pool (bounded at maxConcurrentClusters) rather than the shared
// multicluster.Executor, so the wrapper's execution arm reports that rather
// than silently doing nothing; discovery resolves through the
// DiscoverClusterNames method above.
type gitopsFanoutDeps struct {
	s *Server
}

// AsFanout returns this Server bound to the canonical fanout.Deps interface
// (kubestellar-mcp#1639), so fanout.ResolveTargets and any future
// fan-out-wide concern can consume the gitops domain's collaborators
// without the domain adopting the interface shape itself.
func (s *Server) AsFanout() fanout.Deps {
	return gitopsFanoutDeps{s: s}
}

func (f gitopsFanoutDeps) DiscoverClusterNames() ([]string, error) {
	return f.s.DiscoverClusterNames()
}

func (f gitopsFanoutDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return nil, fmt.Errorf("gitops domain fans out through its own bounded worker pool, not the executor")
}

// Compile-time interface compliance check, mirroring the guard the kubectl
// domain's adapter carries (kubectl.go).
var _ fanout.Deps = gitopsFanoutDeps{}

// DriftResult aggregates drift results from multiple clusters.
type DriftResult struct {
	Source       upstreamgitops.ManifestSource `json:"source"`
	TotalDrifts  int                           `json:"totalDrifts"`
	ClusterCount int                           `json:"clusterCount"`
	Drifts       []upstreamgitops.DriftResult  `json:"drifts"`
}

// SyncResult aggregates sync results from multiple clusters.
type SyncResult struct {
	Source    upstreamgitops.ManifestSource `json:"source"`
	DryRun    bool                          `json:"dryRun"`
	Summaries []upstreamgitops.SyncSummary  `json:"summaries"`
}

func runClusterTasks(clusterNames []string, fn func(string)) {
	sem := make(chan struct{}, maxConcurrentClusters)
	var wg sync.WaitGroup

	for _, clusterName := range clusterNames {
		sem <- struct{}{}
		wg.Add(1)
		go func(cluster string) {
			defer wg.Done()
			defer func() { <-sem }()
			fn(cluster)
		}(clusterName)
	}

	wg.Wait()
}

// boundedGitOpsClusterLabel validates a caller-supplied cluster name against
// this server's discovered kubeconfig contexts before it is used as a
// Prometheus label value by the whole-cluster failure arms (#1548's review).
// Before those arms existed, mcpserver_gitops_* series were only recorded
// inside DriftDetector.DetectDrift / Syncer.Sync, which run only after
// GetConfig resolved the name against the kubeconfig, so the cluster label
// was bounded to the kubeconfig context set - the invariant pkg/metrics
// documents. The failure arms record caller-supplied strings directly, and
// a garbage or unknown name that fails GetConfig would otherwise mint a new
// series per distinct string (unbounded cardinality), regardless of that
// invariant. Unrecognized names are mapped to the fixed
// otherGitOpsClusterLabel value; the tool response keeps the raw name so the
// in-band entry still tells the caller which name failed (the #1490
// contract). The discovered set is computed once per call, not per arm,
// since a fan-out's arms run concurrently against the same targets.
func (s *Server) boundedGitOpsClusterLabel(cluster string, known map[string]bool) string {
	if cluster == "" {
		return cluster
	}
	if known == nil {
		return otherGitOpsClusterLabel
	}
	if known[cluster] {
		return cluster
	}
	return otherGitOpsClusterLabel
}

// knownGitOpsClusters returns the set of cluster names this server's
// kubeconfig knows, or nil when discovery fails or returns nothing usable
// (the caller's labels then all bound to otherGitOpsClusterLabel, the same
// conservative fallback boundedClusterLabel uses).
func (s *Server) knownGitOpsClusters() map[string]bool {
	if s.Access == nil {
		return nil
	}
	clusters, err := s.Access.DiscoverClusters()
	if err != nil {
		return nil
	}
	return clusterNameSet(clusters)
}

// clusterNameSet projects a discovery result into the bounded label set
// knownGitOpsClusters hands its callers, or nil for an empty discovery
// (matching knownGitOpsClusters's nil-on-nothing-usable contract).
func clusterNameSet(clusters []multicluster.ClusterInfo) map[string]bool {
	if len(clusters) == 0 {
		return nil
	}
	known := make(map[string]bool, len(clusters))
	for _, c := range clusters {
		known[c.Name] = true
	}
	return known
}

// HandleDetectDrift detects drift between git and clusters.
func (s *Server) HandleDetectDrift(ctx context.Context, args json.RawMessage) (interface{}, error) {
	var params struct {
		Repo     string   `json:"repo"`
		Path     string   `json:"path"`
		Branch   string   `json:"branch"`
		Clusters []string `json:"clusters"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if params.Repo == "" {
		return nil, fmt.Errorf("repo is required")
	}

	source := upstreamgitops.ManifestSource{
		Repo:   params.Repo,
		Path:   params.Path,
		Branch: params.Branch,
	}

	// Read manifests from git
	reader := s.NewManifestReader()
	defer reader.Cleanup()

	manifests, err := reader.ReadFromGit(ctx, source)
	if err != nil {
		return nil, fmt.Errorf("failed to read manifests from git: %w", err)
	}

	if len(manifests) == 0 {
		return map[string]interface{}{
			"message": "No manifests found in repository",
			"source":  source,
		}, nil
	}

	// Resolve target clusters and the bounded label set from ONE discovery
	// walk: when the caller passed no clusters, both the fan-out fallback
	// and the failure arms' label bounding need the same discovered set, so
	// discoverOnce serves both halves rather than the handler running
	// discovery twice per call (kubestellar-mcp#1790). An explicit cluster
	// list skips discovery for targets exactly as
	// fanout.ResolveTargets does, and the label set still comes from the
	// one walk the bounding needs.
	targetClusters, knownClusters, err := s.resolveTargetsAndKnownClusters(params.Clusters)
	if err != nil {
		return nil, err
	}

	// Detect drift on each cluster
	result := &DriftResult{
		Source:       source,
		ClusterCount: len(targetClusters),
	}

	allDrifts := make([]upstreamgitops.DriftResult, 0)
	var mu sync.Mutex

	// A per-cluster failure below records DriftTypeError, not
	// DriftTypeMissing: nothing about the cluster's manifests was checked,
	// so the state is unknown rather than missing - counting a whole
	// cluster's failure as per-resource missing drift was the conflation
	// kubestellar-mcp#1490 split out of the missing value. Each failure arm
	// also records its own mcpserver_gitops_drift_total observation via
	// metrics.RecordGitOpsDrift (kubestellar-mcp#1548): the recording call
	// otherwise lives inside DriftDetector.DetectDrift, which never runs on
	// these arms, so a whole-cluster failure produced an in-band
	// DriftTypeError entry in the tool response while the
	// MCPServerGitOpsDriftCheckErrors alert read a clean window. One
	// observation per failed cluster, the same count the response's entry
	// list carries; no arm both appends a failure entry and runs the
	// detector for the same cluster, so nothing double-counts. The
	// observation's cluster label is bounded against the kubeconfig set
	// (boundedGitOpsClusterLabel), keeping pkg/metrics' "cluster names are
	// capped by the discovered cluster set" invariant on arms that record
	// caller-supplied names before GetConfig bounds them.
	runClusterTasks(targetClusters, func(cluster string) {
		armStart := time.Now()
		config, err := s.Access.GetConfig(cluster)
		if err != nil {
			metrics.RecordGitOpsDrift(s.boundedGitOpsClusterLabel(cluster, knownClusters), time.Since(armStart), map[string]int{
				string(upstreamgitops.DriftTypeError): 1,
			})
			mu.Lock()
			allDrifts = append(allDrifts, upstreamgitops.DriftResult{
				Cluster:     cluster,
				DriftType:   upstreamgitops.DriftTypeError,
				Differences: []string{fmt.Sprintf("Failed to get config: %v", err)},
			})
			mu.Unlock()
			return
		}

		detector, err := s.NewDriftDetector(config)
		if err != nil {
			metrics.RecordGitOpsDrift(s.boundedGitOpsClusterLabel(cluster, knownClusters), time.Since(armStart), map[string]int{
				string(upstreamgitops.DriftTypeError): 1,
			})
			mu.Lock()
			allDrifts = append(allDrifts, upstreamgitops.DriftResult{
				Cluster:     cluster,
				DriftType:   upstreamgitops.DriftTypeError,
				Differences: []string{fmt.Sprintf("Failed to create detector: %v", err)},
			})
			mu.Unlock()
			return
		}

		drifts, err := detector.DetectDrift(ctx, manifests, cluster)
		if err != nil {
			metrics.RecordGitOpsDrift(s.boundedGitOpsClusterLabel(cluster, knownClusters), time.Since(armStart), map[string]int{
				string(upstreamgitops.DriftTypeError): 1,
			})
			mu.Lock()
			allDrifts = append(allDrifts, upstreamgitops.DriftResult{
				Cluster:     cluster,
				DriftType:   upstreamgitops.DriftTypeError,
				Differences: []string{fmt.Sprintf("Failed to detect drift: %v", err)},
			})
			mu.Unlock()
			return
		}

		mu.Lock()
		allDrifts = append(allDrifts, drifts...)
		mu.Unlock()
	})

	result.Drifts = allDrifts
	result.TotalDrifts = len(allDrifts)

	return result, nil
}

// HandleSyncFromGit syncs manifests from git to clusters.
func (s *Server) HandleSyncFromGit(ctx context.Context, args json.RawMessage) (interface{}, error) {
	var params struct {
		Repo      string   `json:"repo"`
		Path      string   `json:"path"`
		Branch    string   `json:"branch"`
		Clusters  []string `json:"clusters"`
		DryRun    bool     `json:"dry_run"`
		Namespace string   `json:"namespace"`
		Include   []string `json:"include"`
		Exclude   []string `json:"exclude"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	if params.Repo == "" {
		return nil, fmt.Errorf("repo is required")
	}

	// Validate namespace override to prevent access to system namespaces (#377).
	if params.Namespace != "" {
		if err := nsval.ValidateNamespace(params.Namespace); err != nil {
			return nil, fmt.Errorf("invalid namespace: %w", err)
		}
	}

	source := upstreamgitops.ManifestSource{
		Repo:   params.Repo,
		Path:   params.Path,
		Branch: params.Branch,
	}

	// Read manifests from git
	reader := s.NewManifestReader()
	defer reader.Cleanup()

	manifests, err := reader.ReadFromGit(ctx, source)
	if err != nil {
		return nil, fmt.Errorf("failed to read manifests from git: %w", err)
	}

	if len(manifests) == 0 {
		return map[string]interface{}{
			"message": "No manifests found in repository",
			"source":  source,
		}, nil
	}

	// Resolve target clusters and the bounded label set from ONE discovery
	// walk, same as HandleDetectDrift (kubestellar-mcp#1790).
	targetClusters, knownClusters, err := s.resolveTargetsAndKnownClusters(params.Clusters)
	if err != nil {
		return nil, err
	}

	// Sync to each cluster
	result := &SyncResult{
		Source: source,
		DryRun: params.DryRun,
	}

	opts := upstreamgitops.SyncOptions{
		DryRun:    params.DryRun,
		Namespace: params.Namespace,
		Include:   params.Include,
		Exclude:   params.Exclude,
	}

	summaries := make([]upstreamgitops.SyncSummary, 0, len(targetClusters))
	var mu sync.Mutex

	// Each per-cluster failure arm below records its own
	// mcpserver_gitops_sync_total{action="failed"} observation via
	// metrics.RecordGitOpsSync (kubestellar-mcp#1548): the recording call
	// otherwise lives inside Syncer.Sync, which never runs on these arms,
	// so a whole-cluster sync failure produced a Failed:1 SyncSummary in
	// the tool response while the MCPServerHighGitOpsSyncFailureRate
	// numerator read nothing. One observation per failed cluster, matching
	// the response's Failed count; the arms return before Syncer.Sync can
	// record the same cluster, so nothing double-counts. The observation's
	// cluster label is bounded against the kubeconfig set
	// (boundedGitOpsClusterLabel), same as HandleDetectDrift's.
	runClusterTasks(targetClusters, func(cluster string) {
		armStart := time.Now()
		config, err := s.Access.GetConfig(cluster)
		if err != nil {
			metrics.RecordGitOpsSync(s.boundedGitOpsClusterLabel(cluster, knownClusters), time.Since(armStart), map[string]int{
				string(upstreamgitops.SyncActionFailed): 1,
			})
			mu.Lock()
			summaries = append(summaries, upstreamgitops.SyncSummary{
				Cluster: cluster,
				Failed:  1,
				Results: []upstreamgitops.SyncResult{{
					Cluster: cluster,
					Action:  upstreamgitops.SyncActionFailed,
					Message: fmt.Sprintf("Failed to get config: %v", err),
				}},
			})
			mu.Unlock()
			return
		}

		syncer, err := s.NewManifestSyncer(config)
		if err != nil {
			metrics.RecordGitOpsSync(s.boundedGitOpsClusterLabel(cluster, knownClusters), time.Since(armStart), map[string]int{
				string(upstreamgitops.SyncActionFailed): 1,
			})
			mu.Lock()
			summaries = append(summaries, upstreamgitops.SyncSummary{
				Cluster: cluster,
				Failed:  1,
				Results: []upstreamgitops.SyncResult{{
					Cluster: cluster,
					Action:  upstreamgitops.SyncActionFailed,
					Message: fmt.Sprintf("Failed to create syncer: %v", err),
				}},
			})
			mu.Unlock()
			return
		}

		summary, err := syncer.Sync(ctx, manifests, cluster, opts)
		if err != nil {
			metrics.RecordGitOpsSync(s.boundedGitOpsClusterLabel(cluster, knownClusters), time.Since(armStart), map[string]int{
				string(upstreamgitops.SyncActionFailed): 1,
			})
			mu.Lock()
			summaries = append(summaries, upstreamgitops.SyncSummary{
				Cluster: cluster,
				Failed:  1,
				Results: []upstreamgitops.SyncResult{{
					Cluster: cluster,
					Action:  upstreamgitops.SyncActionFailed,
					Message: fmt.Sprintf("Failed to sync: %v", err),
				}},
			})
			mu.Unlock()
			return
		}

		mu.Lock()
		summaries = append(summaries, *summary)
		mu.Unlock()
	})

	result.Summaries = summaries
	return result, nil
}

// HandleReconcile brings clusters back in sync with git.
func (s *Server) HandleReconcile(ctx context.Context, args json.RawMessage) (interface{}, error) {
	// Reconcile is just sync without dry_run
	var params struct {
		Repo      string   `json:"repo"`
		Path      string   `json:"path"`
		Branch    string   `json:"branch"`
		Clusters  []string `json:"clusters"`
		Namespace string   `json:"namespace"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	// Build sync args
	syncArgs, _ := json.Marshal(map[string]interface{}{
		"repo":      params.Repo,
		"path":      params.Path,
		"branch":    params.Branch,
		"clusters":  params.Clusters,
		"namespace": params.Namespace,
		"dry_run":   false,
	})

	return s.HandleSyncFromGit(ctx, syncArgs)
}

// HandlePreviewChanges shows what would change without applying.
func (s *Server) HandlePreviewChanges(ctx context.Context, args json.RawMessage) (interface{}, error) {
	var params struct {
		Repo      string   `json:"repo"`
		Path      string   `json:"path"`
		Branch    string   `json:"branch"`
		Clusters  []string `json:"clusters"`
		Namespace string   `json:"namespace"`
	}
	if err := json.Unmarshal(args, &params); err != nil {
		return nil, fmt.Errorf("invalid arguments: %w", err)
	}

	// Build sync args with dry_run=true
	syncArgs, _ := json.Marshal(map[string]interface{}{
		"repo":      params.Repo,
		"path":      params.Path,
		"branch":    params.Branch,
		"clusters":  params.Clusters,
		"namespace": params.Namespace,
		"dry_run":   true,
	})

	return s.HandleSyncFromGit(ctx, syncArgs)
}
