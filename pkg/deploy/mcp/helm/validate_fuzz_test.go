package helm

import (
	"regexp"
	"strings"
	"testing"
	"time"
)

// FuzzValidateHelmIdentifier enforces the validateHelmIdentifier contract
// as a property: for any (kind, value) input the accept/reject decision must
// match the documented rules. validateHelmIdentifier gates Helm release
// names, namespaces, and kube-context names — every one of which is
// AI-provided MCP tool input eventually spliced into a helm argv element,
// so flag-injection or invalid-DNS-label bypasses are security-relevant
// (see kubestellar-mcp#269).
//
// Companion to FuzzValidateRepoURL / FuzzValidateBranchName in pkg/gitops
// and FuzzValidateNamespace in pkg/security/namespace. This target must be
// added to the .github/workflows/fuzz.yml matrix so it is exercised by the
// weekly Fuzz workflow.
func FuzzValidateHelmIdentifier(f *testing.F) {
	seeds := []string{
		"",
		"a",
		"1",
		"my-release",
		"release.name.with.dots",
		"kube-system",
		"-flag",
		"--flag=value",
		"UPPER",
		"trailing-",
		"-leading",
		"with_underscore",
		"sp ace",
		"a/b",
		strings.Repeat("a", 253),
		"日本語",
		"\x00",
	}
	for _, s := range seeds {
		f.Add("release", s)
		f.Add("namespace", s)
	}

	// Independent model of the documented contract. Divergence between this
	// and the implementation is what the fuzzer is looking for.
	labelRe := regexp.MustCompile(`^[a-z0-9][a-z0-9\-\.]*[a-z0-9]$|^[a-z0-9]$`)

	f.Fuzz(func(t *testing.T, kind, value string) {
		err := validateHelmIdentifier(kind, value)

		// Empty is explicitly accepted (upstream required-field check owns it).
		if value == "" {
			if err != nil {
				t.Fatalf("validateHelmIdentifier(%q, %q) rejected empty value: %v", kind, value, err)
			}
			return
		}

		flagInjection := strings.HasPrefix(value, "-")
		badPattern := !labelRe.MatchString(value) || len(value) > 63
		shouldReject := flagInjection || badPattern

		if shouldReject && err == nil {
			t.Fatalf("validateHelmIdentifier(%q, %q) accepted a value that should be rejected (flagInjection=%v badPattern=%v)",
				kind, value, flagInjection, badPattern)
		}
		if !shouldReject && err != nil {
			t.Fatalf("validateHelmIdentifier(%q, %q) rejected a value the contract allows: %v", kind, value, err)
		}

		// Invariant: any accepted value is a legal helm argv element
		// (no leading '-', matches the DNS-ish label pattern).
		if err == nil {
			if strings.HasPrefix(value, "-") {
				t.Fatalf("validateHelmIdentifier(%q, %q) accepted a leading '-' value (flag injection)", kind, value)
			}
			if !labelRe.MatchString(value) || len(value) > 63 {
				t.Fatalf("validateHelmIdentifier(%q, %q) accepted a value that does not match the identifier pattern", kind, value)
			}
		}
	})
}

// FuzzValidateHelmSetKey enforces the validateHelmSetKey contract as a
// property. --set keys are attacker-controlled input (AI-provided MCP tool
// arguments) that get concatenated into a comma-separated --set argument;
// commas, braces, backticks, spaces, or a leading '-' let an attacker
// inject extra key=value pairs or CLI flags (kubestellar-mcp#288).
func FuzzValidateHelmSetKey(f *testing.F) {
	seeds := []string{
		"",
		"image.tag",
		"replicas",
		"foo[0].bar",
		"foo,bar",
		"foo{bar}",
		"foo`bar`",
		"foo bar",
		"-flag",
		"a.b.c",
		"日本語",
	}
	for _, s := range seeds {
		f.Add(s)
	}

	forbidden := ",{}` "

	f.Fuzz(func(t *testing.T, key string) {
		err := validateHelmSetKey(key)

		flagInjection := strings.HasPrefix(key, "-")
		hasForbidden := strings.ContainsAny(key, forbidden)
		shouldReject := flagInjection || hasForbidden

		if shouldReject && err == nil {
			t.Fatalf("validateHelmSetKey(%q) accepted a value that should be rejected (flagInjection=%v hasForbidden=%v)",
				key, flagInjection, hasForbidden)
		}
		if !shouldReject && err != nil {
			t.Fatalf("validateHelmSetKey(%q) rejected a value the contract allows: %v", key, err)
		}

		if err == nil {
			if strings.HasPrefix(key, "-") {
				t.Fatalf("validateHelmSetKey(%q) accepted a leading '-' key (flag injection)", key)
			}
			if strings.ContainsAny(key, forbidden) {
				t.Fatalf("validateHelmSetKey(%q) accepted a key containing a forbidden character", key)
			}
		}
	})
}

// FuzzValidateHelmSetValue enforces the validateHelmSetValue contract as a
// property. --set values are AI-provided and reach helm's --set parser
// unquoted; a comma splits them into two key=value pairs, letting an
// attacker override any other chart value (kubestellar-mcp#288).
func FuzzValidateHelmSetValue(f *testing.F) {
	seeds := []string{
		"",
		"latest",
		"v1.2.3",
		"foo,bar",
		"foo{bar}",
		"foo[0]",
		"foo`bar`",
		"日本語",
		"",
	}
	for _, s := range seeds {
		f.Add(s)
	}

	f.Fuzz(func(t *testing.T, value string) {
		err := validateHelmSetValue(value)

		hasForbidden := strings.ContainsAny(value, helmSetSpecialChars)
		shouldReject := hasForbidden

		if shouldReject && err == nil {
			t.Fatalf("validateHelmSetValue(%q) accepted a value containing a Helm structural character", value)
		}
		if !shouldReject && err != nil {
			t.Fatalf("validateHelmSetValue(%q) rejected a value the contract allows: %v", value, err)
		}

		if err == nil && strings.ContainsAny(value, helmSetSpecialChars) {
			t.Fatalf("validateHelmSetValue(%q) accepted a value containing a forbidden character", value)
		}
	})
}

