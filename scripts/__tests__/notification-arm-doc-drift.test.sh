#!/bin/bash
# scripts/__tests__/notification-arm-doc-drift.test.sh
#
# Drift test pinning the method table's notification arm to the code and
# doc surfaces that describe it (kubestellar-mcp#1804).
#
# rpcloop.Dispatch's default arm used to take every method it did not
# recognize down the -32601 unknown-method path, including JSON-RPC
# notifications: id-less messages in the spec's notifications/ namespace
# that well-behaved MCP clients emit on healthy sessions -
# notifications/cancelled on every user interrupt of an in-flight tool
# call, notifications/roots/list_changed when a client's roots change.
# Each of those incremented
# mcpserver_protocol_errors_total{kind="unknown_method"}, and
# MCPServerProtocolErrors fires on any non-zero count in 15m, so one user
# cancellation paged a warning for a healthy session; the wire also
# carried a "Method not found" reply addressed to an id nobody sent. The
# fix keys the arm on the method namespace and the absence of an id:
# an id-less notifications/ method is ignored (no reply, no counter),
# while an id-bearing method on the same prefix keeps the counted -32601
# reply (a notification never carries an id, so one that does is a spec
# violation worth counting).
#
# This suite holds that contract closed so it cannot drift back or be
# widened silently, in both directions:
#
# Cases:
#   1. the arm exists in dispatch.go in the guarded shape: the
#      notifications/ prefix constant, the req.ID == nil guard, and the
#      return-nil body (a deletion or reshaping of the arm fails here);
#   2. the arm is ordered before the unknown-method counter's recording
#      site (a reorder that records-then-returns-nil would keep the
#      paging behavior while passing a naive presence check);
#   3. the integration wire cycles exercise the arm: both servers'
#      wire-cycle tests send a notifications/cancelled line and assert
#      no reply for it (deleting the line from either cycle silently
#      stops pinning that binary's loop);
#   4. every doc surface that names the protocol-errors counter carries
#      the notification-exclusion note naming notifications/cancelled
#      (alert yaml description, alerts README catalog row, runbook
#      inventory row, runbook triage section, slo.md enumeration,
#      dashboards README row, ARCHITECTURE.md method-table sentence);
#   5. the counter's kind set is unchanged (parse_error/unknown_method/
#      invalid_params/unknown_tool): the fix must ignore notifications,
#      never reclassify them into a new kind.
#
# Red-first: reverting the dispatch.go arm fails cases 1-2; deleting the
# integration line fails case 3; reverting any doc surface's note fails
# case 4.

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
DISPATCH_GO="$ROOT/pkg/mcp/rpcloop/dispatch.go"
DISPATCH_TEST_GO="$ROOT/pkg/mcp/rpcloop/dispatch_test.go"
ALERTS_YAML="$ROOT/docs/alerts/mcpserver-rules.yaml"
ALERTS_README="$ROOT/docs/alerts/README.md"
RUNBOOK="$ROOT/runbooks/mcp-server-operations/networking-and-protocol.md"
RUNBOOK_INV="$ROOT/runbooks/mcp-server-operations/container-health-metrics-and-telemetry.md"
SLO_MD="$ROOT/docs/slo.md"
DASH_README="$ROOT/docs/dashboards/README.md"
ARCH_MD="$ROOT/docs/ARCHITECTURE.md"
OPS_ITEST="$ROOT/test/integration/server_test.go"
DEPLOY_ITEST="$ROOT/test/integration/deploy_server_test.go"

for f in "$DISPATCH_GO" "$DISPATCH_TEST_GO" "$ALERTS_YAML" "$ALERTS_README" "$RUNBOOK" "$RUNBOOK_INV" "$SLO_MD" "$DASH_README" "$ARCH_MD" "$OPS_ITEST" "$DEPLOY_ITEST"; do
  if [ ! -f "$f" ]; then
    echo "notification-arm-doc-drift.test.sh: required file not found: $f" >&2
    exit 2
  fi
done

echo ""
echo "notification-arm-doc-drift (rpcloop notification arm vs its doc and test surfaces)"
echo ""

# Case 1: the arm exists in the guarded shape.
arm_ok="true"
grep -q 'const notificationMethodPrefix = "notifications/"' "$DISPATCH_GO" || arm_ok="false"
grep -q 'req.ID == nil && strings.HasPrefix(req.Method, notificationMethodPrefix)' "$DISPATCH_GO" || arm_ok="false"
if [ "$arm_ok" = "true" ]; then
  pass "dispatch.go carries the notifications/ prefix constant and the id-less guard"
else
  fail "dispatch.go's notification arm is missing or reshaped" \
    "restore the notificationMethodPrefix constant and the req.ID == nil && strings.HasPrefix(...) guard in rpcloop.Dispatch's default arm (kubestellar-mcp#1804); without it every user cancellation fires MCPServerProtocolErrors"
fi

