package gitops

import (
	"context"
	"reflect"
	"testing"
)

// TestManifestSourceFullyValidated is the gitops-domain arm of the #1399
// option-B property gate (mirroring the helm domain's
// TestHelmInstallParamsFullyValidated): it reflection-enumerates every
// string field of ManifestSource and asserts that a rejection canary placed
// in that field is rejected by ReadFromGit before any git subprocess can
// act on attacker-chosen input.
//
// Which argv element each field reaches (manifest.go:125,
// `git clone --depth 1 --branch <branch> -- <repo> <tempdir>`):
//   - Repo   -> the URL argument after the "--" separator, guarded by
//     validateRepoURLWithSchemes (https-only in production, host must not
//     resolve to a blocked IP) plus the pre-exec revalidateRepoHost
//     DNS re-check
//   - Branch -> the value of --branch, guarded by validateBranchName
//     (leading '-' rejected, charset allowlist)
//   - Path   -> never reaches the git argv: it is joined inside the cloned
//     tempDir by resolveManifestPath, which rejects absolute paths and any
//     path that escapes the repository directory. It cannot inject a flag,
//     but it is still user-controlled filesystem access, so it gets a
//     traversal canary rather than an exemption.
//
// A NEW string field added to ManifestSource fails this test until a
// validator is wired in, which is the failure mode instance 6 of #1399
// exposed (a field added to a reviewed exec path with no gate noticing).
//
// Repo and Branch canaries are rejected before any network access, so those
// two arms are fully deterministic. The Path canary is only reachable after
// a successful clone, so that arm clones the established local file://
// fixture (makeLocalRepo, which skips when git is unavailable) instead of
// depending on the network.
func TestManifestSourceFullyValidated(t *testing.T) {
	// canaryFor returns the rejection canary for one field.
	canaryFor := func(field string) string {
		if field == "Repo" {
			// Non-https scheme is rejected before any DNS lookup or clone.
			return "file:///canary/local/read"
		}
		if field == "Branch" {
			return "--canary-flag-injection=1"
		}
		// Path: traversal that escapes the cloned tree.
		return "../../canary/escape"
	}

	sourceType := reflect.TypeOf(ManifestSource{})
	for i := 0; i < sourceType.NumField(); i++ {
		field := sourceType.Field(i)
		if field.Type.Kind() != reflect.String {
			continue
		}
		t.Run(field.Name, func(t *testing.T) {
			source := ManifestSource{
				Repo:   "https://github.com/kubestellar/canary.git",
				Path:   ".",
				Branch: "main",
			}
			canary := canaryFor(field.Name)
			reflect.ValueOf(&source).Elem().Field(i).SetString(canary)

			// The Repo/Branch canaries must be rejected by the production
			// https-only reader before any subprocess runs. The Path canary
			// cannot be: resolveManifestPath runs post-clone, so that arm
			// needs a real (local) clone below.
			if field.Name != "Path" {
				reader := NewManifestReader()
				t.Cleanup(reader.Cleanup)
				if _, err := reader.ReadFromGit(context.Background(), source); err == nil {
					t.Fatalf("ReadFromGit accepted field %s with canary %q: a new argv-bound ManifestSource field must be wired to a validator before it can pass this gate (#1399)", field.Name, canary)
				}
				return
			}

			// Path arm: clone the local fixture (file scheme allowed for
			// the fixture only, as every clone test in this package does),
			// then assert the traversal canary is rejected by
			// resolveManifestPath.
			if _, err := canaryLocalRepoPath(t, source); err == nil {
				t.Fatalf("ReadFromGit accepted a Path traversal canary %q: manifest reads escaped the cloned repository directory", canary)
			}
		})
	}
}

// canaryLocalRepoPath clones the shared local fixture with the supplied
// source's Path (the canary under test) and returns ReadFromGit's error.
func canaryLocalRepoPath(t *testing.T, source ManifestSource) ([]Manifest, error) {
	t.Helper()
	repoURL := makeLocalRepo(t, map[string]string{
		"cm.yaml": "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: c\n",
	})
	reader := NewManifestReaderWithSchemes(map[string]bool{"file": true})
	t.Cleanup(reader.Cleanup)
	source.Repo = repoURL
	source.Branch = "main"
	return reader.ReadFromGit(context.Background(), source)
}

// TestManifestSourceCanaryCounts asserts the canary sweep actually visited
// the string fields it exists to guard. If ManifestSource loses every
// string field, the property test above would silently stop testing
// anything; this companion fails so a human re-decides where the gate
// belongs instead of an empty loop passing green.
func TestManifestSourceCanaryCounts(t *testing.T) {
	sourceType := reflect.TypeOf(ManifestSource{})
	stringFields := 0
	for i := 0; i < sourceType.NumField(); i++ {
		if sourceType.Field(i).Type.Kind() == reflect.String {
			stringFields++
		}
	}
	if stringFields == 0 {
		t.Fatalf("ManifestSource has no string fields for the #1399 property test to sweep")
	}
}
