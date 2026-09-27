package backend

import "database/sql"

func validatePlayers(v any) {
	players, ok := v.(map[string]any)
	if !ok || len(players) > 128 {
		fail(400, "invalid_checkpoint")
	}
	for player, value := range players {
		s := obj(value)
		if len(player) < 1 || len(player) > 128 || !exact(s, "position", "velocity", "jump_held") {
			fail(400, "invalid_checkpoint")
		}
		for _, k := range []string{"position", "velocity"} {
			vec := arr(s[k])
			if len(vec) != 3 {
				fail(400, "invalid_checkpoint")
			}
			for _, x := range vec {
				if !numeric(x) || num(x) < -100000 || num(x) > 100000 {
					fail(400, "invalid_checkpoint")
				}
			}
		}
		if _, ok := s["jump_held"].(bool); !ok {
			fail(400, "invalid_checkpoint")
		}
	}
}
func (a *Admission) checkedRoute(d M) M {
	r := a.route()
	if r == nil || r["generation"] != d["generation"] {
		fail(409, "generation_mismatch")
	}
	if num(r["lease_until"]) <= a.Clock() {
		fail(409, "lease_expired")
	}
	if !equal(d["world"], r["world"]) {
		fail(409, "world_mismatch")
	}
	return r
}
func (a *Admission) Checkpoint(d M, t string, write, sleep bool) M {
	a.requireServer(t)
	a.Mu.Lock()
	defer a.Mu.Unlock()
	raw := a.route()
	if sleep && raw != nil && raw["generation"] == d["generation"] && equal(raw["world"], d["world"]) {
		intent := obj(raw["field_sleep_intent"])
		if len(intent) > 0 {
			require(intent["request_hash"] == digest(d), "sleep_request_conflict")
			a.finishFieldSleep(raw)
		}
		if truth(raw["sleeping"]) && raw["sleep_request_hash"] == digest(d) {
			return M{"saved": true, "sleeping": true, "revision": raw["sleep_revision"]}
		}
	}
	r := a.checkedRoute(d)
	block := obj(r["world"])["block_id"]
	var revision int64
	var world, payload, savedHash string
	e := a.DB.QueryRow("SELECT revision,world,payload,digest FROM checkpoints WHERE block=?", block).Scan(&revision, &world, &payload, &savedHash)
	exists := e == nil
	if e != sql.ErrNoRows {
		must(e)
	}
	if exists {
		// Player migration is complete; terrain revisions no longer invalidate
		// block sleep sequencing or the independent character record.
		if hash(payload) != savedHash {
			fail(500, "checkpoint_corrupt")
		}
	}
	if !write {
		// Compatibility envelope for block sleep sequencing only. Legacy player
		// payloads have been imported into PlayerStore and are never reloaded here.
		return M{"schema": 1, "revision": revision, "players": M{}}
	}
	if sleep {
		if len(obj(a.Config["scheduler"])) == 0 {
			fail(409, "sleep_not_enabled")
		}
		var active, tickets int
		must(a.DB.QueryRow("SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1", r["generation"]).Scan(&active))
		must(a.DB.QueryRow("SELECT COUNT(*) FROM tickets WHERE generation=? AND consumed=0 AND expires>?", r["generation"], a.Clock()).Scan(&tickets))
		if active+tickets > 0 {
			fail(409, "sleep_blocked")
		}
		a.Players.Mu.Lock()
		var writers int
		err := a.Players.DB.QueryRow("SELECT COUNT(*) FROM player_records WHERE payload::jsonb->>'owner_generation'=? AND payload::jsonb->>'owner_block'=?", r["generation"], block).Scan(&writers)
		a.Players.Mu.Unlock()
		must(err)
		if writers > 0 {
			fail(409, "sleep_blocked")
		}
	}
	validatePlayers(d["players"])
	if len(obj(d["players"])) != 0 {
		fail(409, "player_checkpoint_removed")
	}
	expected := d["revision"]
	if !integer(expected) || n(expected) < 0 {
		fail(400, "invalid_checkpoint_revision")
	}
	payload = canonical(d["players"])
	h := hash(payload)
	if !sleep && exists && n(expected) == revision-1 && h == savedHash {
		return M{"revision": revision, "saved": true}
	}
	if n(expected) != revision {
		fail(409, "checkpoint_revision_conflict")
	}
	if sleep && a.Journal != nil {
		state := obj(a.Journal.Read(str(block))["state"])
		if has(state, "field") {
			require(has(d, "field"), "field_handoff_required")
			return a.fieldSleep(d, r, revision)
		}
		require(!has(d, "field"), "field_not_active")
	}
	transaction(a.DB, func(db DB) {
		exec(db, "INSERT INTO checkpoints VALUES(?,?,?,?,?,?) ON CONFLICT(block) DO UPDATE SET revision=excluded.revision,world=excluded.world,payload=excluded.payload,digest=excluded.digest,saved_at=excluded.saved_at", block, revision+1, canonical(r["world"]), payload, h, a.Clock())
		if sleep {
			r["ready"] = false
			r["lease_until"] = 0
			r["sleeping"] = true
			r["sleep_revision"] = revision + 1
			r["sleep_request_hash"] = digest(d)
			saveRoute(db, r)
		}
	})
	if sleep {
		a.Players.deployment(str(block), str(r["generation"]), 0)
	}
	return M{"revision": revision + 1, "saved": true, "sleeping": sleep}
}
func (a *Admission) Field(d M, t, action string) M {
	a.requireServer(t)
	a.Mu.Lock()
	defer a.Mu.Unlock()
	a.checkedRoute(d)
	j := a.Journal
	block := str(a.Config["block_id"])
	j.Mu.Lock()
	defer j.Mu.Unlock()
	if action == "load" {
		return j.read(block)
	}
	if action == "snapshot_receipt" {
		identifier(d["command_id"])
		current := j.read(block)
		field := obj(obj(current["state"])["field"])
		require(field["generation"] == d["generation"] && field["writer"] == d["writer"] && num(field["lease_until"]) > j.Clock(), "field_writer_fenced")
		var raw, h, chain string
		var sequence int64
		err := j.DB.QueryRow("SELECT command,result,chain,seq FROM events WHERE block=? AND command_id=?", block, d["command_id"]).Scan(&raw, &h, &chain, &sequence)
		current["found"] = err == nil
		if err == nil {
			event := obj(decode([]byte(raw)))
			require(event["type"] == "godot_"+str(d["domain"])+"_snapshot" && equal(obj(event["request"])["intent"], d["intent"]), "command_id_conflict")
			current["receipt"] = M{"sequence": sequence, "state_hash": h, "chain": chain, "replayed": true}
		} else if err != sql.ErrNoRows {
			must(err)
		}
		current["lease_remaining_seconds"] = max(0, num(field["lease_until"])-j.Clock())
		return current
	}
	if action == "industry_inputs" || action == "construction_inputs" {
		current := j.read(block)
		state := obj(current["state"])
		field := obj(state["field"])
		require(field["generation"] == d["generation"] && field["writer"] == d["writer"] && num(field["lease_until"]) > j.Clock(), "field_writer_fenced")
		versions := M{}
		if has(state, "campaign") {
			players := obj(obj(state["industry"])["players"])
			for _, key := range []string{"actor", "target"} {
				if id := str(d[key]); id != "" {
					players[id] = M{}
				}
			}
			if targets, ok := d["targets"].([]any); ok {
				require(len(targets) <= 64, "invalid_targets")
				for _, value := range targets {
					identifier(value)
					players[str(value)] = M{}
				}
			}
			for id := range players {
				profile := campaignStoredProfile(j.DB, id)
				players[id] = profile
				versions[id] = digest(profile)
			}
		}
		current["profile_versions"] = versions
		current["lease_remaining_seconds"] = max(0, num(field["lease_until"])-j.Clock())
		return current
	}
	if action == "construction_snapshot" || action == "industry_snapshot" {
		domain := "construction"
		if action == "industry_snapshot" {
			domain = "industry"
		}
		receipt := j.domainSnapshot(block, d, domain)
		current := j.read(block)
		current["receipt"] = receipt
		current["lease_remaining_seconds"] = max(0, num(obj(obj(current["state"])["field"])["lease_until"])-j.Clock())
		return current
	}
	modern := has(obj(j.read(block)["state"]), "campaign")
	building := action == "build_plan" || action == "build_cancel" || action == "build_step"
	medical := action == "industry_heal" || action == "industry_revive"
	campaignAction := modern && (action == "industry_take_medicine" || action == "industry_crop" || action == "industry_produce" || action == "industry_die" || action == "industry_respawn" || action == "industry_repair" || action == "industry_attack_player" || action == "industry_attack_base" || action == "industry_execute")
	industry := campaignAction || medical || action == "industry_configure" || action == "industry_pickup" || action == "industry_process" || action == "industry_deliver" || action == "industry_start" || action == "industry_tick" || action == "industry_shoot"
	if !industry && !building && action != "acquire" && action != "save" && action != "release" && action != "fallback" && action != "task" && action != "refill" {
		fail(404, "not_found")
	}
	cmd := M{"type": "field_" + action}
	if action != "fallback" {
		cmd["generation"] = d["generation"]
		cmd["writer"] = d["writer"]
	}
	if (campaignAction && action != "industry_produce") || medical || action == "task" || action == "build_plan" || action == "build_cancel" || action == "industry_configure" || action == "industry_start" || action == "industry_shoot" {
		// The dedicated server forwards identity from admitted membership, never from a client-supplied actor.
		var active int
		must(a.DB.QueryRow("SELECT COUNT(*) FROM admitted WHERE generation=? AND player=? AND peer=? AND epoch=? AND active=1", d["generation"], d["actor"], d["peer"], d["epoch"]).Scan(&active))
		if active != 1 {
			fail(403, "active_session_required")
		}
		if !modern {
			require(obj(j.read(block)["state"])["owner"] == d["actor"], "owner_required")
		}
		for _, key := range []string{"actor", "peer", "epoch"} {
			cmd[key] = d[key]
		}
		if action == "task" {
			for _, key := range []string{"resident", "work", "task_revision"} {
				cmd[key] = d[key]
			}
		}
	}
	if industry {
		for _, key := range []string{"industry_revision", "building", "resident", "enabled", "cell", "target", "hit_base"} {
			if has(d, key) {
				cmd[key] = d[key]
			}
		}
		if medical || action == "industry_attack_player" || action == "industry_execute" || (action == "industry_tick" && d["target"] != "") {
			var active int
			must(a.DB.QueryRow("SELECT COUNT(*) FROM admitted WHERE generation=? AND player=? AND active=1", d["generation"], d["target"]).Scan(&active))
			require(active == 1, "active_target_required")
		}
	}
	if building {
		for _, key := range []string{"building", "build_revision"} {
			cmd[key] = d[key]
		}
		if action == "build_plan" {
			for _, key := range []string{"cell", "rotation", "height", "building_type"} {
				if has(d, key) {
					cmd[key] = d[key]
				}
			}
		}
	}
	if action == "acquire" {
		if truth(d["online"]) {
			cmd["online"] = true
		}
		cmd["world"] = d["world"]
		cmd["layout"] = d["layout"]
		if !has(obj(j.read(block)["state"]), "field") {
			current := j.catchUp(block, nil)
			if num(obj(current["state"])["cursor"])+60 <= j.Clock() {
				fail(503, "catchup_pending")
			}
		}
	}
	if action == "save" || action == "release" || action == "refill" {
		cmd["revision"] = d["revision"]
		cmd["snapshot"] = d["snapshot"]
	}
	receipt := j.fieldCommand(block, d["command_id"], cmd)
	current := j.read(block)
	field := obj(obj(current["state"])["field"])
	remaining := 0.0
	if len(field) > 0 {
		remaining = max(0, num(field["lease_until"])-j.Clock())
	}
	current["receipt"] = receipt
	current["lease_remaining_seconds"] = remaining
	return current
}
