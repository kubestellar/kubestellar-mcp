package rbac

import (
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"k8s.io/client-go/rest"
)

// errorRoundTripper is an http.RoundTripper whose RoundTrip always fails with
// err. rest.Config honors a custom Transport (transport.New passes it through
// when no TLS options are set), so wiring one behind RESTConfigFactory lets a
// test deliver an exact discovery error to toolAuditKubeconfig with no DNS,
// no TLS handshake, and no timing dependence.
type errorRoundTripper struct {
	err error
}

func (rt *errorRoundTripper) RoundTrip(*http.Request) (*http.Response, error) {
	return nil, rt.err
}

// kubeconfigOneContext returns a kubeconfig body with a single context so the
// audit tool probes exactly one cluster.
func kubeconfigOneContext(server string) string {
	return fmt.Sprintf(`apiVersion: v1
kind: Config
current-context: ctx-a
clusters:
- name: cluster-a
  cluster:
    server: %s
    insecure-skip-tls-verify: true
users:
- name: user-a
  user:
    token: abc
contexts:
- name: ctx-a
  context:
    cluster: cluster-a
    user: user-a
`, server)
}

// runAuditWithDiscoveryError drives audit_kubeconfig with a RESTConfigFactory
// that returns a rest.Config whose transport always fails with the given
// error, and returns the tool's report text.
func runAuditWithDiscoveryError(t *testing.T, discoveryErr error) string {
	t.Helper()
	path := writeKubeconfig(t, kubeconfigOneContext("https://probe.example.invalid:6443"))
	server := &testServer{
		discoverer: stubDiscoverer{},
		kubeconfig: path,
		restConfigFactory: func(string) (*rest.Config, error) {
			return &rest.Config{
				Host:      "https://probe.example.invalid:6443",
				Transport: &errorRoundTripper{err: discoveryErr},
			}, nil
		},
	}
	result, rpcErr := callTool(t, server, "audit_kubeconfig", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	return result.Content[0].Text
}

// auditErrorLine extracts the rendered "Error:" line for the probed context.
func auditErrorLine(t *testing.T, text string) string {
	t.Helper()
	for _, line := range strings.Split(text, "\n") {
		if strings.Contains(line, "Error:") {
			return line
		}
	}
	t.Fatalf("no Error: line found in audit report:\n%s", text)
	return ""
}

// TestToolAuditKubeconfig_DiscoveryErrorLadder pins each arm of the
// error-classification ladder in toolAuditKubeconfig. Until these tests the
// ladder was missed by both the unit suite and the envtest integration suite:
// the .invalid-TLD strategy can only ever produce a DNS failure, so no test
// could distinguish an expired certificate from an expired token.
func TestToolAuditKubeconfig_DiscoveryErrorLadder(t *testing.T) {
	cases := []struct {
		name     string
		err      error
		expected string
	}{
		{
			name:     "certificate error",
			err:      errors.New("tls: failed to verify certificate: x509: certificate has expired or is not yet valid"),
			expected: "Certificate error (expired or invalid)",
		},
		{
			name:     "connection refused",
			err:      errors.New("dial tcp 10.0.0.1:6443: connect: connection refused"),
			expected: "Connection refused (cluster may be down)",
		},
		{
			name:     "dns failure",
			err:      errors.New("dial tcp: lookup probe.example.invalid: no such host"),
			expected: "DNS resolution failed (host not found)",
		},
		{
			name:     "timeout",
			err:      errors.New("context deadline exceeded (Client.Timeout exceeded while awaiting headers)"),
			expected: "Connection timeout",
		},
		{
			name:     "deadline exceeded",
			err:      errors.New("Get \"https://probe.example.invalid:6443/version\": context deadline exceeded"),
			expected: "Connection timeout",
		},
		{
			name:     "unauthorized",
			err:      errors.New("the server has asked for the client to provide credentials (get /version)"),
			expected: "Unauthorized (credentials may be expired)",
		},
		{
			name:     "forbidden",
			err:      errors.New("forbidden: User \"user-a\" cannot get path \"/version\" (get /version)"),
			expected: "Forbidden (insufficient permissions)",
		},
		{
			name:     "unclassified error falls through raw",
			err:      errors.New("server misbehaving"),
			expected: "server misbehaving",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			text := runAuditWithDiscoveryError(t, tc.err)
			line := auditErrorLine(t, text)
			if !strings.Contains(line, tc.expected) {
				t.Fatalf("expected error line to contain %q, got:\n%s", tc.expected, line)
			}
			// The summary must count the context as inaccessible.
			assertContains(t, text, "**Inaccessible:** 1")
			assertContains(t, text, "**Accessible:** 0")
		})
	}
}

