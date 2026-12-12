package gitops

import (
	"context"
	"fmt"
	"net"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/kubestellar/kubestellar-mcp/pkg/security/netguard"
)

// allowedRepoSchemes restricts git clone to safe URL schemes.
// http://, file://, and ssh:// are blocked to prevent MITM, SSRF, and local file reads.
var allowedRepoSchemes = map[string]bool{
	"https": true,
}

var validGitBranchPattern = regexp.MustCompile(`^[a-zA-Z0-9._/-]+$`)

// gitopsDNSTimeout bounds hostname resolution for repo URL validation.
const gitopsDNSTimeout = 3 * time.Second

// gitopsHostResolver resolves a hostname to IP strings, mirroring
// net.DefaultResolver.LookupHost's signature. It is a package-level
// variable so tests can substitute a deterministic stand-in (the same
// seam pkg/security/netguard.DefaultResolver and the Helm-side
// helmHostResolver/SetHostResolver already provide) instead of
// depending on the host's real DNS. The default is the standard
// library resolver used by the production path.
var gitopsHostResolver = net.DefaultResolver.LookupHost

// SetGitopsHostResolver replaces the DNS resolver used by
// validateRepoURLWithSchemes' hostname branch, returning a function
// that restores the previous resolver. It is the exported test seam the
// gitopsHostResolver comment above promises, mirroring the Helm-side
// SetHostResolver (pkg/deploy/mcp/helm/validate.go): integration tests
// substitute a two-answer resolver pair - a public answer for pass-1
// validation, a blocked answer swapped into netguard.DefaultResolver
// for the pre-clone re-check - to drive the DNS-rebinding shape
// through ReadFromGit without network egress (see issue #884, #1587).
func SetGitopsHostResolver(resolve func(ctx context.Context, host string) ([]string, error)) (restore func()) {
	orig := gitopsHostResolver
	gitopsHostResolver = resolve
	return func() { gitopsHostResolver = orig }
}

// isGitopsBlockedIP returns true if ip falls into a range that must not be
// contacted by git clone (loopback, private, link-local, unspecified, CGNAT,
// cloud metadata). Delegates to the shared predicate in pkg/security/netguard
// so this stays in sync with the Helm-side check.
func isGitopsBlockedIP(ip net.IP) bool {
	return netguard.IsBlockedIP(ip)
}

// validateRepoURLWithSchemes validates a repo URL against a custom scheme
// allowlist to prevent SSRF, local file reads, and arbitrary SSH
// connections. Production callers pass allowedRepoSchemes (https-only);
// tests may pass a wider or narrower set.
func validateRepoURLWithSchemes(repo string, schemes map[string]bool) error {
	if repo == "" {
		return fmt.Errorf("repo URL is required")
	}
	u, err := url.Parse(repo)
	if err != nil {
		return fmt.Errorf("invalid repo URL: %w", err)
	}
	if u.Scheme == "" {
		return fmt.Errorf("repo URL must include a scheme (e.g., https://); got %q", repo)
	}
	if !schemes[u.Scheme] {
		return fmt.Errorf("repo URL scheme %q is not allowed; only https:// is permitted", u.Scheme)
	}
	// file:// URLs don't have a host — skip host check for file scheme
	if u.Scheme != "file" && u.Host == "" {
		return fmt.Errorf("repo URL must include a host; got %q", repo)
	}

	// SSRF protection: resolve the hostname and reject private/internal IPs.
	// Prevents git clone from reaching cloud metadata, RFC 1918, CGNAT, and
	// other internal services via DNS rebinding (#276).
	host := u.Hostname()
	if host != "" {
		if ip := net.ParseIP(host); ip != nil {
			if isGitopsBlockedIP(ip) {
				return fmt.Errorf("repo URL %q resolves to blocked IP %s (private/internal address): %w", repo, ip, netguard.ErrBlockedIP)
			}
		} else {
			ctx, cancel := context.WithTimeout(context.Background(), gitopsDNSTimeout)
			defer cancel()
			ips, err := gitopsHostResolver(ctx, host)
			if err != nil {
				return fmt.Errorf("repo URL %q: DNS lookup failed — cannot verify safety: %w", repo, err)
			}
			for _, ipStr := range ips {
				if ip := net.ParseIP(ipStr); ip != nil && isGitopsBlockedIP(ip) {
					return fmt.Errorf("repo URL %q resolves to blocked IP %s (private/internal address): %w", repo, ip, netguard.ErrBlockedIP)
				}
			}
		}
	}
	return nil
}

func validateBranchName(branch string) error {
	if branch == "" {
		return nil
	}
	if strings.HasPrefix(branch, "-") || !validGitBranchPattern.MatchString(branch) {
		return fmt.Errorf("invalid git branch name %q: only letters, numbers, dots, underscores, slashes, and hyphens are allowed", branch)
	}
	return nil
}

// revalidateRepoHost re-resolves the repo URL's hostname and re-applies the
// blocked-IP check immediately before git clone is exec'd, narrowing the
// TOCTOU window against DNS rebinding attacks that flip a benign A record to
// a blocked address (cloud metadata, RFC 1918, CGNAT, loopback) between
// validateRepoURLWithSchemes and git's own network resolution. Delegates to
// netguard.ResolveAndBlock, the same bounded re-check used by the Helm-side
// mitigation (pkg/deploy/mcp/helm: revalidateHelmHosts). See issue #884.
func revalidateRepoHost(repo string) error {
	if repo == "" {
		return nil
	}
	u, err := url.Parse(repo)
	if err != nil {
		return fmt.Errorf("unparseable repo URL")
	}
	// file:// URLs have no host and are only used by tests via
	// NewManifestReaderWithSchemes; they cannot rebind DNS, so skip.
	if u.Scheme == "file" || u.Hostname() == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), gitopsDNSTimeout)
	defer cancel()
	return netguard.ResolveAndBlock(ctx, u.Hostname(), nil)
}
