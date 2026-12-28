# Build the manager binary
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine3.24@sha256:73ccbb50bd7aee45389a12248d61e76f144a841429551fd6208201b535b09868 AS builder
ARG TARGETOS
ARG TARGETARCH

WORKDIR /acm-workspace

# Copy the Go Modules manifests
COPY go.mod go.sum ./

# cache deps before building and copying source so that we don't need to re-download as much
# and so that source changes don't invalidate our downloaded layer
RUN go mod download

# Copy the go source
COPY . ./

# Build
RUN CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build -a -o manager main.go

# Use distroless as minimal base image to package the manager binary
# Refer to https://github.com/GoogleContainerTools/distroless for more details
FROM gcr.io/distroless/static:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5

WORKDIR /
COPY --chown=65532:65532 --from=builder /acm-workspace/manager .
COPY --chown=65532:65532 --from=builder /acm-workspace/application-connector.yaml .
COPY --chown=65532:65532 --from=builder /acm-workspace/application-connector-dependencies.yaml .
COPY --chown=65532:65532 --from=builder /acm-workspace/application-connector-optional.yaml .
USER 65532:65532

ENTRYPOINT ["/manager"]
