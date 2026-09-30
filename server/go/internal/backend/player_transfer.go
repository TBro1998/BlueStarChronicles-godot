package backend

import (
	"database/sql"
	"strings"
)

// Formal travel splits the player profile out of the source journal and stores
// it as a frozen opaque asset. The final movement checkpoint/writer revocation,
// source snapshot, asset and receipt share ONE PostgreSQL transaction. The
// target consumes that asset in the same transaction as its Godot merge result.
// player_records remains a membership/position fence, not a second cargo store.
func (j *Journal) attachPlayerAssets(p *PlayerStore) {
	a, b := databaseURL(j.DB.DSN), databaseURL(p.DB.DSN)
	require(a.Host == b.Host && a.Path == b.Path, "player_transfer_database_mismatch")
	j.PlayerAssets = p
}

type playerSchemaDB struct {
	DB
	namespace string
}

func (d playerSchemaDB) query(q string) string {
	for _, table := range []string{"asset_snapshots", "asset_receipts", "asset_transfers", "player_records", "player_receipts", "player_deployments"} {
		q = strings.ReplaceAll(q, table, `"`+d.namespace+`".`+table)
	}
	return q
}
func (d playerSchemaDB) Exec(q string, args ...any) (sql.Result, error) {
	return d.DB.Exec(d.query(q), args...)
}
func (d playerSchemaDB) Query(q string, args ...any) (*sql.Rows, error) {
	return d.DB.Query(d.query(q), args...)
}
func (d playerSchemaDB) QueryRow(q string, args ...any) *sql.Row {
	return d.DB.QueryRow(d.query(q), args...)
}
func (j *Journal) playerDB(db DB) playerSchemaDB {
	require(j.PlayerAssets != nil, "player_transfer_disabled")
	namespace := databaseURL(j.PlayerAssets.DB.DSN).Query().Get("search_path")
	require(schemaName.MatchString(namespace), "player_transfer_database_mismatch")
	return playerSchemaDB{db, namespace}
}
func handoffRead(db DB, player string) M {
	var raw string
	err := db.QueryRow("SELECT payload FROM player_handoffs WHERE player=?", player).Scan(&raw)
	if err == sql.ErrNoRows {
		return nil
	}
	must(err)
	return obj(decode([]byte(raw)))
}
func handoffPending(db DB, player string) bool {
	return obj(handoffRead(db, player))["status"] == "prepared"
}
func putCampaignProfile(db DB, player string, profile any) {
	if handoffPending(db, player) {
		require(equal(profile, campaignStoredProfile(db, player)), "player_transfer_pending")
		return
	}
	exec(db, "INSERT INTO campaign_players VALUES(?,?) ON CONFLICT(player) DO UPDATE SET payload=excluded.payload", player, canonical(profile))
}
func handoffPut(db DB, player string, h M) {
	exec(db, "INSERT INTO player_handoffs VALUES(?,?) ON CONFLICT(player) DO UPDATE SET payload=excluded.payload", player, canonical(h))
}

// A dedicated target must be live before the source may relinquish the player.
func (a *Admission) TransferTarget(d M, token string) M {
	a.Identity(token)
	require(d["block_id"] == a.Config["block_id"], "block_mismatch")
	require(a.Journal != nil && a.Journal.PlayerAssets != nil, "player_transfer_disabled")
	a.Journal.EnableExpedition(str(a.Config["block_id"]))
	scheduled := a.Scheduler(true)
	if scheduled != nil && scheduled["state"] != "ready" {
		fail(409, "world_not_ready")
	}
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.liveRoute()
	if scheduled != nil {
		require(r["allocation"] == scheduled["allocation"], "world_not_ready")
	}
	require(a.Journal != nil && a.Journal.PlayerAssets != nil, "player_transfer_disabled")
	return M{"block_id": a.Config["block_id"], "generation": r["generation"], "world": r["world"]}
}

