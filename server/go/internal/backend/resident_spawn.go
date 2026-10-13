package backend

// Ship-born residents; mirrors scripts/simulation/resident_rules.gd.
var residentSpawnCost = map[string]int64{"food": 20, "scrap": 2}
var residentSexes = map[string]bool{"male": true, "female": true}

const residentFieldCap = 3
const residentRosterLimit = 500

// One resident from the actor's active ship. The cost leaves that ship's stock
// and is recorded in the block ledger; the resident joins the roster and the
// running field roster together, idle and unhurt at the executor's cell. Life,
// terrain and reachability of that cell are checked by the fenced Godot authority.
func validateResidentSpawnSnapshot(before, state, intent M) {
	require(has(before, "campaign"), "campaign_required")
	actor := identifier(intent["actor"])
	rid := identifier(intent["resident"])
	sex := str(intent["sex"])
	require(residentSexes[sex], "invalid_sex")
	cell := arr(intent["cell"])
	require(len(cell) == 2, "invalid_field_integer")
	for _, v := range cell {
		fieldInteger(v, 0, 32)
	}
	oldAssets, newAssets := obj(obj(before["campaign"])["assets"]), obj(obj(state["campaign"])["assets"])
	oldAsset, newAsset := obj(oldAssets[actor]), obj(newAssets[actor])
	require(oldAsset["kind"] == "ship" && oldAsset["status"] == "active", "resident_ship_required")
	require(equal(before["resources"], state["resources"]) && equal(before["construction"], state["construction"]), "snapshot_scope_conflict")

	oldResidents := obj(before["residents"])
	oldField := obj(before["field"])
	roster := arr(oldField["residents"])
	require(!has(oldResidents, rid), "resident_exists")
	require(len(roster) < residentFieldCap && len(oldResidents) < residentRosterLimit, "resident_capacity")
	expectedResidents := obj(clone(oldResidents))
	expectedResidents[rid] = M{"hunger": 0, "fatigue": 0, "work": nil, "progress": 0, "status": "idle", "owner": actor, "sex": sex}
	require(equal(expectedResidents, state["residents"]), "snapshot_scope_conflict")
	expectedField := obj(clone(oldField))
	expectedField["residents"] = append(arr(clone(roster)), rid)
	obj(obj(expectedField["snapshot"])["units"])[rid] = M{"position": clone(cell), "health": 100, "cargo": 0, "reserved": false, "cooldown": 0}
	require(equal(expectedField, state["field"]), "snapshot_scope_conflict")

	require(len(oldAsset) == len(newAsset), "snapshot_scope_conflict")
	for id, value := range oldAssets {
		if id != actor {
			require(equal(newAssets[id], value), "snapshot_scope_conflict")
		}
	}
	for key, value := range oldAsset {
		if key != "inventory" {
			require(equal(newAsset[key], value), "snapshot_scope_conflict")
		}
	}
	spent := map[string]int64{}
	for item, amount := range residentSpawnCost {
		require(n(obj(oldAsset["inventory"])[item]) >= amount, "resident_materials_required")
		spent[item] = -amount
	}
	require(sameDelta(cargoDelta(obj(oldAsset["inventory"]), obj(newAsset["inventory"])), spent), "snapshot_scope_conflict")

	// The ledger keeps ship stock spent on residents in the block accounts.
	oldIndustry, newIndustry := obj(before["industry"]), obj(state["industry"])
	const ledger = "resident_spawn_spent"
	for key, value := range oldIndustry {
		if key != "revision" && key != ledger {
			require(equal(newIndustry[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range newIndustry {
		require(has(oldIndustry, key) || key == ledger, "snapshot_scope_conflict")
	}
	require(n(newIndustry["revision"]) == n(oldIndustry["revision"])+1, "snapshot_scope_conflict")
	recorded := cargoDelta(obj(oldIndustry[ledger]), obj(newIndustry[ledger]))
	require(sameDelta(recorded, residentSpawnCost), "snapshot_scope_conflict")
}
