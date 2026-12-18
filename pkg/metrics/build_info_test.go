package metrics

import (
	"strings"
	"testing"
)

// This file pins mcpserver_build_info (the constant-1 gauge carrying the
// build identity by version/commit/builddate labels) and its recording
// contract: the series exists only after an explicit SetBuildInfo call
// (never a defaulted one), an empty version refuses rather than recording
// a wrong identity, and a re-record with a different identity replaces the
// series instead of accumulating a second one.

// resetBuildInfo removes every mcpserver_build_info series and restores
// whatever was present before the test, so one test's recording cannot
// leak into another's gather (the family is a process-global GaugeVec).
func resetBuildInfo(t *testing.T) {
	t.Helper()
	BuildInfo.Reset()
	t.Cleanup(func() { BuildInfo.Reset() })
}

func TestSetBuildInfoRecordsSeries(t *testing.T) {
	resetBuildInfo(t)

	if err := SetBuildInfo("v0.9.28", "abc1234", "2026-12-17T00:00:00Z"); err != nil {
		t.Fatalf("SetBuildInfo() error = %v", err)
	}

	family, ok := gather(t)["mcpserver_build_info"]
	if !ok {
		t.Fatal("mcpserver_build_info family missing after SetBuildInfo; a scraped target must carry its identity")
	}
	m := family.GetMetric()
	if len(m) != 1 {
		t.Fatalf("expected exactly one build_info series, got %d", len(m))
	}
	if got := labelValue(m[0], "version"); got != "v0.9.28" {
		t.Errorf("version label = %q, want %q", got, "v0.9.28")
	}
	if got := labelValue(m[0], "commit"); got != "abc1234" {
		t.Errorf("commit label = %q, want %q", got, "abc1234")
	}
	if got := labelValue(m[0], "builddate"); got != "2026-12-17T00:00:00Z" {
		t.Errorf("builddate label = %q, want %q", got, "2026-12-17T00:00:00Z")
	}
	if got := m[0].GetGauge().GetValue(); got != 1 {
		t.Errorf("build_info value = %v, want the constant 1", got)
	}
}

func TestSetBuildInfoRecordsDefaultCommitAndDateVerbatim(t *testing.T) {
	resetBuildInfo(t)

	// A build without the commit/builddate ldflags hands internal/
	// version's "unknown" defaults through; those record verbatim so the
	// series shape stays stable while still carrying the version, which
	// is the identity an operator triages on.
	if err := SetBuildInfo("dev", "unknown", "unknown"); err != nil {
		t.Fatalf("SetBuildInfo() error = %v", err)
	}

	m := gather(t)["mcpserver_build_info"].GetMetric()
	if len(m) != 1 {
		t.Fatalf("expected exactly one build_info series, got %d", len(m))
	}
	if got := labelValue(m[0], "commit"); got != "unknown" {
		t.Errorf("commit label = %q, want the verbatim %q", got, "unknown")
	}
}

func TestSetBuildInfoRefusesEmptyVersion(t *testing.T) {
	resetBuildInfo(t)

	err := SetBuildInfo("", "abc1234", "2026-12-17T00:00:00Z")
	if err == nil {
		t.Fatal("SetBuildInfo with an empty version must refuse, not record a series labeled version=\"\"")
	}
	if !strings.Contains(err.Error(), "version") {
		t.Errorf("refusal should name the version input, got %q", err.Error())
	}

	// The refusal must leave no series behind: a family present with a
	// version="" series would read as a recorded identity while carrying
	// none, which is worse than an absent family (an operator sees a
	// target with no build_info and knows the wiring dropped, not a
	// target that looks identified and is not).
	if family, ok := gather(t)["mcpserver_build_info"]; ok {
		for _, m := range family.GetMetric() {
			if labelValue(m, "version") == "" {
				t.Fatal("refused call must not leave a version=\"\" series behind")
			}
		}
	}
}

func TestSetBuildInfoReplacesIdentity(t *testing.T) {
	resetBuildInfo(t)

	if err := SetBuildInfo("v0.9.28", "abc1234", "2026-12-17T00:00:00Z"); err != nil {
		t.Fatalf("SetBuildInfo() first error = %v", err)
	}
	// A re-record (a same-process re-execution path, or a future
	// per-connection identity update) must replace, not accumulate: the
	// gauge's purpose is "which build is THIS process", and two live
	// series would answer a question the process cannot ask.
	if err := SetBuildInfo("v0.9.29", "def5678", "2026-12-18T00:00:00Z"); err != nil {
		t.Fatalf("SetBuildInfo() second error = %v", err)
	}

	m := gather(t)["mcpserver_build_info"].GetMetric()
	if len(m) != 1 {
		t.Fatalf("expected the second recording to replace the first (1 series), got %d", len(m))
	}
	if got := labelValue(m[0], "version"); got != "v0.9.29" {
		t.Errorf("version label = %q, want the second recording's %q", got, "v0.9.29")
	}
}

func TestBuildInfoAbsentUntilRecorded(t *testing.T) {
	resetBuildInfo(t)

	// An unrecorded process must expose NO build_info series rather than
	// a defaulted one: the startup wiring tests fail loudly when the
	// recording is dropped, and a target with no series is the visible
	// shape of that drop. A defaulted "dev"-labeled series here would
	// make the same wiring drop look like a recorded identity.
	if family, ok := gather(t)["mcpserver_build_info"]; ok {
		if n := len(family.GetMetric()); n != 0 {
			t.Fatalf("mcpserver_build_info must have no series before SetBuildInfo, got %d", n)
		}
	}
}
