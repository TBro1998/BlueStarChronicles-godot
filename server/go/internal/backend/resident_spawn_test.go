package backend

import "testing"

func residentSpawnFixture() (M, M, M) {
	field := M{"online": true, "generation": "g", "writer": "w", "lease_until": 1000, "revision": 3, "budget": 0, "residents": []any{"old"},
		"snapshot": M{"schema": 1, "stock": 0, "delivered": 0, "dropped": 0, "delivered_by": M{}, "units": M{
			"old": M{"position": []any{3.0, 8.0}, "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0}}}}
	before := M{"resources": M{"scrap": 50}, "construction": M{"buildings": M{}}, "field": field,
		"residents": M{"old": M{"hunger": 0, "fatigue": 0, "work": "gather_scrap", "progress": 0, "status": "idle", "owner": "bob", "sex": "male"}},
		"campaign": M{"block": "here", "assets": M{
			"alice": M{"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": []any{10, 10}, "inventory": M{"scrap": 12, "food": 100}},
			"bob":   M{"kind": "outpost", "status": "active", "health": 200, "shield": 100, "cell": []any{20, 20}, "inventory": M{"scrap": 12, "food": 100}}}},
		"industry": M{"revision": 4, "defense": M{"status": "ready"}, "players": M{"alice": M{"health": 100}}}}
	after := obj(clone(before))
	inv := obj(obj(obj(obj(after["campaign"])["assets"])["alice"])["inventory"])
	inv["scrap"], inv["food"] = 10, 80
	obj(after["residents"])["rnew"] = M{"hunger": 0, "fatigue": 0, "work": nil, "progress": 0, "status": "idle", "owner": "alice", "sex": "female"}
	f := obj(after["field"])
	f["residents"] = []any{"old", "rnew"}
	obj(obj(f["snapshot"])["units"])["rnew"] = M{"position": []any{11, 10}, "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0}
	industry := obj(after["industry"])
	industry["revision"] = 5
	industry["resident_spawn_spent"] = M{"food": 20, "scrap": 2}
	intent := M{"action": "spawn_resident", "actor": "alice", "resident": "rnew", "sex": "female", "cell": []any{11, 10}}
	return before, after, intent
}

func TestResidentSpawnConservation(t *testing.T) {
	before, after, intent := residentSpawnFixture()
	validateRuinSnapshot(before, after, intent)
	// A second resident adds to the same ledger.
	next := obj(clone(after))
	inv := obj(obj(obj(obj(next["campaign"])["assets"])["alice"])["inventory"])
	inv["scrap"], inv["food"] = 8, 60
	obj(next["residents"])["rtwo"] = M{"hunger": 0, "fatigue": 0, "work": nil, "progress": 0, "status": "idle", "owner": "alice", "sex": "male"}
	f := obj(next["field"])
	f["residents"] = []any{"old", "rnew", "rtwo"}
	obj(obj(f["snapshot"])["units"])["rtwo"] = M{"position": []any{9, 10}, "health": 100, "cargo": 0, "reserved": false, "cooldown": 0}
	industry := obj(next["industry"])
	industry["revision"] = 6
	industry["resident_spawn_spent"] = M{"food": 40, "scrap": 4}
	validateRuinSnapshot(after, next, M{"action": "spawn_resident", "actor": "alice", "resident": "rtwo", "sex": "male", "cell": []any{9, 10}})
	// The block field roster is full at three.
	reject(t, "resident_capacity", func() {
		validateRuinSnapshot(next, next, M{"action": "spawn_resident", "actor": "alice", "resident": "rthree", "sex": "male", "cell": []any{9, 9}})
	})
}

func TestResidentSpawnRejectsForgery(t *testing.T) {
	cases := map[string]string{
		"free_resident": "snapshot_scope_conflict", "other_base": "snapshot_scope_conflict", "ledger": "snapshot_scope_conflict",
		"revision": "snapshot_scope_conflict", "hurt_unit": "snapshot_scope_conflict", "carrying_unit": "snapshot_scope_conflict",
		"working": "snapshot_scope_conflict", "wrong_owner": "snapshot_scope_conflict", "extra_resident": "snapshot_scope_conflict",
		"off_roster": "snapshot_scope_conflict", "moved_cell": "snapshot_scope_conflict", "resources": "snapshot_scope_conflict",
		"field_lease": "snapshot_scope_conflict", "sex": "invalid_sex", "outpost": "resident_ship_required",
		"existing": "resident_exists", "poor": "resident_materials_required", "cell": "invalid_field_integer"}
	for mutation, code := range cases {
		t.Run(mutation, func(t *testing.T) {
			before, after, intent := residentSpawnFixture()
			alice := obj(obj(obj(after["campaign"])["assets"])["alice"])
			unit := obj(obj(obj(obj(after["field"])["snapshot"])["units"])["rnew"])
			resident := obj(obj(after["residents"])["rnew"])
			switch mutation {
			case "free_resident":
				obj(alice["inventory"])["food"] = 100
			case "other_base":
				obj(obj(obj(obj(after["campaign"])["assets"])["bob"])["inventory"])["food"] = 99
			case "ledger":
				obj(obj(after["industry"])["resident_spawn_spent"])["scrap"] = 0
			case "revision":
				obj(after["industry"])["revision"] = 4
			case "hurt_unit":
				unit["health"] = 50
			case "carrying_unit":
				unit["cargo"] = 1
			case "working":
				resident["work"] = "gather_scrap"
			case "wrong_owner":
				resident["owner"] = "bob"
			case "extra_resident":
				obj(after["residents"])["ghost"] = M{"owner": "alice"}
			case "off_roster":
				obj(after["field"])["residents"] = []any{"old"}
			case "moved_cell":
				unit["position"] = []any{12, 10}
			case "resources":
				obj(after["resources"])["scrap"] = 49
			case "field_lease":
				obj(after["field"])["lease_until"] = 2000
			case "sex":
				intent["sex"] = "other"
			case "outpost":
				intent["actor"] = "bob"
			case "existing":
				intent["resident"] = "old"
			case "poor":
				obj(obj(obj(obj(before["campaign"])["assets"])["alice"])["inventory"])["food"] = 19
			case "cell":
				intent["cell"] = []any{11, 40}
			}
			reject(t, code, func() { validateRuinSnapshot(before, after, intent) })
		})
	}
}

// Real Godot reducer + HTTP + PostgreSQL: the resident, the field roster and
// the ship stock change in one journal event that replays from genesis.
func TestResidentSpawnPersistenceAndReplay(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	block, secret := str(w["block_id"]), str(a.Config["server_secret"])
	j.EnableExpedition(block)
	j.Command(block, "ship-bob", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	d["online"] = true
	if r, code := post("acquire", d, secret); code != 200 {
		t.Fatal(r)
	}
	worker := gameplayWorker(t)
	inputs := obj(clone(d))
	inputs["actor"] = "bob"
	request := func(id, resident, sex string, cell []any) M {
		t.Helper()
		row, code := post("industry_inputs", inputs, secret)
		if code != 200 {
			t.Fatal(row)
		}
		state := obj(row["state"])
		intent := M{"action": "spawn_resident", "actor": "bob", "command_id": id, "resident": resident, "sex": sex, "cell": cell}
		command := obj(clone(intent))
		command["type"] = "field_industry_spawn_resident"
		command["now"] = int64(*clock)
		command["generation"] = d["generation"]
		command["writer"] = d["writer"]
		command["industry_revision"] = n(obj(state["industry"])["revision"])
		after := worker.Apply(state, command)
		return M{"generation": d["generation"], "world": w, "writer": d["writer"], "command_id": id, "expected_sequence": row["sequence"], "profile_versions": row["profile_versions"], "state": after, "intent": intent}
	}
	spawn := request("spawn-one", "rbob1", "female", []any{12, 8})
	forged := obj(clone(spawn))
	forged["command_id"] = "forged-spawn"
	obj(obj(obj(obj(obj(forged["state"])["campaign"])["assets"])["bob"])["inventory"])["food"] = 100
	if r, code := post("industry_snapshot", forged, secret); code != 409 || r["error"] != "snapshot_scope_conflict" {
		t.Fatal("forged spawn accepted", r, code)
	}
	for i := 0; i < 2; i++ {
		r, code := post("industry_snapshot", spawn, secret)
		if code != 200 || truth(obj(r["receipt"])["replayed"]) != (i == 1) {
			t.Fatal(r, code)
		}
	}
	state := obj(j.Read(block)["state"])
	resident := obj(obj(state["residents"])["rbob1"])
	if resident["owner"] != "bob" || resident["sex"] != "female" || resident["work"] != nil {
		t.Fatal(resident)
	}
	field := obj(state["field"])
	if !has(obj(obj(field["snapshot"])["units"]), "rbob1") || len(arr(field["residents"])) != 2 {
		t.Fatal(field)
	}
	inv := obj(obj(obj(obj(state["campaign"])["assets"])["bob"])["inventory"])
	if n(inv["food"]) != 80 || n(inv["scrap"]) != 10 {
		t.Fatal("cost not applied exactly once", inv)
	}
	// The next field checkpoint must carry the new unit; the roster now has two.
	save := obj(clone(d))
	save["command_id"] = "save-after-spawn"
	save["revision"] = n(field["revision"]) // journal integers stay integers
	// As FieldAuthority.snapshot(): counters are integers, positions may be fractional.
	snapshot := obj(clone(field["snapshot"]))
	for _, key := range []string{"schema", "stock", "delivered", "dropped"} {
		snapshot[key] = n(snapshot[key])
	}
	for _, value := range obj(snapshot["units"]) {
		u := obj(value)
		u["health"], u["cargo"] = n(u["health"]), n(u["cargo"])
	}
	save["snapshot"] = snapshot
	if r, code := post("save", save, secret); code != 200 {
		t.Fatal(r, code)
	}
	j.Replay(block, false)
}
