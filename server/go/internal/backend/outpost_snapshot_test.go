package backend

import "testing"

// Execute actual Godot construction rules, then the authenticated PostgreSQL
// snapshot boundary. Seed only portable input; never use retired menu cargo.
func TestOutpostBackpackConstructionPersistenceAndReplay(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	block, secret := str(w["block_id"]), str(a.Config["server_secret"])
	j.EnableExpedition(block)
	d["online"] = true
	if r, code := post("acquire", d, secret); code != 200 {
		t.Fatal(r)
	}
	home := "grid-v1/6034/2424"
	j.Create(home, M{"scrap": 100})
	j.EnableExpedition(home)
	j.Command(home, "ship-bob", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	j.CampaignArrive(block, "bob", "01234567890123456789012345678901ab")
	profile := j.CampaignProfile("bob")
	profile["backpack"] = M{"schema": 1, "items": M{"scrap": 8, "wood": 5}, "slots": []any{"", "", "", "", "", "", "", "", "", ""}, "selected": 0}
	putCampaignProfile(j.DB, "bob", profile)
	worker := gameplayWorker(t)
	inputs := obj(clone(d))
	inputs["actor"] = "bob"
	building := "core"
	makeRequest := func(action, id string) M {
		t.Helper()
		row, code := post("construction_inputs", inputs, secret)
		if code != 200 {
			t.Fatal(row)
		}
		state := obj(row["state"])
		intent := M{"action": "field_build_" + action, "actor": "bob", "building": building, "building_type": "outpost_core", "cell": []any{20, 20}, "height": 0, "rotation": 0, "build_revision": n(obj(state["construction"])["revision"])}
		command := obj(clone(intent))
		command["type"] = intent["action"]
		command["now"] = int64(*clock)
		command["generation"] = d["generation"]
		command["writer"] = d["writer"]
		after := worker.Apply(state, command)
		return M{"generation": d["generation"], "world": w, "writer": d["writer"], "command_id": id, "expected_sequence": row["sequence"], "profile_versions": row["profile_versions"], "state": after, "intent": intent}
	}
	plan := makeRequest("plan", "plan-core")
	if _, code := post("construction_snapshot", plan, "not-a-server"); code != 403 {
		t.Fatal("snapshot accepted player credentials", code)
	}
	forged := obj(clone(plan))
	forged["command_id"] = "early-asset"
	obj(obj(obj(forged["state"])["campaign"])["assets"])["bob"] = M{"kind": "outpost", "building": "core", "status": "active"}
	if r, code := post("construction_snapshot", forged, secret); code != 409 || r["error"] != "snapshot_scope_conflict" {
		t.Fatal("unfinished core granted asset", r, code)
	}
	before := j.Read(block)
	oldProfile := j.CampaignProfile("bob")
	changed := obj(clone(oldProfile))
	changed["health"] = 80
	putCampaignProfile(j.DB, "bob", changed)
	if r, code := post("construction_snapshot", plan, secret); code != 409 || r["error"] != "profile_version_conflict" {
		t.Fatal(r, code)
	}
	if !equal(before, j.Read(block)) {
		t.Fatal("stale profile partially committed")
	}
	putCampaignProfile(j.DB, "bob", oldProfile)
	injectFailure(j.DB, "outpost_fail", "UPDATE", "colonies")
	if _, code := post("construction_snapshot", plan, secret); code != 500 {
		t.Fatal(code)
	}
	removeFailure(j.DB, "outpost_fail")
	if !equal(oldProfile, j.CampaignProfile("bob")) || !equal(before, j.Read(block)) {
		t.Fatal("rollback consumed backpack")
	}
	for i := 0; i < 2; i++ {
		r, code := post("construction_snapshot", plan, secret)
		if code != 200 || truth(obj(r["receipt"])["replayed"]) != (i == 1) {
			t.Fatal(r, code)
		}
	}
	if n(obj(obj(j.CampaignProfile("bob")["backpack"])["items"])["scrap"]) != 4 {
		t.Fatal("backpack cost duplicated")
	}
	if has(obj(obj(obj(j.Read(block)["state"])["campaign"])["assets"]), "bob") {
		t.Fatal("unfinished core granted a base")
	}
	// Ship deployment cannot replace an unfinished core during asynchronous work.
	reject(t, "outpost_under_construction", func() {
		j.Command(block, "racing-ship", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	})
	cancel := makeRequest("cancel", "cancel-core")
	for i := 0; i < 2; i++ {
		if r, code := post("construction_snapshot", cancel, secret); code != 200 {
			t.Fatal(r, code)
		}
	}
	if n(obj(obj(j.CampaignProfile("bob")["backpack"])["items"])["scrap"]) != 8 {
		t.Fatal("refund missing or duplicated")
	}
	building = "core-2"
	if r, code := post("construction_snapshot", makeRequest("plan", "plan-again"), secret); code != 200 {
		t.Fatal(r, code)
	}
	for i := 1; i <= 5; i++ {
		*clock += 2
		req := makeRequest("step", "step-"+string(rune('0'+i)))
		if r, code := post("construction_snapshot", req, secret); code != 200 {
			t.Fatalf("step %d: %v code %d", i, r, code)
		}
	}
	state := obj(j.Read(block)["state"])
	asset := obj(obj(obj(state["campaign"])["assets"])["bob"])
	if asset["kind"] != "outpost" || asset["building"] != "core-2" || n(obj(asset["inventory"])["scrap"]) != 0 || n(obj(asset["inventory"])["food"]) != 0 {
		t.Fatal(asset)
	}
	if n(obj(obj(j.CampaignProfile("bob")["backpack"])["items"])["wood"]) != 5 {
		t.Fatal("unrelated backpack item changed")
	}
	j.Replay(block, false)
	reopened := NewJournal(j.DB.DSN)
	defer reopened.Close()
	if !equal(reopened.Read(block)["state"], state) {
		t.Fatal("cold restore changed construction")
	}
	reopened.Replay(block, false)
}
