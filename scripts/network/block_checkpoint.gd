extends RefCounted
class_name BlockCheckpoint
## Durable state excludes transport peer, epoch and tick history from the old process.
static func encode(states: Dictionary) -> Dictionary:
	var result := {}
	for player in states:
		var state: Dictionary = states[player]
		var p: Vector3 = state.position
		var v: Vector3 = state.velocity
		result[player] = {"position": [p.x, p.y, p.z], "velocity": [v.x, v.y, v.z], "jump_held": state.jump_held}
	return result

static func decode(response: Dictionary) -> Dictionary:
	if response.get("schema") != 1 or not response.get("players") is Dictionary:
		return {"error": "invalid_checkpoint_schema"}
	var revision: Variant = response.get("revision")
	if not (revision is int or revision is float) or not is_finite(float(revision)) or revision < 0 or float(revision) != floor(float(revision)):
		return {"error": "invalid_checkpoint_revision"}
	var players: Dictionary = response.players
	if players.size() > 128: return {"error": "checkpoint_capacity"}
	var restored := {}
	for player in players:
		var entry: Variant = players[player]
		if not player is String or player.is_empty() or not entry is Dictionary or not entry.get("jump_held") is bool:
			return {"error": "invalid_checkpoint_player"}
		var vectors := []
		for field in ["position", "velocity"]:
			var vector: Variant = entry.get(field)
			if not vector is Array or vector.size() != 3: return {"error": "invalid_checkpoint_vector"}
			for component in vector:
				if not (component is int or component is float) or not is_finite(float(component)) or absf(float(component)) > 100000.0:
					return {"error": "invalid_checkpoint_vector"}
			vectors.append(Vector3(vector[0], vector[1], vector[2]))
		restored[player] = {"position": vectors[0], "velocity": vectors[1], "jump_held": entry.jump_held, "last_command_tick": -1}
	return {"players": restored, "revision": int(revision)}
