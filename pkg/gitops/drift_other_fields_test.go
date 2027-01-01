package gitops

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func TestDetectDriftComparesFieldsOutsideSpecAndData(t *testing.T) {
	const (
		rbac        = "/apis/rbac.authorization.k8s.io/v1"
		clusterRole = "apiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRole\nmetadata: {name: reader}\n"
		liveRole    = `{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"reader"},"rules":%s}`
		readPods    = "rules:\n- {apiGroups: [''], resources: [pods], verbs: [get]}\n"
		binding     = "apiVersion: rbac.authorization.k8s.io/v1\nkind: RoleBinding\nmetadata: {name: devs, namespace: apps}\n" +
			"roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: dev}\nsubjects:\n- {kind: User, name: alice}\n"
		liveBinding = `{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"RoleBinding","metadata":{"name":"devs","namespace":"apps"},` +
			`"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"Role","name":"dev"},"subjects":[%s]}`
		alice    = `{"apiGroup":"rbac.authorization.k8s.io","kind":"User","name":"alice"}`
		mallory  = `{"apiGroup":"rbac.authorization.k8s.io","kind":"User","name":"mallory"}`
		priority = "apiVersion: scheduling.k8s.io/v1\nkind: PriorityClass\nmetadata: {name: high}\nvalue: 1000\n"
		livePrio = `{"apiVersion":"scheduling.k8s.io/v1","kind":"PriorityClass","metadata":{"name":"high"},"value":%s}`
	)
	rolePath, bindingPath := rbac+"/clusterroles/reader", rbac+"/namespaces/apps/rolebindings/devs"
	const priorityPath = "/apis/scheduling.k8s.io/v1/priorityclasses/high"

	tests := []struct {
		name string
		git  string
		path string
		live string
		want []string
	}{
		{"same rules", clusterRole + readPods, rolePath, fmt.Sprintf(liveRole, `[{"apiGroups":[""],"resources":["pods"],"verbs":["get"]}]`), nil},
		{
			"widened rules", clusterRole + readPods, rolePath,
			fmt.Sprintf(liveRole, `[{"apiGroups":[""],"resources":["pods"],"verbs":["*"]}]`),
			[]string{`rules[0].verbs[0]: "*" (expected: "get")`},
		},
		{"removed rules", clusterRole + readPods, rolePath, fmt.Sprintf(liveRole, "null"), []string{"rules: missing in cluster"}},
		{"empty rules served as null", clusterRole + "rules: []\n", rolePath, fmt.Sprintf(liveRole, "null"), nil},
		{
			"aggregated rules", clusterRole + "aggregationRule: {}\nrules: []\n", rolePath,
			fmt.Sprintf(liveRole, `[{"apiGroups":[""],"resources":["pods"],"verbs":["get"]}]`), nil,
		},
		{"same subject with defaulted apiGroup", binding, bindingPath, fmt.Sprintf(liveBinding, alice), nil},
		{"different subject", binding, bindingPath, fmt.Sprintf(liveBinding, mallory), []string{`subjects[0].name: "mallory" (expected: "alice")`}},
		{
			"extra subject", binding, bindingPath, fmt.Sprintf(liveBinding, alice+","+mallory),
			[]string{"subjects: [" + alice + "," + mallory + `] (expected: [{"kind":"User","name":"alice"}])`},
		},
		{"same number", priority, priorityPath, fmt.Sprintf(livePrio, "1000"), nil},
		{"different number", priority, priorityPath, fmt.Sprintf(livePrio, "5"), []string{"value: 5 (expected: 1000)"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var got []string
			for _, drift := range detectDriftOverHTTP(t, tt.git, tt.path, tt.live) {
				got = append(got, drift.Differences...)
			}
			if !reflect.DeepEqual(got, tt.want) {
				t.Fatalf("differences = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestDetectDriftSecrets(t *testing.T) {
	const live = `{"apiVersion":"v1","kind":"Secret","metadata":{"name":"db","namespace":"apps"},"data":{"password":"b2xk"}}` // "old"

	tests := []struct {
		name string
		git  string
		want []string
	}{
		{"same stringData", "stringData: {password: old}\n", nil},
		{"same data", "data: {password: b2xk}\n", nil},
		{"stringData overrides data", "data: {password: bmV3}\nstringData: {password: old}\n", nil},
		{"different stringData", "stringData: {password: new}\n", []string{"data.password: value differs (hidden)"}},
		{"different data", "data: {password: bmV3}\n", []string{"data.password: value differs (hidden)"}},
		{"missing key", "stringData: {password: old, user: admin}\n", []string{"data.user: missing in cluster"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			git := "apiVersion: v1\nkind: Secret\nmetadata: {name: db, namespace: apps}\n" + tt.git
			drifts := detectDriftOverHTTP(t, git, "/api/v1/namespaces/apps/secrets/db", live)
			if tt.want == nil {
				if len(drifts) != 0 {
					t.Fatalf("got drift %v, want none", drifts[0].Differences)
				}
				return
			}
			if len(drifts) != 1 || !reflect.DeepEqual(drifts[0].Differences, tt.want) {
				t.Fatalf("got %+v, want differences %q", drifts, tt.want)
			}
			dump := fmt.Sprintf("%+v", drifts[0])
			for _, value := range []string{"b2xk", "bmV3", "new"} {
				if strings.Contains(dump, value) {
					t.Fatalf("result exposes the Secret value %q: %s", value, dump)
				}
			}
		})
	}
}
