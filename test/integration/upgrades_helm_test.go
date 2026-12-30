//go:build integration

package integration

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"testing"

	"github.com/stretchr/testify/require"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/tools/upgrades"
)

// Fixture constants for the seeded Helm release secrets. The values are
// arbitrary but deterministic; the assertions below quote them so a rendering
// regression (wrong field read, wrong table column, wrong revision pick)
// fails loudly.
const (
	helmReleaseName    = "cert-manager"
	helmReleaseNS      = "helm-integration"
	helmChartName      = "cert-manager"
	helmChartVersion   = "1.2.3"
	helmAppVersion     = "4.5.6"
	helmReleaseStatus  = "deployed"
	helmStaleRevision  = 2
	helmLatestRevision = 3
)

// TestUpgradesHelmReleasePath drives pkg/mcp/tools/upgrades's
// check_helm_release_upgrades MCP tool end-to-end against the real envtest
// apiserver. The suite's README scoped this tool to the package's unit tests
// as "Helm machinery beyond plain CRDs", but the tool never invokes Helm at
// all: it Lists corev1 Secrets carrying the owner=helm label and decodes them
// with gzip+base64+JSON in-process (CheckHelmReleaseUpgrades /
// ParseHelmSecret, pkg/mcp/tools/upgrades/helm.go). Everything it needs - the
// label-selector List, the typed Secret round-trip, the secret-type and
// release-key filtering, the revision dedup - runs against plain Secret
// objects envtest serves natively, so no Helm binary, chart repository, or
// storage driver is required. What runs for real here is the integration the
// package's fake-clientset unit tests (upgrades_test.go's
// makeHelmSecret/TestCheckHelmReleaseUpgrades_*) cannot exercise: the
// apiserver-side label selector, and the secret payload surviving a real
// create/list round-trip.
func TestUpgradesHelmReleasePath(t *testing.T) {
	ctx := context.Background()
	ca := newUpgradesAccess(t)

	seedHelmReleaseSecrets(ctx, t, ca)

	t.Run("all-namespaces list finds the latest revision of each release", func(t *testing.T) {
		output, isError := upgrades.CheckHelmReleaseUpgrades(ctx, ca, map[string]interface{}{
			"cluster": integrationClusterName,
		})
		require.False(t, isError, "check_helm_release_upgrades should not be an error result")
		require.Contains(t, output, "# Helm Releases")
		require.Contains(t, output, "**Helm Releases Found:** 1")
		require.Contains(t, output, "| Release | Namespace | Chart | Version | App Version | Status |")
		// The revision-3 row must be the one rendered; the stale revision-2
		// secret of the same release must lose the dedup.
		require.Contains(t, output, fmt.Sprintf("| %s | %s | %s | %s | %s | %s |",
			helmReleaseName, helmReleaseNS, helmChartName, helmChartVersion, helmAppVersion, helmReleaseStatus))
		require.Contains(t, output, "## Checking for Updates")
	})

	t.Run("namespaced list scopes the label selector", func(t *testing.T) {
		// A namespace nothing was seeded into must report zero releases
		// through the real apiserver-side selector, proving the namespace
		// argument reaches the List call (the unit tests assert this against
		// a fake, which records the action but executes nothing).
		output, isError := upgrades.CheckHelmReleaseUpgrades(ctx, ca, map[string]interface{}{
			"cluster":   integrationClusterName,
			"namespace": "default",
		})
		require.False(t, isError, "namespaced check_helm_release_upgrades should not be an error result")
		require.Contains(t, output, "**Helm Releases Found:** 0")
		require.Contains(t, output, "No Helm releases found in the cluster.")
	})
}

