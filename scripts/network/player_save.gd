extends RefCounted
class_name PlayerSave
## Global player persistence metadata never goes into replicated baselines.
## Character data stays in the global store; motion writes cannot erase it.

static func _counter(value: Variant, minimum: int = 0) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floor(float(value)) and value >= minimum

static func decode(record: Dictionary, block_id: String) -> Dictionary:
	if record.get("schema") != 1 or record.get("current_block_id") != block_id:
		return {"error": "invalid_player_save_schema"}
	if not _counter(record.get("revision"), 1) or not _counter(record.get("writer_epoch"), 1):
		return {"error": "invalid_player_save_revision"}
	if not record.get("character") is Dictionary or not record.has("state"):
		return {"error": "invalid_player_save"}
	var state: Variant = record.state
	if state != null:
		var decoded := BlockCheckpoint.decode({"schema": 1, "revision": record.revision, "players": {"player": state}})
		if decoded.has("error"): return decoded
		state = decoded.players.player
	return {"revision": int(record.revision), "writer_epoch": int(record.writer_epoch), "state": state}

static func encode(states: Dictionary, fences: Dictionary) -> Dictionary:
	var result := {}
	var motion := BlockCheckpoint.encode(states)
	for player in fences:
		result[player] = {"revision": fences[player].revision, "writer_epoch": fences[player].writer_epoch, "state": motion[player]}
	return result

static func confirm(response: Dictionary, submitted: Dictionary, fences: Dictionary) -> bool:
	if response.get("saved") != true or not response.get("revisions") is Dictionary: return false
	var revisions: Dictionary = response.revisions
	if revisions.size() != submitted.size(): return false
	# Validate the entire batch before mutating any local revision.
	for player in submitted:
		if not fences.has(player) or not _counter(revisions.get(player), 1): return false
		if revisions[player] != submitted[player].revision + 1: return false
		if fences[player].revision != submitted[player].revision or fences[player].writer_epoch != submitted[player].writer_epoch: return false
	for player in submitted:
		fences[player].revision = int(revisions[player])
	return true
