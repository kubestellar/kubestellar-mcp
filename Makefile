# kubestellar-mcp Makefile

MODULE := github.com/kubestellar/kubestellar-mcp
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo "dev")
BUILD_DATE := $(shell date -u +"%Y-%m-%dT%H:%M:%SZ")
GIT_COMMIT := $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")

LDFLAGS := -s -w \
	-X $(MODULE)/internal/version.Version=$(VERSION) \
	-X $(MODULE)/internal/version.BuildDate=$(BUILD_DATE) \
	-X $(MODULE)/internal/version.GitCommit=$(GIT_COMMIT)

GO := go
GOOS ?= $(shell go env GOOS)
GOARCH ?= $(shell go env GOARCH)

.PHONY: all build build-ops build-deploy clean test test-integration test-shell install lint duplication-check

all: build

build: build-ops build-deploy

build-ops:
	CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-ops ./cmd/kubestellar-ops

build-deploy:
	CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-deploy ./cmd/kubestellar-deploy

build-all: build-ops-all build-deploy-all

build-ops-all:
	GOOS=linux GOARCH=amd64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-ops-linux-amd64 ./cmd/kubestellar-ops
	GOOS=linux GOARCH=arm64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-ops-linux-arm64 ./cmd/kubestellar-ops
	GOOS=darwin GOARCH=amd64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-ops-darwin-amd64 ./cmd/kubestellar-ops
	GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-ops-darwin-arm64 ./cmd/kubestellar-ops

build-deploy-all:
	GOOS=linux GOARCH=amd64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-deploy-linux-amd64 ./cmd/kubestellar-deploy
	GOOS=linux GOARCH=arm64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-deploy-linux-arm64 ./cmd/kubestellar-deploy
	GOOS=darwin GOARCH=amd64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-deploy-darwin-amd64 ./cmd/kubestellar-deploy
	GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 $(GO) build -ldflags="$(LDFLAGS)" -o bin/kubestellar-deploy-darwin-arm64 ./cmd/kubestellar-deploy

clean:
	rm -rf bin/

test:
	$(GO) test -v ./...

# -race matches the unit suite's build-test.yml invocation so the suite
# that runs the two servers' concurrent wire loops (Run + writeMu
# serialization, the os.Pipe stdio swap's drain goroutine, the real
# multicluster fan-out) is instrumented too: #631/#857 were both
# production races the race detector caught only because a unit test
# happened to drive the same interleaving (kubestellar-mcp#1745). Needs
# CGO_ENABLED=1 (the detector uses cgo); GH runners and dev boxes have
# gcc, the same requirement the unit suite's -race already carries.
test-integration:
	$(GO) test -tags integration -v -race -coverprofile=integration-coverage.out -coverpkg=./... ./test/integration/...

test-shell:
	./scripts/run_shell_tests.sh

install: build
	cp bin/kubestellar-ops $(GOPATH)/bin/
	cp bin/kubestellar-deploy $(GOPATH)/bin/

lint:
	golangci-lint run ./...

# Exact-version pin (kubestellar/console#25319 ruling, the kubestellar-mcp
# instance): `npx --yes jscpd` resolves whatever the registry serves as
# latest at run time and executes it inside the build-test.yml
# duplication-check job, and this repository has no package.json or
# lockfile at all, so nothing else constrains the version. Pinning keeps
# both the supply chain and the clone verdict reproducible against the
# committed .jscpd.json threshold (4.5%). The same pin already landed on
# the siblings: console JSCPD_VERSION := 5.4.3 (#25375),
# console-marketplace 5.4.3 (#1085), homebrew-tap 5.4.2. Bump
# deliberately, re-checking the threshold in the same PR. The pin test in
# scripts/__tests__/makefile-jscpd-pin.test.sh holds this form.
JSCPD_VERSION := 5.4.3

duplication-check:
	npx --yes jscpd@$(JSCPD_VERSION) --config .jscpd.json

