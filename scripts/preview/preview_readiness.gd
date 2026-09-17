class_name PreviewReadiness
extends RefCounted

const POLICY_VERSION := "vertical-neighbors-v1"
const SURFACE_EPSILON := 0.1

static func has_visible_mesh(states: Array, maximum_lod: int = 5) -> bool:
	for state in states:
		if state.get("lod", 0) <= maximum_lod and state.get("loaded", false) and state.get("meshed", false) and state.get("visual_active", false) and state.get("visible", false):
			return true
	return false

static func point_state(terrain: VoxelLodTerrain, point: Vector3, maximum_lod: int) -> Dictionary:
	var states: Array = []
	for lod in terrain.lod_count:
		var visited: Array[Vector3i] = []
		# A surface on a Y block boundary may be meshed in either neighboring block.
		for offset in [-SURFACE_EPSILON, 0.0, SURFACE_EPSILON]:
			var block := terrain.voxel_to_mesh_block_position(point + Vector3(0, offset, 0), lod)
			if block in visited:
				continue
			visited.append(block)
			var state := terrain.debug_get_mesh_block_info(block, lod)
			state["lod"] = lod
			state["block"] = [block.x, block.y, block.z]
			states.append(state)
	return {"ready": has_visible_mesh(states, maximum_lod), "position": [point.x, point.y, point.z], "lod_states": states}

static func neighborhood_positions(target: Vector3, extent: Vector2) -> Array[Vector2]:
	var positions: Array[Vector2] = []
	for z in range(-128, 129, 32):
		for x in range(-128, 129, 32):
			var point := Vector2(clampf(target.x + x, 2.0, extent.x - 2.0), clampf(target.z + z, 2.0, extent.y - 2.0))
			if point not in positions:
				positions.append(point)
	return positions

static func neighborhood_state(host: ShanghaiPreview, target: Vector3) -> Dictionary:
	var ready_count := 0
	var missing: Array = []
	var positions := neighborhood_positions(target, host.samples.extent_m)
	for point in positions:
		var state := point_state(host.solid, Vector3(point.x, host.samples.ground_at(point.x, point.y), point.y), host.solid.lod_count - 1)
		if state.ready:
			ready_count += 1
		else:
			missing.append(state.position)
	# Any visible LOD is diagnostic only; this is not a near-detail acceptance test.
	return {"policy": "ground-grid-128m-step32-any-lod-v1", "diagnostic_only": true,
		"sample_count": positions.size(), "ready_count": ready_count, "missing_positions": missing}

static func target_state(host: ShanghaiPreview, target: Vector3, require_water: bool, maximum_lod: int = 5) -> Dictionary:
	var ground_points: Array = []
	var ground_ready := true
	# A small target neighborhood, not a claim that the whole viewport is ready.
	for z in [-16.0, 0.0, 16.0]:
		for x in [-16.0, 0.0, 16.0]:
			var px := clampf(target.x + x, 2.0, host.samples.extent_m.x - 2.0)
			var pz := clampf(target.z + z, 2.0, host.samples.extent_m.y - 2.0)
			var state := point_state(host.solid, Vector3(px, host.samples.ground_at(px, pz), pz), maximum_lod)
			ground_points.append(state)
			ground_ready = ground_ready and state.ready
	var water_state := {"ready": true, "required": require_water}
	if require_water:
		water_state = point_state(host.water, target, maximum_lod)
		water_state["required"] = true
	return {"ready": ground_ready and water_state.ready, "surface_probe_policy": POLICY_VERSION, "maximum_lod": maximum_lod, "ground_ready": ground_ready, "ground_points": ground_points, "water": water_state}