// TestToolAuditKubeconfig_ConfigError covers the pre-probe guard where
// GetRESTConfigForCluster itself fails (bad kubeconfig cluster stanza).
func TestToolAuditKubeconfig_ConfigError(t *testing.T) {
	path := writeKubeconfig(t, kubeconfigOneContext("https://probe.example.invalid:6443"))
	server := &testServer{
		discoverer: stubDiscoverer{},
		kubeconfig: path,
		restConfigFactory: func(string) (*rest.Config, error) {
			return nil, errors.New("cluster \"missing\" does not exist")
		},
	}
	result, rpcErr := callTool(t, server, "audit_kubeconfig", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	text := result.Content[0].Text
	assertContains(t, text, "Config error: cluster \"missing\" does not exist")
	assertContains(t, text, "**Inaccessible:** 1")
}

// TestToolAuditKubeconfig_ClientConstructionError covers the pre-probe guard
// where kubernetes.NewForConfig rejects the rest.Config (CA data combined
// with insecure) and the handler reports "Client error".
func TestToolAuditKubeconfig_ClientConstructionError(t *testing.T) {
	path := writeKubeconfig(t, kubeconfigOneContext("https://probe.example.invalid:6443"))
	server := &testServer{
		discoverer: stubDiscoverer{},
		kubeconfig: path,
		restConfigFactory: func(string) (*rest.Config, error) {
			return &rest.Config{
				Host: "https://probe.example.invalid:6443",
				TLSClientConfig: rest.TLSClientConfig{
					CAData:   []byte("not-a-real-ca"),
					Insecure: true,
				},
			}, nil
		},
	}
	result, rpcErr := callTool(t, server, "audit_kubeconfig", map[string]interface{}{})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	text := result.Content[0].Text
	assertContains(t, text, "Client error: specifying a root certificates file with the insecure flag is not allowed")
	assertContains(t, text, "**Inaccessible:** 1")
}

// TestToolAuditKubeconfig_SharedClusterNotOrphanedWhenAccessible covers the
// orphan-filter loop: a cluster referenced by BOTH an accessible and an
// inaccessible context must NOT be suggested for deletion, because deleting
// it would break the accessible context.
func TestToolAuditKubeconfig_SharedClusterNotOrphanedWhenAccessible(t *testing.T) {
	// Stand up a fake API server serving the discovery /version payload so
	// the shared context probes as accessible (same inline pattern as
	// TestToolAuditKubeconfig_AccessibleClusterAllGood).
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/version" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"major":"1","minor":"30","gitVersion":"v1.30.0","gitCommit":"abc","gitTreeState":"clean","buildDate":"2026-01-01T00:00:00Z","goVersion":"go1.30","compiler":"gc","platform":"linux/amd64"}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer ts.Close()

	// ctx-live and ctx-dup share cluster-shared (both probe the live server,
	// so both report accessible); ctx-dead alone uses cluster-dead, which is
	// unresolvable. Only cluster-dead/user-dead may appear as orphans.
	body := fmt.Sprintf(`apiVersion: v1
kind: Config
current-context: ctx-live
clusters:
- name: cluster-shared
  cluster:
    server: %s
    insecure-skip-tls-verify: true
- name: cluster-dead
  cluster:
    server: https://dead.example.invalid:6443
    insecure-skip-tls-verify: true
users:
- name: user-shared
  user:
    token: abc
- name: user-dead
  user:
    token: def
contexts:
- name: ctx-live
  context:
    cluster: cluster-shared
    user: user-shared
- name: ctx-dup
  context:
    cluster: cluster-shared
    user: user-shared
- name: ctx-dead
  context:
    cluster: cluster-dead
    user: user-dead
`, ts.URL)
	path := writeKubeconfig(t, body)
	server := &testServer{
		discoverer: stubDiscoverer{},
		kubeconfig: path,
	}
	result, rpcErr := callTool(t, server, "audit_kubeconfig", map[string]interface{}{
		"timeout_seconds": float64(1),
	})
	if rpcErr != nil {
		t.Fatalf("unexpected RPC error: %v", rpcErr)
	}
	text := result.Content[0].Text

	// ctx-live and ctx-dup both probe the live server: accessible.
	assertContains(t, text, "**Accessible:** 2")
	// Only the ctx-dead/cluster-dead context is inaccessible.
	assertContains(t, text, "**Inaccessible:** 1")

	// The shared cluster must be filtered out of the orphan suggestions...
	if strings.Contains(text, "kubectl config delete-cluster cluster-shared") {
		t.Fatalf("shared cluster must not be suggested for deletion:\n%s", text)
	}
	if strings.Contains(text, "kubectl config delete-user user-shared") {
		t.Fatalf("shared user must not be suggested for deletion:\n%s", text)
	}
	// ...while the dead cluster, used only by the inaccessible context, must.
	assertContains(t, text, "kubectl config delete-cluster cluster-dead")
	assertContains(t, text, "kubectl config delete-user user-dead")
}
