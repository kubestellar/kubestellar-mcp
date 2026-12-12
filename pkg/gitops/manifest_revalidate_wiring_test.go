package gitops

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/kubestellar/kubestellar-mcp/pkg/security/netguard"
)

// TestReadFromGitRejectsReboundHostBetweenPasses pins the two-seam
// DNS-rebinding wiring inside ReadFromGit (issue #884's mitigation,
// re-check re-verified per #1587): pass-1 validation resolves the repo
// host to a public address through gitopsHostResolver, the pre-clone
// revalidateRepoHost re-check resolves the same hostname through
// netguard.DefaultResolver and sees a blocked answer, and the clone is
// refused. The direct revalidateRepoHost seam tests
// (manifest_revalidate_test.go, manifest_revalidate_branches_test.go)
// cover the helper's branches in isolation; this test is the one that
// fails if the revalidateRepoHost call is dropped from ReadFromGit or
// wired to the wrong resolver seam - the wiring regression class the
// seam tests cannot catch.
func TestReadFromGitRejectsReboundHostBetweenPasses(t *testing.T) {
	// Pass-1 answers a public address, so validateRepoURLWithSchemes
	// accepts the URL.
	restorePass1 := SetGitopsHostResolver(func(_ context.Context, _ string) ([]string, error) {
		return []string{"140.82.112.4"}, nil
	})
	t.Cleanup(restorePass1)

	// The re-check answers a cloud-metadata address: the rebind. A clone
	// would reach the instance metadata endpoint.
	restoreRecheck := swapNetguardDefaultResolver(t, func(_ context.Context, _ string) ([]string, error) {
		return []string{"169.254.169.254"}, nil
	})
	_ = restoreRecheck

	reader := NewManifestReader()
	_, err := reader.ReadFromGit(context.Background(), ManifestSource{
		Repo: "https://github.com/org/repo.git",
		Path: "manifests/",
	})
	if err == nil {
		t.Fatalf("expected the rebind to be caught by the pre-clone re-check, got nil")
	}
	if !errors.Is(err, netguard.ErrBlockedIP) {
		t.Fatalf("expected error wrapping netguard.ErrBlockedIP, got: %v", err)
	}
	if !strings.Contains(err.Error(), "failed re-validation before clone") {
		t.Fatalf("expected the second-pass marker %q proving the rejection came from the re-check (not pass-1), got: %v",
			"failed re-validation before clone", err)
	}
}

// TestReadFromGitAllowsHostWhenRecheckSeesPublicAnswer is the control:
// the same two-seam wiring with both passes answering public addresses
// reaches the clone step (which then fails on network/DNS grounds, never
// on a blocked-IP verdict), proving the rebind test above rejects on the
// re-check's answer and not on some earlier guard.
func TestReadFromGitAllowsHostWhenRecheckSeesPublicAnswer(t *testing.T) {
	restorePass1 := SetGitopsHostResolver(func(_ context.Context, _ string) ([]string, error) {
		return []string{"140.82.112.4"}, nil
	})
	t.Cleanup(restorePass1)

	restoreRecheck := swapNetguardDefaultResolver(t, func(_ context.Context, _ string) ([]string, error) {
		return []string{"140.82.113.4"}, nil
	})
	_ = restoreRecheck

	reader := NewManifestReader()
	_, err := reader.ReadFromGit(context.Background(), ManifestSource{
		Repo: "https://github.com/org/repo.git",
		Path: "manifests/",
	})
	if err == nil {
		// A successful clone would mean real network egress to a public
		// host; in this environment that must not happen either, but a
		// nil error is not the guard under test - fail loudly.
		t.Fatalf("expected the clone attempt to fail without network egress, got nil")
	}
	if errors.Is(err, netguard.ErrBlockedIP) {
		t.Fatalf("public answer on both passes must not produce a blocked-IP verdict, got: %v", err)
	}
	if strings.Contains(err.Error(), "failed re-validation before clone") {
		t.Fatalf("public answer on both passes must not trip the re-check, got: %v", err)
	}
}

// swapNetguardDefaultResolver replaces netguard.DefaultResolver (the seam
// ResolveAndBlock uses when handed nil, which is what revalidateRepoHost
// does) for the duration of the test, restoring the original on cleanup.
func swapNetguardDefaultResolver(t *testing.T, resolve func(ctx context.Context, host string) ([]string, error)) (restore func()) {
	t.Helper()
	orig := netguard.DefaultResolver
	netguard.DefaultResolver = resolve
	return func() { netguard.DefaultResolver = orig }
}
