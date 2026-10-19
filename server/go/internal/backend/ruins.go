package backend

// Ruin reserves cannot be consumed by abstract gathering or field refills.
func looseScrap(resources M) int64 {
	reserved := int64(0)
	for _, value := range obj(resources["ruins"]) {
		reserved += n(value)
	}
	return max(int64(0), n(resources["scrap"])-reserved)
}

// Keep resource changes in the industry snapshot narrowly scoped to ruin
// initialization and one-unit digging. Other commands cannot rewrite deposits.
func validateRuinSnapshot(before, state, intent M) {
	old, next := obj(before["resources"]), obj(state["resources"])
	action := str(intent["action"])
	if action == "melee" {
		validateMeleeSnapshot(before, state, intent)
		return
	}
	if action == "chop" || action == "harvest" {
		validateHarvestSnapshot(before, state, intent)
		return
	}
	if action == "place" {
		validatePlaceSnapshot(before, state, intent)
		return
	}
	if action == "vehicle_harvest" || action == "vehicle_unload" {
		validateVehicleCargoSnapshot(before, state, intent)
		return
	}
	if action == "deposit" || action == "withdraw" {
		validateStashSnapshot(before, state, intent)
		return
	}
	if action == "spawn_resident" {
		validateResidentSpawnSnapshot(before, state, intent)
		return
	}
	if action == "place" {
		validatePlaceSnapshot(before, state, intent)
		return
	}
	if action != "seed_ruins" && action != "dig" {
		require(equal(old, next), "snapshot_scope_conflict")
		return
	}
	for key, value := range old {
		if key != "ruins" && key != "scrap" {
			require(equal(next[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range next {
		require(has(old, key) || key == "ruins", "snapshot_scope_conflict")
	}
	deposits := obj(next["ruins"])
	reserved := int64(0)
	for _, value := range deposits {
		require(integer(value) && n(value) >= 0 && n(value) <= 2, "invalid_ruin_stock")
		reserved += n(value)
	}
	require(reserved <= n(next["scrap"]), "invalid_ruin_stock")
	if action == "seed_ruins" {
		require(!has(old, "ruins") && equal(old["scrap"], next["scrap"]), "snapshot_scope_conflict")
		return
	}
	id := str(intent["target"])
	previous := obj(old["ruins"])
	require(len(previous) == len(deposits) && n(previous[id]) > 0, "ruin_exhausted")
	for key, value := range previous {
		expected := n(value)
		if key == id {
			expected--
		}
		require(has(deposits, key) && n(deposits[key]) == expected, "snapshot_scope_conflict")
	}
	require(n(next["scrap"]) == n(old["scrap"])-1, "snapshot_scope_conflict")
	oldInventory, nextInventory := obj(before["inventory"]), obj(state["inventory"])
	if has(before, "campaign") {
		actor := str(intent["actor"])
		oldInventory = obj(obj(obj(obj(before["campaign"])["assets"])[actor])["inventory"])
		nextInventory = obj(obj(obj(obj(state["campaign"])["assets"])[actor])["inventory"])
	}
	require(n(nextInventory["scrap"]) == n(oldInventory["scrap"])+1, "snapshot_scope_conflict")
}
