package handlers

import (
	"context"
	"testing"

	"github.com/kubestellar/kubestellar-mcp/pkg/mcp/protocol"
	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

func TestRegistry_RegisterFindTools(t *testing.T) {
	r := NewRegistry()
	if got := r.Find("missing"); got != nil {
		t.Fatal("Find on empty registry should return nil")
	}
	if got := r.Tools(); len(got) != 0 {
		t.Fatalf("Tools on empty registry = %d entries, want 0", len(got))
	}

	var called *Deps
	r.Register(protocol.Tool{Name: "alpha"}, func(_ context.Context, d *Deps, _ map[string]interface{}) (string, bool, metrics.ErrorKind) {
		called = d
		return "a", false, ""
	})
	r.Register(protocol.Tool{Name: "beta"}, func(context.Context, *Deps, map[string]interface{}) (string, bool, metrics.ErrorKind) {
		return "b", true, metrics.ErrorKindK8sAPI
	})

	tools := r.Tools()
	if len(tools) != 2 || tools[0].Name != "alpha" || tools[1].Name != "beta" {
		t.Fatalf("Tools() = %v, want [alpha beta] in registration order", tools)
	}

	deps := &Deps{Kubeconfig: "kc"}
	h := r.Find("alpha")
	if h == nil {
		t.Fatal("Find(alpha) returned nil")
	}
	if res, isErr, kind := h(context.Background(), deps, nil); res != "a" || isErr || kind != "" {
		t.Fatalf("alpha handler = (%q, %v, %q), want (a, false, \"\")", res, isErr, kind)
	}
	if called != deps {
		t.Fatal("handler did not receive the Deps passed to it")
	}
	if res, isErr, kind := r.Find("beta")(context.Background(), deps, nil); res != "b" || !isErr || kind != metrics.ErrorKindK8sAPI {
		t.Fatalf("beta handler = (%q, %v, %q), want (b, true, k8s_api)", res, isErr, kind)
	}
	if r.Find("gamma") != nil {
		t.Fatal("Find(gamma) should return nil")
	}
}

func TestRegistry_DefsReturnsCopy(t *testing.T) {
	r := NewRegistry()
	r.Register(protocol.Tool{Name: "alpha"}, nil)

	defs := r.Defs()
	if len(defs) != 1 || defs[0].Schema.Name != "alpha" {
		t.Fatalf("Defs() = %v, want single alpha entry", defs)
	}
	defs[0].Schema.Name = "mutated"
	if r.Tools()[0].Name != "alpha" {
		t.Fatal("mutating Defs() result must not affect the registry")
	}
}

// TestRegistry_RegisterDeprecatedAlias pins the v1.0 deprecation-cycle
// mechanism (kubestellar-mcp#1469): an old name registered as a deprecated
// alias resolves through Find to the tool's handler, is reported by
// Alias/Aliases with its migration metadata, and a duplicate registration
// of the same old name panics instead of silently shadowing.
func TestRegistry_RegisterDeprecatedAlias(t *testing.T) {
	r := NewRegistry()
	var calls int
	r.Register(protocol.Tool{Name: "get_roles"}, func(context.Context, *Deps, map[string]interface{}) (string, bool, metrics.ErrorKind) {
		calls++
		return "roles", false, ""
	})

	if _, ok := r.Alias("get_role"); ok {
		t.Fatal("Alias(get_role) should not resolve before registration")
	}

	r.RegisterDeprecated("get_role", "get_roles", "v0.9.27", "v0.11.0",
		func(ctx context.Context, d *Deps, args map[string]interface{}) (string, bool, metrics.ErrorKind) {
			return r.Find("get_roles")(ctx, d, args)
		})

	h := r.Find("get_role")
	if h == nil {
		t.Fatal("Find(get_role) returned nil after alias registration")
	}
	if res, isErr, kind := h(context.Background(), &Deps{}, nil); res != "roles" || isErr || kind != "" || calls != 1 {
		t.Fatalf("alias handler = (%q, %v, %q), underlying calls = %d; want (roles, false, \"\", 1)", res, isErr, kind, calls)
	}

	alias, ok := r.Alias("get_role")
	if !ok {
		t.Fatal("Alias(get_role) should resolve after registration")
	}
	if alias.OldName != "get_role" || alias.NewName != "get_roles" ||
		alias.SinceVersion != "v0.9.27" || alias.RemovalVersion != "v0.11.0" {
		t.Fatalf("alias record = %+v; want old=get_role new=get_roles since=v0.9.27 removal=v0.11.0", alias)
	}
	if alias.Handler == nil {
		t.Fatal("alias record should carry the handler")
	}

	aliases := r.Aliases()
	if len(aliases) != 1 || aliases[0].OldName != "get_role" {
		t.Fatalf("Aliases() = %+v; want single get_role entry", aliases)
	}

	// Find on a name that is neither a tool nor an alias still fails.
	if r.Find("get_rolez") != nil {
		t.Fatal("Find(get_rolez) should return nil")
	}

	// A second alias with the same old name must panic, not shadow.
	defer func() {
		if recover() == nil {
			t.Fatal("re-registering the same alias should panic")
		}
	}()
	r.RegisterDeprecated("get_role", "get_roles", "v0.9.27", "v0.11.0", nil)
}

// TestRegistry_AliasesReturnsCopy guards against Aliases() handing out the
// internal slice: mutating the returned record must not change what
// Alias() reports.
func TestRegistry_AliasesReturnsCopy(t *testing.T) {
	r := NewRegistry()
	r.Register(protocol.Tool{Name: "alpha"}, nil)
	r.RegisterDeprecated("old_alpha", "alpha", "v0.9.27", "v0.11.0", nil)

	aliases := r.Aliases()
	aliases[0].NewName = "mutated"
	if got, _ := r.Alias("old_alpha"); got.NewName != "alpha" {
		t.Fatalf("mutating Aliases() result changed the registry: %+v", got)
	}
}
