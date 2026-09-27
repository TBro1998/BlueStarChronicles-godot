package backend

import (
	"strconv"
	"strings"
)

// One gathering receipt changes one deposit and credits only the final hit.
// Position, land cover and line of sight are checked by the Godot authority.
func validateHarvestSnapshot(before, state, intent M) {
	old, next := obj(before["resources"]), obj(state["resources"])
	for key, value := range old {
		if key != "harvested" {
			require(equal(next[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range next {
		require(has(old, key) || key == "harvested", "snapshot_scope_conflict")
	}
	id := str(intent["target"])
	parts := strings.Split(id, ":")
	kind, item, limit, yield := "crop", "wheat", int64(1), int64(1)
	if intent["action"] == "chop" {
		kind, item, limit, yield = "tree", "wood", 3, 3
	}
	require(len(parts) == 4 && parts[0] == kind, "resource_missing")
	for _, part := range parts[1:] {
		_, err := strconv.Atoi(part)
		require(err == nil, "resource_missing")
	}
	previous, deposits := obj(old["harvested"]), obj(next["harvested"])
	hits := n(previous[id])
	require(hits >= 0 && hits < limit, "resource_exhausted")
	require(integer(deposits[id]) && n(deposits[id]) == hits+1, "snapshot_scope_conflict")
	for key, value := range previous {
		if key != id {
			require(equal(deposits[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range deposits {
		require(has(previous, key) || key == id, "snapshot_scope_conflict")
	}
	oldInventory, nextInventory := obj(before["inventory"]), obj(state["inventory"])
	if has(before, "campaign") {
		actor := str(intent["actor"])
		oldInventory = obj(obj(obj(obj(before["campaign"])["assets"])[actor])["inventory"])
		nextInventory = obj(obj(obj(obj(state["campaign"])["assets"])[actor])["inventory"])
	}
	if hits+1 < limit {
		yield = 0
	}
	require(n(nextInventory[item]) == n(oldInventory[item])+yield, "snapshot_scope_conflict")
	for key, value := range oldInventory {
		if key != item {
			require(equal(nextInventory[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range nextInventory {
		require(has(oldInventory, key) || key == item, "snapshot_scope_conflict")
	}
}
