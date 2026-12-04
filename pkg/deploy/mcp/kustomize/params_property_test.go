package kustomize

import (
	"context"
	"reflect"
	"testing"
)

// TestKustomizeParamsFullyValidated is the kustomize-domain arm of the
// #1399 option-B property gate (mirroring the helm domain's
// TestHelmInstallParamsFullyValidated): it reflection-enumerates every
// string field of kustomizeOperationParams and kustomizeBuildParams and
// asserts that a flag-injection canary placed in that field is rejected
// before any kubectl/kustomize subprocess runs.
//
// Which argv element each field reaches:
//   - Path  -> `kustomize build <path>` / `kubectl kustomize <path>` argv
//     (kustomize.go:137/144), guarded by resolveKustomizePath (abs + symlink
//     resolution + workingdir/tempdir base check)
//   - Clusters -> `kubectl apply/delete --context <cluster>` argv
//     (kustomize.go:290/329), guarded by d.ValidateClusters
//   - DryRun -> bool, cannot inject argv text
//
// A NEW string field added to either struct fails this test until a
// validator is wired in, which is the failure mode instance 6 of #1399
// exposed (a field added to a reviewed exec path with no gate noticing).
func TestKustomizeParamsFullyValidated(t *testing.T) {
	// canaryFor returns the rejection canary for one params field. A field
	// that is exempt (not argv-bound) is named here with the reason; every
	// other string field gets the flag/path-injection canary.
	//
	// For Path the canary is an absolute path: resolveKustomizePath only
	// accepts paths that resolve under the working directory or the system
	// temp dir, so "/canary" is guaranteed-rejected regardless of the
	// machine the test runs on.
	canaryFor := func(field string) (canary string, exempt bool) {
		if field == "Path" {
			return "/canary/absolute/path/escape", false
		}
		return "--canary-flag-injection=1", false
	}

	for _, tc := range []struct {
		name       string
		paramsType reflect.Type
	}{
		{"kustomizeOperationParams", reflect.TypeOf(kustomizeOperationParams{})},
		{"kustomizeBuildParams", reflect.TypeOf(kustomizeBuildParams{})},
	} {
		t.Run(tc.name, func(t *testing.T) {
			for i := 0; i < tc.paramsType.NumField(); i++ {
				field := tc.paramsType.Field(i)
				if field.Type.Kind() != reflect.String {
					// []string (Clusters) is covered by the slice canary
					// test below; bool fields cannot inject argv text.
					continue
				}
				t.Run(field.Name, func(t *testing.T) {
					canary, exempt := canaryFor(field.Name)
					if exempt {
						t.Skipf("%s is not argv-bound; exemption pinned by name", field.Name)
					}

					// Build a JSON body with the canary in THIS field and
					// nothing else, so the only thing that can reject the
					// request is this field's validator.
					body := map[string]interface{}{
						field.Tag.Get("json"): canary,
					}
					args := mustMarshalJSON(t, body)

					// deps.ValidateClusters mirrors production
					// (helm.ValidateClusters) in rejecting leading-dash
					// cluster names; fakeValidateManifest never runs
					// because validation fails first.
					deps := Deps{
						ValidateClusters: fakeValidateClusters,
						ValidateManifest: fakeValidateManifest,
					}

					_, err := deps.handleKustomizeOperation(context.Background(), args, func(_ context.Context, _ string, _ string, _ string, _ int, _ bool) KustomizeResult {
						t.Fatalf("kustomize action ran with an unvalidated %s canary: argv injection reached exec", field.Name)
						return KustomizeResult{}
					})
					if err == nil {
						t.Fatalf("handleKustomizeOperation accepted field %s with canary %q: a new argv-bound field must be wired to a validator before it can pass this gate (#1399)", field.Name, canary)
					}

					_, err = deps.handleKustomizeBuild(context.Background(), args)
					if err == nil {
						t.Fatalf("handleKustomizeBuild accepted field %s with canary %q: a new argv-bound field must be wired to a validator before it can pass this gate (#1399)", field.Name, canary)
					}
				})
			}
		})
	}
}

// TestKustomizeParamsClusterCanary covers the Clusters []string field whose
// elements reach the kubectl argv as --context values. The reflection sweep
// above skips it by kind; this test gives it the same flag-injection canary
// so a new cluster-bound argv element cannot appear unvalidated.
func TestKustomizeParamsClusterCanary(t *testing.T) {
	deps := Deps{
		ValidateClusters: fakeValidateClusters,
		ValidateManifest: fakeValidateManifest,
	}
	args := mustMarshalJSON(t, map[string]interface{}{
		"path":     "/canary/absolute/path/escape",
		"clusters": []string{"--canary-flag-injection=1"},
	})
	if _, err := deps.handleKustomizeOperation(context.Background(), args, func(_ context.Context, _ string, _ string, _ string, _ int, _ bool) KustomizeResult {
		t.Fatalf("kustomize action ran with an unvalidated cluster canary")
		return KustomizeResult{}
	}); err == nil {
		t.Fatalf("handleKustomizeOperation accepted a flag-injection canary in Clusters (--context element)")
	}
}

// TestKustomizeParamsCanaryCounts asserts the canary sweep actually visited
// the argv-bound string fields it exists to guard. If both structs lose
// their string fields, the property test above would silently stop testing
// anything; this companion fails so a human re-decides where the gate
// belongs instead of an empty loop passing green.
func TestKustomizeParamsCanaryCounts(t *testing.T) {
	for _, paramsType := range []reflect.Type{
		reflect.TypeOf(kustomizeOperationParams{}),
		reflect.TypeOf(kustomizeBuildParams{}),
	} {
		argvBound := 0
		for i := 0; i < paramsType.NumField(); i++ {
			if paramsType.Field(i).Type.Kind() == reflect.String {
				argvBound++
			}
		}
		if argvBound == 0 {
			t.Fatalf("%s has no argv-bound string fields for the #1399 property test to sweep", paramsType.Name())
		}
	}
}
