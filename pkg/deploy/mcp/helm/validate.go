package helm

import (
	"context"
	"fmt"
	"net"
	"net/url"
	"strings"
	"time"

	nsval "github.com/kubestellar/kubestellar-mcp/pkg/security/namespace"
	"github.com/kubestellar/kubestellar-mcp/pkg/security/netguard"
	"github.com/kubestellar/kubestellar-mcp/pkg/security/sanitize"
)

// helmHostResolver can be replaced in tests to avoid real DNS lookups.
var helmHostResolver = net.LookupHost

// isHelmBlockedIP returns true if the resolved IP must not be contacted by the
// Helm proxy. Blocks loopback, private, link-local, unspecified, CGNAT, and
// cloud-metadata ranges. Delegates to the shared predicate in
// pkg/security/netguard so this stays in sync with the GitOps-side check.
func isHelmBlockedIP(ip net.IP) bool {
	return netguard.IsBlockedIP(ip)
}

// validateHelmChartRef ensures the chart positional argument is safe.
// It blocks local filesystem paths (including nested path traversal), flag
// injection via leading "-", and for oci:// references applies the same
// IP-blocking rules as validateHelmRepoURL to prevent SSRF via OCI
// registries that resolve to private/internal addresses (see #246).
func validateHelmChartRef(chart string) error {
	// Block flag injection: chart is passed as a helm argv element and a
	// leading "-" would be parsed as a CLI flag (same class as #269).
	if strings.HasPrefix(chart, "-") {
		return fmt.Errorf("helm chart ref %q must not begin with '-' (possible flag injection)", chart)
	}

	// Block local filesystem paths and any ".." segment (not only a "../" prefix),
	// so values like foo/../../../etc/passwd cannot bypass the check.
	if strings.HasPrefix(chart, "/") || strings.HasPrefix(chart, "./") || strings.Contains(chart, "..") {
		return fmt.Errorf("helm chart ref %q is a local path \u2014 only remote chart names or oci:// references are allowed", chart)
	}

	// For OCI references, validate the registry URL the same way as --repo.
	if strings.HasPrefix(chart, "oci://") {
		u, err := url.Parse(chart)
		if err != nil {
			return fmt.Errorf("invalid oci chart ref: %w", err)
		}
		if u.Host == "" {
			return fmt.Errorf("oci chart ref must include a registry host; got %q", chart)
		}
		hostname := u.Hostname()
		if ip := net.ParseIP(hostname); ip != nil {
			if isHelmBlockedIP(ip) {
				return fmt.Errorf("oci chart ref %q uses a blocked IP address: %w", chart, netguard.ErrBlockedIP)
			}
			return nil
		}
		addrs, err := helmHostResolver(hostname)
		if err != nil {
			return fmt.Errorf("oci chart ref host %q could not be resolved: %w", hostname, err)
		}
		for _, addr := range addrs {
			ip := net.ParseIP(addr)
			if ip == nil {
				continue
			}
			if isHelmBlockedIP(ip) {
				return fmt.Errorf("oci chart ref %q resolves to blocked IP %s (private/internal address): %w", chart, ip, netguard.ErrBlockedIP)
			}
		}
	}

	return nil
}

