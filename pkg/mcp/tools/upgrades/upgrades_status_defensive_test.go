package upgrades

import (
	"context"
	"fmt"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	dynamicfake "k8s.io/client-go/dynamic/fake"
	k8sfake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

// Covers the remaining defensive/error arms in status.go that were missed
// by both the unit suite and the envtest integration suite: the non-map
// skip arms over OpenShift unstructured data, the ClusterOperator /
// MachineConfigPool List failures, the vanilla nodes-List failure, and the
// SetNestedField failure in TriggerOpenShiftUpgrade. The integration suite
// never reaches these because envtest's ClusterVersion probe returns
// not-found (vanilla branch) and the OpenShift-only tools are documented
// out of its scope.

// makeClusterVersionRawUpdates builds a ClusterVersion whose
// availableUpdates slice contains a raw string entry alongside a valid
// map entry; makeClusterVersion() cannot express this because it types the
// slice as []map[string]interface{}.
func makeClusterVersionRawUpdates(desiredVersion string, updates []interface{}) *unstructured.Unstructured {
	return &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ClusterVersion",
		"metadata":   map[string]interface{}{"name": "version"},
		"spec": map[string]interface{}{
			"channel": "stable-4.14",
		},
		"status": map[string]interface{}{
			"desired":          map[string]interface{}{"version": desiredVersion},
			"availableUpdates": updates,
		},
	}}
}

// TestTriggerOpenShiftUpgrade_NonMapAvailableUpdatesEntries covers both
// non-map skip arms in the availableUpdates loops (validation loop and
// rendering loop): a raw-string entry must be skipped, not panic, and the
// valid entries must still be matched and rendered.
func TestTriggerOpenShiftUpgrade_NonMapAvailableUpdatesEntries(t *testing.T) {
	cv := makeClusterVersionRawUpdates("4.14.7", []interface{}{
		"not-a-map",
		map[string]interface{}{"version": "4.14.8"},
	})

	dynClient := dynamicfake.NewSimpleDynamicClient(clusterVersionScheme(), cv)
	ca := &mockClusterAccess{dynClient: dynClient}

	// A target version present only in the valid map entry must validate.
	result, isErr := TriggerOpenShiftUpgrade(context.Background(), ca, map[string]interface{}{
		"target_version": "4.14.8",
		"confirm":        "yes-upgrade-now",
	})
	require.False(t, isErr)
	assert.Contains(t, result, "# Upgrade Initiated")
	assert.Contains(t, result, "**Target Version:** 4.14.8")
}

// TestTriggerOpenShiftUpgrade_InvalidVersionRendersAroundNonMapEntry also
// drives the rendering loop's skip arm: the invalid-version report lists
// the valid updates and silently drops the non-map entry.
func TestTriggerOpenShiftUpgrade_InvalidVersionRendersAroundNonMapEntry(t *testing.T) {
	cv := makeClusterVersionRawUpdates("4.14.7", []interface{}{
		"not-a-map",
		map[string]interface{}{"version": "4.14.8"},
	})

	dynClient := dynamicfake.NewSimpleDynamicClient(clusterVersionScheme(), cv)
	ca := &mockClusterAccess{dynClient: dynClient}

	result, isErr := TriggerOpenShiftUpgrade(context.Background(), ca, map[string]interface{}{
		"target_version": "4.15.0",
		"confirm":        "yes-upgrade-now",
	})
	require.False(t, isErr)
	assert.Contains(t, result, "Invalid Target Version")
	assert.Contains(t, result, "- 4.14.8")
	assert.NotContains(t, result, "not-a-map")
}

// TestTriggerOpenShiftUpgrade_SetNestedFieldError covers the
// "Failed to set desired version" arm: when the ClusterVersion's spec is
// not a map, SetNestedField fails and the handler must surface the error
// instead of panicking or proceeding to the Update.
func TestTriggerOpenShiftUpgrade_SetNestedFieldError(t *testing.T) {
	cv := &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ClusterVersion",
		"metadata":   map[string]interface{}{"name": "version"},
		// spec is a raw string, so descending into spec.desiredUpdate
		// cannot succeed.
		"spec": "corrupt",
		"status": map[string]interface{}{
			"desired":          map[string]interface{}{"version": "4.14.7"},
			"availableUpdates": []interface{}{map[string]interface{}{"version": "4.14.8"}},
		},
	}}

	dynClient := dynamicfake.NewSimpleDynamicClient(clusterVersionScheme(), cv)
	ca := &mockClusterAccess{dynClient: dynClient}

	result, isErr := TriggerOpenShiftUpgrade(context.Background(), ca, map[string]interface{}{
		"target_version": "4.14.8",
		"confirm":        "yes-upgrade-now",
	})
	assert.True(t, isErr)
	assert.Contains(t, result, "Failed to set desired version")
	assert.Contains(t, result, "spec")
}

