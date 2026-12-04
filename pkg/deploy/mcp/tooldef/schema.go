package tooldef

// DryRunProperty returns the standard "dry_run" boolean property shared by
// every tool that can preview changes before applying them. Before this
// helper existed, each domain's register.go re-declared this exact literal
// (same type, same description) independently, letting the wording drift
// across packages without any single place to fix it.
func DryRunProperty() map[string]interface{} {
	return map[string]interface{}{
		"type":        "boolean",
		"description": "Preview changes without applying",
	}
}

// ClustersProperty returns the standard "clusters" array-of-strings property
// shared by every multi-cluster tool, parameterized by description since
// different tools scope "not specified" differently (e.g. "all clusters"
// vs. "clusters where release exists").
func ClustersProperty(description string) map[string]interface{} {
	return map[string]interface{}{
		"type":        "array",
		"items":       map[string]interface{}{"type": "string"},
		"description": description,
	}
}

// StringProperty returns a plain string property with the given description.
// It is the base every other string-valued helper below builds on; before it
// existed each register.go re-declared the same two-key literal inline, so
// the only way to audit a wording was to read every site (issue #1418).
func StringProperty(description string) map[string]interface{} {
	return map[string]interface{}{
		"type":        "string",
		"description": description,
	}
}

// RepoProperty returns the standard gitops "repo" property: the URL of the
// git repository manifests are read from. All four gitops tools describe it
// identically; the "(e.g., ...)" hint that appeared on only one of the four
// sites is dropped so tools/list carries one wording (issue #1418).
func RepoProperty() map[string]interface{} {
	return StringProperty("Git repository URL")
}

// PathProperty returns the standard gitops "path" property: the path within
// the repository to the manifests. The "(e.g., production/)" hint that
// appeared on only one of four sites is dropped for the same reason as
// RepoProperty's (issue #1418).
func PathProperty() map[string]interface{} {
	return StringProperty("Path within repo to manifests")
}

// BranchProperty returns the standard gitops "branch" property. All sites
// already agreed on this wording.
func BranchProperty() map[string]interface{} {
	return StringProperty("Git branch (default: main)")
}

// NamespaceProperty returns a "namespace" property. Namespace is the most
// re-declared property in the deploy-server registries (13 sites, 9 distinct
// wordings at the time this helper was added), so the description stays a
// parameter: tools genuinely differ on whether the namespace is a filter,
// a target, or an override. Domains that share one rule should pass the
// same constant so the wording has one home (issue #1418).
func NamespaceProperty(description string) map[string]interface{} {
	return StringProperty(description)
}

// ResourceKindProperty returns a "kind" property whose description names the
// resource kinds a tool accepts. The description is a parameter because the
// deploy-server tools deliberately accept different kind sets (kubectl's
// broader surface vs labels' small mutation set); consolidating the wording
// does not change that. The enumerations themselves are the handlers'
// contract to keep honest (issue #1418).
func ResourceKindProperty(description string) map[string]interface{} {
	return StringProperty(description)
}

// ResourceNameProperty returns the standard "name" property for a resource
// being mutated or looked up.
func ResourceNameProperty() map[string]interface{} {
	return StringProperty("Resource name")
}

// AppNameProperty returns the standard "app" property. The long
// "matches label app=<name> or name contains <name>" wording that appeared
// on one of five sites is dropped in favor of the majority "App name"
// (issue #1418).
func AppNameProperty() map[string]interface{} {
	return StringProperty("App name")
}
