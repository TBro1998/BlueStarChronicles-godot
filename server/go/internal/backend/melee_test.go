package backend

import "testing"

func meleeFixture() (M, M, M) {
	pack := M{"schema": 1, "items": M{"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1}, "slots": []any{"", "axe", "pickaxe", "sword", "gun", "", "", "", "", ""}, "selected": 1}
	before := M{"resources": M{"scrap": 5, "ruins": M{"ruin": 2}}, "industry": M{"players": M{"alice": M{"backpack": pack}}}}
	after := obj(clone(before))
	obj(after["resources"])["harvested"] = M{"tree:1:1:0": 2, "crop:1:1:1": 1}
	obj(obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"])["wheat"] = 1
	intent := M{"action": "melee", "actor": "alice", "melee_targets": []any{M{"kind": "tree", "id": "tree:1:1:0"}, M{"kind": "crop", "id": "crop:1:1:1"}}}
	return before, after, intent
}

func TestMeleeConservationAxeMultipleResources(t *testing.T) {
	before, after, intent := meleeFixture()
	validateRuinSnapshot(before, after, intent)
	next := obj(clone(after))
	obj(obj(next["resources"])["harvested"])["tree:1:1:0"] = 3
	obj(obj(obj(obj(obj(next["industry"])["players"])["alice"])["backpack"])["items"])["wood"] = 5
	intent["melee_targets"] = []any{M{"kind": "tree", "id": "tree:1:1:0"}}
	validateRuinSnapshot(after, next, intent)
	reject(t, "resource_exhausted", func() { validateRuinSnapshot(next, next, intent) })
}

func TestMeleeConservationRejectsForgery(t *testing.T) {
	for _, mutation := range []string{"extra_deposit", "early_reward", "stock", "equipment", "duplicate", "gun"} {
		t.Run(mutation, func(t *testing.T) {
			before, after, intent := meleeFixture()
			code := "snapshot_scope_conflict"
			pack := obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])
			switch mutation {
			case "extra_deposit":
				obj(obj(after["resources"])["harvested"])["crop:1:1:2"] = 1
			case "early_reward":
				obj(pack["items"])["wood"] = 5
			case "stock":
				obj(after["resources"])["scrap"] = 4
			case "equipment":
				pack["selected"] = 4
			case "duplicate":
				intent["melee_targets"] = []any{M{"kind": "tree", "id": "tree:1:1:0"}, M{"kind": "tree", "id": "tree:1:1:0"}}
				code = "invalid_targets"
			case "gun":
				obj(obj(obj(obj(before["industry"])["players"])["alice"])["backpack"])["selected"] = 4
				code = "melee_required"
			}
			reject(t, code, func() { validateRuinSnapshot(before, after, intent) })
		})
	}
}

func TestMeleeSnapshotPersistenceAndReplay(t *testing.T) {
	a, j, world, deployment, _, post := fieldHTTPFixture(t)
	deployment["online"] = true
	row, code := post("acquire", deployment, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	state := obj(clone(row["state"]))
	state["industry"] = M{"schema": 1, "revision": 1, "order": M{}, "defense": M{"status": "ready"}, "players": M{"alice": M{"backpack": M{"schema": 1, "items": M{"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1, "wheat": 2}, "slots": []any{"", "axe", "pickaxe", "sword", "gun", "", "", "", "", ""}, "selected": 0}}}}
	obj(state["resources"])["harvested"] = M{"crop:1:1:1": 1, "crop:1:1:2": 1}
	body := M{"generation": deployment["generation"], "writer": deployment["writer"], "world": world, "command_id": "melee-crops", "expected_sequence": row["sequence"], "state": state, "intent": M{"action": "melee", "actor": "alice", "melee_targets": []any{M{"kind": "crop", "id": "crop:1:1:1"}, M{"kind": "crop", "id": "crop:1:1:2"}}}}
	row, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	retry, status := post("industry_snapshot", body, str(a.Config["server_secret"]))
	if status != 200 || !truth(obj(retry["receipt"])["replayed"]) || !equal(row["state"], retry["state"]) {
		t.Fatal(retry)
	}
	j.Replay(str(world["block_id"]), false)
}
