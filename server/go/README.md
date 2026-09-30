# Go backend

The backend uses **PostgreSQL exclusively**. SQLite files and previous development
saves are not imported, and there is no SQLite fallback. Start with an empty business
database, separate from Nakama. Admission, global players, domain journal, scheduler
and per-block records use validated PostgreSQL schemas within that database.

## Development and verification

```sh
docker run -d --name bsc-postgres-dev \
  -e POSTGRES_USER=bsc -e POSTGRES_PASSWORD=bsc-local-dev -e POSTGRES_DB=bsc \
  -p 127.0.0.1:55432:5432 postgres:18.6-alpine
export BSC_TEST_DATABASE_URL='postgresql://bsc:bsc-local-dev@127.0.0.1:55432/bsc?sslmode=disable'
# Required by live AdmissionService tests; point to an installed Godot 4.7.2.
export BSC_GAMEPLAY_GODOT='/path/to/godot'
export BSC_GAMEPLAY_PROJECT="$(pwd)"
cd server/go
go test ./...
go test -race ./... # requires a C compiler
go vet ./...
CGO_ENABLED=0 go build -trimpath -o bsc-backend ./cmd/bsc-backend
```

Tests use disposable schemas in the configured database. They fail if PostgreSQL
is missing; they do not silently skip persistence tests. The development password
above is only for the local test instance. Docker deployment generates separate
random credentials for the game database and Nakama.

Admission services with a domain journal now require a Godot rules worker. Set
`gameplay_godot` and `gameplay_project` in private configuration, or the environment
variables above. `gameplay_project` contains `scripts/simulation/gameplay_worker.gd`.
The admission Docker image includes a minimal worker project automatically.
Worker failure never falls back to Go rules. To run all migration checks, use
`python -m tools.verify_gameplay_migration --godot <executable>` from the project root.
Player transfers require the journal and player schemas in the same database;
`player_database` may select another schema, but not another PostgreSQL database.

Configuration `database` must be a `postgresql://` or `postgres://` URL. The optional
`search_path` parameter selects a single validated schema (default `bsc`). See
`config/admission.example.json`. Store credentials in private config files.
Multiblock admission derives `<base>_block_<block-hash>`, `<base>_domain`, and
`<base>_players`; scheduler uses a separate base and `<base>_registry`.

## Operations

Container diagnostics resolve credentials from `/run/secrets/admission_config`:

```sh
/app/bsc-backend active
/app/bsc-backend active --directory admission
/app/bsc-backend inspect --database players --query 'SELECT player,digest FROM player_records'
/app/bsc-backend replay --database domain --block grid-v1/3014/1212
```

`--database` accepts `admission`, `players`, `domain`, `block:<block-id>`, or an
explicit PostgreSQL URL. Set `BSC_ADMISSION_CONFIG` to change the private config
location. Inspection connections enforce PostgreSQL read-only transactions.
Use `pg_dump --format=custom` and `pg_restore` for backup and restore. The optional
`copy-database` CLI writes a new custom-format archive and requires `pg_dump` on
PATH; it does not copy schemas into another live installation.

## Contracts and limits

- PostgreSQL stores canonical snapshot/event text without JSONB re-encoding;
  hashes, request receipts and replay retain their exact byte contract.
- Journal changes and receipts commit in transactions. Namespace-scoped
  transaction locks serialize transaction writers across connections.
- Admission and scheduler ownership is still **single-process**. PostgreSQL alone
  does not make the orchestration layer safe for multiple active Go instances.
- Construction, production, medicine and defense execute in the Godot field
  executor. Menu, gathering and offline rules execute in a private Godot worker;
  Go authenticates, schedules and persists fenced snapshots. Frozen Go reducers
  remain only for historical replay and oracle fixtures. Formal player travel
  atomically splits/prepares then accepts/merges a portable profile, while the
  legacy player record provides session and position fencing. See
  [migration progress](../../docs/reference/architecture/GODOT_GAMEPLAY_MIGRATION.md).
- World preparation uses a bounded (64 KiB) authenticated resource summary,
  never a full decoded geometry map. World downloads relay the authoritative JSON
  bytes unchanged with a 64 MiB Content-Length bound, two concurrent slots and
  client-context cancellation. This keeps the admission container at 256 MiB even
  for dense 60 MiB city payloads; oversized/invalid framing fails closed, and a
  truncated stream remains a client transport error. Deploy the world summary
  endpoint before upgrading admission. See `world_http_test.go` for allocation,
  authentication, concurrency, cancellation and idempotent-genesis regressions.
- `Fault` is an expected protocol rejection. Internal HTTP errors are sanitized;
  both protocol rejection and internal failure roll back transactions.
- `Journal.Replay(..., true)` repairs a verified projection explicitly; the CLI
  `replay` command is read-only.
- The JSON rule vectors remain regression fixtures. Legacy database dumps and
  migration code are retired.
