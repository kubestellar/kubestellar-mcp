#!/bin/bash
# scripts/__tests__/alert-severity-doc-drift.test.sh
#
# Drift test pinning the alert rules' severity labels to the docs a
# responder routes by (kubestellar-mcp#1760's folded telemetry finding:
# the #1750/#1752 class, one surface over - the label every rule carries
# vs the docs that say what it means).
#
# Every rule in docs/alerts/mcpserver-rules.yaml carries exactly one
# routing label - severity: critical (3 rules), warning (17), info (1) -
# and that label is the only thing an operator's Alertmanager routing or
# on-call triage view can key on. At filing it was documented nowhere:
# docs/alerts/README.md (the alert catalog, 275 lines) never mentioned
# severity, and docs/severity-levels.md (the P1-P4 scale the incident
# and postmortem templates point at) named exactly two of the 21 alerts,
# both in the P2 row - while the three critical rules span two different
# P-levels (MCPServerActiveClustersDroppedToZero P1, cited by metric not
# by alert; MCPServerCriticalToolErrorRate P2, named) and
# MCPServerScrapeTargetDown (the blackout detector, the one rule that
# still pages when the process is fully down) appeared in no P row at
# all. An operator keying on severity: critical got two different
# response expectations across three alerts, and the alert they were
# most likely to be holding during a full outage had no incident-level
# definition.
#
# The severity label is a doc surface no existing gate binds:
#   - pkg/metrics/alert_rules_test.go pins expr names <-> metrics.go and
#     counter alert-coverage, never the severity label;
#   - check-runbook-anchors.py pins alert links -> runbook headings;
#   - alert-expr-runbook-coverage-drift.test.sh (#1751/#1753) pins expr
#     metrics -> linked runbook sections and README catalog rows;
#   - metrics-inventory-doc-drift.test.sh pins the runbook inventory and
#     the slo.md enumeration to metrics.go;
#   - scrape-down-job-drift / dashboard-job-scope-drift pin the job
#     matchers.
# Nothing compares the severity labels to the routing docs, so the
# mapping could drift silently in both directions: a severity flip on a
# rule changes nothing in any doc, and a P-row rewrite that drops an
# alert name changes nothing in any gate.
#
# Cases:
#   1. every rule's severity label is one of the three documented values
#      (critical|warning|info) - a fourth value landing unnoticed fails
#      here, in the PR that adds it;
#   2. every rule carries a severity label at all (a rule added without
#      one is the loudest form of the same gap: it routes nowhere);
#   3. the alerts README's severity paragraph names all three values
#      (a rewrite that drops the vocabulary from the catalog fails here);
#   4. every critical rule is named in a docs/severity-levels.md P row
#      (the founding instance red-firsts here:
#      MCPServerActiveClustersDroppedToZero was only metric-cited and
#      MCPServerScrapeTargetDown was absent);
#   5. every severity-levels.md alert name names a rule that exists
#      (the reverse direction: a renamed or removed rule leaves a dead
#      P-row citation promising a triage definition no rule provides);
#   6. the alerts README's severity paragraph cites this suite as the
#      drift gate, so the next editor reads the coupling before
#      changing either side.
#
# Pure filesystem reads: no network, no GitHub API calls, no fixture
# setup, the same shape scrape-down-job-drift.test.sh carries.

set -euo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  echo "  ✗ $1"
  echo "    → $2"
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RULES="$ROOT/docs/alerts/mcpserver-rules.yaml"
ALERTS_README="$ROOT/docs/alerts/README.md"
SEVERITY_DOC="$ROOT/docs/severity-levels.md"

if [ ! -f "$RULES" ]; then
  echo "alert-severity-doc-drift.test.sh: rules file not found at $RULES" >&2
  exit 2
fi
if [ ! -f "$ALERTS_README" ]; then
  echo "alert-severity-doc-drift.test.sh: alerts README not found at $ALERTS_README" >&2
  exit 2
fi
if [ ! -f "$SEVERITY_DOC" ]; then
  echo "alert-severity-doc-drift.test.sh: severity levels doc not found at $SEVERITY_DOC" >&2
  exit 2
fi

echo ""
echo "alert-severity-doc-drift (rule severity labels vs the routing docs)"
echo ""

# The severity labels, one "<alert> <severity>" pair per line, extracted
# with the same anchored-alert-walk shape the expr-coverage suite's awk
# blocks use: a rule's `- alert:` line starts the record and the record's
# own `severity:` line (before the next `- alert:`) is its label. grep
# over the raw file (not a YAML parse) keeps the suite dependency-free
# the way scrape-down-job-drift is; the walk is bounded by the file's
# own two-space rule indentation.
alert_severity_pairs="$(awk '
  /^        - alert: / { alert = $3 }
  /^            severity: / {
    if (alert != "") {
      print alert, $2
      alert = ""
    }
  }
' "$RULES")"

if [ -z "$alert_severity_pairs" ]; then
  echo "alert-severity-doc-drift.test.sh: no (alert, severity) pairs extracted from $RULES - the awk walk is likely broken (rule indentation changed?)" >&2
  exit 2
fi

