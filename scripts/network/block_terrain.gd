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
	#
	# `origin.y` is the **voxel surface top**, not the OSM ground: a body stands on the metre
	# block whose top face is at `floori(ground) + 1`, which is up to a metre above the
	# interpolated field. Spawning at `ground + 1` put the capsule's feet below a solid block
	# on every patch with a fractional ground height, and the actor then left the world
	# through the side of that block. Callers add the capsule half height themselves; see
	# `BlockSession.spawn_point()`.
	for z in range(128, int(samples.extent_m.y) - 128, 64):
		for x in range(128, int(samples.extent_m.x) - 128, 64):
			var valid := true
			var base := samples.ground_at(x, z)
			var face := float(floori(base) + 1)
			for dx in [-12, 0, 12, 24]:
				for dz in [-8, 0, 8]:
					var column := samples.water_column_at(x + dx, z + dz)
					# The whole patch has to share one block top, or the two spawns straddle a
					# step and the stricter of the two is the only honest patch height.
					if column.x <= 16.0 or absf(column.z - base) > 0.3: valid = false
					elif absf(float(floori(samples.ground_at(x + dx, z + dz)) + 1) - face) > 0.0: valid = false
			if valid:
				loaded.origin = Vector3(x, face, z)
				return loaded
	return {"error": "no_dry_spawn_patch"}
