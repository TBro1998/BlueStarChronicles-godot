package backend

import (
	"context"
	"database/sql"
	"sort"
	"time"
)

// Asset snapshots are opaque consistent units, not item balances. The dedicated
// server owns gameplay validation. This protocol is opt-in until all gameplay
// callers have migrated; enabling it alone must not move existing inventories.
func (p *PlayerStore) initAssets() {
	exec(p.DB, `CREATE TABLE IF NOT EXISTS asset_snapshots(
 asset TEXT PRIMARY KEY, payload TEXT NOT NULL, digest TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS asset_receipts(
 asset TEXT NOT NULL, request_id TEXT NOT NULL, request_hash TEXT NOT NULL,
 result TEXT NOT NULL, PRIMARY KEY(asset,request_id));
 CREATE TABLE IF NOT EXISTS asset_transfers(
 asset TEXT NOT NULL, transfer_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(asset,transfer_id));`)
}

func assetRead(db DB, id string) M {
	var raw, h string
	err := db.QueryRow("SELECT payload,digest FROM asset_snapshots WHERE asset=?", id).Scan(&raw, &h)
	if err == sql.ErrNoRows {
		return nil
	}
	must(err)
	require(hash(raw) == h, "asset_snapshot_corrupt")
	return obj(decode([]byte(raw)))
}
func assetPut(db DB, id string, state M) {
	raw := canonical(state)
	exec(db, "INSERT INTO asset_snapshots VALUES(?,?,?) ON CONFLICT(asset) DO UPDATE SET payload=excluded.payload,digest=excluded.digest", id, raw, hash(raw))
}
func assetLive(db DB, block, generation string, at float64) bool {
	var saved string
	var lease float64
	err := db.QueryRow("SELECT generation,lease FROM player_deployments WHERE block=? FOR SHARE", block).Scan(&saved, &lease)
	if err == sql.ErrNoRows {
		return false
	}
	must(err)
	return saved == generation && lease > at
}
func assetWriter(db DB, state M, block, generation string, d M, at float64) {
	require(state != nil && state["owner"] == block && state["generation"] == generation && assetLive(db, block, generation, at), "asset_writer_fenced")
	require(integer(d["writer_epoch"]) && n(d["writer_epoch"]) == n(state["writer_epoch"]), "asset_writer_fenced")
	require(integer(d["revision"]) && n(d["revision"]) == n(state["revision"]), "asset_revision_conflict")
}
func assetPayload(d M) any {
	require(integer(d["schema"]) && n(d["schema"]) > 0, "asset_schema_required")
	_, ok := d["snapshot"].(map[string]any)
	require(ok, "asset_snapshot_required")
	return clone(d["snapshot"])
}

