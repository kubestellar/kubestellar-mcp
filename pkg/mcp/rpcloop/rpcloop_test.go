package rpcloop

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// captureKlog redirects klog's output to a buffer for the duration of a
// test, mirroring pkg/mcp/server's TestServerSendMarshalError pattern:
// klog defaults to --logtostderr=true, so that must be disabled before
// SetOutput takes effect. The returned func restores klog's default
// output and must be deferred by the caller.
func captureKlog(t *testing.T) (*bytes.Buffer, func()) {
	t.Helper()
	var logBuf bytes.Buffer
	fs := flag.NewFlagSet("test", flag.ContinueOnError)
	klog.InitFlags(fs)
	require.NoError(t, fs.Set("logtostderr", "false"))
	// Parse-error logging is gated behind klog.V(2), matching this
	// package's existing "tool call succeeded" verbosity (instrument.go)
	// for high-frequency, low-severity lines; raise verbosity so tests
	// can observe it.
	require.NoError(t, fs.Set("v", "2"))
	klog.SetOutput(&logBuf)
	return &logBuf, func() { klog.SetOutput(nil) }
}

// echoHandler is a Handler that replies to every request with its ID and
// method name, so tests can assert on dispatch without needing a real MCP
// server wired up.
func echoHandler(t *testing.T) Handler {
	t.Helper()
	return func(_ context.Context, req *protocol.Request) *protocol.Response {
		if req.Method == "initialized" || req.Method == "notifications/initialized" {
			return nil
		}
		return protocol.NewResult(req.ID, map[string]interface{}{"method": req.Method})
	}
}

func marshalLine(t *testing.T, req protocol.Request) string {
	t.Helper()
	data, err := json.Marshal(req)
	require.NoError(t, err)
	return string(data) + "\n"
}

func TestLoopRunProcessesMultipleRequestsAndHandlesEOF(t *testing.T) {
	var input bytes.Buffer
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "initialize"}))
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 2, Method: "tools/list"}))
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 3, Method: "unknown_method"}))

	var output bytes.Buffer
	loop := NewLoop(&input, &output)

	err := loop.Run(context.Background(), echoHandler(t))
	require.NoError(t, err)

	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	require.Len(t, lines, 3)

	for i, line := range lines {
		var resp protocol.Response
		require.NoError(t, json.Unmarshal([]byte(line), &resp), "line %d", i)
		assert.Equal(t, "2.0", resp.JSONRPC)
		assert.Nil(t, resp.Error)
	}
}

func TestLoopRunSkipsEmptyLinesAndNilResponses(t *testing.T) {
	var input bytes.Buffer
	input.WriteString("\n\n")
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "initialize"}))
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 2, Method: "notifications/initialized"}))
	input.WriteString("\n")

	var output bytes.Buffer
	loop := NewLoop(&input, &output)

	err := loop.Run(context.Background(), echoHandler(t))
	require.NoError(t, err)

	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	require.Len(t, lines, 1, "only the initialize request should produce a response")
}

func TestLoopRunHandlesMalformedJSON(t *testing.T) {
	var input bytes.Buffer
	input.WriteString("{not valid json}\n")
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 99, Method: "initialize"}))

	var output bytes.Buffer
	loop := NewLoop(&input, &output)

	err := loop.Run(context.Background(), echoHandler(t))
	require.NoError(t, err)

	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	require.Len(t, lines, 2)

	var parseErr protocol.Response
	require.NoError(t, json.Unmarshal([]byte(lines[0]), &parseErr))
	require.NotNil(t, parseErr.Error)
	assert.Equal(t, -32700, parseErr.Error.Code)
	assert.Equal(t, "Parse error", parseErr.Error.Message)
	assert.Nil(t, parseErr.ID)

	var initResp protocol.Response
	require.NoError(t, json.Unmarshal([]byte(lines[1]), &initResp))
	assert.Nil(t, initResp.Error)
	assert.EqualValues(t, 99, initResp.ID)
}

// TestLoopRunLogsMalformedJSON covers the previously silent parse-error
// branch: before this change, a malformed request produced the -32700
// wire response but left no trace in logs, so an operator watching a
// misbehaving/malicious client had nothing to grep for. err's message
// here comes from encoding/json and never contains the raw line, so the
// log line stays bounded.
func TestLoopRunLogsMalformedJSON(t *testing.T) {
	logBuf, restore := captureKlog(t)
	defer restore()

	var input bytes.Buffer
	input.WriteString("{not valid json}\n")

	loop := NewLoop(&input, &bytes.Buffer{})
	require.NoError(t, loop.Run(context.Background(), echoHandler(t)))
	klog.Flush()

	assert.Contains(t, logBuf.String(), "mcp request parse error")
}