// makeClusterOperatorRawConditions builds a ClusterOperator whose
// conditions slice contains a raw string entry alongside a valid map.
func makeClusterOperatorRawConditions(name string) *unstructured.Unstructured {
	return &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ClusterOperator",
		"metadata":   map[string]interface{}{"name": name},
		"status": map[string]interface{}{
			"conditions": []interface{}{
				"not-a-map",
				map[string]interface{}{"type": "Available", "status": "True"},
			},
		},
	}}
}

// TestGetUpgradeStatus_ClusterOperatorNonMapCondition covers the non-map
// skip arm in writeClusterOperatorStatusTable's condition loop: the raw
// entry is skipped, the valid Available condition is still rendered, and
// the row shows "-" for the conditions the entry would have matched.
func TestGetUpgradeStatus_ClusterOperatorNonMapCondition(t *testing.T) {
	cs := newFakeClientWithVersion("v1.28.0")
	cv := makeClusterVersion("4.14.8", "stable-4.14", "", nil, nil, nil)
	co := makeClusterOperatorRawConditions("etcd")

	dynClient := dynamicfake.NewSimpleDynamicClient(newOpenShiftScheme(), cv, co)
	ca := &mockClusterAccess{client: cs, dynClient: dynClient}

	result, isErr := GetUpgradeStatus(context.Background(), ca, map[string]interface{}{})
	require.False(t, isErr)
	assert.Contains(t, result, "## ClusterOperator Status")
	// Available rendered from the valid entry; Progressing/Degraded stay "-".
	assert.Contains(t, result, "| etcd | True | - | - |")
}

// TestGetUpgradeStatus_ClusterOperatorListError covers the early-return
// arm in writeClusterOperatorStatusTable: a failed ClusterOperator List
// must skip the table without failing the whole status report.
func TestGetUpgradeStatus_ClusterOperatorListError(t *testing.T) {
	cs := newFakeClientWithVersion("v1.28.0")
	cv := makeClusterVersion("4.14.8", "stable-4.14", "", nil, nil, nil)

	dynClient := dynamicfake.NewSimpleDynamicClient(newOpenShiftScheme(), cv)
	dynClient.PrependReactor("list", "clusteroperators", func(_ k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, fmt.Errorf("clusteroperator list failed")
	})
	ca := &mockClusterAccess{client: cs, dynClient: dynClient}

	result, isErr := GetUpgradeStatus(context.Background(), ca, map[string]interface{}{})
	require.False(t, isErr)
	assert.Contains(t, result, "# Upgrade Status")
	assert.NotContains(t, result, "## ClusterOperator Status")
}

// makeMachineConfigPoolRawConditions builds a MachineConfigPool whose
// conditions slice contains a raw string entry alongside a valid map.
func makeMachineConfigPoolRawConditions(name string) *unstructured.Unstructured {
	return &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "machineconfiguration.openshift.io/v1",
		"kind":       "MachineConfigPool",
		"metadata":   map[string]interface{}{"name": name},
		"status": map[string]interface{}{
			"machineCount":        int64(3),
			"readyMachineCount":   int64(3),
			"updatedMachineCount": int64(3),
			"conditions": []interface{}{
				"not-a-map",
				map[string]interface{}{"type": "Updating", "status": "False"},
			},
		},
	}}
}

// TestGetUpgradeStatus_MachineConfigPoolNonMapCondition covers the non-map
// skip arm in writeMachineConfigPoolStatusTable's condition loop: the raw
// entry is skipped and the Updating condition falls back to "False".
func TestGetUpgradeStatus_MachineConfigPoolNonMapCondition(t *testing.T) {
	cs := newFakeClientWithVersion("v1.28.0")
	cv := makeClusterVersion("4.14.8", "stable-4.14", "", nil, nil, nil)
	mcp := makeMachineConfigPoolRawConditions("master")

	dynClient := dynamicfake.NewSimpleDynamicClient(newOpenShiftScheme(), cv, mcp)
	ca := &mockClusterAccess{client: cs, dynClient: dynClient}

	result, isErr := GetUpgradeStatus(context.Background(), ca, map[string]interface{}{})
	require.False(t, isErr)
	assert.Contains(t, result, "## MachineConfigPool Status")
	// Degraded falls back to "False" because only the non-map entry
	// (skipped) and the Updating entry exist.
	assert.Contains(t, result, "| master | 3/3 | 3/3 | False | False |")
}

