package helm

import (
	"bytes"
	"context"
	"io"
	"os/exec"
	"time"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// execHelm runs the helm CLI with the given arguments, capturing stdout and
// stderr into separate buffers. It centralizes the
// exec.CommandContext/bytes.Buffer boilerplate that was previously
// duplicated across helmInstall, helmList, helmReleaseExists, helmRollback,
// and helmUninstall. stdin may be nil when the invocation has no input to
// pipe in (e.g. no --values -).
//
// cluster, when non-empty and observe is true, records the per-cluster
// latency of this subprocess into mcpserver_exec_fanout_duration_seconds
// (metrics.RecordExecFanoutDuration, kubestellar-mcp#1397). The observation
// scope is the population ExecFanoutTotal counts: only the three release
// operations (helmInstall/helmRollback/helmUninstall) pass observe=true,
// the same calls whose outcomes aggregateHelmResults records into
// mcpserver_exec_fanout_total. The read-only probes (helmList's `helm
// list`, helmReleaseExists's `helm status`) pass observe=false so the
// latency histogram, MCPServerHighExecFanoutLatencyP95 and the
// Exec fan-out latency dashboard panel read the operation population only -
// a slow release-discovery sweep must not blend into (or dilute) the
// operation latency the alert's annotation triages (kubestellar-mcp#1657).
// cluster == "" skips the observation entirely (callers that cannot
// attribute the invocation to a single cluster; none today - every execHelm
// site is per-cluster).
func execHelm(ctx context.Context, stdin io.Reader, cluster string, observe bool, args ...string) (stdout, stderr bytes.Buffer, err error) {
	start := time.Now()
	cmd := exec.CommandContext(ctx, "helm", args...)
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if stdin != nil {
		cmd.Stdin = stdin
	}
	err = cmd.Run()
	if cluster != "" && observe {
		metrics.RecordExecFanoutDuration(metrics.ExecFanoutHelm, cluster, time.Since(start))
	}
	return stdout, stderr, err
}