func (a *Admission) PlayerTransfer(d M, token, action string) M {
	a.requireServer(token)
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.checkedRoute(d)
	j := a.Journal
	require(j != nil && j.PlayerAssets != nil, "player_transfer_disabled")
	if action == "arrive" {
		return a.mergePlayerTransfer(d, r)
	}
	player := identifier(d["player_id"])
	var active int
	membershipErr := a.DB.QueryRow("SELECT active FROM admitted WHERE generation=? AND player=? AND peer=? AND epoch=?", r["generation"], player, d["peer"], d["epoch"]).Scan(&active)
	require(membershipErr != sql.ErrNoRows, "active_session_required")
	must(membershipErr)
	j.Mu.Lock()
	defer j.Mu.Unlock()
	block := str(a.Config["block_id"])
	if action == "inputs" {
		require(active == 1, "active_session_required")
		require(!handoffPending(j.DB, player), "player_transfer_pending")
		current := j.read(block)
		profile := campaignStoredProfile(j.DB, player)
		current["profile"], current["profile_version"] = profile, digest(profile)
		return current
	}
	require(action == "prepare", "player_transfer_action_unknown")
	identifier(d["command_id"])
	p := j.PlayerAssets
	p.Mu.Lock()
	defer p.Mu.Unlock()
	var result M
	transaction(j.DB, func(db DB) {
		// Retry precedes all mutable revision/profile checks. The exact original
		// request can resolve a commit even after the target has consumed the unit.
		var raw string
		err := db.QueryRow("SELECT command FROM events WHERE block=? AND command_id=?", block, d["command_id"]).Scan(&raw)
		if err == nil {
			old := obj(decode([]byte(raw)))
			require(old["type"] == "godot_player_snapshot" && equal(old["intent"], d), "command_id_conflict")
			result = M{"released": true, "handoff": handoffRead(db, player), "replayed": true}
			return
		}
		if err != sql.ErrNoRows {
			must(err)
		}
		require(active == 1, "active_session_required")
		require(!handoffPending(db, player), "player_transfer_pending")
		row := journalRow(db, block)
		require(integer(d["expected_sequence"]) && n(d["expected_sequence"]) == n(row["sequence"]), "sequence_conflict")
		before := obj(row["state"])
		require(has(before, "campaign"), "campaign_required")
		profile := campaignStoredProfile(db, player)
		require(d["profile_version"] == digest(profile), "profile_version_conflict")
		target := str(d["target"])
		BlockKey(target)
		require(target != block, "asset_same_block")
		targetGen := str(d["target_generation"])
		pdb := j.playerDB(db)
		at := a.Clock()
		require(assetLive(pdb, target, targetGen, at), "asset_target_unavailable")
		proposed, ok := d["source_state"].(map[string]any)
		require(ok, "snapshot_required")
		expected := obj(clone(before))
		delete(obj(obj(expected["industry"])["players"]), player)
		portable := obj(d["portable"])
		carrySplit(before, expected, player, portable)
		require(equal(proposed, expected), "snapshot_scope_conflict")
		fields := []string{"player_id", "profile", "state", "world"}
		if has(portable, "vehicles") {
			fields = append(fields, "vehicles")
		}
		require(exact(portable, fields...) && portable["player_id"] == player && equal(portable["profile"], profile) && equal(portable["state"], d["state"]) && equal(portable["world"], r["world"]), "player_transfer_snapshot_conflict")
		p.releaseIn(pdb, d, block, at)
		id := "travel-" + digest(M{"player": player, "source": block, "command_id": d["command_id"]})
		require(assetRead(pdb, id) == nil, "asset_exists")
		transfer := M{"id": d["command_id"], "source": block, "source_generation": r["generation"], "source_epoch": 1, "source_revision": 2, "snapshot_digest": digest(portable), "schema": 1, "target": target, "target_generation": targetGen, "status": "prepared"}
		unit := M{"owner": block, "generation": r["generation"], "writer_epoch": 1, "revision": 2, "status": "frozen", "schema": 1, "snapshot": portable, "transfer": transfer}
		assetPut(pdb, id, unit)
		exec(pdb, "INSERT INTO asset_transfers VALUES(?,?,?)", id, d["command_id"], canonical(transfer))
		receipt := M{"action": "split_prepare", "revision": 2, "writer_epoch": 1}
		exec(pdb, "INSERT INTO asset_receipts VALUES(?,?,?,?)", id, d["command_id"], digest(d), canonical(receipt))
		h := M{"asset_id": id, "transfer_id": d["command_id"], "source": block, "target": target, "target_generation": targetGen, "status": "prepared"}
		handoffPut(db, player, h)
		j.commitPlayerSnapshot(db, block, row, d, proposed)
		require(assetLive(pdb, block, str(r["generation"]), a.Clock()) && assetLive(pdb, target, targetGen, a.Clock()), "asset_writer_fenced")
		result = M{"released": true, "handoff": h, "replayed": false}
	})
	exec(a.DB, "UPDATE admitted SET active=0 WHERE generation=? AND player=? AND peer=? AND epoch=?", r["generation"], player, d["peer"], d["epoch"])
	return result
}

