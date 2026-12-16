package cmd

import (
	"testing"

	"github.com/spf13/cobra"
	"github.com/stretchr/testify/require"
	"k8s.io/klog/v2"
)

// This file pins kubestellar-deploy's klog flag wiring
// (kubestellar-mcp#1672): kubestellar-ops wires klog.InitFlags into its
// cobra flag set (#697, closing #684, whose step 3 asked for the wiring
// "in cmd/*/main.go so --v flag propagates"), but kubestellar-deploy never
// got the second half - so every V(2) line its code paths emit (the shared
// rpcloop skeleton's "mcp request parse error" and "deprecated tool alias
// called" correlation lines the runbooks and docs/alerts/README.md send
// responders to read, pkg/gitops's sync/drift started/completed pair, and
// instrument.go's success-side "tool call succeeded" line) ran behind
// klog's default verbosity 0 with no operator-facing way to raise it:
// `kubestellar-deploy --mcp-server --v=2` exited with "unknown flag: --v".

// TestDeployRootCommand_HasKlogFlags pins the registration: the three
// flags the runbook sentences lean on must resolve on the root command's
// persistent set - --v (the verbosity gate every V(2) line sits behind),
// --logtostderr (stderr routing; true by default in klog v2, but the flag
// an operator adjusting routing needs), and --log_file (the file sink an
// operator collecting logs for correlation wants).
func TestDeployRootCommand_HasKlogFlags(t *testing.T) {
	cmd := NewRootCommand()
	for _, name := range []string{"v", "logtostderr", "log_file"} {
		flag := cmd.PersistentFlags().Lookup(name)
		require.NotNilf(t, flag, "expected klog flag %q to be registered on kubestellar-deploy", name)
	}
}

// TestDeployRootCommand_VFlagRaisesKlogVerbosity pins the effect, not just
// the registration: setting --v through the cobra flag set must raise the
// process-global klog verbosity so the V(2) lines actually print. Without
// the InitFlags wiring a cobra --v flag would not exist at all; with a
// wiring that failed to bind, verbosity would stay 0 while the flag
// silently no-ops. Verbosity is reset in cleanup so the raised level
// cannot leak into sibling tests in the package.
func TestDeployRootCommand_VFlagRaisesKlogVerbosity(t *testing.T) {
	cmd := NewRootCommand()

	require.False(t, klog.V(2).Enabled(), "klog verbosity must start at its default (V(2) disabled) for this test to mean anything")
	require.NoError(t, cmd.PersistentFlags().Set("v", "2"))
	t.Cleanup(func() {
		_ = cmd.PersistentFlags().Set("v", "0")
	})
	require.True(t, klog.V(2).Enabled(), "setting --v=2 through the cobra flag set must raise klog's verbosity to 2")
}

// TestDeployRootCommand_KlogFlagsAreInheritedBySubcommands pins the
// "propagates" half of #684's step 3: klog flags are registered on the
// persistent set, so the root command's local-flag view resolves them
// and the version subcommand inherits them through its inherited-flag
// view. cobra only merges persistent flags into a command's full
// Flags() set during execution, so the pre-execution lookups that can
// see the registration are LocalFlags() (root) and InheritedFlags()
// (subcommands) - the views cobra's own flag documentation says to use
// outside a running command - and the completion subcommand is added
// lazily by cobra during Execute, so only version is present before
// execution to check. A future edit moving the registration onto a
// local-only set would pass the HasKlogFlags check above and silently
// stop propagating.
func TestDeployRootCommand_KlogFlagsAreInheritedBySubcommands(t *testing.T) {
	cmd := NewRootCommand()
	require.NotNil(t, cmd.LocalFlags().Lookup("v"), "klog --v must resolve through the root command's local-flag view (fed by the persistent set), so subcommands propagate it")
	var sub *cobra.Command
	for _, c := range cmd.Commands() {
		if c.Name() == "version" {
			sub = c
			break
		}
	}
	require.NotNil(t, sub, `expected "version" subcommand to exist for the inheritance check`)
	require.NotNil(t, sub.InheritedFlags().Lookup("v"), `subcommand "version" must inherit klog --v from the root's persistent flag set`)
}