// Asset performs a single durable transition. A per-asset database lock covers
// ownership, frozen state and receipts, allowing unrelated assets to commit in
// parallel. Receipt replay includes CURRENT ownership, never stale activation.
func (p *PlayerStore) Asset(action, block, generation string, d M, at float64) M {
	started := time.Now()
	id := identifier(d["asset_id"])
	var response M
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	tx, err := p.DB.BeginTx(ctx, nil)
	must(err)
	defer tx.Rollback()
	db := databaseTx{tx}
	locks := []string{id}
	if action == "split" || action == "merge" {
		other := identifier(d["other_asset_id"])
		require(other != id, "asset_same_unit")
		locks = append(locks, other)
	}
	sort.Strings(locks)
	for _, lock := range locks {
		exec(db, "SELECT pg_advisory_xact_lock(hashtextextended(current_schema() || ':asset:' || ?, 0))", lock)
	}
	state := assetRead(db, id)
	require(assetLive(db, block, generation, at), "asset_writer_fenced")
	if action == "transfer" {
		transferID := identifier(d["transfer_id"])
		var raw string
		err := db.QueryRow("SELECT payload FROM asset_transfers WHERE asset=? AND transfer_id=?", id, transferID).Scan(&raw)
		require(err != sql.ErrNoRows, "asset_transfer_missing")
		must(err)
		transfer := obj(decode([]byte(raw)))
		require(transfer["source"] == block || transfer["target"] == block, "asset_access_denied")
		response = M{"transfer": transfer, "owner": state["owner"], "revision": state["revision"], "status": state["status"]}
	} else if action == "read" {
		require(state != nil, "asset_missing")
		require(state["owner"] == block || obj(state["transfer"])["target"] == block || obj(state["transfer"])["source"] == block, "asset_access_denied")
		response = M{"state": state}
	} else {
		requestID := identifier(d["request_id"])
		requestHash := digest(M{"action": action, "block": block, "generation": generation, "request": d})
		var oldHash, raw string
		err = db.QueryRow("SELECT request_hash,result FROM asset_receipts WHERE asset=? AND request_id=?", id, requestID).Scan(&oldHash, &raw)
		if err == nil {
			require(oldHash == requestHash, "asset_request_conflict")
			response = M{"receipt": decode([]byte(raw)), "state": state, "replayed": true}
		} else {
			require(err == sql.ErrNoRows, "asset_receipt_error")
			switch action {
			case "create":
				require(state == nil, "asset_exists")
				state = M{"owner": block, "generation": generation, "writer_epoch": 1, "revision": 1, "status": "active", "schema": d["schema"], "snapshot": assetPayload(d)}
			case "split", "merge":
				assetWriter(db, state, block, generation, d, at)
				require(state["status"] == "active", "asset_frozen")
				otherID := str(d["other_asset_id"])
				other := assetRead(db, otherID)
				if action == "split" {
					require(other == nil, "asset_exists")
					other = M{"owner": block, "generation": generation, "writer_epoch": 1, "revision": 1, "status": "active", "schema": d["other_schema"], "snapshot": assetPayload(M{"schema": d["other_schema"], "snapshot": d["other_snapshot"]})}
				} else {
					assetWriter(db, other, block, generation, M{"revision": d["other_revision"], "writer_epoch": d["other_writer_epoch"]}, at)
					require(other["status"] == "active", "asset_frozen")
					other["status"] = "consumed"
					other["snapshot"] = nil
					other["revision"] = n(other["revision"]) + 1
					other["writer_epoch"] = n(other["writer_epoch"]) + 1
				}
				state["snapshot"] = assetPayload(d)
				state["schema"] = d["schema"]
				state["revision"] = n(state["revision"]) + 1
				assetPut(db, otherID, other)
			case "recover":
				require(state != nil && state["owner"] == block, "asset_access_denied")
				require(state["generation"] != generation && !assetLive(db, block, str(state["generation"]), at), "asset_writer_still_live")
				require(integer(d["revision"]) && n(d["revision"]) == n(state["revision"]), "asset_revision_conflict")
				state["generation"] = generation
				state["writer_epoch"] = n(state["writer_epoch"]) + 1
				state["revision"] = n(state["revision"]) + 1
				// Frozen assets stay frozen after a source restart.
			case "save", "prepare", "cancel":
				assetWriter(db, state, block, generation, d, at)
				if action == "cancel" {
					transfer := obj(state["transfer"])
					require(state["status"] == "frozen" && transfer["id"] == d["transfer_id"], "asset_transfer_conflict")
					transfer["status"] = "cancelled"
					exec(db, "UPDATE asset_transfers SET payload=? WHERE asset=? AND transfer_id=?", canonical(transfer), id, transfer["id"])
					state["status"] = "active"
				} else {
					require(state["status"] == "active", "asset_frozen")
					state["snapshot"] = assetPayload(d)
					state["schema"] = d["schema"]
					if action == "prepare" {
						transferID := identifier(d["transfer_id"])
						target := str(d["target"])
						BlockKey(target)
						require(target != block, "asset_same_block")
						// Bind the target writer, not merely its network address.
						targetGeneration := str(d["target_generation"])
						require(assetLive(db, target, targetGeneration, at), "asset_target_unavailable")
						transfer := M{"id": transferID, "source": block, "source_generation": generation, "source_epoch": state["writer_epoch"], "source_revision": n(state["revision"]) + 1, "snapshot_digest": digest(state["snapshot"]), "schema": state["schema"], "target": target, "target_generation": targetGeneration, "status": "prepared"}
						result, err := db.Exec("INSERT INTO asset_transfers VALUES(?,?,?) ON CONFLICT DO NOTHING", id, transferID, canonical(transfer))
						must(err)
						inserted, err := result.RowsAffected()
						must(err)
						require(inserted == 1, "asset_transfer_id_reused")
						state["transfer"] = transfer
						state["status"] = "frozen"
					}
				}
				state["revision"] = n(state["revision"]) + 1
			case "accept":
				require(state != nil, "asset_missing")
				transfer := obj(state["transfer"])
				require(state["status"] == "frozen" && transfer["id"] == d["transfer_id"] && transfer["target"] == block && transfer["target_generation"] == generation, "asset_transfer_conflict")
				require(integer(d["revision"]) && n(d["revision"]) == n(state["revision"]), "asset_revision_conflict")
				transfer["status"] = "accepted"
				exec(db, "UPDATE asset_transfers SET payload=? WHERE asset=? AND transfer_id=?", canonical(transfer), id, transfer["id"])
				state["owner"] = block
				state["generation"] = generation
				state["writer_epoch"] = n(state["writer_epoch"]) + 1
				state["revision"] = n(state["revision"]) + 1
				state["status"] = "active"
			default:
				fail(404, "asset_action_unknown")
			}
			assetPut(db, id, state)
			receipt := M{"action": action, "revision": state["revision"], "writer_epoch": state["writer_epoch"]}
			exec(db, "INSERT INTO asset_receipts VALUES(?,?,?,?)", id, requestID, requestHash, canonical(receipt))
			response = M{"receipt": receipt, "state": state, "replayed": false}
		}
	}
	if action == "split" || action == "merge" {
		response["other_state"] = assetRead(db, str(d["other_asset_id"]))
	}
	require(assetLive(db, block, generation, at+time.Since(started).Seconds()), "asset_writer_fenced")
	must(tx.Commit())
	return response
}

func (a *Admission) Asset(d M, token, action string) M {
	a.requireServer(token)
	require(truth(a.Config["asset_protocol"]), "asset_protocol_disabled")
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.checkedRoute(d)
	result := a.Players.Asset(action, str(a.Config["block_id"]), str(r["generation"]), d, a.Clock())
	result["lease_remaining_seconds"] = max(0, num(r["lease_until"])-a.Clock())
	return result
}
