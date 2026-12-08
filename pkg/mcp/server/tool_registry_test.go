package server

import (
	"fmt"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestFindToolHandler_ReturnsNilForUnknownTool(t *testing.T) {
	handler := findToolHandler("completely_nonexistent_tool_xyz")
	assert.Nil(t, handler, "findToolHandler should return nil for unknown tool names")
}

func TestRegisteredTools_ReturnsNonEmptyList(t *testing.T) {
	tools := registeredTools()
	require.NotEmpty(t, tools, "registeredTools() should return tools after init()")
}

func TestRegisteredTools_AllHaveNonEmptyName(t *testing.T) {
	tools := registeredTools()
	for i, tool := range tools {
		assert.NotEmpty(t, tool.Name, "tool at index %d has empty Name", i)
	}
}

func TestRegisteredTools_AllHaveDescription(t *testing.T) {
	tools := registeredTools()
	for _, tool := range tools {
		assert.NotEmpty(t, tool.Description, "tool %q has empty Description", tool.Name)
	}
}

func TestRegisteredTools_AllHaveHandler(t *testing.T) {
	for _, td := range toolRegistry.Defs() {
		assert.NotNil(t, td.Handler, "tool %q has nil handler", td.Schema.Name)
	}
}

func TestRegisteredTools_NoDuplicateNames(t *testing.T) {
	seen := make(map[string]int)
	for _, td := range toolRegistry.Defs() {
		seen[td.Schema.Name]++
	}
	for name, count := range seen {
		assert.Equal(t, 1, count, "tool %q is registered %d times (expected 1)", name, count)
	}
}

func TestFindToolHandler_ReturnsHandlerForKnownTool(t *testing.T) {
	// list_clusters is registered by tools_cluster_registry.go init()
	handler := findToolHandler("list_clusters")
	require.NotNil(t, handler, "findToolHandler should find 'list_clusters'")
}

func TestRegisteredTools_CountMatchesRegistry(t *testing.T) {
	tools := registeredTools()
	// registeredTools() serves every tool plus every deprecated alias
	// (the v1.0 deprecation cycle, kubestellar-mcp#1469): the old names
	// stay listed until their removal version, so the length identity is
	// defs + aliases, not defs alone.
	assert.Equal(t, len(toolRegistry.Defs())+len(toolRegistry.Aliases()), len(tools),
		"registeredTools() length should match toolRegistry defs plus aliases")
}

func TestRegisteredTools_InputSchemaHasObjectType(t *testing.T) {
	for _, td := range toolRegistry.Defs() {
		assert.Equal(t, "object", td.Schema.InputSchema.Type,
			"tool %q InputSchema.Type should be 'object'", td.Schema.Name)
	}
}

// TestRegisterDeprecatedTool pins the v1.0 deprecation-cycle registration
// seam (kubestellar-mcp#1469): RegisterDeprecatedTool binds an old name to
// a currently-registered tool's handler, the alias's entry in
// registeredTools() carries the deprecation notice naming the replacement,
// and dispatch through the old name returns the new name's result.
func TestRegisterDeprecatedTool(t *testing.T) {
	// Guard against the test mutating the package-level registry for
	// other tests: verify the alias afterwards but use a tool that is
	// definitely registered (list_clusters, pinned by
	// tools_registry_validation_test.go).
	RegisterDeprecatedTool("list_cluster", "list_clusters", "v0.9.27", "v0.11.0")

	handler := findToolHandler("list_cluster")
	require.NotNil(t, handler, "findToolHandler should resolve the deprecated alias")

	alias, ok := toolRegistry.Alias("list_cluster")
	require.True(t, ok, "Alias(list_cluster) should resolve after registration")
	assert.Equal(t, "list_clusters", alias.NewName)
	assert.Equal(t, "v0.9.27", alias.SinceVersion)
	assert.Equal(t, "v0.11.0", alias.RemovalVersion)

	// The alias appears in tools/list output with its notice.
	found := false
	for _, tool := range registeredTools() {
		if tool.Name == "list_cluster" {
			found = true
			assert.Contains(t, tool.Description, "DEPRECATED since v0.9.27")
			assert.Contains(t, tool.Description, "list_clusters")
			assert.Contains(t, tool.Description, "v0.11.0")
		}
	}
	assert.True(t, found, "registeredTools() should list the deprecated alias")
}

// TestRegisterDeprecatedToolUnknownTargetPins pins the fail-fast contract:
// an alias whose replacement names no registered tool panics at
// registration rather than dispatching nil at the first client call.
func TestRegisterDeprecatedToolUnknownTargetPins(t *testing.T) {
	defer func() {
		r := recover()
		require.NotNil(t, r, "RegisterDeprecatedTool with an unregistered target should panic")
		assert.Contains(t, fmt.Sprint(r), "not registered")
	}()
	RegisterDeprecatedTool("old_thing", "definitely_not_a_tool_xyz", "v0.9.27", "v0.11.0")
}
