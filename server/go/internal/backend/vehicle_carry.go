package backend

import (
	"fmt"
	"sort"
)

// Vehicles travelling with their owner between blocks. Godot's PlayerTransfer
// (scripts/network/player_transfer.gd) decides which vehicles go; storage only
// checks that the carried copies are exactly the committed vehicles minus the
// block-local keys, and that the materials ledger moves with them.
var carryDrop = []string{"task", "anchor", "result", "cell", "yaw", "goal", "ordered_at", "arrived_at", "factory"}

func portableVehicle(v M, player string) bool {
	return v["owner"] == player && v["status"] == "ready" && !has(v, "goal") && !has(v, "driver")
}

func sortedKeys(m M) []string {
	k := keys(m)
	sort.Strings(k)
	return k
}

// Applies the source side of a carry to expected (a clone of the committed
// state with the player already removed).
func carrySplit(before, expected M, player string, portable M) {
	if !has(portable, "vehicles") {
		return
	}
	carried, ok := portable["vehicles"].(map[string]any)
	require(ok && len(carried) > 0, "player_transfer_snapshot_conflict")
	committed := obj(obj(before["industry"])["vehicles"])
	industry := obj(expected["industry"])
	remaining := obj(industry["vehicles"])
	for _, id := range sortedKeys(carried) {
		old, ok := committed[id].(map[string]any)
		require(ok && portableVehicle(old, player), "player_transfer_snapshot_conflict")
		copy := obj(clone(old))
		for _, key := range carryDrop {
			delete(copy, key)
		}
		require(equal(copy, carried[id]), "player_transfer_snapshot_conflict")
		delete(remaining, id)
		cost := obj(old["cost"])
		for _, material := range sortedKeys(cost) {
			key := "vehicle_" + material + "_spent"
			industry[key] = max(int64(0), n(industry[key])-n(cost[material]))
		}
	}
}

// Applies the target side: carried vehicles take fresh ids and wait to be set
// down; the target ledger takes on their build cost.
func carryMerge(expected, portable M) {
	carried := obj(portable["vehicles"])
	if len(carried) == 0 {
		return
	}
	industry := obj(expected["industry"])
	if !has(industry, "vehicles") {
		industry["vehicles"] = M{}
	}
	vehicles := obj(industry["vehicles"])
	for _, id := range sortedKeys(carried) {
		v := obj(clone(carried[id]))
		v["status"] = "arriving"
		seq := n(industry["vehicle_seq"]) + 1
		industry["vehicle_seq"] = seq
		vehicles[fmt.Sprintf("v%d", seq)] = v
		cost := obj(v["cost"])
		for _, material := range sortedKeys(cost) {
			key := "vehicle_" + material + "_spent"
			industry[key] = n(industry[key]) + n(cost[material])
		}
	}
}
