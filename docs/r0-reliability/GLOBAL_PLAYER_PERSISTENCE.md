# Global Player Persistence

Player saves are authoritative across all blocks in one admission deployment.
A block owns only a temporary simulation session, never a historical character copy.
This change requires matching Go admission and Godot server/client builds.

## Storage and Ownership

- `players.sqlite3`, beside the root admission database, is the world-wide store.
  Set `player_database` to override it. All multiblock admissions share this store.
  Separate game worlds must use separate player databases/state directories.
- `player_records` is keyed by the authenticated stable player ID. It contains
  `current_block_id`, terrain identity, motion state, `character`, monotonic
  `revision` and `writer_epoch`, plus the current block/generation/peer/session.
- `character` is reserved for portable character domain data. Current gameplay
  only persists motion; no inventory/health APIs are introduced by this change.
  Motion writes cannot overwrite character data.
- `player_deployments` carries the block generation and existing 20-second lease.
  Only the current global writer on a live deployment may write a player.
- `player_receipts` provides durable acquisition, batch-save and release retries.
  Acquisition receipts also serve as the durable transfer record (`transfer_id`).
- Block `checkpoints` retain only compatibility revision/sleep metadata and an
  empty `players` object. Historical payloads are migration input, not authority.
  Colony resources, residents, buildings and field journals remain block-owned.

The existing one-writer-process-per-state-directory rule still applies. Do not run
multiple admission processes against one global SQLite database. This is not a
multi-host consensus implementation.

## Join, Save and Leave

1. The target block is prepared and admission validates the authenticated identity,
   deployment, capacity, ticket and peer/session binding.
2. Redemption atomically acquires global player ownership and returns `player_save`.
   Another live block owning the player causes `player_already_active`.
3. Godot restores the global motion state on same-block reconnect. Crossing blocks
   uses the target's validated local spawn; it never resurrects a historical
   target-block position. Terrain changes also invalidate motion, not character data.
4. `POST /v1/internal/players/save` submits `generation`, `world`, `request_id`, and
   `players: {player_id: {revision, writer_epoch, state}}`. All entries commit in
   one transaction; the result contains per-player `revisions`.
5. Leave submits final motion and the same revision/writer fences through release.
   Saving the final state and revoking global ownership are one transaction.
   The local admission active flag is updated afterward as a recoverable projection.
6. The explicit leave button waits for the server's durable-release acknowledgement
   before returning to the map menu. Transport loss uses the same server release
   path. The runtime cache drops the player after release.
7. The next block may acquire only after release or expiry/invalidation of the old
   deployment lease. Every acquisition increments the global writer epoch.

Redemption retries are allowed only for the exact original ticket, peer and still
active session. Other-peer replay and replay after release remain rejected. A crash
between global acquisition and local admission commit leaves a fenced reservation:
retrying the same request completes it, or lease expiry allows recovery. A failed
Godot admission confirmation stops the server rather than renewing an orphaned
reservation indefinitely.

Batch saves and membership changes are single-flight in Godot. An ambiguous response
retries the exact payload/request ID; it never sends newer state at the same revision.
Late source-block writes cannot alter the new owner. A release receipt retried after
target arrival cannot revoke target ownership.

This implements menu-based leave/enter travel, not seamless boundary crossing.
It does not reserve a target or promise rollback to the source if the target fails.
The last global state remains durable; reacquisition resumes in the last assigned
block (using a safe spawn if no target motion was committed yet).

## Sleep and Recovery

A block can sleep only after sessions/tickets are drained and no global player
writer remains for that deployment. Field sleep retains its durable journal intent,
but no longer embeds player snapshots. A crash cannot roll a player back by waking
an old block checkpoint. Global records and receipts survive admission restarts;
restarting does not extend existing leases.

## Upgrade and Migration

1. Drain players and stop old block servers, admission and scheduler writers.
2. Back up the whole state directory, including SQLite WAL contents. Use the existing
   stopped-service `copy-database` workflow; copying only an individual block is no longer
   a complete player backup.
3. Deploy matching Go and Godot builds. Do not run old block writers with the new API:
   nonempty block checkpoint saves are rejected with `player_checkpoint_removed`.
4. On first startup the new store scans the root admission DB and multiblock
   `blocks/*.sqlite3` before serving requests. It verifies checkpoint hashes and
   validates player motion. Legacy pending field-sleep intents take precedence over
   the older checkpoint in that same block.
5. If a player appears in more than one historical block, startup fails with
   `legacy_player_location_conflict`. Explicitly select the authoritative location:

   ```json
   {
     "legacy_player_locations": {
       "authenticated-player-id": "grid-v1/6029/2424"
     }
   }
   ```

6. Migration archives all source payloads in `legacy_player_archive`, imports each
   player once, and records `block-checkpoints-v1` in `player_migrations` in one
   transaction. Source databases are not modified by migration. Later restarts
   never re-import stale block snapshots or overwrite live global records.

Do not delete `players.sqlite3` as a reset/repair operation while retaining old block
checkpoints: it would request a fresh legacy import. Backups and rollback must treat
the global store and block/domain databases as one deployment backup set.

## Verification

- `cd server/go && go test ./...` and `go vet ./...`
- `go test -race ./...` (requires a C compiler; Linux test-tools image works)
- GUT: `tests/godot/test_player_save.gd`, `test_block_checkpoint.gd`,
  `test_admission_recovery.gd`
- `python -m tools.verify_network_lifecycle --godot <godot> --profile local`
  uses isolated admission state and real Nakama/ENet, with periodic global saves.
  Add `--graceful-leave` to verify durable departure acknowledgement before re-entry.
- `python -m tools.verify_admission_live` checks real identity and retry fencing.
- `tools.backend_diagnostics.admission_state` reads player state from the global
  database. `player_revisions` are per-player; `block_revision` is sleep metadata.
  Its `revision` compatibility field is the maximum observed player revision, not
  a global monotonic sequence. Route and player reads are separate DB snapshots.

The global and block stores deliberately remain separate ownership domains. Future
inventory pickup/deposit features must add transactional or durable-idempotent
cross-domain commands; direct independent writes would not provide conservation.