// TestGetUpgradeStatus_MachineConfigPoolListError covers the early-return
// arm in writeMachineConfigPoolStatusTable: a failed MachineConfigPool
// List must skip the table without failing the whole status report.
func TestGetUpgradeStatus_MachineConfigPoolListError(t *testing.T) {
	cs := newFakeClientWithVersion("v1.28.0")
	cv := makeClusterVersion("4.14.8", "stable-4.14", "", nil, nil, nil)

	dynClient := dynamicfake.NewSimpleDynamicClient(newOpenShiftScheme(), cv)
	dynClient.PrependReactor("list", "machineconfigpools", func(_ k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, fmt.Errorf("machineconfigpool list failed")
	})
	ca := &mockClusterAccess{client: cs, dynClient: dynClient}

	result, isErr := GetUpgradeStatus(context.Background(), ca, map[string]interface{}{})
	require.False(t, isErr)
	assert.Contains(t, result, "# Upgrade Status")
	assert.NotContains(t, result, "## MachineConfigPool Status")
}

// TestGetUpgradeStatus_HistoryNonMapEntry covers the non-map skip arm in
// writeRecentUpgradeHistory: a raw-string history entry is skipped and the
// valid entries still render.
func TestGetUpgradeStatus_HistoryNonMapEntry(t *testing.T) {
	cs := newFakeClientWithVersion("v1.28.0")
	cv := &unstructured.Unstructured{Object: map[string]interface{}{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ClusterVersion",
		"metadata":   map[string]interface{}{"name": "version"},
		"status": map[string]interface{}{
			"desired": map[string]interface{}{"version": "4.14.8"},
			"history": []interface{}{
				"not-a-map",
				map[string]interface{}{
					"version":        "4.14.7",
					"state":          "Completed",
					"startedTime":    "2026-01-02T03:04:05Z",
					"completionTime": "2026-01-02T05:06:07Z",
				},
			},
		},
	}}

	dynClient := dynamicfake.NewSimpleDynamicClient(newOpenShiftScheme(), cv)
	ca := &mockClusterAccess{client: cs, dynClient: dynClient}

	result, isErr := GetUpgradeStatus(context.Background(), ca, map[string]interface{}{})
	require.False(t, isErr)
	assert.Contains(t, result, "## Recent History")
	assert.Contains(t, result, "| 4.14.7 | Completed | 2026-01-02T03:04:05Z | 2026-01-02T05:06:07Z |")
	assert.NotContains(t, result, "not-a-map")
}

// TestGetUpgradeStatus_VanillaNodesListError covers the
// "Failed to list nodes" arm in writeKubernetesUpgradeStatus: a failed
// node List on the vanilla branch must surface as an error result.
func TestGetUpgradeStatus_VanillaNodesListError(t *testing.T) {
	cs := k8sfake.NewSimpleClientset()
	cs.PrependReactor("list", "nodes", func(_ k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, fmt.Errorf("node list failed")
	})

	// ClusterVersion probe returns not-found so the handler takes the
	// vanilla branch, where the node List then fails.
	scheme := runtime.NewScheme()
	scheme.AddKnownTypeWithName(schema.GroupVersionKind{
		Group: "config.openshift.io", Version: "v1", Kind: "ClusterVersion",
	}, &unstructured.Unstructured{})
	dynClient := dynamicfake.NewSimpleDynamicClient(scheme)
	dynClient.PrependReactor("get", "clusterversions", func(_ k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, fmt.Errorf("clusterversions.config.openshift.io \"version\" not found")
	})

	ca := &mockClusterAccess{client: cs, dynClient: dynClient}
	result, isErr := GetUpgradeStatus(context.Background(), ca, map[string]interface{}{})
	assert.True(t, isErr)
	assert.Contains(t, result, "Failed to list nodes")
	assert.Contains(t, result, "node list failed")
}
