package metrics

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"sigs.k8s.io/yaml"
)

// alertRulesFile mirrors the subset of the PrometheusRule CRD structure used
// by docs/alerts/mcpserver-rules.yaml.
type alertRulesFile struct {
	Spec struct {
		Groups []struct {
			Name  string `json:"name"`
			Rules []struct {
				Alert string `json:"alert"`
				Expr  string `json:"expr"`
			} `json:"rules"`
		} `json:"groups"`
	} `json:"spec"`
}

var (
	// metricNameRE pulls every metric's registered Name out of this
	// package's source, so the expected set always tracks metrics.go
	// without needing to be maintained by hand.
	metricNameRE = regexp.MustCompile(`Name:\s*"(mcpserver_[a-zA-Z0-9_]+)"`)

	// counterTotalRE pulls just the "_total" counter names, the subset of
	// metrics.go's registrations that count discrete outcomes (as opposed
	// to a duration histogram) and are therefore the ones an alert rule
	// would reasonably fire on.
	counterTotalRE = regexp.MustCompile(`Name:\s*"(mcpserver_[a-zA-Z0-9_]*_total)"`)

	// tokenRE finds every mcpserver_* identifier referenced by an alert
	// expr, including PromQL selectors and label matchers.
	tokenRE = regexp.MustCompile(`\bmcpserver_[a-zA-Z0-9_]*\b`)

	// histogramSuffixes are the series suffixes Prometheus appends to a
	// histogram's base metric name; an expr referencing "<name>_bucket"
	// is referencing the histogram defined with base name "<name>".
	histogramSuffixes = []string{"_bucket", "_sum", "_count"}
)

// metricsWithoutAlertCoverage lists mcpserver_*_total counters that are
// intentionally not referenced by any alert rule in
// docs/alerts/mcpserver-rules.yaml. Every entry must either cite an *open*
// issue tracking its follow-up alert, or (when a maintainer has decided a
// metric will never get one) a "permanent: ..." note pointing at the
// documented rationale instead of an issue number - an issue citation goes
// stale the moment the issue is closed, even by the very PR that added the
// citation (see kubestellar-mcp#1178, closed by the PR that repointed both
// entries at it). TestEveryCounterHasAlertCoverage fails on any unlisted,
// unreferenced counter so a newly-added outcome metric can't silently ship
// with no alerting coverage - see kubestellar-mcp#1159, which found this
// had already happened twice.
//
// mcpserver_ai_query_errors_total previously had its own exemption entry;
// it is now the numerator of MCPServerHighAIQueryErrorRate in
// docs/alerts/mcpserver-rules.yaml (mirroring how
// MCPServerHighToolErrorRate uses mcpserver_tool_errors_total), so it no
// longer needs one.
//
// mcpserver_gitops_drift_total previously carried a "permanent" exemption:
// its informational missing/modified counts are not pass/fail outcomes, so
// no threshold-based alert fits them. Since kubestellar-mcp#1490 its
// drift_type="error" value (a check that could not be completed - not
// drift) is referenced by MCPServerGitOpsDriftCheckErrors, so the counter
// as a whole is alert-covered and needs no exemption; the
// missing/modified-only rationale still holds for those values and stays
// documented in docs/alerts/README.md.
var metricsWithoutAlertCoverage = map[string]string{}

// readAlertRules loads and parses docs/alerts/mcpserver-rules.yaml, shared
// by both tests in this file.
func readAlertRules(t *testing.T) alertRulesFile {
	t.Helper()
	rulesPath := filepath.Join("..", "..", "docs", "alerts", "mcpserver-rules.yaml")
	raw, err := os.ReadFile(rulesPath)
	if err != nil {
		t.Fatalf("reading %s: %v", rulesPath, err)
	}

	var rules alertRulesFile
	if err := yaml.Unmarshal(raw, &rules); err != nil {
		t.Fatalf("parsing %s: %v", rulesPath, err)
	}
	return rules
}

