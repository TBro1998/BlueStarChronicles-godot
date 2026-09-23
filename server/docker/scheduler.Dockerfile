FROM golang:1.27.1-bookworm@sha256:69a7b9788769bec032d238959b61854e9ae87f57be9029ec04e9885fabf99195 AS build
WORKDIR /src
COPY server/go/go.mod server/go/go.sum ./
RUN go mod download
COPY server/go/ ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /out/bsc-backend ./cmd/bsc-backend

FROM debian:bookworm-slim@sha256:3783cc01769c7b2b1b83a5c5ad96c815348e28ed7da68e2e3687004faa906251
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build /out/bsc-backend /app/bsc-backend
RUN mkdir /state
WORKDIR /app
HEALTHCHECK --interval=3s --timeout=2s --retries=3 CMD ["/app/bsc-backend", "health", "http://127.0.0.1:8770/health"]
ENTRYPOINT ["/app/bsc-backend", "scheduler", "--config", "/run/secrets/scheduler_config"]
