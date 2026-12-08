package mcp

import "github.com/kubestellar/kubestellar-mcp/pkg/deploy/mcp/tooldef"

// toolDefs returns every registered tool definition in the exact order
// clients should see them via tools/list. The order follows the domain
// grouping (app, deploy, gitops, helm, kubectl, kustomize, labels) so
// tools/list output stays byte-identical to the pre-refactor flat package.
// Use this slice (not map iteration) whenever tool order matters.
//
// Every sub-package returns []tooldef.ToolDef directly, so no per-domain
// conversion happens here; the *ToolDefs methods in the *_adapter.go files
// are pure wiring that bind each domain's dependencies to this *Server.
func (s *Server) toolDefs() []tooldef.ToolDef {
	var defs []tooldef.ToolDef
	defs = append(defs, s.appToolDefs()...)
	defs = append(defs, s.deployToolDefs()...)
	defs = append(defs, s.gitopsToolDefs()...)
	defs = append(defs, s.helmToolDefs()...)
	defs = append(defs, s.kubectlToolDefs()...)
	defs = append(defs, s.kustomizeToolDefs()...)
	defs = append(defs, s.labelToolDefs()...)
	return defs
}

// findToolDef looks up a tool definition by name for dispatch in
// handleToolCall. A name registered as a deprecated alias resolves to its
// replacement's definition (the v1.0 deprecation cycle,
// kubestellar-mcp#1469).
func (s *Server) findToolDef(name string) (tooldef.ToolDef, bool) {
	for _, d := range s.toolDefs() {
		if d.Name == name {
			return d, true
		}
	}
	if alias, ok := s.deprecatedAliases[name]; ok {
		return s.findToolDef(alias.NewName)
	}
	return tooldef.ToolDef{}, false
}

// RegisterDeprecatedTool registers oldName as a deprecated alias of the
// tool newName on this server, per the deprecation policy in
// docs/ARCHITECTURE.md (kubestellar-mcp#1469): the old name keeps
// dispatching to the replacement's handler and stays in tools/list
// (marked deprecated) until the removal version, while each call through
// it records the mcpserver_deprecated_tool_calls_total counter and emits a
// structured deprecation log line. Panics if newName is not a registered
// tool, so a typo'd migration target fails at registration rather than at
// the first client call.
func (s *Server) RegisterDeprecatedTool(oldName, newName, sinceVersion, removalVersion string) {
	if _, ok := s.findToolDef(newName); !ok {
		panic("mcp: RegisterDeprecatedTool(" + oldName + ", " + newName + "): " + newName + " is not a registered tool")
	}
	if s.deprecatedAliases == nil {
		s.deprecatedAliases = map[string]deprecatedAlias{}
	}
	s.deprecatedAliases[oldName] = deprecatedAlias{
		NewName:        newName,
		SinceVersion:   sinceVersion,
		RemovalVersion: removalVersion,
	}
}
