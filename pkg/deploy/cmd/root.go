package cmd

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/spf13/cobra"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	"github.com/kubestellar/kubestellar-mcp/internal/version/versioncmd"
	"github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

var (
	mcpServer             bool
	metricsAddr           string
	runMCPServer          func(context.Context) error = mcp.RunMCPServer
	newRootCommand                                    = NewRootCommand
	startMetricsServer                                = metrics.StartServer
	shutdownMetricsServer                             = metrics.Shutdown
	setBuildInfo                                      = metrics.SetBuildInfo
	signalNotify                                      = signal.Notify
	signalStop                                        = signal.Stop
	stderr                io.Writer                   = os.Stderr
)

func NewRootCommand() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "kubestellar-deploy",
		Short: "App-centric multi-cluster deployment and operations",
		Long: `kubestellar-deploy provides app-centric multi-cluster deployment and operations.

Work with your apps, not your clusters. kubestellar-deploy automatically discovers
where your apps are running and aggregates results from all clusters.

Key features:
  - App discovery: Find where your apps run across all clusters
  - Unified logs: Aggregate logs from all clusters
  - Smart placement: Deploy to clusters matching criteria (GPU, memory, labels)
  - Blue/green deployments: Zero-downtime deployments across clusters
  - GitOps: Sync clusters from git, detect drift, reconcile

Examples:
  # Start as MCP server (for Claude Code integration)
  kubestellar-deploy --mcp-server

  # Show version
  kubestellar-deploy version`,
		RunE: func(cmd *cobra.Command, args []string) error {
			if mcpServer {
				klog.InfoS("starting MCP server", "server", "kubestellar-deploy", "metricsEnabled", metricsAddr != "")

				// Only start the /metrics endpoint when an operator
				// explicitly configures an address; otherwise no HTTP
				// listener is opened and no metrics data is exposed
				// outside the process (mirrors pkg/cmd/root.go's
				// kubestellar-ops wiring). Metrics recorded here land in
				// the same mcpserver_* series as kubestellar-ops with no
				// binary-distinguishing label - an operator enabling this
				// on both binaries must scrape them as distinct
				// Prometheus targets (e.g. separate job/instance labels),
				// see docs/slo.md and docs/alerts/README.md.
				if metricsAddr != "" {
					// Record the build identity before the listener
					// starts, so the mcpserver_build_info series is
					// present on a target's first scrape
					// (internal/version's ldflags values are the same
					// ones --version and the MCP handshake report;
					// without this a scraped target carried no version
					// anchor at all). A failure is fatal to metrics
					// startup rather than recording a wrong identity
					// (SetBuildInfo's contract). Mirrors pkg/cmd/root.go
					// (kubestellar-ops).
					if err := setBuildInfo(version.Version, version.GitCommit, version.BuildDate); err != nil {
						_, _ = fmt.Fprintf(stderr, "metrics build info error: %v\n", err)
						return err
					}
					metricsSrv, err := startMetricsServer(metricsAddr)
					if err != nil {
						_, _ = fmt.Fprintf(stderr, "metrics server error: %v\n", err)
						return err
					}
					klog.InfoS("metrics server listening", "addr", metricsAddr)
					defer func() {
						shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 5*time.Second)
						defer shutdownCancel()
						_ = shutdownMetricsServer(shutdownCtx, metricsSrv)
					}()
				}

				// Wire SIGINT/SIGTERM into ctx cancellation so this
				// unblocks any in-flight rpcloop.Loop tool handler and lets
				// the deferred metrics shutdown above run cleanly, instead
				// of the process exiting immediately on the signal's
				// default disposition with no cleanup at all. This
				// previously relied solely on cmd.Context() (always
				// context.Background(), since Execute() never calls
				// ExecuteContext), unlike the sibling kubestellar-ops
				// server in pkg/cmd/root.go, whose RunMCPServer doc
				// comment already assumed a cancellable ctx was wired in
				// by its caller (see kubestellar-mcp#1077).
				parentCtx := cmd.Context()
				if parentCtx == nil {
					// cmd.Context() is nil unless Execute() went through
					// cobra's ExecuteContext path; this package's Execute()
					// (and any test calling cmd.RunE directly) never does,
					// so fall back to Background rather than panicking
					// context.WithCancel(nil).
					parentCtx = context.Background()
				}
				ctx, cancel := context.WithCancel(parentCtx)
				defer cancel()

				sigCh := make(chan os.Signal, 1)
				// SIGPIPE is registered alongside the shutdown signals so
				// that a write to a dead stdout (the MCP client exited and
				// closed its read end of the stdio pipe) returns EPIPE as
				// an ordinary error instead of killing the process: the Go
				// runtime's epipecheck turns EPIPE on fd 1/2 into a SIGPIPE
				// that the default disposition handles by dying, before the
				// error ever reaches rpcloop.SendResponse's error branch -
				// so without this registration
				// mcpserver_response_write_failures_total
				// (kubestellar-mcp#1425) can never increment on the primary
				// stdio transport, and the loop dies mid-response with no
				// metric and no log. SIGPIPE is drained separately below:
				// it is a transport symptom, not a shutdown request, and
				// must not cancel the server the way SIGINT/SIGTERM do.
				signalNotify(sigCh, syscall.SIGINT, syscall.SIGTERM)
				defer signalStop(sigCh)

				pipeCh := make(chan os.Signal, 1)
				signalNotify(pipeCh, syscall.SIGPIPE)
				defer signalStop(pipeCh)
				go func() {
					// Draining keeps the channel from filling once its
					// single buffered slot is taken; registration alone (no
					// drain) also delivers EPIPE as an error, but a full
					// channel would drop subsequent SIGPIPE deliveries on
					// the floor and silently restore the default
					// death-on-EPIPE behavior mid-loop.
					for range pipeCh {
					}
				}()

				go func() {
					select {
					case sig := <-sigCh:
						klog.InfoS("received shutdown signal", "signal", sig)
						cancel()
					case <-ctx.Done():
					}
				}()

				err := runMCPServer(ctx)
				if err != nil {
					// A signal-initiated shutdown cancels ctx and the rpc
					// loop returns context.Canceled for it; that is the
					// clean shutdown SLO 3 documents ("exits cleanly (exit
					// code 0) on SIGTERM"), not an error (kubestellar-mcp#1918).
					if errors.Is(err, context.Canceled) {
						klog.InfoS("MCP server stopped after shutdown signal")
						return nil
					}
					klog.ErrorS(err, "MCP server stopped with an error")
				} else {
					klog.InfoS("MCP server stopped")
				}
				return err
			}
			return cmd.Help()
		},
	}

	cmd.PersistentFlags().BoolVar(&mcpServer, "mcp-server", false, "Run as MCP server for Claude Code integration")
	cmd.PersistentFlags().StringVar(&metricsAddr, "metrics-addr", "", "Address to serve Prometheus /metrics on (e.g. 127.0.0.1:9091); disabled unless explicitly set")

	// Wire klog's flags (--v, --logtostderr, etc.) into the cobra flag
	// set, mirroring pkg/cmd/root.go's kubestellar-ops wiring (#697)
	// (kubestellar-mcp#1672). Without this, klog runs at its default
	// verbosity 0 and every V(2) line this binary's code paths emit is
	// unreachable: the shared rpcloop skeleton's "mcp request parse
	// error" and "deprecated tool alias called" correlation lines (the
	// ones runbooks/mcp-server-operations/networking-and-protocol.md's
	// parse_error arm and docs/alerts/README.md's MCPServerDeprecatedToolCalls
	// entry tell responders to read), pkg/gitops's sync/drift
	// started/completed pair (deploy-only for sync - only this binary
	// constructs the GitOps Syncer), and instrument.go's success-side
	// "tool call succeeded" line. klog.InitFlags binds the flags to
	// klog's process-global state, so one fresh FlagSet per
	// NewRootCommand call re-registers the same bound variables - the
	// binary keeps a single effective --v, and the repeated-construction
	// pattern the tests use stays safe.
	klogFlags := flag.NewFlagSet("klog", flag.ContinueOnError)
	klog.InitFlags(klogFlags)
	cmd.PersistentFlags().AddGoFlagSet(klogFlags)

	cmd.AddCommand(newVersionCommand())

	return cmd
}

func newVersionCommand() *cobra.Command {
	return versioncmd.New("kubestellar-deploy")
}

func Execute() error {
	rootCmd := newRootCommand()
	if err := rootCmd.Execute(); err != nil {
		_, _ = fmt.Fprintln(stderr, err)
		return err
	}
	return nil
}
