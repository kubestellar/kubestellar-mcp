package gitops

import (
	"fmt"
	"reflect"
	"testing"
)

func TestDetectDriftComparesValuesTheAPIServerNormalizes(t *testing.T) {
	container := func(fields string) string {
		return "apiVersion: v1\nkind: Pod\nmetadata: {name: web, namespace: apps}\nspec:\n  containers:\n  - {name: web, " + fields + "}\n"
	}
	liveContainer := func(fields string) string {
		return fmt.Sprintf(`{"apiVersion":"v1","kind":"Pod","metadata":{"name":"web","namespace":"apps"},"spec":{"containers":[{"name":"web"%s}]}}`, fields)
	}
	const first = "spec.containers[0]"

	tests := []struct {
		name string
		git  string
		live string
		want []string
	}{
		{"same cpu in millicores", "resources: {limits: {cpu: 1000m}}", `,"resources":{"limits":{"cpu":"1"}}`, nil},
		{"same cpu as a whole number", "resources: {requests: {cpu: 2}}", `,"resources":{"requests":{"cpu":"2"}}`, nil},
		{"same cpu as a fraction", "resources: {requests: {cpu: 0.5}}", `,"resources":{"requests":{"cpu":"500m"}}`, nil},
		{"same memory", "resources: {limits: {memory: 1024Mi}}", `,"resources":{"limits":{"memory":"1Gi"}}`, nil},
		{
			"different cpu", "resources: {limits: {cpu: 1000m}}", `,"resources":{"limits":{"cpu":"2"}}`,
			[]string{first + `.resources.limits.cpu: "2" (expected: "1000m")`},
		},
		{
			"decimal and binary memory", "resources: {limits: {memory: 1G}}", `,"resources":{"limits":{"memory":"1Gi"}}`,
			[]string{first + `.resources.limits.memory: "1Gi" (expected: "1G")`},
		},
		{
			"not a quantity", "resources: {limits: {cpu: lots}}", `,"resources":{"limits":{"cpu":"1"}}`,
			[]string{first + `.resources.limits.cpu: "1" (expected: "lots")`},
		},
		{
			"equal quantities outside resources", "env: [{name: SIZE, value: 1000m}]", `,"env":[{"name":"SIZE","value":"1"}]`,
			[]string{first + `.env[0].value: "1" (expected: "1000m")`},
		},
		{"empty list dropped by the server", "args: []", "", nil},
		{"null dropped by the server", "command: null", "", nil},
		{"missing list", "args: [serve]", "", []string{first + ".args: missing in cluster"}},
		{"list emptied in git", "args: []", `,"args":["serve"]`, []string{first + `.args: ["serve"] (expected: [])`}},
		{"missing empty map", "securityContext: {}", "", []string{first + ".securityContext: missing in cluster"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var got []string
			for _, drift := range detectDriftOverHTTP(t, container(tt.git), "/api/v1/namespaces/apps/pods/web", liveContainer(tt.live)) {
				got = append(got, drift.Differences...)
			}
			if !reflect.DeepEqual(got, tt.want) {
				t.Fatalf("differences = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestDetectDriftComparesQuantitiesInOtherKinds(t *testing.T) {
	const quota = "apiVersion: v1\nkind: ResourceQuota\nmetadata: {name: team, namespace: apps}\nspec: {hard: {pods: 10, requests.cpu: 4000m}}\n"
	const live = `{"apiVersion":"v1","kind":"ResourceQuota","metadata":{"name":"team","namespace":"apps"},"spec":{"hard":{"pods":"%s","requests.cpu":"4"}}}`
	const path = "/api/v1/namespaces/apps/resourcequotas/team"

	if drifts := detectDriftOverHTTP(t, quota, path, fmt.Sprintf(live, "10")); len(drifts) != 0 {
		t.Fatalf("got drift %v, want none", drifts[0].Differences)
	}
	drifts := detectDriftOverHTTP(t, quota, path, fmt.Sprintf(live, "20"))
	want := []string{`spec.hard.pods: "20" (expected: 10)`}
	if len(drifts) != 1 || !reflect.DeepEqual(drifts[0].Differences, want) {
		t.Fatalf("got %+v, want differences %q", drifts, want)
	}
}
