package gitops

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"k8s.io/client-go/rest"
)

// detectDriftOverHTTP reads gitYAML with the manifest reader and compares it
// with liveJSON served at path, so both sides are decoded as in production.
func detectDriftOverHTTP(t *testing.T, gitYAML, path, liveJSON string) []DriftResult {
	t.Helper()

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path != path {
			w.WriteHeader(http.StatusNotFound)
			_, _ = w.Write([]byte(`{"kind":"Status","apiVersion":"v1","status":"Failure","reason":"NotFound","code":404}`))
			return
		}
		_, _ = w.Write([]byte(liveJSON))
	}))
	defer server.Close()

	manifests, err := NewManifestReader().ReadFromReader(strings.NewReader(gitYAML))
	if err != nil {
		t.Fatalf("ReadFromReader() unexpected error: %v", err)
	}
	detector, err := NewDriftDetector(&rest.Config{Host: server.URL})
	if err != nil {
		t.Fatalf("NewDriftDetector() unexpected error: %v", err)
	}
	drifts, err := detector.DetectDrift(context.Background(), manifests, "alpha")
	if err != nil {
		t.Fatalf("DetectDrift() unexpected error: %v", err)
	}
	return drifts
}

func TestDetectDriftComparesDeploymentsAsServed(t *testing.T) {
	const path = "/apis/apps/v1/namespaces/apps/deployments/web"
	const gitYAML = `
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: apps
spec:
  replicas: 3
  template:
    spec:
      containers:
      - name: web
        image: nginx:1.29
        ports:
        - containerPort: 80
`
	live := func(replicas, containers string) string {
		return `{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"web","namespace":"apps"},` +
			`"spec":{"replicas":` + replicas + `,"template":{"spec":{"containers":[` + containers + `]}}}}`
	}
	const defaulted = `{"name":"web","image":"nginx:1.29","imagePullPolicy":"IfNotPresent",` +
		`"terminationMessagePath":"/dev/termination-log","ports":[{"containerPort":80,"protocol":"TCP"}]}`

	tests := []struct {
		name     string
		live     string
		wantDiff string // empty means no drift
	}{
		{"same numbers and server defaults", live("3", defaulted), ""},
		{"different replicas", live("5", defaulted), "spec.replicas: 5 (expected: 3)"},
		{
			"different image",
			live("3", strings.Replace(defaulted, "nginx:1.29", "nginx:1.28", 1)),
			`spec.template.spec.containers[0].image: "nginx:1.28" (expected: "nginx:1.29")`,
		},
		{"extra container", live("3", defaulted+`,{"name":"sidecar","image":"proxy"}`), "spec.template.spec.containers: ["},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			drifts := detectDriftOverHTTP(t, gitYAML, path, tt.live)
			if tt.wantDiff == "" {
				if len(drifts) != 0 {
					t.Fatalf("got drift %v, want none", drifts[0].Differences)
				}
				return
			}
			if len(drifts) != 1 || len(drifts[0].Differences) != 1 {
				t.Fatalf("got %+v, want one drift with one difference", drifts)
			}
			assertContainsDiff(t, drifts[0].Differences, tt.wantDiff)
		})
	}
}

func TestReadFromReaderNumberTypes(t *testing.T) {
	manifests, err := NewManifestReader().ReadFromReader(strings.NewReader("kind: Demo\nspec: {whole: 3, fraction: 1.5}\n---\n---\nkind: Second\n"))
	if err != nil {
		t.Fatalf("ReadFromReader() unexpected error: %v", err)
	}
	if len(manifests) != 2 {
		t.Fatalf("got %d manifests, want 2 (empty documents skipped)", len(manifests))
	}
	if got, ok := manifests[0].Spec["whole"].(int64); !ok || got != 3 {
		t.Fatalf("whole = %#v, want int64(3)", manifests[0].Spec["whole"])
	}
	if got, ok := manifests[0].Spec["fraction"].(float64); !ok || got != 1.5 {
		t.Fatalf("fraction = %#v, want float64(1.5)", manifests[0].Spec["fraction"])
	}
}

func TestReadFromReaderRejectsNonObjectDocument(t *testing.T) {
	if _, err := NewManifestReader().ReadFromReader(strings.NewReader("- just\n- a list\n")); err == nil {
		t.Fatal("ReadFromReader() error = nil, want an error for a list document")
	}
}
