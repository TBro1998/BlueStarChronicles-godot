package backend

import "testing"

func vehicleCargoFixture() (M, M) {
	before := M{
		"resources": M{"scrap": 5, "ruins": M{"r1": 2, "r2": 1}, "harvested": M{"tree:1:1:0": 1}},
		"industry":  M{"vehicles": M{"v1": M{"owner": "alice", "status": "ready", "cargo": M{"wood": 3}}}},
		"campaign":  M{"assets": M{"alice": M{"status": "active", "inventory": M{"scrap": 10}}}},
	}
	return before, obj(clone(before))
}

func vehicleOf(state M) M { return obj(obj(obj(state["industry"])["vehicles"])["v1"]) }
func aliceInventory(state M) M {
	return obj(obj(obj(obj(state["campaign"])["assets"])["alice"])["inventory"])
}

func TestVehicleHarvestConservation(t *testing.T) {
	before, after := vehicleCargoFixture()
	// Two arm hits finish the tree: wood lands in cargo, not the outpost.
	obj(obj(after["resources"])["harvested"])["tree:1:1:0"] = 3
	obj(vehicleOf(after)["cargo"])["wood"] = 6
	validateRuinSnapshot(before, after, M{"action": "vehicle_harvest", "vehicle": "v1", "kind": "tree", "target": "tree:1:1:0"})
	// A partial crop hit on a fresh deposit is not possible (limit 1), so check
	// a partial tree hit instead: no yield before the last hit.
	partial := obj(clone(before))
	obj(obj(partial["resources"])["harvested"])["tree:2:2:0"] = 2
	validateRuinSnapshot(before, partial, M{"action": "vehicle_harvest", "vehicle": "v1", "kind": "tree", "target": "tree:2:2:0"})
	// A ruin bite moves the same scrap out of the deposit and the block stock.
	ruin := obj(clone(before))
	obj(obj(ruin["resources"])["ruins"])["r1"] = 0
	obj(ruin["resources"])["scrap"] = 3
	obj(vehicleOf(ruin)["cargo"])["scrap"] = 2
	validateRuinSnapshot(before, ruin, M{"action": "vehicle_harvest", "vehicle": "v1", "kind": "ruin", "target": "r1"})
}

func TestVehicleHarvestRejectsForgery(t *testing.T) {
	for _, mutation := range []string{"extra_wood", "early_yield", "free_scrap", "stock", "other_deposit", "outpost", "bad_id"} {
		t.Run(mutation, func(t *testing.T) {
			before, after := vehicleCargoFixture()
			intent := M{"action": "vehicle_harvest", "vehicle": "v1", "kind": "tree", "target": "tree:1:1:0"}
			code := "snapshot_scope_conflict"
			obj(obj(after["resources"])["harvested"])["tree:1:1:0"] = 3
			obj(vehicleOf(after)["cargo"])["wood"] = 6
			switch mutation {
			case "extra_wood":
				obj(vehicleOf(after)["cargo"])["wood"] = 7
			case "early_yield":
				obj(obj(after["resources"])["harvested"])["tree:1:1:0"] = 2
			case "free_scrap":
				obj(vehicleOf(after)["cargo"])["scrap"] = 1
			case "stock":
				obj(after["resources"])["scrap"] = 4
			case "other_deposit":
				obj(obj(after["resources"])["harvested"])["crop:1:1:1"] = 1
			case "outpost":
				aliceInventory(after)["wood"] = 3
			case "bad_id":
				intent["target"] = "tree:x:1:0"
				code = "resource_missing"
			}
			reject(t, code, func() { validateRuinSnapshot(before, after, intent) })
		})
	}
	before, after := vehicleCargoFixture()
	obj(obj(after["resources"])["ruins"])["r1"] = 1
	obj(vehicleOf(after)["cargo"])["scrap"] = 1
	reject(t, "snapshot_scope_conflict", func() {
		validateRuinSnapshot(before, after, M{"action": "vehicle_harvest", "vehicle": "v1", "kind": "ruin", "target": "r1"})
	})
}

func TestVehicleUnloadConservation(t *testing.T) {
	before, after := vehicleCargoFixture()
	delete(vehicleOf(after), "cargo")
	aliceInventory(after)["wood"] = 3
	intent := M{"action": "vehicle_unload", "vehicle": "v1"}
	validateRuinSnapshot(before, after, intent)
	for _, mutation := range []string{"lost", "minted", "kept", "resources"} {
		t.Run(mutation, func(t *testing.T) {
			_, bad := vehicleCargoFixture()
			delete(vehicleOf(bad), "cargo")
			aliceInventory(bad)["wood"] = 3
			switch mutation {
			case "lost":
				aliceInventory(bad)["wood"] = 2
			case "minted":
				aliceInventory(bad)["scrap"] = 11
			case "kept":
				vehicleOf(bad)["cargo"] = M{"wood": 3}
			case "resources":
				obj(bad["resources"])["scrap"] = 4
			}
			reject(t, "snapshot_scope_conflict", func() { validateRuinSnapshot(before, bad, intent) })
		})
	}
}

func TestMeleeVehicleHitChangesNoResources(t *testing.T) {
	before, after, intent := meleeFixture()
	after = obj(clone(before))
	intent["melee_targets"] = []any{M{"kind": "vehicle", "id": "v1", "part": 3}}
	validateRuinSnapshot(before, after, intent)
}
