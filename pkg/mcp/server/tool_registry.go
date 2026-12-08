package server

import (
	"fmt"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/server/handlers"
)

// ToolHandler and ToolDef are the handler types shared with domain packages.
// They are aliases so registry files in this package keep compiling unchanged
// while domain code migrates to importing handlers directly.
type (
	ToolHandler = handlers.ToolHandler
	ToolDef     = handlers.ToolDef
)

// toolRegistry holds all registered tool definitions. Domain files register
// into it via init() or explicit registration functions.
var toolRegistry = handlers.NewRegistry()

// RegisterTool adds a tool definition to the package registry. Called from
// domain-specific files (tools_cluster_registry.go, tools_workloads_registry.go,
// etc.) during package initialization.
func RegisterTool(schema Tool, handler ToolHandler) {
	toolRegistry.Register(schema, handler)
}

// registeredTools returns all registered tool schemas.
func registeredTools() []Tool {
	return toolRegistry.Tools()
}

// findToolHandler looks up a handler by tool name. Returns nil if not found.
// A name registered as a deprecated alias resolves through here too.
func findToolHandler(name string) ToolHandler {
	return toolRegistry.Find(name)
}

// RegisterDeprecatedTool registers oldName as a deprecated alias of the
// currently-registered tool newName, per the deprecation policy in
// docs/ARCHITECTURE.md (kubestellar-mcp#1469): the old name keeps
// dispatching to the same handler and stays in tools/list (marked
// deprecated) until the removal version, while each call through it
// records the mcpserver_deprecated_tool_calls_total counter and emits a
// structured deprecation log line. Panics if newName has no registered
// handler, so a typo'd migration target fails at startup rather than at
// the first client call.
func RegisterDeprecatedTool(oldName, newName, sinceVersion, removalVersion string) {
	target := toolRegistry.Find(newName)
	if target == nil {
		panic("server: RegisterDeprecatedTool(" + oldName + ", " + newName + "): " + newName + " is not registered")
	}
	toolRegistry.RegisterDeprecated(oldName, newName, sinceVersion, removalVersion, target)
}

// registeredTools returns all registered tool schemas, with deprecated
// aliases appended after them so a client still sees (and can call) the
// old names until their removal version; each alias's description carries
// the deprecation notice and the replacement name.
func registeredTools() []Tool {
	tools := toolRegistry.Tools()
	for _, alias := range toolRegistry.Aliases() {
		tools = append(tools, Tool{
			Name: alias.OldName,
			Description: fmt.Sprintf("DEPRECATED since %s, removal planned for %s: use %q instead. ",
				alias.SinceVersion, alias.RemovalVersion, alias.NewName) +
				"Deprecated alias kept for the v1.0 deprecation cycle (docs/ARCHITECTURE.md); calls through it are counted in mcpserver_deprecated_tool_calls_total.",
			InputSchema: InputSchema{},
		})
	}
	return tools
}