// alertReferencedBaseMetrics returns the set of base metric names (histogram
// suffixes stripped) referenced by at least one alert expr.
func alertReferencedBaseMetrics(rules alertRulesFile) map[string]bool {
	referenced := map[string]bool{}
	for _, g := range rules.Spec.Groups {
		for _, r := range g.Rules {
			for _, tok := range tokenRE.FindAllString(r.Expr, -1) {
				base := tok
				for _, suf := range histogramSuffixes {
					base = strings.TrimSuffix(base, suf)
				}
				if base == "" || base == "mcpserver_" {
					continue // bare prefix match, not a real series name
				}
				referenced[base] = true
			}
		}
	}
	return referenced
}

// TestAlertRulesReferenceRegisteredMetrics guards
// docs/alerts/mcpserver-rules.yaml against drifting from this package: every
// mcpserver_* token used in an alert expr must name a metric actually
// defined here (as its base name, or with a histogram's
// _bucket/_sum/_count suffix). Nothing else in CI checks this -
// dashboard-alert-lint.yml's `make alert-lint` only validates that the YAML
// parses and spec.groups is non-empty (see Makefile's alert-lint target),
// so a renamed or removed metric can silently leave a dangling alert (or a
// typo'd one can silently never fire) with no test catching it.
func TestAlertRulesReferenceRegisteredMetrics(t *testing.T) {
	src, err := os.ReadFile("metrics.go")
	if err != nil {
		t.Fatalf("reading metrics.go: %v", err)
	}
	defined := map[string]bool{}
	for _, m := range metricNameRE.FindAllStringSubmatch(string(src), -1) {
		defined[m[1]] = true
	}
	if len(defined) == 0 {
		t.Fatal("no mcpserver_* metric definitions found in metrics.go - regex is likely broken")
	}

	rules := readAlertRules(t)

	seen := 0
	for _, g := range rules.Spec.Groups {
		for _, r := range g.Rules {
			for _, tok := range tokenRE.FindAllString(r.Expr, -1) {
				base := tok
				for _, suf := range histogramSuffixes {
					base = strings.TrimSuffix(base, suf)
				}
				if base == "" || base == "mcpserver_" {
					continue // bare prefix match, not a real series name
				}
				seen++
				if !defined[base] {
					t.Errorf("alert %q (group %q) expr references %q (base metric %q), which is not defined in pkg/metrics/metrics.go; update the alert or the metric", r.Alert, g.Name, tok, base)
				}
			}
		}
	}
	if seen == 0 {
		t.Fatal("no mcpserver_* tokens found in any alert expr - YAML parsing or regex is likely broken")
	}
}

// TestEveryCounterHasAlertCoverage guards the opposite direction of
// TestAlertRulesReferenceRegisteredMetrics: every mcpserver_*_total counter
// registered in metrics.go must be referenced by at least one alert expr in
// docs/alerts/mcpserver-rules.yaml, unless it is listed (with a tracking
// issue) in metricsWithoutAlertCoverage above. Without this, a new outcome
// counter can ship with no operator-facing alert and nothing in CI notices -
// see kubestellar-mcp#1159, which found this had already happened twice.
func TestEveryCounterHasAlertCoverage(t *testing.T) {
	src, err := os.ReadFile("metrics.go")
	if err != nil {
		t.Fatalf("reading metrics.go: %v", err)
	}
	counters := counterTotalRE.FindAllStringSubmatch(string(src), -1)
	if len(counters) == 0 {
		t.Fatal("no mcpserver_*_total counters found in metrics.go - regex is likely broken")
	}

	referenced := alertReferencedBaseMetrics(readAlertRules(t))

	for _, m := range counters {
		name := m[1]
		if referenced[name] {
			if issue, exempt := metricsWithoutAlertCoverage[name]; exempt {
				t.Errorf("%s is referenced by an alert rule now - remove its stale exemption (tracked by %s) from metricsWithoutAlertCoverage", name, issue)
			}
			continue
		}
		if _, exempt := metricsWithoutAlertCoverage[name]; exempt {
			continue
		}
		t.Errorf("%s has no alert rule in docs/alerts/mcpserver-rules.yaml and no exemption in metricsWithoutAlertCoverage; add an alert rule or an explicitly-tracked exemption", name)
	}
}
