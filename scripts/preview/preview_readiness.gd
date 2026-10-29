class_name PreviewReadiness
extends RefCounted
## Readiness policy for the voxel preview: "is this point's world actually there yet".
##
## The old policy asked a Terrain3D region about itself (`region_loaded`, `height_finite`).
## Neither concept survives the move to 1 m blocks: there are no regions, and "height is
## finite" was true for any uploaded heightmap cell. What replaces it are the two questions
## that decide whether a voxel read means anything:
##
## 1. is the point inside the streaming radius at all (`covers()`)? Outside it every read
##    returns air, and air is indistinguishable from a hole;
## 2. does the column have a block top (`height_at()` is finite)? Inside the radius but before
##    generation, the same read also returns air.
##
## Both have to hold before a point counts as ready. Checking only the first is what made an
## earlier probe report "ready" over ground that had not been generated.

const POLICY_VERSION := "voxel-streaming-v1"

static func point_state(host: ShanghaiPreview, point: Vector3) -> Dictionary:
	var streamed := host.solid != null and host.solid.covers(point)
	var known := host.surface != null and streamed and is_finite(host.surface.height_at(point.x, point.z))
	return {"ready": streamed and known, "position": [point.x, point.y, point.z],
		"streamed": streamed, "column_known": known,
		"render_frames_elapsed": Engine.get_process_frames() - host.uploaded_frame}

## Points sampled around a target for the coverage check. A voxel world has no region to ask,
## so coverage is proved by reading columns at a spread of offsets around the target: 9 per
## target point at the target radius, which is the same 32 m square the heightfield policy
## used, so an unstreamed hole at the corner of a target still fails.
static func neighborhood_positions(target: Vector3, extent: Vector2) -> Array[Vector2]:
	var positions: Array[Vector2] = []
	# 32 m offsets keep the same footprint as the old policy at a coarser cost: a 256 m
	# square rather than a 256 m square sampled every 32 m.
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
	return {"policy": POLICY_VERSION, "diagnostic_only": true, "sample_count": positions.size(),
		"ready_count": count, "missing_positions": missing}

## The target check the inspection route gates on. `maximum_lod` is ignored: the voxel world is
## pinned to one LOD, so there is no coarser level a far view could legitimately settle for.
static func target_state(host: ShanghaiPreview, target: Vector3, require_water: bool,
		_maximum_lod: int = 5) -> Dictionary:
	var points: Array = []
	var ground_ready := true
	for z in [-16.0, 0.0, 16.0]:
		for x in [-16.0, 0.0, 16.0]:
			var point := Vector3(clampf(target.x + x, 8.0, host.samples.extent_m.x - 8.0), 0, clampf(target.z + z, 8.0, host.samples.extent_m.y - 8.0))
			var state := point_state(host, point)
			points.append(state)
			ground_ready = ground_ready and state.ready
	# Water is drawn by its own blocks now, so "uploaded" means the top water metre at the target
	# is streamed. The generator decides which metre that is (`water_top`), and asking it
	# here keeps the probe on the same metre the water is written to: the probe used to ask
	# `floori(level)`, which is air since the water sank a metre into the terrain, and every water
	# viewpoint then waited out its whole deadline.
	var inside := host.water_geometry != null and host.water_geometry.contains(target)
	var streamed := host.surface != null and VoxelBlockCatalog.is_water(
		host.surface.block_at(Vector3i(floori(target.x), VoxelWorldGenerator.water_top(host.samples, floori(target.x), floori(target.z)), floori(target.z))))
	var water_ready := not require_water or (inside and streamed)
	# Plants are drawn by their own field, tile by tile after the ground streams; a screenshot taken
	# before it settles shows a world without trees.
	var plants: Variant = host.solid.plants if host.solid != null else null
	var plants_ready: bool = plants == null or plants.settled()
	return {"ready": ground_ready and water_ready and plants_ready, "surface_probe_policy": POLICY_VERSION,
		"ground_ready": ground_ready, "plants_ready": plants_ready, "ground_points": points,
		"water": {"required": require_water, "ready": water_ready,
			"mesh_uploaded": streamed, "footprint_contains_target": inside}}
