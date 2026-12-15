package mcp

import (
	"context"

	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/labels"
	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/tooldef"
	"github.com/kubestellar/kubestellar-mcp/pkg/multicluster"
)

// serverLabelsDeps adapts *Server's multicluster manager/executor and the
// root package's sensitive-kind guards to the labels.Deps interface (the
// canonical fanout.Deps, kubestellar-mcp#1638) expected by the extracted
// sub-package.
type serverLabelsDeps struct {
	s *Server
}

func (d *serverLabelsDeps) DiscoverClusterNames() ([]string, error) {
	return d.s.discoverClusterNames()
}

func (d *serverLabelsDeps) ExecuteOnSelected(ctx context.Context, clusterNames []string, fn multicluster.ExecuteFunc) ([]multicluster.ClusterResult, error) {
	return d.s.executor.ExecuteOnSelected(ctx, clusterNames, fn)
}

func (d *serverLabelsDeps) IsSensitiveKind(kind string) bool {
	return isSensitiveKind(kind)
}

func (d *serverLabelsDeps) SensitiveKindError(kind string) error {
	return sensitiveKindError(kind)
}

// Compile-time interface compliance checks: the shim satisfies both the
// canonical fan-out interface labels.Deps now aliases and the
// labels-specific sensitive-kind half.
var (
	_ labels.Deps              = (*serverLabelsDeps)(nil)
	_ labels.SensitiveKindDeps = (*serverLabelsDeps)(nil)
)

// labelToolDefs returns the pkg/deploy/mcp/labels sub-package's tools
// (add_labels, remove_labels) with each handler bound to this *Server via
// serverLabelsDeps. Order is preserved so tools/list output stays
// byte-identical (see registry.go).
func (s *Server) labelToolDefs() []tooldef.ToolDef {
	return labels.Tools(&serverLabelsDeps{s: s})
}
