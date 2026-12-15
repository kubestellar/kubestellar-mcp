package server

import (
	"bytes"
	"errors"
	"flag"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/assert"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// TestServerSendMarshalError covers the json.Marshal error branch in
// (*Server).send (server.go:183). The happy path is exercised by every
// tool-call test in this package, but the marshal-failure arm — which
// logs and drops the response instead of writing to the transport — is
// unreachable through the public API because sendResult (and the
// rpcloop.ToolsCall skeleton's protocol.NewError replies, since #1643
// retired this server's own sendError helper) only pass Response values
// whose Result / Error.Data fields are set by
// production code that never inserts unmarshalable types. Without a
// direct test, a regression in the log-and-return handling (e.g. an
// accidental panic on marshal error, or a missing early return that
// would then try to Fprintf a nil `data`) would go unnoticed.
//
// We reach the arm by handing send a Response whose Result contains a
// channel — encoding/json refuses to marshal channels — and asserting
// that:
//
//   - the writer received nothing (early return honored), and
//   - a marshal-failure line was written to the standard logger.
func TestServerSendMarshalError(t *testing.T) {
	var writerBuf bytes.Buffer
	s := &Server{writer: &writerBuf}

	// Redirect klog's output so we can observe the log line produced by
	// the marshal-error arm. klog writes to stderr by default
	// (--logtostderr=true), so we must disable that before SetOutput
	// takes effect.
	var logBuf bytes.Buffer
	fs := flag.NewFlagSet("test", flag.ContinueOnError)
	klog.InitFlags(fs)
	if err := fs.Set("logtostderr", "false"); err != nil {
		t.Fatalf("failed to disable logtostderr: %v", err)
	}
	klog.SetOutput(&logBuf)
	defer klog.SetOutput(nil)

	// A channel value is not JSON-marshalable, so json.Marshal returns
	// an *UnsupportedTypeError and send hits its error arm.
	unmarshalable := make(chan int)
	s.send(Response{
		JSONRPC: "2.0",
		ID:      1,
		Result:  unmarshalable,
	})
	klog.Flush()

	if writerBuf.Len() != 0 {
		t.Errorf("expected writer to receive nothing on marshal error, got %q", writerBuf.String())
	}
	got := logBuf.String()
	if !strings.Contains(got, "Failed to marshal MCP response") {
		t.Errorf("expected marshal-error log line, got %q", got)
	}
}

// TestServerSendHappyPathWritesNewlineDelimitedJSON pins the successful
// path so a future refactor cannot silently swap the newline framing or
// break the JSON-RPC envelope shape without a test failure. This
// complements TestServerSendMarshalError and, together, take
// (*Server).send from 81.8 % to 100 % line coverage.
func TestServerSendHappyPathWritesNewlineDelimitedJSON(t *testing.T) {
	var buf bytes.Buffer
	s := &Server{writer: &buf}

	s.send(Response{
		JSONRPC: "2.0",
		ID:      float64(7),
		Result:  map[string]string{"ok": "yes"},
	})

	line := buf.String()
	if !strings.HasSuffix(line, "\n") {
		t.Errorf("expected newline-terminated frame, got %q", line)
	}
	// The framed line must be a well-formed JSON-RPC envelope, not
	// just any string containing the fields.
	if !strings.Contains(line, `"jsonrpc":"2.0"`) {
		t.Errorf("missing jsonrpc field: %q", line)
	}
	if !strings.Contains(line, `"id":7`) {
		t.Errorf("missing id field: %q", line)
	}
	if !strings.Contains(line, `"result":{"ok":"yes"}`) {
		t.Errorf("missing result field: %q", line)
	}
}

// TestServerSendWriteFailureRecordsMetric covers the write-failure path of
// (*Server).send end to end: the counting itself lives in
// rpcloop.SendResponse (kubestellar-mcp#1425), and this test pins that the
// server's own send helper - the write wire point every ops-server
// response goes through, including handler replies written directly rather
// than returned to the Loop - still lands in the counter when the
// transport is broken. A dead client otherwise left this server reporting
// status="success" for every tool call in mcpserver_tool_calls_total
// while losing each response.
func TestServerSendWriteFailureRecordsMetric(t *testing.T) {
	// A writer that always fails, standing in for the broken transport.
	s := &Server{writer: failingWriter{err: errors.New("broken pipe")}}

	before := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)

	s.send(Response{
		JSONRPC: "2.0",
		ID:      1,
		Result:  map[string]string{"ok": "yes"},
	})

	after := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)
	assert.Equal(t, before+1, after, "a failed response write must record exactly one increment")
}

// failingWriter is an io.Writer whose Write always fails. It mirrors
// pkg/mcp/rpcloop's test stub for the same condition; it is defined once
// here because the server package writes responses through its own send
// helper rather than the Loop's.
type failingWriter struct{ err error }

func (w failingWriter) Write(_ []byte) (int, error) { return 0, w.err }