// validateHelmRepoURL ensures the Helm --repo URL is safe to contact.
// Only https:// is allowed. The hostname is resolved (via helmHostResolver) and
// any private, loopback, link-local, CGNAT, or cloud-metadata IP is rejected to
// prevent SSRF / cloud IMDS credential theft (see #216).
func validateHelmRepoURL(repo string) error {
	u, err := url.Parse(repo)
	if err != nil {
		return fmt.Errorf("invalid repo URL: %w", err)
	}
	if u.Scheme != "https" {
		return fmt.Errorf("helm repo URL scheme %q is not allowed; use https://", u.Scheme)
	}
	if u.Host == "" {
		return fmt.Errorf("helm repo URL must include a host; got %q", repo)
	}

	hostname := u.Hostname()

	// If the host is already an IP literal, check it directly (no DNS lookup needed).
	if ip := net.ParseIP(hostname); ip != nil {
		if isHelmBlockedIP(ip) {
			return fmt.Errorf("helm repo URL %q uses a blocked IP address: %w", repo, netguard.ErrBlockedIP)
		}
		return nil
	}

	// Resolve the hostname and block any private/internal IPs (SSRF protection).
	addrs, err := helmHostResolver(hostname)
	if err != nil {
		return fmt.Errorf("helm repo URL host %q could not be resolved: %w", hostname, err)
	}
	for _, addr := range addrs {
		ip := net.ParseIP(addr)
		if ip == nil {
			continue
		}
		if isHelmBlockedIP(ip) {
			return fmt.Errorf("helm repo URL %q resolves to blocked IP %s (private/internal address): %w", repo, ip, netguard.ErrBlockedIP)
		}
	}
	return nil
}

// revalidateHelmHosts performs a second DNS resolution check on the chart and
// repo hostnames immediately before exec. This narrows the TOCTOU window
// between the initial validation (validateHelmChartRef/validateHelmRepoURL)
// and helm's own DNS resolution. If a DNS rebinding attack switched the
// record to a blocked IP after validation, this check catches it (#275).
//
// ctx bounds the re-check itself: if it carries no deadline,
// netguard.ResolveAndBlock applies netguard.DefaultDNSTimeout so a hung DNS
// server cannot stall the exec indefinitely.
func revalidateHelmHosts(ctx context.Context, chart, repo string) error {
	// Re-check OCI chart hostname if applicable.
	if strings.HasPrefix(chart, "oci://") {
		ref := strings.TrimPrefix(chart, "oci://")
		host := strings.SplitN(ref, "/", 2)[0]
		// Strip port if present.
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		if host != "" {
			if err := resolveAndBlock(ctx, host); err != nil {
				return fmt.Errorf("chart host %q: %w", host, err)
			}
		}
	}
	// Re-check --repo hostname if specified.
	if repo != "" {
		u, err := url.Parse(repo)
		if err == nil && u.Hostname() != "" {
			if err := resolveAndBlock(ctx, u.Hostname()); err != nil {
				return fmt.Errorf("repo host %q: %w", u.Hostname(), err)
			}
		}
	}
	return nil
}

// resolveAndBlock resolves a hostname and returns an error if any resulting IP
// is in a blocked range. Delegates to the shared, bounded implementation in
// pkg/security/netguard, adapting helmHostResolver (replaceable in tests via
// SetHostResolver) into the context-aware netguard.Resolver shape.
func resolveAndBlock(ctx context.Context, host string) error {
	return netguard.ResolveAndBlock(ctx, host, func(_ context.Context, h string) ([]string, error) {
		return helmHostResolver(h)
	})
}

// helmSetSpecialChars are characters that Helm's --set parser treats as
// structural delimiters: comma (list separator), braces (set syntax),
// brackets (index syntax), and backtick (raw string quoting). Any of these
// appearing in a user-supplied key or value would let an attacker inject extra
// key=value pairs or override values beyond what was intended.
// See: https://github.com/kubestellar/kubestellar-mcp/issues/288
const helmSetSpecialChars = ",{}[]`"

// validateHelmIdentifier rejects values that would be misinterpreted as CLI flags
// (leading "-") or that do not conform to Kubernetes DNS label / subdomain format.
func validateHelmIdentifier(kind, value string) error {
	if value == "" {
		return nil // empty values are handled by existing required-field checks
	}
	if strings.HasPrefix(value, "-") {
		return fmt.Errorf("%s %q must not begin with '-' (possible flag injection)", kind, value)
	}
	if err := sanitize.ValidateK8sName(value); err != nil {
		return fmt.Errorf("%s %q is not a valid Kubernetes identifier: %w", kind, value, err)
	}
	return nil
}

