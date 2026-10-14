extends SceneTree
## CPU generation and real Jolt headless collision, no external API calls.
var failures := 0
var checks := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var envelope := {"revision": "a".repeat(64), "snapshot": {"schema_version": 1, "block_id": "grid-v1/1800/900", "bbox": [0.0, 0.0, 0.01, 0.001], "terrain": {"width": 2, "height": 2, "layout": "north_to_south_row_major_nodes", "values_m": [-10.0, 20.0, 10.0, 40.0]}, "landcover": {"width": 2, "height": 2, "layout": "north_to_south_row_major_cells", "classes": [10, 50, 30, 60]}, "generation_issues": []}}
	var samples := WorldSamples.new()
	check(samples.configure(envelope) == OK, "Validated source")
	check(is_equal_approx(samples.height_at(samples.extent_m.x * 0.5, samples.extent_m.y * 0.5), 15.0), "Bilinear source height")
	check(samples.class_at(samples.extent_m.x, samples.extent_m.y) == 60, "Classification edge")
	var bad := envelope.duplicate(true)
	bad.snapshot.landcover.classes[0] = 0
	check(WorldSamples.new().configure(bad) == ERR_INVALID_DATA, "Reject NoData")
	var blocked := envelope.duplicate(true)
	blocked.snapshot.generation_issues = ["water_solver_not_implemented"]
	var blocked_samples := WorldSamples.new()
	blocked_samples.configure(blocked)
	check(GeographicTerrain.new().configure(blocked_samples) == ERR_UNAVAILABLE, "Reject unresolved water")
	var terrain := GeographicTerrain.new()
	check(terrain.configure(samples) == OK, "Heightfield configured")
	check(terrain.heights[0] == -10.0, "Negative elevation preserved")
	check(terrain.regions.size() == 2, "Multiple regions")
	var east: Terrain3DRegion = terrain.regions[1]
	check(is_equal_approx(east.height_map.get_pixel(0, 4).r, samples.ground_at(1024, 16)), "Region seam world coordinates")
	check(Terrain3DUtil.is_hole(Terrain3DUtil.as_uint(east.control_map.get_pixel(255, 255).r)), "Padded region is a hole")
	check(not terrain.contains(Vector3(samples.extent_m.x + 1, 0, 0)), "Reject outside boundary")
	var again := GeographicTerrain.new()
	var samples_again := WorldSamples.new()
	samples_again.configure(envelope)
	again.configure(samples_again)
	check(again.revision == terrain.revision, "Deterministic regeneration")
	var world := Node3D.new()
	root.add_child(world)
	var collision := terrain.create_server_collision()
	world.add_child(collision)
	await physics_frame
	await physics_frame
	for point in [Vector2(32, 32), Vector2(256, 48), Vector2(1024, 32), Vector2(1096, 80)]:
		var query := PhysicsRayQueryParameters3D.create(Vector3(point.x, 100, point.y), Vector3(point.x, -100, point.y), 1)
		var hit := world.get_world_3d().direct_space_state.intersect_ray(query)
		check(not hit.is_empty() and absf(hit.position.y - samples.height_at(point.x, point.y)) < 0.01, "Jolt ray matches grid at " + str(point))
	var outside := world.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(1200, 100, 32), Vector3(1200, -100, 32), 1))
	check(outside.is_empty(), "No collision in padded area")
	var wet := envelope.duplicate(true)
	wet.snapshot.bbox = [0.0, 0.0, 0.0002, 0.0002]
	wet.snapshot.terrain.values_m = [10.0, 10.0, 10.0, 10.0]
	wet.snapshot.generation_issues = ["water_solver_not_implemented"]
	var lake := WorldSamples.new()
	lake.configure(wet)
	var solution := {"solver_version": "game-static-water-v1", "base_revision": lake.revision, "block_id": lake.block_id, "ready": true, "issues": [], "grid": {"width": 3, "height": 3, "layout": "north_to_south_row_major_nodes", "signed_distance_m": [-2.0, -2.0, -2.0, -2.0, 2.0, -2.0, -2.0, -2.0, -2.0], "surface_m": [10,10,10,10,10,10,10,10,10], "depth_m": [2,2,2,2,2,2,2,2,2]}}
	var mismatch := solution.duplicate(true)
	mismatch.base_revision = "c".repeat(64)
	check(lake.configure_water({"revision": "b".repeat(64), "solution": mismatch}) == ERR_INVALID_DATA, "Reject foreign water revision")
	check(lake.configure_water({"revision": "b".repeat(64), "solution": solution}) == OK, "Apply locked water")
	check(lake.height_at(0, 0) == 10 and lake.ground_at(0, 0) == 8, "Carve bed without source mutation")
	var surface := GeographicWaterMesh.new()
	check(surface.configure(lake, solution) == OK, "Clipped independent water mesh")
	check(not surface.vertices.is_empty(), "Water triangles exist")
	check(not surface.contains(Vector3(lake.extent_m.x * 0.5, 10, lake.extent_m.y * 0.5)), "Dry island remains a hole")
	check(surface.contains(Vector3(1, 10, 1)), "Wet corner retained")
	var instance := surface.create_instance()
	check(instance.get_child_count() == 0 and instance is MeshInstance3D, "Water has no solid collision")
	instance.free()
	# v2: the server publishes the carve and a bank berm as an offset from source.
	var banked := WorldSamples.new()
	banked.configure(wet)
	var v2 := solution.duplicate(true)
	v2.solver_version = "game-static-water-v2"
	v2.policy = {"berm_width_m": 20.0, "berm_rise_m": 0.1}
	v2.grid.surface_m = [12, 12, 12, 12, 12, 12, 12, 12, 12]
	# Wet ring carved to the bed; the dry island is a low bank filled to a berm.
	v2.grid.ground_offset_m = [0.0, 0.0, 0.0, 0.0, 2.1, 0.0, 0.0, 0.0, 0.0]
	var no_offset := v2.duplicate(true)
	no_offset.grid.erase("ground_offset_m")
	check(WorldSamples.new().configure(wet) == OK and banked.configure_water({"revision": "b".repeat(64), "solution": no_offset}) == ERR_INVALID_DATA, "v2 requires published ground offset")
	banked = WorldSamples.new()
	banked.configure(wet)
	check(banked.configure_water({"revision": "b".repeat(64), "solution": v2}) == OK, "Apply v2 water")
	var middle := banked.extent_m * 0.5
	check(is_equal_approx(banked.ground_at(middle.x, middle.y), 12.1), "Low bank filled to berm above surface")
	check(is_equal_approx(banked.ground_at(0, 0), 10.0), "Zero offset keeps source height")
	check(is_equal_approx(banked.water_column_at(middle.x, middle.y).z, banked.ground_at(middle.x, middle.y)), "Column ground matches ground_at")
	var waterline := GeographicWaterMesh.new()
	check(waterline.configure(banked, v2) == OK and not waterline.vertices.is_empty(), "v2 water mesh clipped at waterline")
	var lowest := INF
	for vertex in waterline.vertices:
		var edge := Vector2(vertex.x, vertex.z)
		if edge.distance_to(middle) < banked.extent_m.x * 0.45:
			lowest = minf(lowest, banked.ground_at(edge.x, edge.y) - vertex.y)
	check(lowest > -0.01, "Water edge never hangs above its bank")
	var broken := v2.duplicate(true)
	broken.policy = {}
	check(GeographicWaterMesh.new().configure(banked, broken) == ERR_INVALID_DATA, "v2 mesh requires berm policy")
	world.free()
	print("Terrain3D data checks: ", checks, "; failures: ", failures)
	quit(1 if failures else 0)
