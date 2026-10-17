package backend

import (
	"database/sql"
	"strconv"
	"strings"
	"sync"
)

type Journal struct {
	DB           *Database
	Mu           sync.Mutex
	Clock        func() float64
	Gameplay     GameplayExecutor
	PlayerAssets *PlayerStore
}

func NewJournal(path string) *Journal {
	j := &Journal{DB: OpenDB(path), Clock: now}
	exec(j.DB, `CREATE TABLE IF NOT EXISTS colonies(block TEXT PRIMARY KEY,state TEXT NOT NULL,seq BIGINT NOT NULL,chain TEXT NOT NULL,mode TEXT NOT NULL,generation TEXT,lease DOUBLE PRECISION NOT NULL);
 CREATE TABLE IF NOT EXISTS campaign_players(player TEXT PRIMARY KEY,payload TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS player_handoffs(player TEXT PRIMARY KEY,payload TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS domain_executors(block TEXT NOT NULL,domain TEXT NOT NULL,executor TEXT NOT NULL,PRIMARY KEY(block,domain));
 CREATE TABLE IF NOT EXISTS events(block TEXT NOT NULL,seq BIGINT NOT NULL,command_id TEXT NOT NULL,command TEXT NOT NULL,prior TEXT NOT NULL,result TEXT NOT NULL,chain TEXT NOT NULL,PRIMARY KEY(block,seq),UNIQUE(block,command_id));`)
	return j
}
func (j *Journal) Close() {
	if j.Gameplay != nil {
		j.Gameplay.Close()
	}
	j.DB.Close()
}
func (j *Journal) Create(block string, resources M) {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	var one int
	e := j.DB.QueryRow("SELECT 1 FROM colonies WHERE block=?", block).Scan(&one)
	if e == nil {
		return
	}
	if e != sql.ErrNoRows {
		must(e)
	}
	state := initial(int64(j.Clock()), resources)
	cmd := M{"type": "genesis", "state": state}
	chain := digest(M{"prior": "", "command": cmd, "result": digest(state)})
	transaction(j.DB, func(db DB) {
		exec(db, "INSERT INTO colonies VALUES(?,?,0,?,?,NULL,0)", block, canonical(state), chain, "sleeping")
		exec(db, "INSERT INTO events VALUES(?,0,?,?,?,?,?)", block, "genesis", canonical(cmd), "", digest(state), chain)
	})
}
func journalRow(db DB, block string) M {
	var raw, chain, mode string
	var seq int64
	var generation sql.NullString
	var lease float64
	e := db.QueryRow("SELECT state,seq,chain,mode,generation,lease FROM colonies WHERE block=?", block).Scan(&raw, &seq, &chain, &mode, &generation, &lease)
	require(e != sql.ErrNoRows, "colony_missing")
	must(e)
	state := obj(decode([]byte(raw)))
	require(state["rules"] == Rules["version"] && state["rules_digest"] == RulesDigest, "rules_migration_required")
	var gen any
	if generation.Valid {
		gen = generation.String
	}
	return M{"state": state, "sequence": seq, "chain": chain, "mode": mode, "generation": gen, "lease": lease}
}
func (j *Journal) read(block string) M { m := journalRow(j.DB, block); delete(m, "lease"); return m }
func (j *Journal) Read(block string) M { j.Mu.Lock(); defer j.Mu.Unlock(); return j.read(block) }
func (j *Journal) Command(block string, id any, cmd M, actor, generation, expected any, system bool) M {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	return j.command(block, id, cmd, actor, generation, expected, system)
}

// Old reducers remain solely for historical journal replay and trusted migrations.
func retiredMenuCommand(kind string) bool {
	return kind == "establish_outpost" || kind == "load_scrap" || kind == "unload_scrap"
}

