//go:build integration

package integration

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/tools/upgrades"
	"github.com/kubestellar/kubestellar-mcp/pkg/openshift"
)

// Fixture constants for the seeded OpenShift upgrade objects. The values are
// arbitrary but deterministic; the assertions below quote them so a rendering
// regression (wrong field read, wrong table column) fails loudly.
const (
	openShiftDesiredVersion  = "4.15.0"
	openShiftChannel         = "stable-4.15"
	openShiftClusterID       = "mcp-integration-openshift-cluster"
	openShiftProgressMessage = "Working towards 4.15.0"
	openShiftOperatorName    = "openshift-apiserver"
	openShiftPoolName        = "master"
)

// TestUpgradesOpenShiftPath drives the OpenShift render arms of the same four
// upgrade tools TestUpgradesKubernetesPath covers end-to-end against the real
// envtest apiserver. The Kubernetes-path test can only reach the fall-through
// branches because nothing serves the OpenShift CRDs, so this file seeds the
// three CustomResourceDefinitions the tools probe (ClusterVersion,
// ClusterOperator, MachineConfigPool) with open schemas, exactly as
// policy_test.go does for Gatekeeper, and then creates the objects a real
// OpenShift cluster-operator would have written: a ClusterVersion named
// "version" (the name every probe hard-codes) carrying a desired version, a
// Progressing condition, availableUpdates and history, plus one ClusterOperator
// and one MachineConfigPool with healthy conditions and fully rolled-out
// counts.
//
// No OpenShift controllers exist in envtest, and none are needed: every tool
// only reads these GVRs through the dynamic client, so what runs for real here
// is CRD discovery, the Get/List round-trips, and the condition classification
// (openshift.FindProgressingCondition and the Available/Progressing/Degraded
// and Updating/Degraded switches) over apiserver-persisted objects — the
// integration the package's dynamicfake unit tests (upgrades_status_test.go,
// upgrades_status_defensive_test.go, prerequisites_branches_test.go) cannot
// exercise.
//
// The CRDs are torn down in a t.Cleanup so the later-running
// TestUpgradesKubernetesPath (files compile in name order, and
// "upgrades_openshift_test.go" sorts before "upgrades_test.go") still sees a
// cluster where the ClusterVersion probe returns not-found.
func TestUpgradesOpenShiftPath(t *testing.T) {
	ctx := context.Background()
	ca := newUpgradesAccess(t)

	seedOpenShiftUpgradeCRDs(ctx, t, ca.dynamicClient)
	seedOpenShiftUpgradeObjects(ctx, t, ca.dynamicClient)

	tests := []struct {
		name    string
		handler func(ctx context.Context, ca upgrades.ClusterAccess, args map[string]interface{}) (string, bool)
		want    []string
	}{
		{
			name:    "detect_cluster_type",
			handler: upgrades.DetectClusterType,
			want: []string{
				"# Cluster Type Detection",
				// ClusterTypeOpenShift is the lowercase "openshift".
				"**Cluster Type:** openshift",
				"**Detection Method:** ClusterVersion CRD found (config.openshift.io/v1)",
			},
		},
		{
			name:    "get_cluster_version_info",
			handler: upgrades.GetClusterVersionInfo,
			want: []string{
				"# Cluster Version Information",
				"**Cluster Type:** OpenShift",
				"**Current Version:** " + openShiftDesiredVersion,
				"**Update Channel:** " + openShiftChannel,
				"**Cluster ID:** " + openShiftClusterID,
				"**Upgrade Status:** In Progress",
				"**Progress:** " + openShiftProgressMessage,
				"## Available Updates",
				"| Version | Image |",
				"| 4.15.1 |",
				"| 4.16.0 |",
				"## Upgrade History",
				"| 4.14.7 | Completed |",
			},
		},
		{
			name:    "get_upgrade_status",
			handler: upgrades.GetUpgradeStatus,
			want: []string{
				"# Upgrade Status",
				"**Cluster Type:** OpenShift",
				"**Target Version:** " + openShiftDesiredVersion,
				"**Status:** Upgrade in progress",
				"**Progress:** " + openShiftProgressMessage,
				"## ClusterOperator Status",
				"| Operator | Available | Progressing | Degraded |",
				"| " + openShiftOperatorName + " | True | False | False |",
				"## MachineConfigPool Status",
				"| Pool | Ready | Updated | Updating | Degraded |",
				"| " + openShiftPoolName + " | 3/3 | 3/3 | False | False |",
				"## Recent History",
				"| " + openShiftDesiredVersion + " | Partial |",
				"| 4.14.7 | Completed |",
				"In progress",
			},
		},
		{
			name:    "get_upgrade_prerequisites",
			handler: upgrades.GetUpgradePrerequisites,
			// Only the OpenShift-specific section is asserted, not the
			// summary counts: the earlier-running diagnostics and policy
			// tests leave pods behind in the shared apiserver (a
			// CrashLoopBackOff fixture with no cleanup), so the global
			// passed/failed totals are not deterministic here. The
			// OpenShift checks below read only the CRDs this test seeds,
			// which nothing else in the suite touches.
			want: []string{
				"# Upgrade Prerequisites Check",
				"## OpenShift-Specific Checks",
				"- [x] No degraded ClusterOperators",
				"- [x] All ClusterOperators available",
				"- [x] No ClusterOperators progressing",
				"- [x] No MachineConfigPools updating",
				"- [x] No MachineConfigPools degraded",
			},
		},
	}

	for _, tt := range tests {
		tt := tt
		t.Run(tt.name, func(t *testing.T) {
			output, isError := tt.handler(ctx, ca, map[string]interface{}{
				"cluster": integrationClusterName,
			})
			require.Falsef(t, isError, "%s returned an error result: %s", tt.name, output)
			require.NotEmptyf(t, strings.TrimSpace(output), "%s returned an empty result", tt.name)
			for _, want := range tt.want {
				require.Containsf(t, output, want, "%s output missing %q", tt.name, want)
			}
		})
	}

	t.Run("get_upgrade_status reports not upgrading once Progressing flips to False", func(t *testing.T) {
		// Flip the live ClusterVersion's Progressing condition, the way the
		// cluster-version operator does when an update finishes, then re-run
		// the tool: the same Get must now take writeClusterVersionProgress's
		// not-progressing arm against apiserver-persisted data.
		cv, err := ca.dynamicClient.Resource(openshift.ClusterVersionGVR).Get(ctx, "version", metav1.GetOptions{})
		require.NoError(t, err, "Get ClusterVersion before flipping Progressing")

		require.NoError(t, unstructured.SetNestedSlice(cv.Object, []interface{}{
			map[string]interface{}{"type": "Available", "status": "True"},
			map[string]interface{}{"type": "Progressing", "status": "False"},
		}, "status", "conditions"), "set status.conditions")

		_, err = ca.dynamicClient.Resource(openshift.ClusterVersionGVR).Update(ctx, cv, metav1.UpdateOptions{})
		require.NoError(t, err, "Update ClusterVersion with Progressing=False")

		output, isError := upgrades.GetUpgradeStatus(ctx, ca, map[string]interface{}{
			"cluster": integrationClusterName,
		})
		require.False(t, isError, "get_upgrade_status should not be an error result")
		require.Contains(t, output, "**Cluster Type:** OpenShift")
		require.Contains(t, output, "**Target Version:** "+openShiftDesiredVersion)
		require.Contains(t, output, "**Status:** Not currently upgrading")
		require.NotContains(t, output, "Upgrade in progress")
	})
}

