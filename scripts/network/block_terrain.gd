extends RefCounted
class_name BlockTerrain
## Explicit pinned Shanghai deployment, not admission to arbitrary viewer payloads.
const BLOCK_ID := "grid-v1/3014/1212"
const COLLISION := "heightmap-rot90-overlap66-spacing4-static-v1"

static func prepare(selection: Dictionary = {}, payload: Dictionary = {}) -> Dictionary:
	if selection.is_empty():
		selection = {"block_id": BLOCK_ID, "longitude": 121.475, "latitude": 31.225}
	if payload.is_empty(): payload = BlockWorldData.bundled_payload(selection)
	if payload.is_empty() or payload.has("error"):
		return {"error": "bundled_payload_invalid"}
	var loaded := BlockWorldData.prepare(selection, payload)
	if loaded.has("error"): return loaded
	var ground: GeographicTerrain = loaded.ground
	var samples: WorldSamples = loaded.samples
	loaded.world = {"protocol": "block-net-v1", "block_id": selection.block_id,
		"snapshot": samples.revision, "water": samples.water_revision,
		"heightfield": ground.revision,
		"collision": (ground.revision + "|" + COLLISION + "|Jolt Physics").sha256_text(),
		"engine": Engine.get_version_info().string}
	# Find a deterministic, dry, locally gentle patch for the initial two-player deployment.
	for z in range(128, int(samples.extent_m.y) - 128, 64):
		for x in range(128, int(samples.extent_m.x) - 128, 64):
			var valid := true
			var base := samples.ground_at(x, z)
			for dx in [-12, 0, 12, 24]:
				for dz in [-8, 0, 8]:
					var column := samples.water_column_at(x + dx, z + dz)
					if column.x <= 16.0 or absf(column.z - base) > 0.3: valid = false
			if valid:
				loaded.origin = Vector3(x, base + 1.0, z)
				return loaded
	return {"error": "no_dry_spawn_patch"}
