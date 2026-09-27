extends RefCounted
## Stable resource identities shared by the renderer and dedicated authority.
const TILE := 24.0

static func resource_id(key: Vector2i, index: int, kind: String) -> String:
	return "%s:%d:%d:%d" % [kind, key.x, key.y, index]

static func dry(samples: WorldSamples, at: Vector2) -> bool:
	if at.x < 0 or at.y < 0 or at.x >= samples.extent_m.x - 4 or at.y >= samples.extent_m.y - 4: return false
	if samples.water_column_at(at.x, at.y).x < 2.0: return false
	var cell := Vector2i(floori(at.x / 16.0), floori(at.y / 16.0))
	for z in range(cell.y - 1, cell.y + 2):
		for x in range(cell.x - 1, cell.x + 2):
			for point: Vector2 in samples.ruin_cells.get(Vector2i(x, z), []):
				if at.distance_squared_to(point) < 9.0: return false
	var h := samples.ground_at(at.x, at.y)
	return is_finite(h) and absf(samples.ground_at(at.x + 1, at.y) - h) < 0.5 and absf(samples.ground_at(at.x, at.y + 1) - h) < 0.5

static func density(cover: int) -> Vector3:
	match cover:
		10, 95: return Vector3(0.75, 0.85, 0.0)
		20: return Vector3(0.65, 0.4, 0.0)
		30: return Vector3(0.95, 0.06, 0.0)
		40: return Vector3(0.18, 0.02, 0.95)
		50: return Vector3(0.12, 0.015, 0.0)
		90: return Vector3(0.6, 0.12, 0.0)
		60, 100: return Vector3(0.08, 0.01, 0.0)
		_: return Vector3.ZERO

static func tile(samples: WorldSamples, key: Vector2i) -> Dictionary:
	var result := {}
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(samples.block_id + ":vegetation-v2:" + str(key))
	for i in 1024:
		var at := Vector2(rng.randf_range(0, TILE), rng.randf_range(0, TILE)) + Vector2(key) * TILE
		var chance := rng.randf()
		rng.randf() # Preserve the renderer's rotation draw.
		var d := density(samples.class_at(at.x, at.y))
		var tree := i < 16 and chance < d.y
		var crop := chance < d.z
		if not (tree or crop) or not dry(samples, at): continue
		var position := Vector3(at.x, samples.ground_at(at.x, at.y), at.y)
		if tree: result[resource_id(key, i, "tree")] = {"kind": "tree", "position": position}
		if crop: result[resource_id(key, i, "crop")] = {"kind": "crop", "position": position}
	return result

static func resolve(samples: WorldSamples, id: String, near: Vector3) -> Dictionary:
	var parts := id.split(":")
	if parts.size() != 4 or parts[0] not in ["tree", "crop"]: return {}
	for i in range(1, 4):
		if not parts[i].is_valid_int(): return {}
	var key := Vector2i(int(parts[1]), int(parts[2]))
	var player_tile := Vector2i(floori(near.x / TILE), floori(near.z / TILE))
	if absi(key.x - player_tile.x) > 1 or absi(key.y - player_tile.y) > 1: return {}
	return tile(samples, key).get(id, {})

static func limit(kind: String) -> int:
	return 3 if kind == "tree" else 1
