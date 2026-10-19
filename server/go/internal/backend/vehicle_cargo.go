package backend

import (
	"strconv"
	"strings"
)

// Conservation for vehicle harvester writes. Arm power, cargo capacity,
// reach and parking are checked by the fenced Godot authority; here every
// unit a vehicle picks up must leave exactly one deposit, and every unit it
// unloads must land in its owner's outpost inventory.
func validateVehicleCargoSnapshot(before, state, intent M) {
	id := str(intent["vehicle"])
	oldVehicle := obj(obj(obj(before["industry"])["vehicles"])[id])
	newVehicle := obj(obj(obj(state["industry"])["vehicles"])[id])
	require(len(oldVehicle) > 0 && len(newVehicle) > 0, "vehicle_missing")
	gained := cargoDelta(obj(oldVehicle["cargo"]), obj(newVehicle["cargo"]))
	old, next := obj(before["resources"]), obj(state["resources"])
	owner := str(oldVehicle["owner"])
	oldInventory := obj(obj(obj(obj(before["campaign"])["assets"])[owner])["inventory"])
	nextInventory := obj(obj(obj(obj(state["campaign"])["assets"])[owner])["inventory"])
	if intent["action"] == "vehicle_unload" {
		require(equal(old, next), "snapshot_scope_conflict")
		require(!has(newVehicle, "cargo"), "snapshot_scope_conflict")
		received := cargoDelta(oldInventory, nextInventory)
		for item, amount := range obj(oldVehicle["cargo"]) {
			require(received[item] == n(amount), "snapshot_scope_conflict")
			delete(received, item)
		}
		require(len(received) == 0, "snapshot_scope_conflict")
		return
	}
	target, kind := str(intent["target"]), str(intent["kind"])
	require(equal(oldInventory, nextInventory), "snapshot_scope_conflict")
	for key, value := range old {
		if key != "harvested" && key != "ruins" && key != "scrap" && key != "dug" {
			require(equal(next[key], value), "snapshot_scope_conflict")
		}
	}
	for key := range next {
		require(has(old, key) || key == "harvested" || key == "dug", "snapshot_scope_conflict")
	}
	switch kind {
	case "voxel":
		// A harvester arm took metres out of the ground. Same ledger and same yield table as a
		// hand mine, except the goods land in the vehicle's cargo instead of a backpack, and the
		// arm may break several metres per bite.
		x, y, z, valid := voxelID(target)
		require(valid && voxelInBounds(x, y, z), "invalid_field_integer")
		block := n(intent["block"])
		yield, diggable := voxelYield[block]
		require(diggable, "block_not_diggable")
		mark := strconv.FormatInt(x, 10) + ":" + strconv.FormatInt(y, 10) + ":" + strconv.FormatInt(z, 10)
		oldDug, nextDug := obj(old["dug"]), obj(next["dug"])
		require(!has(oldDug, mark), "block_already_mined")
		require(equal(nextDug[mark], block), "snapshot_scope_conflict")
		require(len(nextDug) == len(oldDug)+1, "snapshot_scope_conflict")
		for key, value := range oldDug {
			require(equal(nextDug[key], value), "snapshot_scope_conflict")
		}
		require(equal(next["harvested"], old["harvested"]) && equal(next["ruins"], old["ruins"]), "snapshot_scope_conflict")
		paid := map[string]int64{}
		for material, amount := range yield {
			value := n(amount)
			if material == "scrap" {
				// The pool pays what it holds, exactly as a hand mine
				value = min(value, max(0, n(old["scrap"])))
			}
			if value > 0 {
				paid[material] += value
			}
		}
		require(n(next["scrap"]) == n(old["scrap"])-paid["scrap"], "snapshot_scope_conflict")
		require(sameDelta(gained, paid), "snapshot_scope_conflict")
		require(n(obj(state["industry"])["mined"]) == n(obj(before["industry"])["mined"])+1, "snapshot_scope_conflict")
	case "tree", "crop":
		parts := strings.Split(target, ":")
		require(len(parts) == 4 && parts[0] == kind, "resource_missing")
		for _, p := range parts[1:] {
			_, err := strconv.Atoi(p)
			require(err == nil, "resource_missing")
		}
		require(equal(next["ruins"], old["ruins"]) && equal(next["scrap"], old["scrap"]), "snapshot_scope_conflict")
		limit, yield, item := int64(1), int64(1), "wheat"
		if kind == "tree" {
			limit, yield, item = 3, 3, "wood"
		}
		previous, deposits := obj(old["harvested"]), obj(next["harvested"])
		hits := n(previous[target])
		require(hits >= 0 && hits < limit, "resource_exhausted")
		after := n(deposits[target])
		require(integer(deposits[target]) && after > hits && after <= limit, "snapshot_scope_conflict")
		for key := range deposits {
			require(has(previous, key) || key == target, "snapshot_scope_conflict")
		}
		for key, value := range previous {
			if key != target {
				require(equal(deposits[key], value), "snapshot_scope_conflict")
			}
		}
		if after < limit {
			yield = 0
		}
		expected := map[string]int64{}
		if yield > 0 {
			expected[item] = yield
		}
		require(sameDelta(gained, expected), "snapshot_scope_conflict")
	case "ruin":
		require(equal(next["harvested"], old["harvested"]), "snapshot_scope_conflict")
		previous, deposits := obj(old["ruins"]), obj(next["ruins"])
		require(len(previous) == len(deposits), "snapshot_scope_conflict")
		taken := n(previous[target]) - n(deposits[target])
		require(n(previous[target]) > 0 && taken >= 1 && n(deposits[target]) >= 0, "ruin_exhausted")
		for key, value := range previous {
			if key != target {
				require(has(deposits, key) && equal(deposits[key], value), "snapshot_scope_conflict")
			}
		}
		require(n(next["scrap"]) == n(old["scrap"])-taken, "snapshot_scope_conflict")
		require(sameDelta(gained, map[string]int64{"scrap": taken}), "snapshot_scope_conflict")
	default:
		require(false, "invalid_targets")
	}
}

// Per-item increase from one stock to another; zero changes are omitted.
func cargoDelta(old, next M) map[string]int64 {
	out := map[string]int64{}
	for key, value := range next {
		if d := n(value) - n(old[key]); d != 0 {
			out[key] = d
		}
	}
	for key, value := range old {
		if !has(next, key) && n(value) != 0 {
			out[key] = -n(value)
		}
	}
	return out
}

func sameDelta(a, b map[string]int64) bool {
	if len(a) != len(b) {
		return false
	}
	for key, value := range a {
		if b[key] != value {
			return false
		}
	}
	return true
}