.PHONY: dashboard-lint
dashboard-lint:
	@fail=0; \
	for f in docs/dashboards/*.json; do \
		echo "checking $$f"; \
		if ! jq empty "$$f" >/dev/null 2>&1; then \
			echo "  invalid JSON: $$f"; fail=1; continue; \
		fi; \
		if [ "$$(jq 'has("title")' "$$f")" != "true" ]; then \
			echo "  missing \"title\": $$f"; fail=1; \
		fi; \
		if [ "$$(jq 'has("panels")' "$$f")" != "true" ]; then \
			echo "  missing \"panels\": $$f"; fail=1; \
		fi; \
		if [ -n "$$(jq -r '.panels[] | select(has("datasource") | not) | .title' "$$f")" ]; then \
			echo "  panel(s) missing \"datasource\" (they ignore the dashboard's datasource variable and fall back to the workspace default): $$f"; \
			jq -r '.panels[] | select(has("datasource") | not) | "    " + .title' "$$f"; \
			fail=1; \
		fi; \
	done; \
	exit $$fail

.PHONY: alert-lint
alert-lint:
	@fail=0; \
	for f in docs/alerts/*.yaml; do \
		echo "checking $$f"; \
		if ! python3 -c "import sys, yaml; yaml.safe_load(open(sys.argv[1]))" "$$f" >/dev/null 2>&1; then \
			echo "  invalid YAML: $$f"; fail=1; continue; \
		fi; \
		if ! python3 -c "import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); sys.exit(0 if d.get('spec', {}).get('groups') else 1)" "$$f"; then \
			echo "  missing spec.groups: $$f"; fail=1; \
		fi; \
	done; \
	if [ $$fail -ne 0 ]; then exit $$fail; fi; \
	echo "checking runbook anchors referenced from docs/alerts/*.yaml"; \
	python3 scripts/check-runbook-anchors.py || fail=1; \
	exit $$fail

.PHONY: docs-check
docs-check:
	# Source-driven docs-coverage gate (kubestellar-mcp#1400, Option A):
	# the tool names are read from the Go registration sites, so a tool
	# added/renamed/removed without updating README.md or docs/index.md
	# fails here instead of shipping a stale Features table.
	python3 scripts/check_docs_tool_coverage.py
	# Generated tool-schema reference drift gate (kubestellar-mcp#1492):
	# docs/tool-schemas.md is generated from the same registration sites,
	# so a parameter added/renamed/retyped without regenerating the
	# reference fails here instead of shipping a stale contract page.
	python3 scripts/generate_tool_schemas.py --check

.PHONY: shell-lint
shell-lint:
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck not found: https://github.com/koalaman/shellcheck#installing"; exit 1; }
	# --severity=warning: these scripts gate the coverage ratchet CI relies
	# on (kubestellar-mcp#802), so this must catch real bugs (warning and
	# above); style/info-level nits (e.g. SC2016 on an intentionally
	# single-quoted sed literal) are not worth failing the build over.
	shellcheck --severity=warning scripts/*.sh scripts/lib/startup-failure-patrol-modes/*.sh scripts/__tests__/*.sh

.PHONY: help
help:
	@echo "Available targets:"
	@echo "  build         - Build both binaries for current platform"
	@echo "  build-ops     - Build kubestellar-ops for current platform"
	@echo "  build-deploy  - Build kubestellar-deploy for current platform"
	@echo "  build-all     - Build all binaries for all platforms"
	@echo "  clean         - Remove build artifacts"
	@echo "  test          - Run tests"
	@echo "  test-integration - Run envtest-based integration suite (test/integration/)"
	@echo "  test-shell    - Run shell tests in scripts/__tests__/ via scripts/run_shell_tests.sh"
	@echo "  install       - Install to GOPATH/bin"
	@echo "  lint          - Run linter"
	@echo "  dashboard-lint - Validate docs/dashboards/*.json syntax and required fields"
	@echo "  alert-lint    - Validate docs/alerts/*.yaml syntax and required fields"
	@echo "  docs-check    - Verify README/docs/index tool tables and docs/tool-schemas.md match the registered MCP tools"
	@echo "  shell-lint    - Run shellcheck over scripts/*.sh and scripts/__tests__/*.sh"