// TestLoopRunRecordsParseErrorMetric covers the metrics half of the
// parse-error branch: the -32700 wire reply was already covered by
// TestLoopRunHandlesMalformedJSON and the log line by
// TestLoopRunLogsMalformedJSON, but until the mcpserver_protocol_errors_total
// counter existed a client sending only garbage produced zero mcpserver_*
// series (tools/call never runs), leaving every tool-error-rate alert silent
// by construction.
func TestLoopRunRecordsParseErrorMetric(t *testing.T) {
	before := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorParse)))

	var input bytes.Buffer
	input.WriteString("{not valid json}\n")

	loop := NewLoop(&input, &bytes.Buffer{})
	require.NoError(t, loop.Run(context.Background(), echoHandler(t)))

	after := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorParse)))
	assert.Equal(t, before+1, after, "a malformed line must record exactly one parse_error increment")
}

// TestLoopRunDoesNotRecordParseErrorForValidLines guards the counter against
// over-counting: valid requests and skipped blank lines must leave the
// parse_error series untouched, so the counter only ever counts actual
// -32700 replies.
func TestLoopRunDoesNotRecordParseErrorForValidLines(t *testing.T) {
	beforeParse := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorParse)))

	var input bytes.Buffer
	input.WriteString("\n")
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "initialize"}))

	loop := NewLoop(&input, &bytes.Buffer{})
	require.NoError(t, loop.Run(context.Background(), echoHandler(t)))

	afterParse := testutil.ToFloat64(metrics.ProtocolErrorsTotal.WithLabelValues(string(metrics.ProtocolErrorParse)))
	assert.Equal(t, beforeParse, afterParse, "a valid request must not record a parse error")
}

// TestLoopRunLogsScanError covers the previously silent terminal-error
// path: an oversized frame (or any other scanner.Err()) ended Run, but
// the reason was only visible if a caller happened to print the returned
// error. This asserts the shutdown cause is now always captured in
// structured logs regardless of caller.
func TestLoopRunLogsScanError(t *testing.T) {
	logBuf, restore := captureKlog(t)
	defer restore()

	loop := NewLoop(strings.NewReader(strings.Repeat("a", 4096)+"\n"), &bytes.Buffer{})
	loop.SetMaxFrameSize(1024)

	err := loop.Run(context.Background(), echoHandler(t))
	require.Error(t, err)
	klog.Flush()

	assert.Contains(t, logBuf.String(), "mcp rpc loop stopped due to a read/scan error")
}

func TestLoopRunReturnsNilOnCleanEOF(t *testing.T) {
	loop := NewLoop(strings.NewReader(""), &bytes.Buffer{})
	err := loop.Run(context.Background(), echoHandler(t))
	assert.NoError(t, err)
}

func TestLoopRunRespectsContextCancellation(t *testing.T) {
	// A request followed by more input: cancel ctx before Run so the very
	// first scanner.Scan() iteration observes ctx.Done() and returns
	// ctx.Err() without invoking handler.
	var input bytes.Buffer
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "initialize"}))

	var output bytes.Buffer
	loop := NewLoop(&input, &output)

	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	handlerCalled := false
	err := loop.Run(ctx, func(ctx context.Context, req *protocol.Request) *protocol.Response {
		handlerCalled = true
		return protocol.NewResult(req.ID, nil)
	})

	assert.ErrorIs(t, err, context.Canceled)
	assert.False(t, handlerCalled, "handler should not run once ctx is already done")
}

func TestLoopRunWithinDefaultMaxFrameSize(t *testing.T) {
	largeValue := strings.Repeat("x", 500000)
	req := protocol.Request{
		JSONRPC: "2.0",
		ID:      1,
		Method:  "tools/call",
		Params:  json.RawMessage(`{"name":"noop","arguments":{"data":"` + largeValue + `"}}`),
	}

	var input bytes.Buffer
	input.WriteString(marshalLine(t, req))

	var output bytes.Buffer
	loop := NewLoop(&input, &output)

	err := loop.Run(context.Background(), echoHandler(t))
	require.NoError(t, err)

	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	require.Len(t, lines, 1, "a request within the 1 MiB default cap should be processed")
}