# Case 2: the arm returns before the unknown-method counter records.
arm_line="$(grep -n 'strings.HasPrefix(req.Method, notificationMethodPrefix)' "$DISPATCH_GO" | head -1 | cut -d: -f1)"
record_line="$(grep -n 'metrics.RecordProtocolError(metrics.ProtocolErrorUnknownMethod)' "$DISPATCH_GO" | head -1 | cut -d: -f1)"
if [ -n "$arm_line" ] && [ -n "$record_line" ] && [ "$arm_line" -lt "$record_line" ]; then
  pass "the notification arm precedes the unknown_method recording site"
else
  fail "the notification arm no longer precedes the unknown_method recording site" \
    "the guard must return nil before metrics.RecordProtocolError(metrics.ProtocolErrorUnknownMethod) runs, or an ignored notification still increments the counter"
fi

# Case 3: both integration wire cycles pin the arm over the wire. The
# needle is the request literal itself (a JSON-RPC frame with no id and
# the notifications/cancelled method), not a prose mention: deleting the
# request line while keeping the comments must fail here.
WIRE_LINE='{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99}}'
ops_pin="true"
grep -qF "$WIRE_LINE" "$OPS_ITEST" || ops_pin="false"
deploy_pin="true"
grep -qF "$WIRE_LINE" "$DEPLOY_ITEST" || deploy_pin="false"
if [ "$ops_pin" = "true" ] && [ "$deploy_pin" = "true" ]; then
  pass "both integration wire cycles send a notifications/cancelled line"
else
  fail "an integration wire cycle stopped sending notifications/cancelled" \
    "test/integration/server_test.go and deploy_server_test.go each send an id-less notifications/cancelled line in their wire cycle and assert no reply for it; removing the line unpins that binary's loop (kubestellar-mcp#1804)"
fi

# Case 3b: the unit tests pin the boundary both ways.
unit_pin="true"
grep -q 'TestDispatchNotificationPrefixReturnsNilWithoutMetric' "$DISPATCH_TEST_GO" || unit_pin="false"
grep -q 'TestDispatchNotificationPrefixWithIDRecordsUnknownMethod' "$DISPATCH_TEST_GO" || unit_pin="false"
grep -q 'TestDispatchNilIDMethodOutsideNotificationNamespaceRecordsUnknownMethod' "$DISPATCH_TEST_GO" || unit_pin="false"
if [ "$unit_pin" = "true" ]; then
  pass "dispatch_test.go pins the arm and both of its boundaries"
else
  fail "a dispatch_test.go boundary test is missing" \
    "the arm needs its three pins: id-less notifications/ methods are swallowed, id-bearing ones record unknown_method, and id-less methods outside the prefix record unknown_method"
fi

# Case 4: every doc surface that names the counter carries the note.
# Needles are short enough to survive the markdown line wrapping of each
# surface (a multi-word phrase spanning a wrap cannot be grepped).
note_missing=""
for pair in "$ALERTS_YAML:Well-formed JSON-RPC notifications" \
            "$ALERTS_README:ignores notifications it does not implement" \
            "$RUNBOOK:never appear in this counter" \
            "$RUNBOOK:never lands here" \
            "$RUNBOOK_INV:never lands here" \
            "$SLO_MD:ignores notifications it does not implement" \
            "$DASH_README:never carries a user" \
            "$ARCH_MD:an id-less unrecognized method under the"; do
  f="${pair%%:*}"
  needle="${pair#*:}"
  if ! grep -qF "$needle" "$f"; then
    note_missing="$note_missing ${f#"$ROOT"/}"
  fi
done
if [ -z "$note_missing" ]; then
  pass "every protocol-errors doc surface carries the notification-exclusion note"
else
  fail "doc surfaces missing the notification-exclusion note:$note_missing" \
    "each surface that names mcpserver_protocol_errors_total (or the method table) must say well-formed notifications/ notifications are ignored and never counted, naming notifications/cancelled (kubestellar-mcp#1804)"
fi

# Case 4b: the note names the concrete client behavior, not just the rule.
cancelled_named="true"
for f in "$ALERTS_YAML" "$ALERTS_README" "$SLO_MD" "$RUNBOOK"; do
  grep -q 'notifications/cancelled' "$f" || cancelled_named="false"
done
if [ "$cancelled_named" = "true" ]; then
  pass "the note names notifications/cancelled on every counter-bearing surface"
else
  fail "a counter-bearing doc surface names the rule without the example" \
    "the alert yaml, alerts README, runbook triage section and slo.md each name notifications/cancelled as the concrete well-formed notification, so a reader can recognize the traffic being excluded"
fi

# Case 5: the kind set is unchanged.
kinds="$(grep -oE 'ProtocolErrorParse|ProtocolErrorUnknownMethod|ProtocolErrorInvalidParams|ProtocolErrorUnknownTool' "$ROOT/pkg/metrics/metrics.go" | sort -u | wc -l)"
if [ "$kinds" -eq 4 ]; then
  pass "the protocol-error kind set stays the four closed values"
else
  fail "the protocol-error kind set changed ($kinds of 4 recognized constants found)" \
    "the #1804 fix ignores notifications; it must not add or remove a kind - update this suite in the same PR as any deliberate kind-set change"
fi

echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN drift checks failed"
  exit 1
fi
echo "✓ $TESTS_RUN drift checks passed"
