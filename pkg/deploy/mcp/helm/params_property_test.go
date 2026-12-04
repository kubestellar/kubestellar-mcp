package helm

import (
	"context"
	"reflect"
	"testing"
)

// TestHelmInstallParamsFullyValidated is the property gate the maintainer
// ruling on #1399 called for (option B): it reflection-enumerates EVERY
// string field of helmInstallParams and asserts that a flag-injection
// canary placed in that field is rejected by validateHelmInstallParams
// before any cluster is touched.
//
// Why reflection and not a hand-listed case per field: instance 6 of the
// #1399 class was exactly a field (version, later timeout) added to
// helmInstallParams with no validator and no test noticing. A hand-listed
// test inherits that gap; enumerating the struct's fields makes a NEW
// field fail this test the moment it is added, until a validator call for
// it is wired into validateHelmInstallParams.
//
// The canary is a leading-dash value ("--canary-flag-injection=1"): every
// argv-bound field must reject it, because helm would otherwise parse the
// value as a flag (see validateHelmIdentifier/validateHelmVersion/
// validateHelmTimeout/validateHelmSetKey, all of which reject a leading
// '-'). ValuesYAML is the one deliberate exception: it is piped via stdin
// (--values -), never as an argv element, so it cannot inject a flag; the
// test pins that exception by name so moving it to argv fails loudly here.
func TestHelmInstallParamsFullyValidated(t *testing.T) {
	// canaryFor returns the rejection canary for one params field. A field
	// that is exempt (stdin-only, or not argv-bound) is named here with the
	// reason; every other string field gets the flag-injection canary.
	canaryFor := func(field string) (canary string, exempt bool) {
		if field == "ValuesYAML" {
			// Piped to helm via stdin (--values -), never an argv element:
			// it cannot inject a flag. If ValuesYAML ever moves into argv,
			// this exemption becomes wrong and the test must fail instead.
			return "", true
		}
		return "--canary-flag-injection=1", false
	}

	paramsType := reflect.TypeOf(helmInstallParams{})
	for i := 0; i < paramsType.NumField(); i++ {
		field := paramsType.Field(i)
		if field.Type.Kind() != reflect.String {
			// []string (Clusters) and map values (Values) are covered below;
			// bool fields (Wait, DryRun) cannot inject argv text.
			continue
		}
		t.Run(field.Name, func(t *testing.T) {
			canary, exempt := canaryFor(field.Name)
			if exempt {
				t.Skipf("%s is stdin-only, not argv-bound; exemption pinned by name", field.Name)
			}

			params := helmInstallParams{
				ReleaseName: "demo",
				Chart:       "stable/nginx",
				Namespace:   "apps",
			}
			// Place the canary in THIS field; every other field keeps a
			// valid value so the only thing that can reject the params is
			// this field's validator.
			paramsValue := reflect.ValueOf(&params).Elem()
			paramsValue.Field(i).SetString(canary)

			if err := validateHelmInstallParams(params); err == nil {
				t.Fatalf("validateHelmInstallParams accepted field %s with flag-injection canary %q: a new argv-bound field must be wired to a validator before it can pass this gate (#1399)", field.Name, canary)
			}
		})
	}
}

// TestHelmInstallParamsCanaryCounts asserts the canary sweep actually
// visited the argv-bound string fields it exists to guard. If
// helmInstallParams loses every string field (rename, type change), the
// property test above would silently stop testing anything; this companion
// fails so a human re-decides where the gate belongs instead of an empty
// loop passing green.
func TestHelmInstallParamsCanaryCounts(t *testing.T) {
	paramsType := reflect.TypeOf(helmInstallParams{})
	argvBound := 0
	for i := 0; i < paramsType.NumField(); i++ {
		field := paramsType.Field(i)
		if field.Type.Kind() != reflect.String || field.Name == "ValuesYAML" {
			continue
		}
		argvBound++
	}
	if argvBound == 0 {
		t.Fatalf("helmInstallParams has no argv-bound string fields for the #1399 property test to sweep")
	}
}

