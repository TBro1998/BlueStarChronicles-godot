class_name PlayerTransfer
extends RefCounted
## Pure aggregate split/merge. No publication before persistence confirmation.
##
## The player's parked vehicles travel with them: ready, not moving, nobody in
## the cockpit. Cargo and part damage come along; the task, position and home
## factory stay behind. The block ledger `vehicle_<material>_spent` (materials
## held in vehicles) moves by each vehicle's build cost so both blocks still
## balance. Go mirrors these rules exactly (player_transfer.go).
const CARRY_DROP := ["task", "anchor", "result", "cell", "yaw", "goal", "ordered_at", "arrived_at", "factory"]

## Whether a committed vehicle may leave the block with its owner.
static func portable_vehicle(v: Dictionary, player: String) -> bool:
	return v.get("owner") == player and v.get("status") == "ready" and not v.has("goal") and not v.has("driver")

static func split(state: Dictionary, player: String, profile: Dictionary, movement: Dictionary, world: Dictionary) -> Dictionary:
	if not state.has("campaign"): return {"error": "campaign_required"}
	if profile.get("current_block") != state.campaign.block: return {"error": "player_transfer_wrong_block"}
	var source := state.duplicate(true)
	source.industry.players.erase(player)
	var portable := {"player_id": player, "profile": profile.duplicate(true), "state": movement.duplicate(true), "world": world.duplicate(true)}
	var vehicles: Dictionary = source.industry.get("vehicles", {})
	var carried := {}
	var ids := vehicles.keys()
	ids.sort()
	for id in ids:
		var v: Dictionary = vehicles[id]
		if not portable_vehicle(v, player): continue
		var copy := v.duplicate(true)
		for key in CARRY_DROP: copy.erase(key)
		carried[id] = copy
		vehicles.erase(id)
		for material in v.get("cost", {}):
			var key := "vehicle_%s_spent" % material
			source.industry[key] = maxi(0, int(source.industry.get(key, 0)) - int(v.cost[material]))
	if not carried.is_empty(): portable.vehicles = carried
	return {"source_state": source, "portable": portable}

static func merge(state: Dictionary, portable: Dictionary) -> Dictionary:
	if not state.has("campaign"): return {"error": "campaign_required"}
	if not portable.get("player_id") is String or not portable.get("profile") is Dictionary: return {"error": "player_transfer_snapshot_conflict"}
	if portable.has("vehicles") and not portable.vehicles is Dictionary: return {"error": "player_transfer_snapshot_conflict"}
	var target := state.duplicate(true)
	var profile: Dictionary = portable.profile.duplicate(true)
	profile.current_block = state.campaign.block
	target.industry.players[portable.player_id] = profile
	var carried: Dictionary = portable.get("vehicles", {})
	if not carried.is_empty():
		if not target.industry.has("vehicles"): target.industry.vehicles = {}
		var ids := carried.keys()
		ids.sort()
		for id in ids:
			var v: Dictionary = carried[id].duplicate(true)
			v.status = "arriving"
			target.industry.vehicle_seq = int(target.industry.get("vehicle_seq", 0)) + 1
			target.industry.vehicles["v%d" % int(target.industry.vehicle_seq)] = v
			for material in v.get("cost", {}):
				var key := "vehicle_%s_spent" % material
				target.industry[key] = int(target.industry.get(key, 0)) + int(v.cost[material])
	return {"target_state": target}
