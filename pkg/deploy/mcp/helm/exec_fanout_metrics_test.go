package helm

import (
	"context"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// Metrics coverage for the helm domain's per-cluster fan-out recording
// (kubestellar-mcp#1397). aggregateHelmResults is the single recording
// point: a per-cluster failure is a HelmResult{Status:"failed"} inside a
// successful tool response, so until mcpserver_exec_fanout_total existed a
// fully-failing fan-out still recorded
// mcpserver_tool_calls_total{status="success"} for the overall call and was
// invisible on /metrics. Mirrors the before/after assertion pattern of
// pkg/deploy/mcp/server_test.go's TestHandleToolCallInvalidParamsRecordsMetric.

func execFanoutSeries(t *testing.T, domain metrics.ExecFanoutDomain, cluster, status string) float64 {
	t.Helper()
	return testutil.ToFloat64(metrics.ExecFanoutTotal.WithLabelValues(string(domain), cluster, status))
}

// execFanoutDurationCount sums the sample counts of every series the
// exec-fan-out duration histogram has for the given domain/cluster label
// pair, so a test can assert an observation happened without reaching into
// the histogram vec's observer plumbing.
func execFanoutDurationCount(t *testing.T, domain metrics.ExecFanoutDomain, cluster string) uint64 {
	t.Helper()
	families, err := metrics.Registry.Gather()
	if err != nil {
		t.Fatalf("Registry.Gather() error = %v", err)
	}
	for _, f := range families {
		if f.GetName() != "mcpserver_exec_fanout_duration_seconds" {
			continue
		}
		for _, m := range f.GetMetric() {
			for _, l := range m.GetLabel() {
				if l.GetName() == "domain" && l.GetValue() == string(domain) {
					for _, l2 := range m.GetLabel() {
						if l2.GetName() == "cluster" && l2.GetValue() == cluster {
							return m.GetHistogram().GetSampleCount()
						}
					}
				}
			}
		}
	}
	return 0
}

// TestHelmUninstallFailureRecordsExecFanoutMetric asserts the failed arm of
// helmUninstall increments mcpserver_exec_fanout_total{domain="helm",
// status="error"} for the failing cluster, building on
// TestHelmUninstall_RealUninstallFailure's fixture (fake helm exits 1 on
// the targeted cluster).
func TestHelmUninstallFailureRecordsExecFanoutMetric(t *testing.T) {
	setupFakeHelm(t)
	t.Setenv("FAKE_HELM_STATUS_CLUSTERS", "beta")
	t.Setenv("FAKE_HELM_UNINSTALL_FAIL_CLUSTERS", "beta")

	before := execFanoutSeries(t, metrics.ExecFanoutHelm, "beta", "error")

	server := newHelmTestServer(t, map[string]string{
		"beta": "https://beta.example.com",
	})
	args := mustMarshalJSON(t, map[string]interface{}{
		"release_name": "webapp",
		"namespace":    "staging",
		"dry_run":      false,
	})

	got, err := server.handleHelmUninstall(context.Background(), args)
	if err != nil {
		t.Fatalf("handleHelmUninstall() error = %v; want nil (per-cluster failure is a Result, not a Go error)", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 0 {
		t.Fatalf("successCount = %d, want 0 (fixture forces the failure arm)", result["successCount"])
	}

	after := execFanoutSeries(t, metrics.ExecFanoutHelm, "beta", "error")
	if after != before+1 {
		t.Fatalf("mcpserver_exec_fanout_total{domain=helm,cluster=beta,status=error}: before=%v after=%v, want +1", before, after)
	}
}

// TestHelmUninstallSuccessRecordsExecFanoutMetric asserts the success arm
// increments the status="success" series, so the counter tracks per-cluster
// volume (not only failures) the way mcpserver_multicluster_operation_total
// does.
func TestHelmUninstallSuccessRecordsExecFanoutMetric(t *testing.T) {
	setupFakeHelm(t)
	t.Setenv("FAKE_HELM_STATUS_CLUSTERS", "beta")

	before := execFanoutSeries(t, metrics.ExecFanoutHelm, "beta", "success")

	server := newHelmTestServer(t, map[string]string{
		"beta": "https://beta.example.com",
	})
	args := mustMarshalJSON(t, map[string]interface{}{
		"release_name": "webapp",
		"namespace":    "staging",
		"dry_run":      false,
	})

	got, err := server.handleHelmUninstall(context.Background(), args)
	if err != nil {
		t.Fatalf("handleHelmUninstall() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 1 {
		t.Fatalf("successCount = %d, want 1", result["successCount"])
	}

	after := execFanoutSeries(t, metrics.ExecFanoutHelm, "beta", "success")
	if after != before+1 {
		t.Fatalf("mcpserver_exec_fanout_total{domain=helm,cluster=beta,status=success}: before=%v after=%v, want +1", before, after)
	}
}

// TestHelmInstallFailureRecordsExecFanoutMetric asserts the same recording
// through handleHelmInstall, whose per-cluster loop also funnels into
// aggregateHelmResults. It drives the pre-exec SSRF re-validation arm: an
// oci:// chart ref that passes initial input validation (a hostname, not a
// literal IP) but resolves to a blocked address at revalidateHelmHosts
// returns HelmResult{Status:"failed"} for that cluster without shelling
// out.
func TestHelmInstallFailureRecordsExecFanoutMetric(t *testing.T) {
	setupFakeHelm(t)
	// handleHelmInstall validates cluster names by identifier rules and
	// fans out directly (no discovery call on this path), so the test
	// must register the discovered set itself: since kubestellar-mcp#1634
	// the cluster label is bounded at the recording boundary against the
	// registered set, and an unregistered name would correctly land on
	// cluster="other" instead of "alpha".
	metrics.SetDiscoveredClusters([]string{"alpha"})
	// The stub resolver answers per call: first validation pass sees a
	// public address (chart accepted), then the per-cluster
	// revalidateHelmHosts call sees a rebind to a blocked IP, which is the
	// exact TOCTOU arm the re-validation exists for.
	calls := 0
	setHelmMockResolver(t, func(_ string) ([]string, error) {
		calls++
		if calls <= 1 {
			return []string{"93.184.216.34"}, nil
		}
		return []string{"127.0.0.1"}, nil
	})

	before := execFanoutSeries(t, metrics.ExecFanoutHelm, "alpha", "error")

	server := newHelmTestServer(t, map[string]string{
		"alpha": "https://alpha.example.com",
	})
	args := mustMarshalJSON(t, map[string]interface{}{
		"release_name": "webapp",
		"chart":        "oci://rebind.example.com/webapp",
		"namespace":    "staging",
		"clusters":     []string{"alpha"},
	})

	got, err := server.handleHelmInstall(context.Background(), args)
	if err != nil {
		t.Fatalf("handleHelmInstall() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 0 {
		t.Fatalf("successCount = %d, want 0 (SSRF re-check forces the failed arm)", result["successCount"])
	}

	after := execFanoutSeries(t, metrics.ExecFanoutHelm, "alpha", "error")
	if after != before+1 {
		t.Fatalf("mcpserver_exec_fanout_total{domain=helm,cluster=alpha,status=error}: before=%v after=%v, want +1", before, after)
	}
}

// TestExecHelmObservesPerClusterDuration asserts the operation arm of
// execHelm records into mcpserver_exec_fanout_duration_seconds for the
// cluster it ran against, via the same fake-helm shim the other tests use.
func TestExecHelmObservesPerClusterDuration(t *testing.T) {
	setupFakeHelm(t)
	// execHelm records directly with no discovery on the path; register
	// the cluster so the recording boundary (kubestellar-mcp#1634) keeps
	// the observation on the alpha series this test asserts.
	metrics.SetDiscoveredClusters([]string{"alpha"})

	// The metrics registry is process-global and shared with every other
	// test in this package, so assert an increase rather than an absolute
	// count.
	before := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")

	stdout, _, err := execHelm(context.Background(), nil, "alpha", true, "list", "--kube-context", "alpha", "-o", "json")
	if err != nil {
		t.Fatalf("execHelm() error = %v, want nil (fake helm exits 0 for list)", err)
	}
	if stdout.Len() == 0 {
		t.Fatal("execHelm() stdout empty; fake helm shim not on PATH?")
	}

	after := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")
	if after <= before {
		t.Fatalf("mcpserver_exec_fanout_duration_seconds observations for alpha: before=%d after=%d, want an increase", before, after)
	}
}

// TestExecHelmProbeDoesNotObserveDuration asserts the observation-scope arm
// of execHelm (kubestellar-mcp#1657): a probe invocation (observe=false,
// the shape helmList and helmReleaseExists pass) runs the same subprocess
// but records NO mcpserver_exec_fanout_duration_seconds observation, so
// the latency histogram keeps the operation population
// ExecFanoutTotal counts - the population MCPServerHighExecFanoutLatencyP95
// and the Exec fan-out latency dashboard panel are documented to read.
func TestExecHelmProbeDoesNotObserveDuration(t *testing.T) {
	setupFakeHelm(t)

	before := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")

	stdout, _, err := execHelm(context.Background(), nil, "alpha", false, "list", "--kube-context", "alpha", "-o", "json")
	if err != nil {
		t.Fatalf("execHelm() error = %v, want nil (fake helm exits 0 for list)", err)
	}
	if stdout.Len() == 0 {
		t.Fatal("execHelm() stdout empty; fake helm shim not on PATH?")
	}

	after := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")
	if after != before {
		t.Fatalf("mcpserver_exec_fanout_duration_seconds observations for alpha: before=%d after=%d, want no increase (probe invocations must not observe)", before, after)
	}
}

// TestHelmReleaseExistsProbeDoesNotObserveDuration drives the real probe
// path end-to-end (kubestellar-mcp#1657): handleHelmUninstall with no
// explicit clusters runs helmReleaseExists (a `helm status` probe) against
// every discovered cluster inside prepareHelmReleaseRequest, then the
// uninstall operation itself. Only the uninstall's duration may land in
// mcpserver_exec_fanout_duration_seconds; the status probe's latency must
// not, or a slow release-discovery sweep blends into (or dilutes) the
// operation latency the MCPServerHighExecFanoutLatencyP95 alert and the
// Exec fan-out latency panel read. This is the red-first test for the
// finding: before the observe flag existed, the probe observed too.
func TestHelmReleaseExistsProbeDoesNotObserveDuration(t *testing.T) {
	logFile := setupFakeHelm(t)
	// Make the status probe succeed for "alpha" so discovery picks the
	// cluster up and the uninstall runs against it.
	t.Setenv("FAKE_HELM_STATUS_CLUSTERS", "alpha")

	server := newHelmTestServer(t, map[string]string{
		"alpha": "https://alpha.example.com",
	})
	args := mustMarshalJSON(t, map[string]interface{}{
		"release_name": "webapp",
		"namespace":    "production",
		"dry_run":      false,
	})

	before := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")

	got, err := server.handleHelmUninstall(context.Background(), args)
	if err != nil {
		t.Fatalf("handleHelmUninstall() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["successCount"].(int) != 1 {
		t.Fatalf("successCount = %d, want 1 (probe finds alpha, uninstall succeeds)", result["successCount"])
	}

	// Exactly one observation: the uninstall operation. The `helm status`
	// probe the fixture's log records must not have contributed one.
	after := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")
	if after != before+1 {
		t.Fatalf("mcpserver_exec_fanout_duration_seconds observations for alpha: before=%d after=%d, want exactly +1 (the uninstall operation only, not the status probe)", before, after)
	}
	if log := readLogFile(t, logFile); !strings.Contains(log, "cmd=status") {
		t.Fatalf("fixture did not run a status probe, so the test cannot pin its exclusion; log:\n%s", log)
	}
}

// TestHelmListDoesNotObserveDuration drives the read-only helm_list tool
// end-to-end (kubestellar-mcp#1657): its per-cluster `helm list` subprocess
// runs against each target cluster but its outcomes are never counted by
// mcpserver_exec_fanout_total (the runbook's exec-fan-out step 5 records
// that exclusion as intentional), so its latency must not observe into
// mcpserver_exec_fanout_duration_seconds either - the histogram, the
// MCPServerHighExecFanoutLatencyP95 alert and the Exec fan-out latency
// panel read the operation population only.
func TestHelmListDoesNotObserveDuration(t *testing.T) {
	setupFakeHelm(t)
	t.Setenv("FAKE_HELM_LIST_JSON", `[{"name":"myapp","namespace":"default","revision":"1","status":"deployed","chart":"myapp-1.0","app_version":"1.0"}]`)

	server := newHelmTestServer(t, map[string]string{
		"alpha": "https://alpha.example.com",
	})
	args := mustMarshalJSON(t, map[string]interface{}{
		"namespace": "default",
	})

	before := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")

	got, err := server.handleHelmList(context.Background(), args)
	if err != nil {
		t.Fatalf("handleHelmList() error = %v, want nil", err)
	}
	result := got.(map[string]interface{})
	if result["totalReleases"].(int) != 1 {
		t.Fatalf("totalReleases = %d, want 1 (fixture lists one release)", result["totalReleases"])
	}

	after := execFanoutDurationCount(t, metrics.ExecFanoutHelm, "alpha")
	if after != before {
		t.Fatalf("mcpserver_exec_fanout_duration_seconds observations for alpha: before=%d after=%d, want no increase (helm list is a read-only probe, not an operation)", before, after)
	}
}
