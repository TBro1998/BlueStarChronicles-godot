package backend

// Materials a player may move between the portable backpack and their base in
// the current block; mirrors Equipment.STASH_MATERIALS on the Godot side.
var stashMaterials = map[string]bool{"scrap": true, "alloy": true, "wood": true, "wheat": true}

const stashLimit = 10000

// Starter backpack assumed for a committed profile that has none yet.
func profileBackpack(profile M) M {
	if !has(profile, "backpack") {
		return M{"schema": 1, "items": M{"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1}, "slots": []any{"", "", "", "", "", "", "", "", "", ""}, "selected": 0}
	}
	return obj(profile["backpack"])
}

// Conservation for an atomic backpack ↔ base transfer. Reach, life and base
// status are checked by the fenced Godot authority; here every unit leaving
// one side must land on the other, the block ledger must record it, and no
// other block or asset state may change.
func validateStashSnapshot(before, state, intent M) {
	actor := str(intent["actor"])
	items := obj(intent["items"])
	require(len(items) >= 1 && len(items) <= len(stashMaterials), "invalid_stash")
	baseGain := map[string]int64{}
	sign := int64(1)
	if intent["action"] == "withdraw" {
		sign = -1
	}
	for material, value := range items {
		require(stashMaterials[material] && integer(value) && n(value) >= 1 && n(value) <= stashLimit, "invalid_stash")
		baseGain[material] = sign * n(value)
	}
	require(equal(before["resources"], state["resources"]) && equal(before["construction"], state["construction"]), "snapshot_scope_conflict")

	oldAssets, newAssets := obj(obj(before["campaign"])["assets"]), obj(obj(state["campaign"])["assets"])
	oldAsset, newAsset := obj(oldAssets[actor]), obj(newAssets[actor])
	require(oldAsset["status"] == "active" && len(oldAsset) == len(newAsset), "snapshot_scope_conflict")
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
	require(sameDelta(cargoDelta(obj(oldAsset["inventory"]), obj(newAsset["inventory"])), baseGain), "snapshot_scope_conflict")

	oldIndustry, newIndustry := obj(before["industry"]), obj(state["industry"])
	ledger := "stash_deposited"
	if sign < 0 {
		ledger = "stash_withdrawn"
	}
	for key, value := range oldIndustry {
		if key != "players" && key != "revision" && key != ledger {
			require(equal(newIndustry[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range newIndustry {
		require(has(oldIndustry, key) || key == ledger, "snapshot_scope_conflict")
	}
	require(n(newIndustry["revision"]) == n(oldIndustry["revision"])+1, "snapshot_scope_conflict")
	recorded := cargoDelta(obj(oldIndustry[ledger]), obj(newIndustry[ledger]))
	for material, amount := range baseGain {
		require(recorded[material] == sign*amount, "snapshot_scope_conflict")
	}
	require(len(recorded) == len(baseGain), "snapshot_scope_conflict")

	// Profiles are fenced by version in domainSnapshot; as with melee, only the
	// actor's backpack is compared with the block's committed copy.
	oldProfile := obj(obj(oldIndustry["players"])[actor])
	newProfile := obj(obj(newIndustry["players"])[actor])
	expected := obj(clone(profileBackpack(oldProfile)))
	expectedItems := obj(expected["items"])
	for material, amount := range baseGain {
		expectedItems[material] = n(expectedItems[material]) - amount
	}
	require(equal(expected, newProfile["backpack"]), "snapshot_scope_conflict")
}
