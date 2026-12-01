# Armada operator built from the upstream release tag with a current Go toolchain
# and dependency bumps (k8s#263). Upstream's published 0.8.1 image is built with
# go1.24.0 (stdlib critical CVE-2025-68121, ~25 stdlib highs) and grpc v1.65.0
# (critical CVE-2026-33186), plus stale x/net, x/text, otel/sdk and compress.
#
# Built as upstream builds it (.goreleaser.yaml: CGO off, cmd/main.go) and
# packaged as upstream packages it (scratch, binary at /armada-operator). The
# unit tests run during the build. Drop this image once an upstream release
# ships a current Go and these deps.
ARG OPERATOR_VERSION=0.8.1

FROM golang:1.27.4 AS build
ARG OPERATOR_VERSION
RUN git clone --depth 1 --branch v${OPERATOR_VERSION} https://github.com/armadaproject/armada-operator.git /src
WORKDIR /src
RUN go get google.golang.org/grpc@v1.85.0 \
      golang.org/x/net@v0.63.0 \
      golang.org/x/text@v0.44.0 \
      go.opentelemetry.io/otel/sdk@v1.47.0 \
      github.com/klauspost/compress@v1.20.5 \
 && go mod tidy \
 && go test ./internal/... \
 && CGO_ENABLED=0 go build -trimpath -o /armada-operator ./cmd/main.go

FROM scratch
COPY --from=build /armada-operator /
ENTRYPOINT ["/armada-operator"]