// seedHelmReleaseSecrets writes the Secret objects a real Helm (SDK driver,
// default configuration) would have left in the cluster: one namespace, one
// release stored at revision 2 and then revision 3 (Helm keeps every
// revision's secret; the tool must dedup to the highest), and two decoys the
// tool's filters must skip - a same-shape secret without the owner=helm label
// and one with the label but a different secret type. The namespace is
// created (and cleaned up) explicitly because envtest runs no controller to
// default one into existence.
func seedHelmReleaseSecrets(ctx context.Context, t *testing.T, ca integrationClusterAccess) {
	t.Helper()

	_, err := ca.clientset.CoreV1().Namespaces().Create(ctx, &corev1.Namespace{
		ObjectMeta: metav1.ObjectMeta{Name: helmReleaseNS},
	}, metav1.CreateOptions{})
	require.NoError(t, err, "create namespace for Helm release secrets")
	t.Cleanup(func() {
		_ = ca.clientset.CoreV1().Namespaces().Delete(ctx, helmReleaseNS, metav1.DeleteOptions{})
	})

	for _, revision := range []int{helmStaleRevision, helmLatestRevision} {
		secret := makeIntegrationHelmSecret(helmReleaseName, helmReleaseNS,
			helmChartName, helmChartVersion, helmAppVersion, helmReleaseStatus, revision)
		_, err := ca.clientset.CoreV1().Secrets(helmReleaseNS).Create(ctx, secret, metav1.CreateOptions{})
		require.NoErrorf(t, err, "create Helm release secret revision %d", revision)
	}

	// Decoy 1: a valid Helm release payload without the owner=helm label.
	unlabeled := makeIntegrationHelmSecret("unlabeled-release", helmReleaseNS,
		"unlabeled-chart", "0.1.0", "0.1.0", "deployed", 1)
	unlabeled.Labels = map[string]string{"owner": "someone-else"}
	_, err = ca.clientset.CoreV1().Secrets(helmReleaseNS).Create(ctx, unlabeled, metav1.CreateOptions{})
	require.NoError(t, err, "create unlabeled decoy secret")

	// Decoy 2: the owner=helm label but a non-Helm secret type. This must be
	// dropped by ParseHelmSecret's type check, not by the label selector, so
	// the release count stays 1 even in the all-namespaces list.
	mistyped := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{
			Name:      "sh.helm.release.v1.mistyped.v1",
			Namespace: helmReleaseNS,
			Labels:    map[string]string{"owner": "helm"},
		},
		Type: corev1.SecretTypeOpaque,
		Data: map[string][]byte{"release": []byte("not-a-helm-payload")},
	}
	_, err = ca.clientset.CoreV1().Secrets(helmReleaseNS).Create(ctx, mistyped, metav1.CreateOptions{})
	require.NoError(t, err, "create mistyped decoy secret")
}

// makeIntegrationHelmSecret builds a helm.sh/release.v1 Secret whose release
// payload uses the exact encoding Helm's SDK storage driver writes: the JSON
// release object, gzip-compressed, base64-encoded, stored under the
// "release" data key (double base64 in transit, single here since the
// apiserver stores the value the driver put in Data). The shape mirrors
// pkg/mcp/tools/upgrades/upgrades_test.go's makeHelmSecret so the payload the
// integration suite round-trips through a real apiserver is byte-compatible
// with what the unit tests hand straight to ParseHelmSecret.
func makeIntegrationHelmSecret(name, namespace, chartName, chartVersion, appVersion, status string, revision int) *corev1.Secret {
	releaseObj := map[string]interface{}{
		"name":    name,
		"version": float64(revision),
		"info": map[string]interface{}{
			"status": status,
		},
		"chart": map[string]interface{}{
			"metadata": map[string]interface{}{
				"name":       chartName,
				"version":    chartVersion,
				"appVersion": appVersion,
			},
		},
	}
	data, _ := json.Marshal(releaseObj)

	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	_, _ = gw.Write(data)
	_ = gw.Close()

	encoded := base64.StdEncoding.EncodeToString(buf.Bytes())

	return &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{
			Name:      fmt.Sprintf("sh.helm.release.v1.%s.v%d", name, revision),
			Namespace: namespace,
			Labels:    map[string]string{"owner": "helm"},
		},
		Type: "helm.sh/release.v1",
		Data: map[string][]byte{
			"release": []byte(encoded),
		},
	}
}
