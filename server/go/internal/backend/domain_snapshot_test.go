package backend

import "testing"

func TestConstructionSnapshotCommitFencingAndReplay(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	d["online"] = true
	state, code := post("acquire", d, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(state)
	}
	block := str(w["block_id"])
	proposed := obj(clone(state["state"]))
	// Persistence does not interpret cost or recipe rules: trusted executor output.
	proposed["construction"] = M{"schema": 1, "revision": 1, "collision_revision": 1, "buildings": M{"test": M{"status": "constructing"}}}
	body := M{"generation": d["generation"], "world": w, "writer": d["writer"], "command_id": "godot-build", "expected_sequence": state["sequence"], "state": proposed}
	result, code := post("construction_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 || !equal(obj(result["state"])["construction"], proposed["construction"]) {
		t.Fatal(result)
	}
	retry, code := post("construction_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 || !truth(obj(retry["receipt"])["replayed"]) {
		t.Fatal(retry)
	}
	j.Replay(block, false)
	lookup := M{"generation": d["generation"], "world": w, "writer": d["writer"], "command_id": "godot-build", "domain": "construction"}
	cached, code := post("snapshot_receipt", lookup, str(a.Config["server_secret"]))
	if code != 200 || !truth(cached["found"]) || !truth(obj(cached["receipt"])["replayed"]) {
		t.Fatal(cached)
	}
	lookup["intent"] = M{"modified": true}
	conflict, code := post("snapshot_receipt", lookup, str(a.Config["server_secret"]))
	if code != 409 || conflict["error"] != "command_id_conflict" {
		t.Fatal(conflict)
	}
	exec(j.DB, "DELETE FROM domain_executors WHERE block=?", block)
	reject(t, "domain_executor_missing", func() { j.Replay(block, false) })
	j.Replay(block, true)
	stale := obj(clone(body))
	stale["command_id"] = "stale"
	rejected, code := post("construction_snapshot", stale, str(a.Config["server_secret"]))
	if code != 409 || rejected["error"] != "sequence_conflict" {
		t.Fatal(rejected)
	}
	invalid := obj(clone(body))
	invalid["command_id"] = "change-writer"
	invalid["expected_sequence"] = result["sequence"]
	obj(obj(invalid["state"])["field"])["writer"] = "forged"
	rejected, code = post("construction_snapshot", invalid, str(a.Config["server_secret"]))
	if code != 409 || rejected["error"] != "snapshot_scope_conflict" {
		t.Fatal(rejected)
	}
	reject(t, "construction_executor_moved", func() { j.FieldCommand(block, "legacy-build", M{"type": "field_build_step"}) })
	reopened := NewJournal(j.DB.DSN)
	defer reopened.Close()
	reopened.Clock = func() float64 { return *clock }
	reopened.Replay(block, false)
	reject(t, "construction_executor_moved", func() { reopened.FieldCommand(block, "old-after-restart", M{"type": "field_build_step"}) })
	*clock += 16
	expired, code := post("construction_snapshot", body, str(a.Config["server_secret"]))
	if code != 409 || expired["error"] != "field_writer_fenced" {
		t.Fatal(expired)
	}
}
func TestIndustrySnapshotProfilesAreCASProtected(t *testing.T) {
	a, j, w, d, _, post := fieldHTTPFixture(t)
	d["online"] = true
	if result, code := post("acquire", d, str(a.Config["server_secret"])); code != 200 {
		t.Fatal(result)
	}
	block := str(w["block_id"])
	j.EnableCampaign(block)
	input := obj(clone(d))
	input["actor"] = "owner"
	row, code := post("industry_inputs", input, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	state := obj(clone(row["state"]))
	obj(state["industry"])["revision"] = 1
	obj(obj(obj(state["industry"])["players"])["owner"])["health"] = 70
	request := M{"generation": d["generation"], "writer": d["writer"], "world": w, "command_id": "medical-result", "expected_sequence": row["sequence"], "profile_versions": row["profile_versions"], "state": state}
	// Another block may update a global player without changing this block's seq.
	oldProfile := campaignStoredProfile(j.DB, "owner")
	changed := obj(clone(oldProfile))
	changed["health"] = 80
	exec(j.DB, "UPDATE campaign_players SET payload=? WHERE player='owner'", canonical(changed))
	result, code := post("industry_snapshot", request, str(a.Config["server_secret"]))
	if code != 409 || result["error"] != "profile_version_conflict" {
		t.Fatal(result)
	}
	if !equal(j.Read(block)["state"], row["state"]) {
		t.Fatal("partial profile write")
	}
	exec(j.DB, "UPDATE campaign_players SET payload=? WHERE player='owner'", canonical(oldProfile))
	result, code = post("industry_snapshot", request, str(a.Config["server_secret"]))
	if code != 200 || n(campaignStoredProfile(j.DB, "owner")["health"]) != 70 {
		t.Fatal(result)
	}
	j.Replay(block, false)
	reject(t, "industry_executor_moved", func() { j.FieldCommand(block, "old-heal", M{"type": "field_industry_heal"}) })
}

func TestConstructionSnapshotRollback(t *testing.T) {
	a, j, w, d, _, post := fieldHTTPFixture(t)
	d["online"] = true
	row, code := post("acquire", d, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	body := M{"generation": d["generation"], "world": w, "writer": d["writer"], "command_id": "failed-build", "expected_sequence": row["sequence"], "state": clone(row["state"])}
	injectFailure(j.DB, "snapshot_fail", "UPDATE", "colonies")
	_, code = post("construction_snapshot", body, str(a.Config["server_secret"]))
	if code != 500 {
		t.Fatal(code)
	}
	removeFailure(j.DB, "snapshot_fail")
	if !equal(j.Replay(str(w["block_id"]), false)["state"], row["state"]) {
		t.Fatal("partial snapshot")
	}
	var count int
	must(j.DB.QueryRow("SELECT COUNT(*) FROM domain_executors").Scan(&count))
	if count != 0 {
		t.Fatal("executor choice committed alone")
	}
	result, code := post("construction_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 || truth(obj(result["receipt"])["replayed"]) {
		t.Fatal(result, code)
	}
}
