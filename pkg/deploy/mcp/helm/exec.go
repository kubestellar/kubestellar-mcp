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
// cluster, when non-empty, observes the per-cluster latency of this
// subprocess into mcpserver_exec_fanout_duration_seconds
// (metrics.RecordExecFanoutDuration, kubestellar-mcp#1397); callers that
// cannot attribute the invocation to a single cluster (none today - every
// execHelm site is per-cluster) may pass "" to skip the observation.
func execHelm(ctx context.Context, stdin io.Reader, cluster string, args ...string) (stdout, stderr bytes.Buffer, err error) {
	start := time.Now()
	cmd := exec.CommandContext(ctx, "helm", args...)
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if stdin != nil {
		cmd.Stdin = stdin
	}
	err = cmd.Run()
	if cluster != "" {
		metrics.RecordExecFanoutDuration(metrics.ExecFanoutHelm, cluster, time.Since(start))
	}
	return stdout, stderr, err
}
