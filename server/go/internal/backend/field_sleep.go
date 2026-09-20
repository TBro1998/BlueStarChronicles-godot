package backend

import "database/sql"

// Handoff uses a durable intent in the admission DB, not a cross-WAL transaction.
// The intent fences admission/writers BEFORE the domain event is committed.
// Recovery replays the same command ID, then finalizes the player checkpoint and route.
func (a *Admission) finishFieldSleep(r M) {
	intent := obj(r["field_sleep_intent"])
	if len(intent) == 0 {
		return
	}
	j := a.Journal
	require(j != nil, "field_journal_required")
	j.Mu.Lock()
	defer j.Mu.Unlock()
	block := str(a.Config["block_id"])
	j.command(block, intent["command_id"], obj(intent["command"]), nil, nil, nil, true)
	players := canonical(intent["players"])
	transaction(a.DB, func(db DB) {
		exec(db, "INSERT OR REPLACE INTO checkpoints VALUES(?,?,?,?,?,?)", block, intent["revision"], canonical(r["world"]), players, hash(players), a.Clock())
		r["sleeping"] = true
		r["sleep_revision"] = intent["revision"]
		r["sleep_request_hash"] = intent["request_hash"]
		delete(r, "field_sleep_intent")
		saveRoute(db, r)
	})
}

func (a *Admission) fieldSleep(d M, r M, checkpointRevision int64) M {
	j := a.Journal
	require(j != nil, "field_journal_required")
	field := obj(d["field"])
	identifier(field["command_id"])
	cmd := M{"type": "field_sleep", "generation": d["generation"], "writer": field["writer"], "revision": field["revision"], "snapshot": field["snapshot"], "now": int64(j.Clock())}
	// Validate while holding both locks. After intent persistence all writer paths
	// are fenced, so the validated event remains applicable after a crash/restart.
	j.Mu.Lock()
	func() {
		defer j.Mu.Unlock()
		block := str(a.Config["block_id"])
		var existing string
		err := j.DB.QueryRow("SELECT command FROM events WHERE block=? AND command_id=?", block, field["command_id"]).Scan(&existing)
		if err == nil {
			fail(409, "command_id_conflict")
		}
		if err != sql.ErrNoRows {
			must(err)
		}
		Apply(obj(j.read(block)["state"]), cmd)
	}()
	r["ready"] = false
	r["lease_until"] = 0
	r["field_sleep_intent"] = M{"command_id": field["command_id"], "command": cmd, "players": d["players"], "revision": checkpointRevision + 1, "request_hash": digest(d)}
	saveRoute(a.DB, r)
	a.finishFieldSleep(r)
	return M{"saved": true, "sleeping": true, "revision": checkpointRevision + 1}
}