// seedOpenShiftUpgradeCRDs creates open-schema CustomResourceDefinitions for
// the three OpenShift upgrade types the tools read, reusing policy_test.go's
// createOpenCRD pattern (and the same crdEstablishTimeout poll). The GVRs come
// straight from pkg/openshift so the suite can never drift from what the tools
// actually probe. Like Gatekeeper, OpenShift normally ships these CRDs with its
// own controllers; recreating just their shape keeps the suite free of a
// vendored OpenShift manifest while giving the dynamic client real resources
// to resolve.
func seedOpenShiftUpgradeCRDs(ctx context.Context, t *testing.T, dynClient dynamic.Interface) {
	t.Helper()

	// Names follow the <plural>.<group> CRD naming rule.
	createOpenCRD(ctx, t, dynClient, "clusterversions.config.openshift.io",
		openshift.ClusterVersionGVR, "ClusterVersion", "clusterversion")
	createOpenCRD(ctx, t, dynClient, "clusteroperators.config.openshift.io",
		openshift.ClusterOperatorGVR, "ClusterOperator", "clusteroperator")
	createOpenCRD(ctx, t, dynClient, "machineconfigpools.machineconfiguration.openshift.io",
		openshift.MachineConfigPoolGVR, "MachineConfigPool", "machineconfigpool")

	t.Cleanup(func() {
		// Remove the CRDs so the ClusterVersion probe goes back to returning
		// not-found for any test that runs after this one (notably
		// TestUpgradesKubernetesPath, whose file sorts later in this package).
		// Deletion finishes in the background, so poll until the resources stop
		// being served rather than trusting the CRD delete to be synchronous.
		for _, crdName := range []string{
			"clusterversions.config.openshift.io",
			"clusteroperators.config.openshift.io",
			"machineconfigpools.machineconfiguration.openshift.io",
		} {
			err := dynClient.Resource(crdGVR).Delete(ctx, crdName, metav1.DeleteOptions{})
			if err != nil {
				t.Logf("delete CRD %s: %v", crdName, err)
			}
		}

		deadline := time.Now().Add(crdEstablishTimeout)
		for {
			_, listErr := dynClient.Resource(openshift.ClusterVersionGVR).List(ctx, metav1.ListOptions{})
			if listErr != nil {
				return
			}
			if time.Now().After(deadline) {
				t.Logf("ClusterVersion CRD was still served %s after deletion request", crdEstablishTimeout)
				return
			}
			time.Sleep(crdEstablishInterval)
		}
	})
}