// FuzzValidateHelmVersion enforces the validateHelmVersion contract as a
// property. The helm_install "version" parameter is AI-provided MCP tool
// input placed as the --version argv element; before kubestellar-mcp#1399 it
// reached helm unvalidated, so a value like "--kubeconfig=/tmp/x" overrode
// the guarded kube-context selection. The contract: empty is accepted (the
// flag is omitted), and any accepted value is a short ASCII string composed
// only of semver-literal / semver-range characters with no leading '-'.
func FuzzValidateHelmVersion(f *testing.F) {
	seeds := []string{
		"",
		"1.2.3",
		"v2.0.0",
		"1.2.3-alpha.1",
		"^1.0.0",
		">=1.0.0,<2.0.0",
		"1.2.x",
		"*",
		"--kubeconfig=/tmp/attacker",
		"-debug",
		"../../etc/passwd",
		"chart:1.2.3",
		"1.2.3\n",
		strings.Repeat("1", 129),
		"日本語",
	}
	for _, s := range seeds {
		f.Add(s)
	}

	f.Fuzz(func(t *testing.T, version string) {
		err := validateHelmVersion(version)

		if version == "" {
			if err != nil {
				t.Fatalf("validateHelmVersion(%q) rejected empty value: %v", version, err)
			}
			return
		}

		flagInjection := strings.HasPrefix(version, "-")
		tooLong := len(version) > helmVersionMaxLen
		badChar := false
		for _, r := range version {
			if !strings.ContainsRune(helmVersionAllowedChars, r) {
				badChar = true
				break
			}
		}
		shouldReject := flagInjection || tooLong || badChar

		if shouldReject && err == nil {
			t.Fatalf("validateHelmVersion(%q) accepted a value that should be rejected (flagInjection=%v tooLong=%v badChar=%v)",
				version, flagInjection, tooLong, badChar)
		}
		if !shouldReject && err != nil {
			t.Fatalf("validateHelmVersion(%q) rejected a value the contract allows: %v", version, err)
		}

		// Invariant: any accepted value is a legal --version argv element.
		if err == nil {
			if strings.HasPrefix(version, "-") {
				t.Fatalf("validateHelmVersion(%q) accepted a leading '-' value (flag injection)", version)
			}
			if len(version) > helmVersionMaxLen {
				t.Fatalf("validateHelmVersion(%q) exceeded the length bound", version)
			}
			for _, r := range version {
				if !strings.ContainsRune(helmVersionAllowedChars, r) {
					t.Fatalf("validateHelmVersion(%q) accepted forbidden character %q", version, string(r))
				}
			}
		}
	})
}

// FuzzValidateHelmTimeout enforces the validateHelmTimeout contract as a
// property. The helm_install "timeout" parameter is AI-provided MCP tool
// input placed as the --timeout argv element; before kubestellar-mcp#1399 it
// reached helm unvalidated, so a value like "--post-renderer=evil.sh"
// executed an arbitrary binary on the MCP host. The contract: empty is
// accepted (the flag is omitted), and any accepted value is a short string
// that time.ParseDuration accepts, with no leading '-'.
func FuzzValidateHelmTimeout(f *testing.F) {
	seeds := []string{
		"",
		"30s",
		"5m",
		"10m30s",
		"1h",
		"0s",
		"--post-renderer=evil.sh",
		"-debug",
		"300",
		"five minutes",
		strings.Repeat("1", 33),
		"1.5h",
		"500ms",
	}
	for _, s := range seeds {
		f.Add(s)
	}

	f.Fuzz(func(t *testing.T, timeout string) {
		err := validateHelmTimeout(timeout)

		if timeout == "" {
			if err != nil {
				t.Fatalf("validateHelmTimeout(%q) rejected empty value: %v", timeout, err)
			}
			return
		}

		flagInjection := strings.HasPrefix(timeout, "-")
		tooLong := len(timeout) > helmTimeoutMaxLen
		_, parseErr := time.ParseDuration(timeout)
		shouldReject := flagInjection || tooLong || parseErr != nil

		if shouldReject && err == nil {
			t.Fatalf("validateHelmTimeout(%q) accepted a value that should be rejected (flagInjection=%v tooLong=%v parseErr=%v)",
				timeout, flagInjection, tooLong, parseErr)
		}
		if !shouldReject && err != nil {
			t.Fatalf("validateHelmTimeout(%q) rejected a value the contract allows: %v", timeout, err)
		}

		// Invariant: any accepted value parses as a Go duration and has no
		// leading '-'.
		if err == nil {
			if strings.HasPrefix(timeout, "-") {
				t.Fatalf("validateHelmTimeout(%q) accepted a leading '-' value (flag injection)", timeout)
			}
			if _, perr := time.ParseDuration(timeout); perr != nil {
				t.Fatalf("validateHelmTimeout(%q) accepted a value that is not a duration: %v", timeout, perr)
			}
		}
	})
}