// validateHelmSetKey rejects --set keys that contain Helm structural characters.
// Keys may contain dots (path separators) and brackets (array indices), both of
// which are normal Helm key syntax, but commas, braces, and backticks are not
// valid in keys and indicate injection attempts.
func validateHelmSetKey(key string) error {
	if strings.HasPrefix(key, "-") {
		return fmt.Errorf("--set key %q must not begin with '-' (possible flag injection)", key)
	}
	for _, ch := range ",{}` " {
		if strings.ContainsRune(key, ch) {
			return fmt.Errorf("--set key %q contains forbidden character %q (possible Helm value injection)", key, string(ch))
		}
	}
	return nil
}

// validateHelmSetValue rejects --set values that contain Helm structural
// characters. A comma in a value causes Helm to split it into multiple
// key=value pairs, allowing injection of extra chart values (#288).
func validateHelmSetValue(value string) error {
	for _, ch := range helmSetSpecialChars {
		if strings.ContainsRune(value, ch) {
			return fmt.Errorf("--set value %q contains forbidden character %q (possible Helm value injection; use values_yaml for complex values)", value, string(ch))
		}
	}
	return nil
}

// helmVersionMaxLen bounds the --version argument. Chart versions and
// version-range expressions accepted by Helm are far shorter than this; the
// bound exists only to stop unbounded argv elements.
const helmVersionMaxLen = 128

// helmTimeoutMaxLen bounds the --timeout argument. A Go duration string is
// at most a handful of characters ("300s", "10m30s"); anything longer is not
// a duration the caller meant to pass.
const helmTimeoutMaxLen = 32

// helmVersionAllowedChars is the character whitelist for the --version
// value: digits, ASCII letters, and the characters Masterminds/semver range
// expressions are written with. Note "/" and ":" are deliberately absent -
// they are how chart references and flag values are shaped, not versions.
const helmVersionAllowedChars = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.,<>=~^*| -"

// validateHelmVersion validates the helm_install "version" parameter, which
// is placed as the value of the --version flag (see install.go). An empty
// value is allowed (the flag is omitted). Anything Helm would parse as a
// flag, or a value outside the version / version-range syntax Helm accepts
// (a semantic-version literal, or a comma-separated list of semver range
// expressions as documented by Masterminds/semver, which Helm uses for
// --version), is rejected. This blocks --kubeconfig / --kube-context
// injection through the unvalidated version field (kubestellar-mcp#1399,
// instance 6).
func validateHelmVersion(version string) error {
	if version == "" {
		return nil // flag omitted when empty
	}
	if strings.HasPrefix(version, "-") {
		return fmt.Errorf("version %q must not begin with '-' (possible flag injection)", version)
	}
	if len(version) > helmVersionMaxLen {
		return fmt.Errorf("version %q exceeds %d characters", version, helmVersionMaxLen)
	}
	// Helm --version accepts a literal version or a semver range expression
	// (comma-separated constraints, per Masterminds/semver which Helm uses).
	// Both are built from ASCII alphanumerics, ".", "-", the comparison
	// operators, and separators; anything else ("/", ":", "=" used to build
	// flag-like values, control characters, non-ASCII) is not a version and
	// is rejected rather than passed through to helm to interpret.
	for _, r := range version {
		if strings.ContainsRune(helmVersionAllowedChars, r) {
			continue
		}
		return fmt.Errorf("version %q contains forbidden character %q (allowed: semver literal or comma-separated semver range)", version, string(r))
	}
	return nil
}