// seedOpenShiftUpgradeObjects creates the ClusterVersion named "version" (the
// fixed name every probe Gets, so the OpenShift arms actually fire), one
// ClusterOperator and one MachineConfigPool, each with the status block a real
// OpenShift controller would have written. The CRDs above are created without
// a /status subresource precisely so a plain Create can carry these status
// blocks, the same trick policy_test.go's seedOwnershipViolations uses — no
// controller exists in envtest to populate them.
func seedOpenShiftUpgradeObjects(ctx context.Context, t *testing.T, dynClient dynamic.Interface) {
	t.Helper()

	clusterVersion := &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ClusterVersion",
		"metadata":   map[string]interface{}{"name": "version"},
		"spec": map[string]interface{}{
			"channel":   openShiftChannel,
			"clusterID": openShiftClusterID,
		},
		"status": map[string]interface{}{
			"desired": map[string]interface{}{"version": openShiftDesiredVersion},
			// Progressing=True drives writeClusterVersionProgress's
			// in-progress arm and getOpenShiftVersionInfo's upgrade-status
			// block; availableUpdates and history drive the two tables.
			"conditions": []interface{}{
				map[string]interface{}{"type": "Available", "status": "True", "message": "Done applying 4.15.0"},
				map[string]interface{}{"type": "Progressing", "status": "True", "message": openShiftProgressMessage},
			},
			"availableUpdates": []interface{}{
				map[string]interface{}{"version": "4.15.1", "image": "quay.io/openshift-release-dev/ocp-release:4.15.1"},
				map[string]interface{}{"version": "4.16.0", "image": "quay.io/openshift-release-dev/ocp-release:4.16.0"},
			},
			"history": []interface{}{
				map[string]interface{}{
					"version":        openShiftDesiredVersion,
					"state":          "Partial",
					"startedTime":    "2026-12-12T10:00:00Z",
					"completionTime": "",
				},
				map[string]interface{}{
					"version":        "4.14.7",
					"state":          "Completed",
					"startedTime":    "2026-11-02T08:00:00Z",
					"completionTime": "2026-11-02T09:30:00Z",
				},
			},
		},
	}}

	clusterOperator := &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ClusterOperator",
		"metadata":   map[string]interface{}{"name": openShiftOperatorName},
		"status": map[string]interface{}{
			// All three conditions are set so the render arms classify each
			// column, and the prerequisite checks count the operator as
			// healthy on every axis.
			"conditions": []interface{}{
				map[string]interface{}{"type": "Available", "status": "True"},
				map[string]interface{}{"type": "Progressing", "status": "False"},
				map[string]interface{}{"type": "Degraded", "status": "False"},
			},
		},
	}}

	machineConfigPool := &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "machineconfiguration.openshift.io/v1",
		"kind":       "MachineConfigPool",
		"metadata":   map[string]interface{}{"name": openShiftPoolName},
		"status": map[string]interface{}{
			// Fully rolled out: ready == updated == machineCount, with Updating
			// and Degraded both False, so the status table row and the
			// prerequisite checks read healthy.
			"machineCount":        int64(3),
			"readyMachineCount":   int64(3),
			"updatedMachineCount": int64(3),
			"conditions": []interface{}{
				map[string]interface{}{"type": "Updating", "status": "False"},
				map[string]interface{}{"type": "Degraded", "status": "False"},
			},
		},
	}}

	objects := []struct {
		gvr schema.GroupVersionResource
		obj *unstructured.Unstructured
	}{
		{openshift.ClusterVersionGVR, clusterVersion},
		{openshift.ClusterOperatorGVR, clusterOperator},
		{openshift.MachineConfigPoolGVR, machineConfigPool},
	}

	for _, o := range objects {
		_, err := dynClient.Resource(o.gvr).Create(ctx, o.obj, metav1.CreateOptions{})
		require.NoErrorf(t, err, "create %s %s", o.obj.GetKind(), o.obj.GetName())
	}
}
