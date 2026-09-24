package backend

import (
	"database/sql"
	"fmt"
	"path/filepath"
	"sync"
)

// PlayerStore is world-wide authority. Block checkpoints are never player authority.
// One admission service owns this database; all block admissions share its lock.
// Lock order: Admission.Mu -> PlayerStore.Mu. Never call admission from this store.
type PlayerStore struct {
	DB *sql.DB
	Mu sync.Mutex
}

func newPlayerStore(c M) *PlayerStore {
	path := str(fallback(c, "player_database", filepath.Join(filepath.Dir(str(c["database"])), "players.sqlite3")))
	p := &PlayerStore{DB: OpenDB(path)}
	ready := false
	defer func() {
		if !ready {
			p.DB.Close()
		}
	}()
	exec(p.DB, `CREATE TABLE IF NOT EXISTS player_records(player TEXT PRIMARY KEY,payload TEXT NOT NULL,digest TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS player_deployments(block TEXT PRIMARY KEY,generation TEXT NOT NULL,lease REAL NOT NULL);
 CREATE TABLE IF NOT EXISTS player_receipts(id TEXT PRIMARY KEY,request_hash TEXT NOT NULL,result TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS player_migrations(id TEXT PRIMARY KEY);
 CREATE TABLE IF NOT EXISTS legacy_player_archive(source TEXT NOT NULL,block TEXT NOT NULL,payload TEXT NOT NULL,saved_at REAL NOT NULL,PRIMARY KEY(source,block));`)
	p.migrate(c)
	ready = true
	return p
}
func (p *PlayerStore) read(db DB, player string) M {
	var payload, h string
	e := db.QueryRow("SELECT payload,digest FROM player_records WHERE player=?", player).Scan(&payload, &h)
	if e == sql.ErrNoRows {
		return nil
	}
	must(e)
	if hash(payload) != h {
		fail(500, "player_save_corrupt")
	}
	return obj(decode([]byte(payload)))
}
func (p *PlayerStore) put(db DB, player string, record M) {
	payload := canonical(record)
	exec(db, "INSERT OR REPLACE INTO player_records VALUES(?,?,?)", player, payload, hash(payload))
}
func (p *PlayerStore) deployment(block, generation string, lease float64) {
	p.Mu.Lock()
	defer p.Mu.Unlock()
	exec(p.DB, "INSERT OR REPLACE INTO player_deployments VALUES(?,?,?)", block, generation, lease)
}
func playerOwnerLive(db DB, record M, now float64) bool {
	if str(record["owner_generation"]) == "" {
		return false
	}
	var generation string
	var lease float64
	e := db.QueryRow("SELECT generation,lease FROM player_deployments WHERE block=?", record["owner_block"]).Scan(&generation, &lease)
	if e == sql.ErrNoRows {
		return false
	}
	must(e)
	return generation == record["owner_generation"] && lease > now
}
func receipt(db DB, id, h string) M {
	var saved, result string
	e := db.QueryRow("SELECT request_hash,result FROM player_receipts WHERE id=?", id).Scan(&saved, &result)
	if e == sql.ErrNoRows {
		return nil
	}
	must(e)
	require(saved == h, "player_request_conflict")
	return obj(decode([]byte(result)))
}
func savePlayerReceipt(db DB, id, h string, result M) {
	exec(db, "INSERT INTO player_receipts VALUES(?,?,?)", id, h, canonical(result))
}

