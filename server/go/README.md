# Go backend

Production admission, Docker scheduling and the existing global authority domain live here.
See [implementation, migration and operator guide](../../docs/reference/deployment/GO_BACKEND.md#go-backend).

```sh
go test ./...             # Includes frozen legacy SQLite/JSON fixtures; no Python needed
go test -race ./...       # Also requires a C compiler for Go's race detector
go vet ./...
CGO_ENABLED=0 go build -trimpath -o bsc-backend ./cmd/bsc-backend
```

The production executable does not call Python. Player persistence now uses an
independent world-wide store; see [global player storage and upgrade guide](../../docs/r0-reliability/GLOBAL_PLAYER_PERSISTENCE.md).
Block/domain journal contracts remain compatible; player-bearing block checkpoint
writes require the matching new Godot build. The retired Python authority services
and their CLI shims have been removed.
Their last implementation is preserved in Git commit `c817907`; fixed SQL/JSON fixtures
under `internal/backend/testdata/legacy-python` retain the old storage and rule contracts.
Python world-data services and operator scripts remain separate from this module.

## Conventions

- `Fault` is an expected protocol rejection; handlers recover it into status/error JSON.
  Internal errors are sanitized at HTTP boundaries. Database transactions roll back
  on both protocol rejection and internal failure.
- Each admission or scheduler instance serializes its own state transitions. The
  shared journal serializes commands and projects each command in one transaction.
  Only one service instance may own a writable state directory.
- JSON is decoded with `UseNumber`. Do not replace `canonical` with `json.Marshal`:
  historical hashes depend on Python-compatible float and Unicode representation.
- `rules.json` is embedded. Any economic rule change requires an explicit versioned
  migration; tests check its digest against the frozen legacy contract.
- `Journal.Replay(..., true)` is an explicit repair API for verified event chains.
  The operator `replay` command is deliberately **read-only**, not a repair command.
- Scheduler startup reconciliation never wakes an unrequested or sleeping block.
  Container mutation is limited to the configured owner, allocation and image.
- Keep credentials out of logs. Private HTTP remains restricted to the existing
  loopback / Docker-private deployment policy; this is not a public TLS gateway.
