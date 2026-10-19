package backend

import (
	"strconv"
	"strings"
)

// Whether a melee sweep touched any metre of the world, as opposed to a tree, a crop, a
// player or a vehicle.
func hasVoxelTargets(intent M) bool {
	targets, ok := intent["melee_targets"].([]any)
	if !ok {
		return false
	}
	for _, value := range targets {
		if str(obj(value)["kind"]) == "voxel" {
			return true
		}
	}
	return false
}

func validateMeleeSnapshot(before, state, intent M) {
	// Infrastructure conservation check for an atomic Godot melee sweep. Geometry, ownership,
	// life and damage are still executed by the fenced Godot authority; this only proves the
	// books balance.
	//
	// A swing that broke blocks pays through the block ledger instead of the harvest counter,
	// so it has its own arithmetic. In practice a swing is one or the other: a pickaxe breaks
	// metres, an axe fells a tree, and the reducer refuses a target it has no tool for.
	if hasVoxelTargets(intent) {
		validateMineSnapshot(before, state, intent)
		return
	}
	actor := str(intent["actor"])
	oldProfile := obj(obj(obj(before["industry"])["players"])[actor])
	oldPack := profileBackpack(oldProfile)
	slots, ok := oldPack["slots"].([]any)
	selected := n(oldPack["selected"])
	require(ok && len(slots) == 10 && selected >= 0 && selected < 10, "invalid_slot")
	item := str(slots[selected])
	require(item != "gun", "melee_required")
	expectedResources := obj(clone(before["resources"]))
	expectedItems := obj(clone(oldPack["items"]))
	targets, ok := intent["melee_targets"].([]any)
	require(ok && len(targets) <= 64, "invalid_targets")
	seen := map[string]bool{}
	dug := int64(0)
	for _, value := range targets {
		hit := obj(value)
		kind, id := str(hit["kind"]), str(hit["id"])
		key := kind + ":" + id
		require(!seen[key], "invalid_targets")
		seen[key] = true
		switch kind {
		case "tree", "crop":
			parts := strings.Split(id, ":")
			require(len(parts) == 4 && parts[0] == kind, "resource_missing")
			for _, p := range parts[1:] {
				_, err := strconv.Atoi(p)
				require(err == nil, "resource_missing")
			}
			if !has(expectedResources, "harvested") {
				expectedResources["harvested"] = M{}
			}
			deposits := obj(expectedResources["harvested"])
			hits := n(deposits[id])
			limit, step, yield, material := int64(1), int64(1), int64(1), "wheat"
			if kind == "tree" {
				limit, yield, material = 3, 3, "wood"
				if item == "axe" {
					step, yield = 2, 5
				}
			}
			require(hits >= 0 && hits < limit, "resource_exhausted")
			deposits[id] = min(limit, hits+step)
			if hits+step >= limit {
				expectedItems[material] = n(expectedItems[material]) + yield
			}
		case "ruin":
			// Retired: a dig used to spend one of a building's two reserved units. Mining is
			// per metre now and arrives as `kind: "voxel"` with its block id, which is checked
			// by validateMineSnapshot. An old client that still sends a ruin target is
			// refused rather than quietly paid under the old ledger.
			require(false, "invalid_targets")
		case "enemy", "player", "vehicle":
			// Combat changes no deposits or backpack items.
		default:
			require(false, "invalid_targets")
		}
	}
	require(equal(expectedResources, state["resources"]), "snapshot_scope_conflict")
	// Scrap dug into a portable backpack leaves the block; the ledger records it.
	require(n(obj(state["industry"])["dug_scrap"]) == n(obj(before["industry"])["dug_scrap"])+dug, "snapshot_scope_conflict")
	nextPack := obj(obj(obj(obj(state["industry"])["players"])[actor])["backpack"])
	expectedPack := obj(clone(oldPack))
	expectedPack["items"] = expectedItems
	require(equal(expectedPack, nextPack), "snapshot_scope_conflict")
}