func (j *Journal) commitPlayerSnapshot(db DB, block string, row, intent, state M) {
	event := M{"type": "godot_player_snapshot", "intent": intent, "state": state}
	h := digest(state)
	chain := digest(M{"prior": row["chain"], "command": event, "result": h})
	exec(db, "INSERT INTO events VALUES(?,?,?,?,?,?,?)", block, n(row["sequence"])+1, intent["command_id"], canonical(event), row["chain"], h, chain)
	exec(db, "UPDATE colonies SET state=?,seq=?,chain=? WHERE block=?", canonical(state), n(row["sequence"])+1, chain, block)
	exec(db, "INSERT INTO domain_executors VALUES(?,'gameplay','godot-v1') ON CONFLICT(block,domain) DO NOTHING", block)
}

// Called before player acquisition. A pending portable unit cannot be bypassed
// using the old position checkpoint. Reconnecting at source explicitly cancels
// an unaccepted transfer through the same Godot merge path.
func (j *Journal) playerEntry(block, player, generation string) M {
	if j.PlayerAssets == nil {
		return nil
	}
	j.Mu.Lock()
	defer j.Mu.Unlock()
	h := handoffRead(j.DB, player)
	if obj(h)["status"] == "prepared" {
		require(h["target"] == block || h["source"] == block, "player_transfer_wrong_block")
		if h["target"] == block {
			require(h["target_generation"] == generation, "asset_target_generation_changed")
		}
		unit := assetRead(j.PlayerAssets.DB, str(h["asset_id"]))
		require(unit != nil && unit["status"] == "frozen" && obj(unit["transfer"])["id"] == h["transfer_id"], "player_transfer_corrupt")
		current := j.read(block)
		return M{"handoff": h, "asset": unit, "state": current["state"], "sequence": current["sequence"], "cancel": h["source"] == block}
	}
	profile := campaignStoredProfile(j.DB, player)
	previous := str(profile["current_block"])
	require(previous == "" || previous == block, "player_transfer_required")
	return nil
}