// acquire runs before the local admission transaction commits. A crash in between
// leaves a durable reservation, not a second writer. The same ticket/peer can finish
// the transaction; otherwise deployment lease expiry permits recovery.
func (p *PlayerStore) acquire(player string, r M, peer, epoch int64, ticket string, now float64) M {
	p.Mu.Lock()
	defer p.Mu.Unlock()
	var result M
	transaction(p.DB, func(db DB) {
		block := str(obj(r["world"])["block_id"])
		claim := M{"player": player, "block": block, "generation": r["generation"], "peer": peer, "epoch": epoch, "ticket": ticket}
		id, h := "acquire:"+ticket, digest(claim)
		if old := receipt(db, id, h); old != nil {
			record := p.read(db, player)
			require(record != nil && record["owner_block"] == block && record["owner_generation"] == r["generation"] && n(record["owner_peer"]) == peer && n(record["owner_epoch"]) == epoch && n(record["writer_epoch"]) == n(old["writer_epoch"]) && playerOwnerLive(db, record, now), "ticket_replayed")
			result = old
			return
		}
		record := p.read(db, player)
		if record == nil {
			record = M{"schema": 1, "revision": 0, "writer_epoch": 0, "character": M{}, "current_block_id": block, "world": r["world"], "state": nil}
		}
		require(!playerOwnerLive(db, record, now), "player_already_active")
		previous := record["current_block_id"]
		// A block-local position cannot be used in another block or terrain revision.
		// Character data is intentionally unaffected by relocation/terrain changes.
		if previous != block || !equal(record["world"], r["world"]) {
			record["state"] = nil
		}
		record["current_block_id"], record["world"] = block, r["world"]
		record["owner_block"], record["owner_generation"] = block, r["generation"]
		record["owner_peer"], record["owner_epoch"] = peer, epoch
		record["writer_epoch"] = n(record["writer_epoch"]) + 1
		record["revision"] = n(record["revision"]) + 1
		record["saved_at"] = now
		p.put(db, player, record)
		result = M{"schema": 1, "revision": record["revision"], "writer_epoch": record["writer_epoch"], "state": record["state"], "character": record["character"], "current_block_id": block, "previous_block_id": previous, "transfer_id": ticket}
		savePlayerReceipt(db, id, h, result)
	})
	return result
}
func checkPlayerWriter(db DB, record M, block, generation string, writer any, now float64) {
	require(record != nil && integer(writer) && record["owner_block"] == block && record["owner_generation"] == generation && n(record["writer_epoch"]) == n(writer) && playerOwnerLive(db, record, now), "stale_player_writer")
}
func validatePlayerWrite(player string, entry M) {
	if !integer(entry["revision"]) || n(entry["revision"]) < 0 || !integer(entry["writer_epoch"]) || n(entry["writer_epoch"]) < 1 {
		fail(400, "invalid_player_revision")
	}
	validatePlayers(M{player: entry["state"]})
}
func (a *Admission) SavePlayers(d M, token string) M {
	a.requireServer(token)
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.checkedRoute(d)
	entries, ok := d["players"].(map[string]any)
	if !ok || len(entries) > 128 {
		fail(400, "invalid_checkpoint")
	}
	identifier(d["request_id"])
	for player, v := range entries {
		validatePlayerWrite(player, obj(v))
	}
	p := a.Players
	p.Mu.Lock()
	defer p.Mu.Unlock()
	var result M
	transaction(p.DB, func(db DB) {
		id := "save:" + str(r["generation"]) + ":" + str(d["request_id"])
		h := digest(d)
		if old := receipt(db, id, h); old != nil {
			result = old
			return
		}
		revisions := M{}
		for player, v := range entries {
			e := obj(v)
			record := p.read(db, player)
			checkPlayerWriter(db, record, str(a.Config["block_id"]), str(r["generation"]), e["writer_epoch"], a.Clock())
			require(n(record["revision"]) == n(e["revision"]), "player_revision_conflict")
			record["state"], record["revision"], record["saved_at"] = e["state"], n(record["revision"])+1, a.Clock()
			if has(e, "respawns") {
				obj(record["character"])["respawns"] = fieldInteger(e["respawns"], 0, 1<<53)
			}
			p.put(db, player, record)
			revisions[player] = record["revision"]
		}
		result = M{"saved": true, "revisions": revisions}
		savePlayerReceipt(db, id, h, result)
	})
	return result
}

// Final state + writer revocation are one global transaction. The local admitted
// flag is only a projection; retrying after either database commit is safe.
func (p *PlayerStore) release(d M, block string, now float64) {
	p.Mu.Lock()
	defer p.Mu.Unlock()
	transaction(p.DB, func(db DB) {
		id := fmt.Sprintf("release:%s:%s:%d", str(d["generation"]), str(d["player_id"]), n(d["epoch"]))
		h := digest(d)
		if receipt(db, id, h) != nil {
			return
		}
		record := p.read(db, str(d["player_id"]))
		// Legacy admissions predating migration have no global writer. They cannot save.
		if record == nil || str(record["owner_generation"]) == "" {
			require(!has(d, "state"), "stale_player_writer")
		} else {
			require(record["owner_block"] == block && record["owner_generation"] == d["generation"] && n(record["owner_epoch"]) == n(d["epoch"]) && n(record["owner_peer"]) == n(d["peer"]), "stale_player_writer")
			if has(d, "state") {
				validatePlayerWrite(str(d["player_id"]), d)
				checkPlayerWriter(db, record, block, str(d["generation"]), d["writer_epoch"], now)
				require(n(record["revision"]) == n(d["revision"]), "player_revision_conflict")
				record["state"] = d["state"]
				if has(d, "respawns") {
					obj(record["character"])["respawns"] = fieldInteger(d["respawns"], 0, 1<<53)
				}
			}
			record["owner_generation"] = ""
			record["revision"], record["saved_at"] = n(record["revision"])+1, now
			p.put(db, str(d["player_id"]), record)
		}
		savePlayerReceipt(db, id, h, M{"released": true})
	})
}

