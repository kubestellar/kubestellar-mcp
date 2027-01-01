package cmd

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/spf13/cobra"
	"k8s.io/cli-runtime/pkg/genericclioptions"
	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/internal/version"
	"github.com/kubestellar/kubestellar-mcp/internal/version/versioncmd"
	"github.com/kubestellar/kubestellar-mcp/pkg/cmd/ai"
	"github.com/kubestellar/kubestellar-mcp/pkg/cmd/clusters"
	"github.com/kubestellar/kubestellar-mcp/pkg/cmd/upgrade"
	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

type mcpServerRunner interface {
	Run(ctx context.Context) error
}

var (
	// Global flags
	kubeconfig    string
	allClusters   bool
	targetCluster string
	mcpServer     bool
	metricsAddr   string

	// Kubernetes config flags
	configFlags *genericclioptions.ConfigFlags

	newQueryCommand                 = ai.NewQueryCommand
	newMCPServer                    = func(kubeconfig string) mcpServerRunner { return server.NewServer(kubeconfig) }
	startMetricsServer              = metrics.StartServer
	shutdownMetricsServer           = metrics.Shutdown
	setBuildInfo                    = metrics.SetBuildInfo
	signalNotify                    = signal.Notify
	signalStop                      = signal.Stop
	stderr                io.Writer = os.Stderr
	exitFunc                        = os.Exit
)

// rootCmd represents the base command
var rootCmd = &cobra.Command{
	Use:   "kubestellar-ops",
	Short: "Multi-cluster Kubernetes diagnostics, RBAC analysis, and security checks",
	Long: `kubestellar-ops provides diagnostic tools for multi-cluster Kubernetes environments.

It provides:
  - Multi-cluster diagnostics (find pod issues, deployment issues)
  - Security analysis (privileged containers, resource limits)
  - RBAC analysis (permissions, role bindings)
  - Cluster health checks

By default, operations run across ALL clusters. Specify --context to target a single cluster.

Examples:
  # Run as MCP server for Claude Code
  kubestellar-ops --mcp-server

  # List all available clusters
  kubestellar-ops clusters list

  # Check cluster health
  kubestellar-ops clusters health --all-clusters`,
	Version: version.Version,
	// Handle natural language queries directly
	Args: func(cmd *cobra.Command, args []string) error {
		// Allow any args - we'll handle natural language queries in Run
		return nil
	},
	Run: func(cmd *cobra.Command, args []string) {
		// Check if running as MCP server
		if mcpServer {
			kubeconfig := ""
			if configFlags.KubeConfig != nil {
				kubeconfig = *configFlags.KubeConfig
			}

			srv := newMCPServer(kubeconfig)

			klog.InfoS("starting MCP server", "server", "kubestellar-ops", "metricsEnabled", metricsAddr != "")

			// Handle shutdown gracefully
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()

			// Only start the /metrics endpoint when an operator explicitly
			// configures an address; otherwise no HTTP listener is opened
			// and no metrics data is exposed outside the process.
			if metricsAddr != "" {
				// Record the build identity before the listener starts, so
				// the mcpserver_build_info series is present on a target's
				// first scrape (internal/version's ldflags values are the
				// same ones --version and the MCP handshake report; without
				// this a scraped target carried no version anchor at all).
				// A failure is fatal to metrics startup rather than
				// recording a wrong identity (SetBuildInfo's contract).
				if err := setBuildInfo(version.Version, version.GitCommit, version.BuildDate); err != nil {
					_, _ = fmt.Fprintf(stderr, "metrics build info error: %v\n", err)
					exitFunc(1)
					return
				}
				metricsSrv, err := startMetricsServer(metricsAddr)
				if err != nil {
					_, _ = fmt.Fprintf(stderr, "metrics server error: %v\n", err)
					exitFunc(1)
					return
				}
				klog.InfoS("metrics server listening", "addr", metricsAddr)
				defer func() {
					shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 5*time.Second)
					defer shutdownCancel()
					_ = shutdownMetricsServer(shutdownCtx, metricsSrv)
				}()
			}

			sigCh := make(chan os.Signal, 1)
			// SIGPIPE is registered alongside the shutdown signals so that
			// a write to a dead stdout (the MCP client exited and closed
			// its read end of the stdio pipe) returns EPIPE as an ordinary
			// error instead of killing the process: the Go runtime's
			// epipecheck turns EPIPE on fd 1/2 into a SIGPIPE that the
			// default disposition handles by dying, before the error ever
			// reaches rpcloop.SendResponse's error branch - so without
			// this registration mcpserver_response_write_failures_total
			// (kubestellar-mcp#1425) can never increment on the primary
			// stdio transport, and the loop dies mid-response with no
			// metric and no log. SIGPIPE is drained separately below: it
			// is a transport symptom, not a shutdown request, and must
			// not cancel the server the way SIGINT/SIGTERM do.
			signalNotify(sigCh, syscall.SIGINT, syscall.SIGTERM)
			defer signalStop(sigCh)

			pipeCh := make(chan os.Signal, 1)
			signalNotify(pipeCh, syscall.SIGPIPE)
			defer signalStop(pipeCh)
			go func() {
				// Draining keeps the channel from filling once its single
				// buffered slot is taken; registration alone (no drain)
				// also delivers EPIPE as an error, but a full channel
				// would drop subsequent SIGPIPE deliveries on the floor
				// and silently restore the default death-on-EPIPE
				// behavior mid-loop.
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

			if err := srv.Run(ctx); err != nil {
				// A signal-initiated shutdown cancels ctx and the rpc
				// loop returns context.Canceled for it; that is the
				// clean shutdown SLO 3 documents ("exits cleanly (exit
				// code 0) on SIGTERM"), not an error (kubestellar-mcp#1918).
				if errors.Is(err, context.Canceled) {
					klog.InfoS("MCP server stopped after shutdown signal")
				} else {
					klog.ErrorS(err, "MCP server stopped with an error")
					_, _ = fmt.Fprintf(stderr, "MCP server error: %v\n", err)
					exitFunc(1)
				}
			} else {
				klog.InfoS("MCP server stopped")
			}
			return
		}

		if len(args) > 0 && isNaturalLanguageQuery(cmd, args) {
			// Treat as natural language query - run the query subcommand
			queryCmd := newQueryCommand(configFlags)
			queryCmd.SetArgs(args)
			if err := queryCmd.Execute(); err != nil {
				_, _ = fmt.Fprintf(stderr, "Error: %v\n", err)
				exitFunc(1)
			}
			return
		}
		// Otherwise show help
		if err := cmd.Help(); err != nil {
			_, _ = fmt.Fprintf(stderr, "Error: %v\n", err)
			exitFunc(1)
		}
	},
}