func TestLoopSetMaxFrameSizeOverride(t *testing.T) {
	loop := NewLoop(strings.NewReader(""), &bytes.Buffer{})
	assert.Equal(t, DefaultMaxFrameSize, loop.effectiveMaxFrameSize())

	loop.SetMaxFrameSize(2048)
	assert.Equal(t, 2048, loop.effectiveMaxFrameSize())

	loop.SetMaxFrameSize(0)
	assert.Equal(t, DefaultMaxFrameSize, loop.effectiveMaxFrameSize(), "non-positive override restores the default")

	loop.SetMaxFrameSize(-1)
	assert.Equal(t, DefaultMaxFrameSize, loop.effectiveMaxFrameSize())
}

func TestLoopRunOversizedFrameSurfacesScanError(t *testing.T) {
	// A single line larger than the configured cap should surface as a
	// scanner error (bufio.ErrTooLong-derived) rather than being silently
	// truncated or accepted.
	oversized := strings.Repeat("y", 4096) + "\n"
	loop := NewLoop(strings.NewReader(oversized), &bytes.Buffer{})
	loop.SetMaxFrameSize(1024)

	err := loop.Run(context.Background(), echoHandler(t))
	assert.Error(t, err)
}

func TestSendResponseWritesNewlineDelimitedJSON(t *testing.T) {
	var output bytes.Buffer
	var mu sync.Mutex

	resp := protocol.NewResult(42, map[string]interface{}{"hello": "world"})
	require.NoError(t, SendResponse(&mu, &output, resp))

	data := output.Bytes()
	assert.True(t, strings.HasSuffix(string(data), "\n"))

	var decoded protocol.Response
	require.NoError(t, json.Unmarshal(data, &decoded))
	assert.Equal(t, "2.0", decoded.JSONRPC)
	assert.EqualValues(t, 42, decoded.ID)
}

func TestSendResponseSerializesConcurrentWriters(t *testing.T) {
	var output bytes.Buffer
	var mu sync.Mutex

	const n = 50
	var wg sync.WaitGroup
	wg.Add(n)
	for i := 0; i < n; i++ {
		go func(i int) {
			defer wg.Done()
			_ = SendResponse(&mu, &output, protocol.NewResult(i, "result"))
		}(i)
	}
	wg.Wait()

	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	require.Len(t, lines, n, "every write must land as its own complete, non-interleaved line")
	for _, line := range lines {
		var resp protocol.Response
		assert.NoError(t, json.Unmarshal([]byte(line), &resp), "line must be valid, non-interleaved JSON: %q", line)
	}
}

func TestNewLoopDefaultsMaxFrameSize(t *testing.T) {
	loop := NewLoop(strings.NewReader(""), &bytes.Buffer{})
	assert.Equal(t, DefaultMaxFrameSize, loop.effectiveMaxFrameSize())
}

func TestLoopRunReturnsContextErrorBeforeReading(t *testing.T) {
	// An already-cancelled context must win over an empty reader: without
	// the pre-read check, Run would report a clean EOF (nil) and callers
	// that translate nil into "graceful shutdown" could not distinguish
	// cancellation from end-of-input.
	loop := NewLoop(strings.NewReader(""), &bytes.Buffer{})

	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	err := loop.Run(ctx, echoHandler(t))
	assert.ErrorIs(t, err, context.Canceled)
}

func TestLoopSetWriteMutexSharesSerializationWithCaller(t *testing.T) {
	var input bytes.Buffer
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "initialize"}))

	var output bytes.Buffer
	var shared sync.Mutex

	loop := NewLoop(&input, &output)
	loop.SetWriteMutex(&shared)
	assert.Same(t, &shared, loop.writeMu)

	require.NoError(t, loop.Run(context.Background(), echoHandler(t)))
	// The caller's own direct write goes through the same mutex, so both
	// frames land intact on the shared writer.
	require.NoError(t, SendResponse(&shared, &output, protocol.NewResult(2, "direct")))

	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	require.Len(t, lines, 2)
	for _, line := range lines {
		var resp protocol.Response
		assert.NoError(t, json.Unmarshal([]byte(line), &resp))
	}
}

func TestLoopSetWriteMutexIgnoresNil(t *testing.T) {
	loop := NewLoop(strings.NewReader(""), &bytes.Buffer{})
	original := loop.writeMu

	loop.SetWriteMutex(nil)

	assert.Same(t, original, loop.writeMu, "a nil mutex must not clear the Loop's own")
}