// validateHelmTimeout validates the helm_install "timeout" parameter, which
// is placed as the value of the --timeout flag (see install.go). An empty
// value is allowed (the flag is omitted). A leading '-' (flag injection,
// e.g. --post-renderer) or anything that is not a Go duration string is
// rejected (kubestellar-mcp#1399, instance 6).
func validateHelmTimeout(timeout string) error {
	if timeout == "" {
		return nil // flag omitted when empty
	}
	if strings.HasPrefix(timeout, "-") {
		return fmt.Errorf("timeout %q must not begin with '-' (possible flag injection)", timeout)
	}
	if len(timeout) > helmTimeoutMaxLen {
		return fmt.Errorf("timeout %q exceeds %d characters", timeout, helmTimeoutMaxLen)
	}
	if _, err := time.ParseDuration(timeout); err != nil {
		return fmt.Errorf("timeout %q is not a valid duration (e.g. \"5m\", \"90s\")", timeout)
	}
	return nil
}

// validateHelmClusters validates user-supplied cluster names (#289).
// Cluster names are passed as --kube-context values; they must meet the same
// Kubernetes identifier rules as release names and namespaces.
func validateHelmClusters(clusters []string) error {
	for _, c := range clusters {
		if err := validateHelmIdentifier("cluster", c); err != nil {
			return err
		}
	}
	return nil
}

// ValidateClusters is the exported form of validateHelmClusters, re-used by
// the kustomize sub-package's Deps.ValidateClusters (see
// pkg/deploy/mcp/kustomize_adapter.go) so both domains share the same
// flag-injection guard on cluster names (#289).
func ValidateClusters(clusters []string) error {
	return validateHelmClusters(clusters)
}

// ResolveAndBlock is the exported form of resolveAndBlock, retained for
// external test compatibility (resolve_and_block_test.go, exports_test.go
// in this package), which exercise this SSRF gate directly.
func ResolveAndBlock(host string) error {
	return resolveAndBlock(context.Background(), host)
}

// SetHostResolver replaces the DNS resolver used by validateHelmRepoURL,
// validateHelmChartRef, and resolveAndBlock, returning a function that
// restores the previous resolver. Retained for external test compatibility
// (resolve_and_block_test.go, exports_test.go in this package).
func SetHostResolver(resolve func(host string) (addrs []string, err error)) (restore func()) {
	orig := helmHostResolver
	helmHostResolver = resolve
	return func() { helmHostResolver = orig }
}

// validateHelmInstallParams runs all of the SSRF and flag-injection guards
// against a helm_install request before any cluster is touched.
func validateHelmInstallParams(params helmInstallParams) error {
	// Validate namespace to prevent access to system namespaces (#377).
	if err := nsval.ValidateNamespace(params.Namespace); err != nil {
		return fmt.Errorf("invalid namespace: %w", err)
	}

	// Validate chart ref to prevent local filesystem access and OCI SSRF (see #246).
	if err := validateHelmChartRef(params.Chart); err != nil {
		return fmt.Errorf("invalid chart ref: %w", err)
	}

	// Validate repo URL to prevent SSRF and local file reads via file:// or ssh://
	if params.Repo != "" {
		if err := validateHelmRepoURL(params.Repo); err != nil {
			return fmt.Errorf("invalid repo URL: %w", err)
		}
	}

	// Validate identifiers against Kubernetes naming rules to prevent flag injection (#269).
	if err := validateHelmIdentifier("release_name", params.ReleaseName); err != nil {
		return err
	}
	if err := validateHelmIdentifier("namespace", params.Namespace); err != nil {
		return err
	}

	// Validate user-supplied cluster names (#289).
	if err := validateHelmClusters(params.Clusters); err != nil {
		return err
	}

	// Validate --version and --timeout values to prevent flag injection and
	// argument confusion via unvalidated argv elements (#1399, instance 6).
	if err := validateHelmVersion(params.Version); err != nil {
		return err
	}
	if err := validateHelmTimeout(params.Timeout); err != nil {
		return err
	}

	// Validate --set keys and values to prevent Helm value injection (#288).
	for k, v := range params.Values {
		if err := validateHelmSetKey(k); err != nil {
			return err
		}
		if err := validateHelmSetValue(v); err != nil {
			return err
		}
	}

	return nil
}
