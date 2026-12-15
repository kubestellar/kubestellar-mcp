package mcp

import (
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
)

// This file pins the deploy server's half of the cross-server wire-parity
// contracts kubestellar-mcp#1643 unified: the alias semantics (duplicate
// registration, listing order, tools/list schema shape) and the registry's
// build-once behavior now match the ops server's, instead of each
// divergence being a separate two-site implementation found by accident.

// TestRegisterDeprecatedToolDuplicatePanics pins the unified
// duplicate-registration contract: registering the same old name twice
// panics, matching the ops server's handlers.Registry.RegisterDeprecated,
// where a duplicate would otherwise silently shadow one entry. The
// pre-#1643 deploy mirror was a map assignment that silently overwrote.
func TestRegisterDeprecatedToolDuplicatePanics(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{})
	server.RegisterDeprecatedTool("old_rollback", "helm_rollback", "v0.9.28", "v0.11.0")
	defer func() {
		r := recover()
		require.NotNil(t, r, "registering the same alias twice should panic")
		assert.Contains(t, r.(string), "registered twice")
	}()
	server.RegisterDeprecatedTool("old_rollback", "helm_uninstall", "v0.9.28", "v0.11.0")
}

// TestHandleListToolsAliasOrderIsRegistrationOrder pins the listing
// order: aliases appear in registration order (a slice), not Go map
// iteration order, which is randomized per response and broke the
// registry's own tools/list determinism the moment the first real alias
// landed (#1643; the ops server's slice-backed registry already listed
// in registration order). Two listings of the same server must agree.
func TestHandleListToolsAliasOrderIsRegistrationOrder(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{})
	server.RegisterDeprecatedTool("zzz_old", "helm_rollback", "v0.9.28", "v0.11.0")
	server.RegisterDeprecatedTool("aaa_older", "helm_uninstall", "v0.9.28", "v0.11.0")

	aliasOrder := func() []string {
		resp := server.handleListTools(&protocol.Request{JSONRPC: "2.0", ID: 1})
		require.NotNil(t, resp)
		payload := resp.Result.(map[string]interface{})
		tools := payload["tools"].([]map[string]interface{})
		var order []string
		for _, tool := range tools {
			name := tool["name"].(string)
			if strings.Contains(name, "_old") {
				order = append(order, name)
			}
		}
		return order
	}

	first := aliasOrder()
	// Registration order, not name order and not a randomized map order:
	// zzz_old was registered first and must list first.
	assert.Equal(t, []string{"zzz_old", "aaa_older"}, first)
	for i := 0; i < 10; i++ {
		assert.Equal(t, first, aliasOrder(), "tools/list alias order must be stable across responses")
	}
}

// TestHandleListToolsAliasSchemaIsBareObjectType pins the alias
// tools/list schema shape: the bare {"type":"object"} the ops server's
// registeredTools emits, without the empty "properties" key the pre-#1643
// deploy mirror emitted - the #1495/bcdb828 alias-schema divergence class
// (a package test caught the mismatch only by accident; nothing compared
// the two halves).
func TestHandleListToolsAliasSchemaIsBareObjectType(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{})
	server.RegisterDeprecatedTool("old_rollback", "helm_rollback", "v0.9.28", "v0.11.0")

	resp := server.handleListTools(&protocol.Request{JSONRPC: "2.0", ID: 1})
	require.NotNil(t, resp)
	payload := resp.Result.(map[string]interface{})
	tools := payload["tools"].([]map[string]interface{})

	for _, tool := range tools {
		if tool["name"] != "old_rollback" {
			continue
		}
		schema, ok := tool["inputSchema"].(map[string]interface{})
		require.True(t, ok, "alias inputSchema must be an object")
		assert.Equal(t, "object", schema["type"])
		_, hasProperties := schema["properties"]
		assert.False(t, hasProperties, "the alias schema must be the bare {\"type\":\"object\"} shape, matching the ops server's registeredTools")
		return
	}
	t.Fatal("alias old_rollback not found in tools/list")
}

// TestToolDefsBuiltOncePerServer pins the build-once registry
// (kubestellar-mcp#1643): the pre-#1643 behavior rebuilt every ToolDef
// and every nested schema map literal on each tools/call and each alias
// resolution (plus a fresh helm.Server/gitops.Server per call, doubled
// for alias calls). The cached slice must be returned by reference on
// every call after the first.
func TestToolDefsBuiltOncePerServer(t *testing.T) {
	server := newHelmTestServer(t, map[string]string{})

	first := server.toolDefs()
	require.NotEmpty(t, first)

	for i := 0; i < 3; i++ {
		again := server.toolDefs()
		require.Len(t, again, len(first))
		// Same backing array, not a rebuild: the once-guard returns the
		// cached slice itself.
		assert.Equal(t, fmt.Sprintf("%p", first), fmt.Sprintf("%p", again),
			"toolDefs must return the once-built registry, not a per-call rebuild")
	}
}