// failingWriter is an io.Writer whose Write always fails, standing in for
// the broken stdio transport the response-write-failure counter exists to
// observe: a closed pipe after the MCP client exits, or EPIPE from a
// crashed client.
type failingWriter struct{ err error }

func (w failingWriter) Write(_ []byte) (int, error) { return 0, w.err }

// TestSendResponseRecordsWriteFailureMetric covers the metrics half of the
// write-failure branch in SendResponse: until the
// mcpserver_response_write_failures_total counter existed, every caller
// dropped SendResponse's write error, so a server whose stdio transport
// broke kept reading and dispatching requests while every response was
// silently lost - every mcpserver_tool_calls_total series kept recording
// status="success" and no alert could see the broken transport
// (kubestellar-mcp#1425). Red-first: without the RecordResponseWriteFailure
// call in SendResponse, the counter does not move.
func TestSendResponseRecordsWriteFailureMetric(t *testing.T) {
	before := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)

	var mu sync.Mutex
	require.Error(t, SendResponse(&mu, failingWriter{err: errors.New("broken pipe")}, protocol.NewResult(1, "result")))

	after := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)
	assert.Equal(t, before+1, after, "a failed response write must record exactly one increment")
}

// TestSendResponseDoesNotRecordWriteFailureOnSuccess guards the counter
// against over-counting: a successful write must leave
// mcpserver_response_write_failures_total untouched, so the counter only
// ever counts responses actually lost to the transport.
func TestSendResponseDoesNotRecordWriteFailureOnSuccess(t *testing.T) {
	before := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)

	var output bytes.Buffer
	var mu sync.Mutex
	require.NoError(t, SendResponse(&mu, &output, protocol.NewResult(1, "result")))

	after := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)
	assert.Equal(t, before, after, "a successful write must not record a response-write failure")

	assert.NotEmpty(t, output.String(), "sanity: the write must have landed")
}

// TestSendResponseDoesNotRecordWriteFailureOnMarshalError keeps the two
// failure classes distinct: a response that never became bytes (marshal
// failure) is SendResponse's caller's to log, not a transport failure, and
// must leave the counter untouched - the counter's meaning is "responses
// lost to a broken transport", which a channel-valued Result never was.
func TestSendResponseDoesNotRecordWriteFailureOnMarshalError(t *testing.T) {
	before := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)

	var mu sync.Mutex
	// A channel value is not JSON-marshalable (mirrors pkg/mcp/server's
	// TestServerSendMarshalError), so SendResponse returns before writing.
	require.Error(t, SendResponse(&mu, &bytes.Buffer{}, &protocol.Response{
		JSONRPC: "2.0",
		ID:      1,
		Result:  make(chan int),
	}))

	after := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)
	assert.Equal(t, before, after, "a marshal failure must not be counted as a transport write failure")
}

// TestLoopRunRecordsResponseWriteFailureMetric proves the counter moves on
// the end-to-end request path, not only through a direct SendResponse call:
// a client request dispatched to a handler whose response cannot be written
// back increments the counter exactly once per response. The deploy server
// routes every response through Loop.send, so this is its only write wire
// point.
func TestLoopRunRecordsResponseWriteFailureMetric(t *testing.T) {
	before := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)

	var input bytes.Buffer
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "ping"}))

	loop := NewLoop(&input, failingWriter{err: errors.New("broken pipe")})
	require.NoError(t, loop.Run(context.Background(), echoHandler(t)))

	after := testutil.ToFloat64(metrics.ResponseWriteFailuresTotal)
	assert.Equal(t, before+1, after, "one dispatched request with a broken transport must record exactly one increment")
}