// Import once, before serving any block. Archive source bytes, never modify them.
// Multiple historical locations are ambiguous: operators must choose explicitly
// with legacy_player_locations (player ID -> block ID), not last-file-wins.
func (p *PlayerStore) migrate(c M) {
	var done int
	must(p.DB.QueryRow("SELECT COUNT(*) FROM player_migrations WHERE id='block-checkpoints-v1'").Scan(&done))
	if done != 0 {
		return
	}
	paths := []string{str(c["database"])}
	if truth(c["multi_block"]) {
		more, e := filepath.Glob(filepath.Join(filepath.Dir(str(c["database"])), "blocks", "*.sqlite3"))
		must(e)
		paths = append(paths, more...)
	}
	candidates := map[string]map[string]M{}
	archives := []M{}
	collect := func(source, block, world, payload string, at float64) {
		decoded := decode([]byte(payload))
		validatePlayers(decoded)
		archives = append(archives, M{"source": source, "block": block, "payload": payload, "saved_at": at})
		for player, state := range obj(decoded) {
			if candidates[player] == nil {
				candidates[player] = map[string]M{}
			}
			candidates[player][block] = M{"schema": 1, "revision": 1, "writer_epoch": 0, "character": M{}, "current_block_id": block, "world": decode([]byte(world)), "state": state, "saved_at": at}
		}
	}
	for _, path := range paths {
		db, e := openReadOnly(path)
		must(e)
		func() {
			defer db.Close()
			var exists int
			must(db.QueryRow("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='checkpoints'").Scan(&exists))
			if exists == 0 {
				return
			}
			rows, e := db.Query("SELECT block,world,payload,digest,saved_at FROM checkpoints")
			must(e)
			defer rows.Close()
			for rows.Next() {
				var block, world, payload, h string
				var at float64
				must(rows.Scan(&block, &world, &payload, &h, &at))
				require(hash(payload) == h, "checkpoint_corrupt")
				collect(path, block, world, payload, at)
			}
			must(rows.Err())
			must(rows.Close())
			// An old durable sleep intent may contain a newer final player snapshot
			// than checkpoints. Import it before new recovery discards player payloads.
			must(db.QueryRow("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='deployment'").Scan(&exists))
			if exists != 0 {
				r := jsonRow(db, "SELECT payload FROM deployment WHERE singleton=1")
				intent := obj(r["field_sleep_intent"])
				if has(intent, "players") {
					collect(path+"#sleep-intent", str(obj(r["world"])["block_id"]), canonical(r["world"]), canonical(intent["players"]), 0)
				}
			}
		}()
	}
	selected := map[string]M{}
	for player, locations := range candidates {
		if len(locations) == 1 {
			for _, record := range locations {
				selected[player] = record
			}
			continue
		}
		block := str(obj(c["legacy_player_locations"])[player])
		if locations[block] == nil {
			panic(fmt.Errorf("legacy_player_location_conflict: player %q has multiple blocks; set legacy_player_locations explicitly", player))
		}
		selected[player] = locations[block]
	}
	transaction(p.DB, func(db DB) {
		for _, v := range archives {
			exec(db, "INSERT OR IGNORE INTO legacy_player_archive VALUES(?,?,?,?)", v["source"], v["block"], v["payload"], v["saved_at"])
		}
		for player, record := range selected {
			if p.read(db, player) == nil {
				p.put(db, player, record)
			}
		}
		exec(db, "INSERT INTO player_migrations VALUES('block-checkpoints-v1')")
	})
}