# Case 2 first (every rule carries a label): the alert-name set from the
# rules file vs the labeled set. A rule with no severity label produces
# an alert name that never appears in the pairs.
all_alerts="$(grep -E '^        - alert: ' "$RULES" | awk '{print $3}' | sort -u)"
labeled_alerts="$(printf '%s\n' "$alert_severity_pairs" | awk '{print $1}' | sort -u)"
unlabeled=""
while IFS= read -r a; do
  if ! grep -qxF "$a" <<< "$labeled_alerts"; then
    unlabeled="$unlabeled $a"
  fi
done <<< "$all_alerts"
if [ -z "$unlabeled" ]; then
  pass "every alert rule carries a severity label ($(printf '%s\n' "$all_alerts" | wc -l) rules)"
else
  fail "alert rules with no severity label:$unlabeled" \
    "a rule without a severity label routes nowhere in Alertmanager or an on-call triage view; add the label in the same PR that adds the rule"
fi

# Case 1: every severity value is one of the three documented values.
undocumented_values="$(printf '%s\n' "$alert_severity_pairs" | awk '{print $2}' | sort -u | grep -vxE 'critical|warning|info' || true)"
if [ -z "$undocumented_values" ]; then
  pass "every severity label is one of critical|warning|info (the documented vocabulary)"
else
  fail "severity values outside the documented critical|warning|info vocabulary:$undocumented_values" \
    "the alerts README's severity paragraph and docs/severity-levels.md define only critical|warning|info; either revert the label or document the new value in both places in the same PR"
fi

# Case 3: the alerts README's severity paragraph names all three values.
# The paragraph is anchored by its bold header, the same heading-anchor
# shape the other doc-drift suites slice prose by.
severity_paragraph="$(sed -n '/^\*\*Severity labels.\*\*/,/^- `MCPServer/p' "$ALERTS_README" | sed '$d')"
if [ -z "$severity_paragraph" ]; then
  echo "alert-severity-doc-drift.test.sh: the '**Severity labels.**' paragraph not found in $ALERTS_README - the catalog restructured?" >&2
  exit 2
fi
missing_vocab=""
for value in critical warning info; do
  if ! grep -q "severity: $value\|\`$value\`" <<< "$severity_paragraph"; then
    missing_vocab="$missing_vocab $value"
  fi
done
if [ -z "$missing_vocab" ]; then
  pass "the alerts README severity paragraph names all three severity values"
else
  fail "severity values missing from the alerts README severity paragraph:$missing_vocab" \
    "the catalog is the first doc a responder reads; a value the paragraph does not name is a label with no documented meaning - restore it or remove the label value from the rules in the same PR"
fi

# Case 4: every critical rule is named in a severity-levels.md P row. A
# critical rule with no P-row citation is the founding instance: the
# label says page, the incident scale never heard of the alert.
critical_alerts="$(printf '%s\n' "$alert_severity_pairs" | awk '$2 == "critical" {print $1}' | sort -u)"
if [ -z "$critical_alerts" ]; then
  echo "alert-severity-doc-drift.test.sh: no critical rules found - either every rule was de-escalated or the extraction broke" >&2
  exit 2
fi
uncited_criticals=""
while IFS= read -r a; do
  if ! grep -q "$a" "$SEVERITY_DOC"; then
    uncited_criticals="$uncited_criticals $a"
  fi
done <<< "$critical_alerts"
if [ -z "$uncited_criticals" ]; then
  pass "every critical rule is named in docs/severity-levels.md (a P row defines its incident level)"
else
  fail "critical rules with no docs/severity-levels.md citation:$uncited_criticals" \
    "the incident and postmortem templates point at severity-levels.md for the P-level definition; a critical alert absent from every P row has an undefined response expectation - add it to the P row its runbook implies in the same PR"
fi

# Case 5 (reverse direction): every MCPServer* alert name the severity
# doc cites names a rule that exists. A renamed or removed rule leaves a
# dead citation promising a triage definition no rule provides.
cited_alerts="$(grep -oE 'MCPServer[A-Za-z]+' "$SEVERITY_DOC" | sort -u)"
dead_citations=""
while IFS= read -r a; do
  if ! grep -qxF "$a" <<< "$all_alerts"; then
    dead_citations="$dead_citations $a"
  fi
done <<< "$cited_alerts"
if [ -z "$dead_citations" ]; then
  pass "every alert name cited in docs/severity-levels.md names an existing rule"
else
  fail "docs/severity-levels.md cites alerts that exist in no rule file:$dead_citations" \
    "a renamed or removed rule leaves a dead P-row citation; update the citation in the same PR that renames or removes the rule"
fi

# Case 6: the alerts README's severity paragraph cites this suite as the
# drift gate, so the next editor reads the coupling before changing
# either side (the same shape scrape-down-job-drift case 4 carries).
if grep -q 'alert-severity-doc-drift.test.sh' <<< "$severity_paragraph"; then
  pass "the severity paragraph cites this suite as the drift gate"
else
  fail "the severity paragraph no longer cites this suite" \
    "the citation is what tells the next editor the severity labels, the catalog paragraph and the severity-levels.md P rows are pinned together"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