// TestLoopRunReturnsOnCancelWhileReadBlocked covers the SLO 3 window the
// inter-iteration ctx check cannot see: a cancellation issued while Scan()
// is blocked in the read syscall on an idle reader (kubestellar-mcp#1918).
// The reader is a pipe held open with no data, so before the cancellable
// read seam landed, Run stayed in the blocked read until the peer closed
// the transport - the process outlived SIGTERM by the peer's lifetime.
// The test cancels ctx while the read is blocked and requires Run to
// return context.Canceled within a bound well under SLO 3's 5 seconds.
func TestLoopRunReturnsOnCancelWhileReadBlocked(t *testing.T) {
	// An os.Pipe whose write end the test keeps open: the loop's feeder
	// blocks reading it exactly the way it blocks an idle stdin.
	pipeReader, pipeWriter := io.Pipe()
	defer func() { _ = pipeWriter.Close() }()

	var output bytes.Buffer
	loop := NewLoop(pipeReader, &output)

	ctx, cancel := context.WithCancel(context.Background())
	runDone := make(chan error, 1)
	go func() { runDone <- loop.Run(ctx, echoHandler(t)) }()

	// Give Run time to reach the blocked read (the feeder's io.Copy on
	// the data-less pipe). The sleep is a settle, not the assertion: the
	// bound below is what fails without the seam, because without it the
	// cancel is never observed until pipeWriter closes (never, within
	// this test, until the deferred cleanup).
	time.Sleep(100 * time.Millisecond)
	cancel()

	select {
	case err := <-runDone:
		assert.ErrorIs(t, err, context.Canceled)
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return within 5s of ctx cancellation while the read was blocked - the SLO 3 exit window (kubestellar-mcp#1918) regressed")
	}
}

// TestLoopRunCleanEOFDuringCancellableRead guards the seam's other edge: a
// reader that ends on its own (no cancellation) must still end Run as a
// clean EOF, and quickly - the seam must not hold the exit open waiting on
// a watcher that only a cancellation would release.
func TestLoopRunCleanEOFDuringCancellableRead(t *testing.T) {
	var input bytes.Buffer
	input.WriteString(marshalLine(t, protocol.Request{JSONRPC: "2.0", ID: 1, Method: "initialize"}))

	var output bytes.Buffer
	loop := NewLoop(&input, &output)

	runDone := make(chan error, 1)
	go func() { runDone <- loop.Run(context.Background(), echoHandler(t)) }()

	select {
	case err := <-runDone:
		require.NoError(t, err)
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return on clean EOF within 5s - the cancellable-read seam holds the exit open")
	}
}

// TestLoopRunCancelWhileReadBlockedLogsNoError covers the log shape of the
// clean signal-initiated shutdown, the other half of the seam's contract
// beside TestLoopRunReturnsOnCancelWhileReadBlocked's exit-code half. The
// watcher releases a Scan() blocked on an idle stdin by closing the pipe
// with ctx.Err(), so the cancellation reaches Run's tail through
// scanner.Err() - the same branch that logs terminal scan errors at ERROR
// severity (#1080's silent-failure fix). Before this test's fix, every
// cleanly-stopped container therefore carried an
// "mcp rpc loop stopped due to a read/scan error" ERROR line, which the
// container-health runbook's Diagnosing Silent Failures step 1 greps for
// ("panic|fatal|error") on every triage: a clean docker stop was
// indistinguishable from a crash in that grep, and any severity-based log
// pipeline counted every clean stop as an error. The cancellation is
// instead logged at V(2) (the cause stays captured, the #1080 goal),
// keeping ERROR severity for the genuine scan errors
// TestLoopRunLogsScanError pins.
func TestLoopRunCancelWhileReadBlockedLogsNoError(t *testing.T) {
	logBuf, restore := captureKlog(t)
	defer restore()

	// An os.Pipe whose write end the test keeps open: the loop's feeder
	// blocks reading it exactly the way it blocks an idle stdin.
	pipeReader, pipeWriter := io.Pipe()
	defer func() { _ = pipeWriter.Close() }()

	var output bytes.Buffer
	loop := NewLoop(pipeReader, &output)

	ctx, cancel := context.WithCancel(context.Background())
	runDone := make(chan error, 1)
	go func() { runDone <- loop.Run(ctx, echoHandler(t)) }()

	time.Sleep(100 * time.Millisecond)
	cancel()

	select {
	case err := <-runDone:
		require.ErrorIs(t, err, context.Canceled)
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return within 5s of ctx cancellation while the read was blocked")
	}
	klog.Flush()

	assert.NotContains(t, logBuf.String(), "mcp rpc loop stopped due to a read/scan error",
		"a signal-initiated shutdown is the clean SLO 3 exit, not a scan failure; its log line must not carry ERROR severity or the scan-error message the failure path owns")
	assert.Contains(t, logBuf.String(), "mcp rpc loop stopped by context cancellation",
		"the shutdown cause stays captured in structured logs (the #1080 goal), at the parse-error line's V(2) tier")
}
