class_name PlayerTransfer
extends RefCounted
## Pure aggregate split/merge. No publication before persistence confirmation.
static func split(state: Dictionary, player: String, profile: Dictionary, movement: Dictionary, world: Dictionary) -> Dictionary:
	if not state.has("campaign"): return {"error": "campaign_required"}
	if profile.get("current_block") != state.campaign.block: return {"error": "player_transfer_wrong_block"}
	var source := state.duplicate(true)
	source.industry.players.erase(player)
	return {"source_state": source, "portable": {"player_id": player, "profile": profile.duplicate(true), "state": movement.duplicate(true), "world": world.duplicate(true)}}

static func merge(state: Dictionary, portable: Dictionary) -> Dictionary:
	if not state.has("campaign"): return {"error": "campaign_required"}
	if not portable.get("player_id") is String or not portable.get("profile") is Dictionary: return {"error": "player_transfer_snapshot_conflict"}
	var target := state.duplicate(true)
	var profile: Dictionary = portable.profile.duplicate(true)
	profile.current_block = state.campaign.block
	target.industry.players[portable.player_id] = profile
	return {"target_state": target}
