extends SceneTree
## Run with a rendering device, not --headless. Compare actual client/server shapes.
var failures := 0

func _initialize() -> void:
	_run.call_deferred()

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok: failures += 1

func _run() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("Rendering integration requires a display")
		quit(1)
		return
	var samples := WorldSamples.new()
	samples.configure({"revision": "a".repeat(64), "snapshot": {"schema_version": 1, "block_id": "test", "bbox": [0, 0, 0.01, 0.001], "terrain": {"width": 3, "height": 3, "layout": "north_to_south_row_major_nodes", "values_m": [-8, 20, 3, 7, -12, 40, 12, 30, -2]}, "landcover": {"width": 1, "height": 1, "layout": "north_to_south_row_major_cells", "classes": [10]}, "generation_issues": []}})
	var grid := GeographicTerrain.new()
	check(grid.configure(samples) == OK, "Prepare nonplanar heightfield")
	var world := Node3D.new()
	root.add_child(world)
	current_scene = world
	var camera := Camera3D.new()
	camera.position = Vector3(1024, 60, 48)
	world.add_child(camera)
	camera.current = true
	var terrain := grid.create_terrain()
	terrain.collision_mode = 3
	world.add_child(terrain)
	terrain.set_camera(camera)
	check(grid.upload(terrain) == OK, "Upload Terrain3D regions")
	var server := grid.create_server_collision()
	for body in server.get_children(): body.collision_layer = 4
	world.add_child(server)
	await create_timer(2.0).timeout
	var space := world.get_world_3d().direct_space_state
	for point in [Vector2(10.5, 5.5), Vector2(255.5, 32.5), Vector2(555, 55), Vector2(1024, 48), Vector2(1099, 100), Vector2(1107, 107)]:
		var a := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(point.x, 100, point.y), Vector3(point.x, -100, point.y), 1))
		var b := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(point.x, 100, point.y), Vector3(point.x, -100, point.y), 4))
		print("RAY ", point, " client=", a.get("position"), " server=", b.get("position"))
		check(not a.is_empty() and not b.is_empty() and absf(a.position.y - b.position.y) < 0.01, "Client/server collision agreement " + str(point))
	for point in [Vector2(-4, 20), Vector2(1200, 20), Vector2(10, 120)]:
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(point.x, 100, point.y), Vector3(point.x, -100, point.y), 1 | 4))
		check(hit.is_empty(), "Padded ground not collidable " + str(point))
	for region in grid.regions:
		terrain.data.remove_region(region, false)
	terrain.data.update_maps(Terrain3DRegion.TYPE_MAX, true, true)
	await create_timer(0.2).timeout
	check(terrain.data.get_region_count() == 0, "Unload region data")
	check(grid.upload(terrain) == OK, "Reload region data")
	await create_timer(0.2).timeout
	check(is_finite(terrain.data.get_height(Vector3(1024, 0, 48))), "Height recovered after reload")
	print("Terrain render checks: failures=", failures)
	world.free()
	quit(1 if failures else 0)
