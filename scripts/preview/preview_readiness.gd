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
