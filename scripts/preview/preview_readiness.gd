class_name PreviewReadiness
extends RefCounted
const POLICY_VERSION := "terrain3d-regions-v1"

static func point_state(host: ShanghaiPreview, point: Vector3) -> Dictionary:
	var ready := host.local_mesh_ready(point)
	return {"ready": ready, "position": [point.x, point.y, point.z], "region_loaded": ready, "height_finite": ready, "render_frames_elapsed": Engine.get_process_frames() - host.uploaded_frame}

static func neighborhood_positions(target: Vector3, extent: Vector2) -> Array[Vector2]:
	var positions: Array[Vector2] = []
	for z in range(-128, 129, 32):
		for x in range(-128, 129, 32):
			var point := Vector2(clampf(target.x + x, 8.0, extent.x - 8.0), clampf(target.z + z, 8.0, extent.y - 8.0))
			if point not in positions:
				positions.append(point)
	return positions

static func neighborhood_state(host: ShanghaiPreview, target: Vector3) -> Dictionary:
	var count := 0
	var missing: Array = []
	var positions := neighborhood_positions(target, host.samples.extent_m)
	for point in positions:
		var state := point_state(host, Vector3(point.x, 0, point.y))
		if state.ready:
			count += 1
		else:
			missing.append(state.position)
	return {"policy": POLICY_VERSION, "diagnostic_only": true, "sample_count": positions.size(), "ready_count": count, "missing_positions": missing}

static func target_state(host: ShanghaiPreview, target: Vector3, require_water: bool, _maximum_lod: int = 5) -> Dictionary:
	var points: Array = []
	var ground_ready := true
	for z in [-16.0, 0.0, 16.0]:
		for x in [-16.0, 0.0, 16.0]:
			var point := Vector3(clampf(target.x + x, 8.0, host.samples.extent_m.x - 8.0), 0, clampf(target.z + z, 8.0, host.samples.extent_m.y - 8.0))
			var state := point_state(host, point)
			points.append(state)
			ground_ready = ground_ready and state.ready
	var water_ready := not require_water or (host.water.mesh != null and host.water.is_visible_in_tree() and host.water_geometry.contains(target))
	return {"ready": ground_ready and water_ready, "surface_probe_policy": POLICY_VERSION, "ground_ready": ground_ready, "ground_points": points, "water": {"required": require_water, "ready": water_ready, "mesh_uploaded": host.water.mesh != null, "footprint_contains_target": host.water_geometry.contains(target)}}
