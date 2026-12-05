package tooldef

import (
	"reflect"
	"testing"
)

func TestDryRunProperty(t *testing.T) {
	got := DryRunProperty()
	want := map[string]interface{}{
		"type":        "boolean",
		"description": "Preview changes without applying",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("DryRunProperty() = %#v, want %#v", got, want)
	}
}

func TestClustersProperty(t *testing.T) {
	got := ClustersProperty("clusters where release exists")
	want := map[string]interface{}{
		"type":        "array",
		"items":       map[string]interface{}{"type": "string"},
		"description": "clusters where release exists",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("ClustersProperty(...) = %#v, want %#v", got, want)
	}

	// A different description must produce a different property value,
	// confirming the parameter is actually threaded through.
	other := ClustersProperty("all clusters")
	if reflect.DeepEqual(got, other) {
		t.Fatalf("ClustersProperty with different descriptions produced identical results")
	}
}

func TestStringProperty(t *testing.T) {
	got := StringProperty("a description")
	want := map[string]interface{}{
		"type":        "string",
		"description": "a description",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("StringProperty() = %#v, want %#v", got, want)
	}
}

func TestGitopsProperties(t *testing.T) {
	cases := []struct {
		name string
		got  map[string]interface{}
		want string
	}{
		{"RepoProperty", RepoProperty(), "Git repository URL"},
		{"PathProperty", PathProperty(), "Path within repo to manifests"},
		{"BranchProperty", BranchProperty(), "Git branch (default: main)"},
		{"ResourceNameProperty", ResourceNameProperty(), "Resource name"},
		{"AppNameProperty", AppNameProperty(), "App name"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			want := map[string]interface{}{
				"type":        "string",
				"description": tc.want,
			}
			if !reflect.DeepEqual(tc.got, want) {
				t.Fatalf("%s() = %#v, want %#v", tc.name, tc.got, want)
			}
		})
	}
}

func TestParameterizedProperties(t *testing.T) {
	// NamespaceProperty and ResourceKindProperty must thread their
	// description through, like ClustersProperty does.
	got := NamespaceProperty("Filter by namespace")
	want := map[string]interface{}{
		"type":        "string",
		"description": "Filter by namespace",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("NamespaceProperty() = %#v, want %#v", got, want)
	}

	got = ResourceKindProperty("Resource kind (e.g., Deployment, Service, Pod, Node)")
	want = map[string]interface{}{
		"type":        "string",
		"description": "Resource kind (e.g., Deployment, Service, Pod, Node)",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("ResourceKindProperty() = %#v, want %#v", got, want)
	}
}