func (j *Journal) command(block string, id any, cmd M, actor, generation, expected any, system bool) M {
	require(system || !retiredMenuCommand(str(cmd["type"])), "menu_command_removed")
	identifier(id)
	var result M
	transaction(j.DB, func(db DB) {
		row := journalRow(db, block)
		// Terrain edits share the construction domain executor: the same journal
		// transaction, writer fence and snapshot endpoint persist both.
		for prefix, domain := range map[string]string{"field_build_": "construction", "field_terrain_": "construction", "field_industry_": "industry"} {
			if strings.HasPrefix(str(cmd["type"]), prefix) {
				var count int
				must(db.QueryRow("SELECT COUNT(*) FROM domain_executors WHERE block=? AND domain=?", block, domain).Scan(&count))
				require(count == 0, domain+"_executor_moved")
			}
		}
		state := obj(row["state"])
		seq := n(row["sequence"])
		chain := row["chain"]
		if !system {
			kind := str(cmd["type"])
			if kind == "deploy_ship" {
				reserved := obj(clone(obj(obj(state["campaign"])["assets"])))
				for _, value := range obj(obj(state["construction"])["buildings"]) {
					b := obj(value)
					if b["type"] == "outpost_core" && b["status"] == "constructing" {
						require(b["owner"] != actor, "outpost_under_construction")
						reserved[str(b["owner"])] = true
					}
				}
				require(has(reserved, str(actor)) || len(reserved) < 16, "asset_capacity")
			}
			if has(state, "campaign") {
				require(actor != nil && cmd["actor"] == actor, "actor_required")
				require(kind == "deploy_ship" || kind == "assign" || kind == "unregister" || kind == "consume", "command_forbidden")
			} else {
				require(actor != nil && (state["owner"] == actor || (cmd["type"] == "claim" && state["owner"] == nil && cmd["owner"] == actor)), "owner_required")
				require(kind == "claim" || kind == "assign" || kind == "unregister" || kind == "consume", "command_forbidden")
			}
		}
		if generation != nil {
			require(row["mode"] == "active" && row["generation"] == generation && num(row["lease"]) > j.Clock(), "writer_fenced")
		}
		var oldseq int64
		var oldcmd, oldresult, oldchain string
		e := db.QueryRow("SELECT seq,command,result,chain FROM events WHERE block=? AND command_id=?", block, id).Scan(&oldseq, &oldcmd, &oldresult, &oldchain)
		if e == nil {
			comparison := obj(clone(gameplayIntent(obj(decode([]byte(oldcmd))))))
			delete(comparison, "profiles")
			incoming := obj(clone(cmd))
			delete(incoming, "profiles")
			require(equal(comparison, incoming), "command_id_conflict")
			result = M{"sequence": oldseq, "state_hash": oldresult, "chain": oldchain, "replayed": true}
			return
		}
		if e != sql.ErrNoRows {
			must(e)
		}
		require(expected == nil || equal(expected, seq), "sequence_conflict")
		cmd = obj(clone(cmd))
		for _, key := range []string{"actor", "target"} {
			if id := str(cmd[key]); id != "" {
				require(!handoffPending(db, id), "player_transfer_pending")
			}
		}
		if has(state, "campaign") {
			profiles := M{}
			for id := range obj(obj(state["industry"])["players"]) {
				profiles[id] = campaignStoredProfile(db, id)
			}
			profileKeys := []string{"actor"}
			if cmd["type"] == "field_industry_heal" || cmd["type"] == "field_industry_revive" || cmd["type"] == "field_industry_attack_player" || cmd["type"] == "field_industry_execute" || cmd["type"] == "field_industry_tick" || cmd["type"] == "field_industry_attack_base" {
				profileKeys = append(profileKeys, "target")
			}
			for _, key := range profileKeys {
				if id := str(cmd[key]); id != "" {
					profiles[id] = campaignStoredProfile(db, id)
				}
			}
			cmd["profiles"] = profiles
		}
		if cmd["type"] == "campaign_migrate" {
			profiles := M{}
			ids := keys(obj(obj(state["industry"])["players"]))
			if owner := str(state["owner"]); owner != "" {
				ids = append(ids, owner)
			}
			for _, id := range ids {
				var raw string
				err := db.QueryRow("SELECT payload FROM campaign_players WHERE player=?", id).Scan(&raw)
				if err == nil {
					profiles[id] = decode([]byte(raw))
				} else if err != sql.ErrNoRows {
					must(err)
				}
			}
			cmd["profiles"] = profiles
		}
		updated := j.applyLive(block, state, cmd)
		if j.Gameplay != nil {
			exec(db, "INSERT INTO domain_executors VALUES(?, 'gameplay', 'godot-v1') ON CONFLICT(block,domain) DO NOTHING", block)
			cmd = M{"type": "godot_gameplay_snapshot", "intent": cmd, "state": updated}
		}
		if has(updated, "campaign") {
			for id, p := range obj(obj(updated["industry"])["players"]) {
				putCampaignProfile(db, id, p)
			}
		}
		// Hash exactly the bytes stored in the projection; avoid serializing the
		// full state twice without changing canonical encoding or event semantics.
		encoded := canonical(updated)
		h := hash(encoded)
		next := digest(M{"prior": chain, "command": cmd, "result": h})
		exec(db, "INSERT INTO events VALUES(?,?,?,?,?,?,?)", block, seq+1, id, canonical(cmd), chain, h, next)
		exec(db, "UPDATE colonies SET state=?,seq=?,chain=? WHERE block=?", encoded, seq+1, next, block)
		result = M{"sequence": seq + 1, "state_hash": h, "chain": next, "replayed": false}
	})
	return result
}
func (j *Journal) CatchUp(block string, through any) M {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	return j.catchUp(block, through)
}
func (j *Journal) catchUp(block string, through any) M {
	row := j.read(block)
	s := obj(row["state"])
	if has(s, "field") {
		return row
	}
	at := int64(j.Clock())
	if through != nil {
		at = n(through)
	}
	cursor := n(s["cursor"])
	step := n(Rules["step_seconds"])
	target := min(at, cursor+240*step)
	target = cursor + max(0, (target-cursor)/step)*step
	if target > cursor {
		j.command(block, "advance-"+strconv.FormatInt(target, 10), M{"type": "advance", "through": target}, nil, nil, row["sequence"], true)
	}
	return j.read(block)
}
func (j *Journal) fieldCommand(block string, id any, cmd M) M {
	identifier(id)
	var raw string
	e := j.DB.QueryRow("SELECT command FROM events WHERE block=? AND command_id=?", block, id).Scan(&raw)
	if e == nil {
		old := gameplayIntent(obj(decode([]byte(raw))))
		without := obj(clone(old))
		delete(without, "now")
		delete(without, "profiles")
		require(equal(without, cmd), "command_id_conflict")
		return j.command(block, id, old, nil, nil, nil, true)
	}
	if e != sql.ErrNoRows {
		must(e)
	}
	stamped := obj(clone(cmd))
	stamped["now"] = int64(j.Clock())
	return j.command(block, id, stamped, nil, nil, nil, true)
}
func (j *Journal) FieldCommand(block string, id any, cmd M) M {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	return j.fieldCommand(block, id, cmd)
}
func (j *Journal) Authority(block string, generation any, lease float64, sleeping bool) {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	r := journalRow(j.DB, block)
	require(!has(obj(r["state"]), "field"), "field_executor_active")
	require(r["generation"] == nil || r["generation"] == generation || num(r["lease"]) <= j.Clock(), "authority_conflict")
	mode := "active"
	if sleeping {
		mode = "sleeping"
		lease = 0
	}
	exec(j.DB, "UPDATE colonies SET mode=?,generation=?,lease=? WHERE block=?", mode, generation, lease, block)
}
func (j *Journal) Replay(block string, repair bool) M {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	var result M
	transaction(j.DB, func(db DB) {
		rows, e := db.Query("SELECT seq,command,prior,result,chain FROM events WHERE block=? ORDER BY seq", block)
		must(e)
		chain := ""
		var state M
		executors := map[string]bool{}
		expected := int64(0)
		func() {
			defer rows.Close()
			for rows.Next() {
				var seq int64
				var raw, prior, h, next string
				must(rows.Scan(&seq, &raw, &prior, &h, &next))
				cmd := obj(decode([]byte(raw)))
				require(seq == expected && prior == chain, "event_chain_corrupt")
				if seq == 0 && cmd["type"] == "genesis" {
					state = obj(cmd["state"])
				} else if cmd["type"] == "godot_gameplay_snapshot" || cmd["type"] == "godot_player_snapshot" {
					executors["gameplay"] = true
					state = obj(cmd["state"])
				} else if cmd["type"] == "godot_construction_snapshot" || cmd["type"] == "godot_industry_snapshot" {
					domain := strings.TrimSuffix(strings.TrimPrefix(str(cmd["type"]), "godot_"), "_snapshot")
					executors[domain] = true
					state = obj(obj(cmd["request"])["state"])
				} else {
					state = Apply(state, cmd)
				}
				require(digest(state) == h && digest(M{"prior": chain, "command": cmd, "result": h}) == next, "event_payload_corrupt")
				chain = next
				expected++
			}
			must(rows.Err())
		}()
		require(expected > 0, "colony_missing")
		if repair {
			require(state["rules"] == Rules["version"] && state["rules_digest"] == RulesDigest, "rules_migration_required")
			exec(db, "INSERT INTO colonies VALUES(?,?,?,?,?,NULL,0) ON CONFLICT(block) DO UPDATE SET state=excluded.state,seq=excluded.seq,chain=excluded.chain", block, canonical(state), expected-1, chain, "sleeping")
		}
		for domain := range executors {
			if repair {
				exec(db, "INSERT INTO domain_executors VALUES(?,?,'godot-v1') ON CONFLICT(block,domain) DO NOTHING", block, domain)
			}
			var executor string
			err := db.QueryRow("SELECT executor FROM domain_executors WHERE block=? AND domain=?", block, domain).Scan(&executor)
			require(err != sql.ErrNoRows, "domain_executor_missing")
			must(err)
			require(executor == "godot-v1", "domain_executor_mismatch")
		}
		current := journalRow(db, block)
		delete(current, "lease")
		require(equal(state, current["state"]) && chain == current["chain"] && expected-1 == n(current["sequence"]), "snapshot_mismatch")
		result = current
	})
	return result
}
func (j *Journal) Blocks() []string {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	rows, e := j.DB.Query("SELECT block FROM colonies ORDER BY block")
	must(e)
	defer rows.Close()
	blocks := []string{}
	for rows.Next() {
		var b string
		must(rows.Scan(&b))
		blocks = append(blocks, b)
	}
	must(rows.Err())
	return blocks
}