// Execute runs the root command
func Execute() error {
	return rootCmd.Execute()
}

func init() {
	cobra.OnInitialize(initConfig)

	// Wire klog's flags (--v, --logtostderr, etc.) into the cobra flag set so
	// operators can control log verbosity consistently across all packages.
	klogFlags := flag.NewFlagSet("klog", flag.ContinueOnError)
	klog.InitFlags(klogFlags)
	rootCmd.PersistentFlags().AddGoFlagSet(klogFlags)

	// Add persistent flags from cli-runtime (includes kubeconfig, context, namespace, etc.)
	configFlags = genericclioptions.NewConfigFlags(true)
	configFlags.AddFlags(rootCmd.PersistentFlags())

	// Add our custom flags (don't redefine kubeconfig - it's in configFlags)
	rootCmd.PersistentFlags().BoolVar(&allClusters, "all-clusters", false, "Operate on all discovered clusters")
	rootCmd.PersistentFlags().StringVar(&targetCluster, "target-cluster", "", "Target specific cluster by name")
	rootCmd.PersistentFlags().BoolVar(&mcpServer, "mcp-server", false, "Run as MCP server (for Claude Code integration)")
	rootCmd.PersistentFlags().StringVar(&metricsAddr, "metrics-addr", "", "Address to serve Prometheus /metrics on (e.g. 127.0.0.1:9090); disabled unless explicitly set")

	// Add subcommands
	rootCmd.AddCommand(clusters.NewClustersCommand(configFlags))
	rootCmd.AddCommand(ai.NewQueryCommand(configFlags))
	rootCmd.AddCommand(upgrade.NewWatchCommand(configFlags))
	rootCmd.AddCommand(newVersionCommand())
}

// isNaturalLanguageQuery decides whether argv looks like a natural language
// query to route to `ai query`, rather than a registered subcommand.
//
// It derives the subcommand set from the live cobra tree (via cmd.Find, which
// also honors aliases and cobra-injected commands like `help` and
// `completion`) rather than from a hand-maintained literal, so newly-added
// subcommands are picked up automatically and can't be silently misrouted
// through the NLQ/ai path.
func isNaturalLanguageQuery(cmd *cobra.Command, args []string) bool {
	if len(args) == 0 {
		return false
	}

	// If it starts with a flag, it's not a natural language query
	if strings.HasPrefix(args[0], "-") {
		return false
	}

	// Ask cobra whether the first arg resolves to a real child command or
	// alias. Find returns the receiver itself (and no error) when nothing
	// matches; anything else means we found a subcommand.
	if cmd != nil {
		if sub, _, err := cmd.Find(args); err == nil && sub != nil && sub != cmd {
			return false
		}
	}

	// Otherwise, treat it as a natural language query
	return true
}

func initConfig() {
	// Set kubeconfig from flag or environment
	if kubeconfig == "" {
		kubeconfig = os.Getenv("KUBECONFIG")
	}
}

func newVersionCommand() *cobra.Command {
	return versioncmd.New("kubestellar-ops")
}