// TestHelmInstallParamsSliceAndMapCanaries covers the non-plain-string
// fields whose ELEMENTS still reach the helm argv: Clusters ([]string,
// --kube-context) and Values (map[string]string, --set k=v). The reflection
// sweep above skips them by kind; this test gives them the same canary so
// they cannot become the next unvalidated argv element.
func TestHelmInstallParamsSliceAndMapCanaries(t *testing.T) {
	base := helmInstallParams{
		ReleaseName: "demo",
		Chart:       "stable/nginx",
		Namespace:   "apps",
	}

	clusterCanary := base
	clusterCanary.Clusters = []string{"--canary-flag-injection=1"}
	if err := validateHelmInstallParams(clusterCanary); err == nil {
		t.Fatalf("validateHelmInstallParams accepted a flag-injection canary in Clusters (--kube-context element)")
	}

	keyCanary := base
	keyCanary.Values = map[string]string{"--canary-key": "v"}
	if err := validateHelmInstallParams(keyCanary); err == nil {
		t.Fatalf("validateHelmInstallParams accepted a flag-injection canary as a --set key")
	}

	// A --set VALUE cannot start an argv element (it is joined as k=v and
	// passed after --set), but the joined string is still one argv element,
	// so the structural-character guard (validateHelmSetValue) is what
	// bounds it. Pin the newline/comma rejection so the join shape cannot
	// silently loosen.
	valueCanary := base
	valueCanary.Values = map[string]string{"replicas": "1,canary=true"}
	if err := validateHelmInstallParams(valueCanary); err == nil {
		t.Fatalf("validateHelmInstallParams accepted a comma-injection canary as a --set value")
	}
}

// TestHelmInstallParamsValidParamsPass is the false-positive guard for the
// sweep above: a fully valid params value must still pass
// validateHelmInstallParams. If a future validator rejects ordinary input,
// this test fails before any user-visible tool call does.
func TestHelmInstallParamsValidParamsPass(t *testing.T) {
	// validateHelmRepoURL resolves the repo hostname; stub the resolver so
	// the test asserts the validation logic only and makes no real DNS
	// call (the CI runner cannot resolve charts.example.com). This is the
	// same stub the repo's other validateHelmRepoURL tests use.
	setHelmMockResolver(t, func(_ string) ([]string, error) {
		return []string{"93.184.216.34"}, nil
	})

	params := helmInstallParams{
		ReleaseName: "demo",
		Chart:       "stable/nginx",
		Namespace:   "apps",
		Version:     "1.2.3",
		Repo:        "https://charts.example.com",
		Timeout:     "5m",
		Values:      map[string]string{"replicas": "2"},
		Clusters:    []string{"alpha"},
	}
	if err := validateHelmInstallParams(params); err != nil {
		t.Fatalf("validateHelmInstallParams rejected a fully valid params value: %v", err)
	}
}

// TestHelmReleaseRequestParamsValidated gives the shared
// prepareHelmReleaseRequest path (helm_rollback / helm_uninstall, #1317)
// the same argv-bound canary coverage: release_name and namespace are the
// two string fields that reach the helm argv from those requests, and
// clusters reach it as --kube-context elements.
func TestHelmReleaseRequestParamsValidated(t *testing.T) {
	s := &Server{}

	if _, _, err := s.prepareHelmReleaseRequest(context.Background(), "--canary-flag-injection=1", "apps", nil); err == nil {
		t.Fatalf("prepareHelmReleaseRequest accepted a flag-injection canary as release_name")
	}
	if _, _, err := s.prepareHelmReleaseRequest(context.Background(), "demo", "--canary-flag-injection=1", nil); err == nil {
		t.Fatalf("prepareHelmReleaseRequest accepted a flag-injection canary as namespace")
	}
	if _, _, err := s.prepareHelmReleaseRequest(context.Background(), "demo", "apps", []string{"--canary-flag-injection=1"}); err == nil {
		t.Fatalf("prepareHelmReleaseRequest accepted a flag-injection canary as a cluster (--kube-context element)")
	}

	// Sanity arm: a valid release request with explicit clusters must get
	// past every validation guard and return the caller's clusters
	// untouched (validation is the unit under test here; the
	// discovery-fallback path and its "not found in any cluster" error are
	// covered by TestHandleHelmUninstall_NoClustersHaveRelease against a
	// stub-backed server).
	namespace, clusters, err := s.prepareHelmReleaseRequest(context.Background(), "demo", "apps", []string{"alpha"})
	if err != nil {
		t.Fatalf("prepareHelmReleaseRequest rejected a valid release request: %v", err)
	}
	if namespace != "apps" {
		t.Fatalf("prepareHelmReleaseRequest namespace = %q, want %q", namespace, "apps")
	}
	if len(clusters) != 1 || clusters[0] != "alpha" {
		t.Fatalf("prepareHelmReleaseRequest clusters = %v, want [alpha]", clusters)
	}
}
