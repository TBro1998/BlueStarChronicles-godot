package backend

import (
	"fmt"
	"testing"
)

// A parked vehicle travels with its owner: the source loses exactly that
// vehicle and its ledger share, the target gains it under a fresh id with its
// cargo and damage, and any tampering on either side is refused.
func TestFormalTravelCarriesParkedVehiclesConservingCargoAndLedger(t *testing.T) {
	f := formalTravelFixture(t)
	block := str(f.w["block_id"])
	state := obj(f.j.Read(block)["state"])
	industry := obj(state["industry"])
	industry["vehicles"] = M{
		"v1": M{"owner": "alice", "status": "ready", "name": "采集车", "hash": "h", "blueprint": M{"parts": []any{}}, "cost": M{"scrap": 10, "alloy": 4},
			"cargo": M{"wood": 3}, "damage": M{"2": 5}, "task": "harvest", "anchor": []any{4, 4}, "cell": []any{12, 10}, "yaw": 0.5, "factory": "factory"},
		"v2": M{"owner": "alice", "status": "ready", "goal": []any{3, 3}, "cost": M{"scrap": 10}},
		"v3": M{"owner": "bob", "status": "ready", "cost": M{"scrap": 10}},
	}
	industry["vehicle_seq"], industry["vehicle_scrap_spent"], industry["vehicle_alloy_spent"] = 3, 30, 4
	exec(f.j.DB, "UPDATE colonies SET state=? WHERE block=?", canonical(state), block)

	inputs := f.a.PlayerTransfer(f.prepare, f.secret, "inputs")
	source := obj(clone(inputs["state"]))
	delete(obj(obj(source["industry"])["players"]), "alice")
	sourceIndustry := obj(source["industry"])
	delete(obj(sourceIndustry["vehicles"]), "v1")
	sourceIndustry["vehicle_scrap_spent"], sourceIndustry["vehicle_alloy_spent"] = 20, 0
	carried := M{"v1": M{"owner": "alice", "status": "ready", "name": "采集车", "hash": "h", "blueprint": M{"parts": []any{}}, "cost": M{"scrap": 10, "alloy": 4},
		"cargo": M{"wood": 3}, "damage": M{"2": 5}}}
	prepare := obj(clone(f.prepare))
	prepare["source_state"], prepare["expected_sequence"], prepare["profile_version"] = source, inputs["sequence"], inputs["profile_version"]
	portable := obj(prepare["portable"])
	portable["profile"], portable["vehicles"] = inputs["profile"], carried

	forged := obj(clone(prepare))
	obj(obj(obj(obj(forged["portable"])["vehicles"])["v1"])["cargo"])["wood"] = 30
	forged["command_id"] = "travel-forged"
	reject(t, "player_transfer_snapshot_conflict", func() { f.a.PlayerTransfer(forged, f.secret, "prepare") })
	stolen := obj(clone(prepare))
	obj(obj(stolen["portable"])["vehicles"])["v3"] = obj(clone(obj(obj(industry["vehicles"])["v3"])))
	stolen["command_id"] = "travel-stolen"
	reject(t, "player_transfer_snapshot_conflict", func() { f.a.PlayerTransfer(stolen, f.secret, "prepare") })
	kept := obj(clone(prepare))
	obj(obj(kept["source_state"])["industry"])["vehicle_scrap_spent"] = 30
	kept["command_id"] = "travel-kept"
	reject(t, "snapshot_scope_conflict", func() { f.a.PlayerTransfer(kept, f.secret, "prepare") })

	if !truth(f.a.PlayerTransfer(prepare, f.secret, "prepare")["released"]) {
		t.Fatal("prepare with vehicles")
	}
	after := obj(obj(f.j.Read(block)["state"])["industry"])
	if has(obj(after["vehicles"]), "v1") || !has(obj(after["vehicles"]), "v2") || !has(obj(after["vehicles"]), "v3") {
		t.Fatal("source vehicles", after["vehicles"])
	}

	targetTicket := issue(f.b, f.bw, "alice")
	redemption := redeemData(targetTicket, f.br, f.bw, 43)
	handoff := obj(f.b.Redeem(redemption, f.secret)["player_handoff"])
	merge := mergeRequest(handoff, targetTicket, f.br, f.bw, "merge-vehicles")
	reject(t, "snapshot_scope_conflict", func() { f.b.PlayerTransfer(merge, f.secret, "arrive") })
	targetIndustry := obj(obj(merge["target_state"])["industry"])
	arriving := obj(clone(carried["v1"]))
	arriving["status"] = "arriving"
	seq := n(targetIndustry["vehicle_seq"]) + 1
	targetIndustry["vehicles"] = M{fmt.Sprintf("v%d", seq): arriving}
	targetIndustry["vehicle_seq"] = seq
	targetIndustry["vehicle_scrap_spent"] = n(targetIndustry["vehicle_scrap_spent"]) + 10
	targetIndustry["vehicle_alloy_spent"] = n(targetIndustry["vehicle_alloy_spent"]) + 4
	if !truth(f.b.PlayerTransfer(merge, f.secret, "arrive")["merged"]) {
		t.Fatal("merge with vehicles")
	}
	landed := obj(obj(obj(obj(f.j.Read(str(f.bw["block_id"]))["state"])["industry"])["vehicles"])[fmt.Sprintf("v%d", seq)])
	if landed["status"] != "arriving" || n(obj(landed["cargo"])["wood"]) != 3 || n(obj(landed["damage"])["2"]) != 5 || has(landed, "task") {
		t.Fatal("target vehicle", landed)
	}
}