func (a *Admission) mergePlayerTransfer(d, r M) M {
	// Admission credential proves player identity before a target has a member.
	ticket := str(d["ticket"])
	require(len(ticket) >= 20 && len(ticket) <= 256, "invalid_redemption")
	var player, generation, world string
	var expires float64
	var consumed int64
	err := a.DB.QueryRow("SELECT player,generation,world,expires,consumed FROM tickets WHERE digest=?", hash(ticket)).Scan(&player, &generation, &world, &expires, &consumed)
	require(err != sql.ErrNoRows && expires > a.Clock(), "ticket_invalid_or_expired")
	must(err)
	require(generation == r["generation"] && world == canonical(r["world"]), "ticket_binding_mismatch")
	identifier(d["command_id"])
	j := a.Journal
	j.Mu.Lock()
	defer j.Mu.Unlock()
	p := j.PlayerAssets
	p.Mu.Lock()
	defer p.Mu.Unlock()
	block := str(a.Config["block_id"])
	var result M
	transaction(j.DB, func(db DB) {
		var raw string
		e := db.QueryRow("SELECT command FROM events WHERE block=? AND command_id=?", block, d["command_id"]).Scan(&raw)
		if e == nil {
			old := obj(decode([]byte(raw)))
			require(old["type"] == "godot_player_snapshot" && equal(old["intent"], d), "command_id_conflict")
			result = M{"merged": true, "replayed": true}
			return
		}
		if e != sql.ErrNoRows {
			must(e)
		}
		require(consumed == 0, "ticket_replayed")
		h := handoffRead(db, player)
		require(h != nil && h["status"] == "prepared" && h["asset_id"] == d["asset_id"] && h["transfer_id"] == d["transfer_id"], "asset_transfer_conflict")
		cancel := truth(d["cancel"])
		if cancel {
			require(h["source"] == block, "asset_access_denied")
		} else {
			require(h["target"] == block && h["target_generation"] == generation, "asset_transfer_conflict")
		}
		pdb := j.playerDB(db)
		unit := assetRead(pdb, str(h["asset_id"]))
		require(unit != nil && unit["status"] == "frozen" && integer(d["asset_revision"]) && n(unit["revision"]) == n(d["asset_revision"]), "asset_revision_conflict")
		require(assetLive(pdb, block, generation, a.Clock()), "asset_writer_fenced")
		row := journalRow(db, block)
		require(integer(d["expected_sequence"]) && n(d["expected_sequence"]) == n(row["sequence"]), "sequence_conflict")
		before := obj(row["state"])
		require(has(before, "campaign"), "campaign_required")
		portable := obj(unit["snapshot"])
		require(portable["player_id"] == player && equal(portable["profile"], campaignStoredProfile(db, player)), "profile_version_conflict")
		// Structural validation only: a trusted Godot reducer decides the relocated
		// profile. No health, item quantity, recipe or capacity rules run in Go.
		proposed, ok := d["target_state"].(map[string]any)
		require(ok, "snapshot_required")
		profile := obj(obj(obj(proposed["industry"])["players"])[player])
		expectedProfile := obj(clone(portable["profile"]))
		expectedProfile["current_block"] = block
		require(equal(profile, expectedProfile), "player_transfer_snapshot_conflict")
		expected := obj(clone(before))
		obj(obj(expected["industry"])["players"])[player] = profile
		carryMerge(expected, portable)
		require(equal(proposed, expected), "snapshot_scope_conflict")
		transfer := obj(unit["transfer"])
		transfer["status"] = "accepted"
		if cancel {
			transfer["status"] = "cancelled"
		}
		unit["owner"], unit["generation"], unit["status"], unit["snapshot"] = block, generation, "consumed", nil
		unit["revision"], unit["writer_epoch"] = n(unit["revision"])+2, n(unit["writer_epoch"])+2
		assetPut(pdb, str(h["asset_id"]), unit)
		exec(pdb, "UPDATE asset_transfers SET payload=? WHERE asset=? AND transfer_id=?", canonical(transfer), h["asset_id"], h["transfer_id"])
		exec(pdb, "INSERT INTO asset_receipts VALUES(?,?,?,?)", h["asset_id"], d["command_id"], digest(d), canonical(M{"action": "accept_merge", "revision": unit["revision"], "writer_epoch": unit["writer_epoch"]}))
		h["status"], h["destination"] = "merged", block
		handoffPut(db, player, h)
		putCampaignProfile(db, player, profile)
		j.commitPlayerSnapshot(db, block, row, d, proposed)
		require(assetLive(pdb, block, generation, a.Clock()), "asset_writer_fenced")
		result = M{"merged": true, "replayed": false}
	})
	return result
}
