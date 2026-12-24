FROM golang:1.27.5-alpine@sha256:373193bcdbf03ded14f4fce730caddd5fd877bebf719d7829c50a75589e45c8d AS builder

WORKDIR /app

COPY go.mod go.sum ./
RUN go mod download

COPY . .

RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /kubestellar-ops ./cmd/kubestellar-ops

FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

RUN apk add --no-cache ca-certificates \
    && addgroup -g 65532 -S nonroot \
    && adduser -u 65532 -S nonroot -G nonroot

COPY --from=builder /kubestellar-ops /usr/local/bin/kubestellar-ops

# MCP Registry ownership verification label
# See: https://github.com/modelcontextprotocol/registry/blob/main/docs/modelcontextprotocol-io/package-types.mdx
LABEL io.modelcontextprotocol.server.name="io.github.kubestellar/kubestellar-mcp"

USER nonroot:nonroot

# The MCP server uses stdio transport (not HTTP), so a process-existence check
# is the appropriate image-level liveness signal: it catches the failure classes
# that remove the process (OOM kills, panics that terminate the process). It
# does NOT catch hangs - a hung process still exists, so pgrep keeps succeeding
# and the verdict stays healthy - nor panics recovered inside the server that
# leave it wedged but running. For those classes use the stdin/stdout
# connectivity check in runbooks/mcp-server-operations/
# container-health-metrics-and-telemetry.md (Container Health Verification), or
# the /healthz listener when the server is started with --metrics-addr.
# scripts/__tests__/dockerfile-healthcheck-doc-drift.test.sh pins this comment
# and the runbook's section together.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD pgrep -x kubestellar-ops > /dev/null || exit 1

ENTRYPOINT ["kubestellar-ops", "--mcp-server"]
