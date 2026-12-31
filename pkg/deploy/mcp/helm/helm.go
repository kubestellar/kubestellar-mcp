// Package helm implements the helm_install/helm_uninstall/helm_list/
// helm_rollback MCP tools for the kubestellar-deploy server. It was
// extracted from the flat pkg/deploy/mcp package (epic #983, phase 1) so
// this domain can be built and tested in isolation. See ClusterAccess for
// the narrow surface this package needs from *mcp.Server, mirroring the
// Server/ClusterAccess shape used by pkg/deploy/mcp/gitops.
package helm

import (
	"context"
	"fmt"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/fanout"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// ClusterAccess is the narrow slice of *multicluster.ClientManager that the
// helm handlers need: cluster discovery, used as the fallback target set
// when the caller does not specify `clusters`.
type ClusterAccess interface {
	DiscoverClusters() ([]multicluster.ClusterInfo, error)
}

// Server holds the dependencies the helm tool handlers need. It is built by
// the root package's thin adapter (helm_adapter.go), which wires Access to
// *deploy/mcp.Server's multicluster manager.
type Server struct {
	Access ClusterAccess
}

// DiscoverClusterNames maps the ClusterAccess discovery result to the
// names-only shape the canonical fanout.Deps interface declares
// (kubestellar-mcp#1639, child 3 of 3 decomposing kubestellar-mcp#1635).
// The projection is the shared fanout.NamesFrom helper
// (kubestellar-mcp#1893), so this is a one-line call rather than a
// re-derived loop. With this and AsFanout below, the concrete helm.Server
// shape satisfies
// fanout.Deps with no change to its fields, so the handlers' re-inlined
// target-resolution prologues collapse to one fanout.ResolveTargets call
// each.
func (s *Server) DiscoverClusterNames() ([]string, error) {
	clusters, err := s.Access.DiscoverClusters()
	if err != nil {
		return nil, err
	}
	return fanout.NamesFrom(clusters), nil
}

// helmFanoutDeps adapts the concrete *Server to the fanout.Deps interface.
// The helm domain fans out by shelling out to the helm CLI per cluster, so
// the wrapper's execution arm reports that rather than silently doing
// nothing; discovery resolves through the DiscoverClusterNames method
// above.
type helmFanoutDeps struct {
	s *Server
}

// AsFanout returns this Server bound to the canonical fanout.Deps interface
// (kubestellar-mcp#1639), so fanout.ResolveTargets and any future
// fan-out-wide concern can consume the helm domain's collaborators without
// the domain adopting the interface shape itself.
func (s *Server) AsFanout() fanout.Deps {
	return helmFanoutDeps{s: s}
}

func (f helmFanoutDeps) DiscoverClusterNames() ([]string, error) {
	return f.s.DiscoverClusterNames()
}

func (f helmFanoutDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return nil, fmt.Errorf("helm domain fans out through the helm CLI per cluster, not the executor")
}

// Compile-time interface compliance check, mirroring the guard the kubectl
// domain's adapter carries (kubectl.go).
var _ fanout.Deps = helmFanoutDeps{}

// HelmReleaseInfo represents information about a Helm release
type HelmReleaseInfo struct {
	Name       string `json:"name"`
	Namespace  string `json:"namespace"`
	Revision   string `json:"revision"`
	Status     string `json:"status"`
	Chart      string `json:"chart"`
	AppVersion string `json:"app_version"`
}

// HelmResult represents the result of a Helm operation
type HelmResult struct {
	Cluster     string `json:"cluster"`
	ReleaseName string `json:"release_name"`
	Namespace   string `json:"namespace"`
	Status      string `json:"status"`
	Message     string `json:"message,omitempty"`
}
