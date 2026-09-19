extends SceneTree
## Actual bundled block + Terrain3D collision + field UI lifecycle smoke test.
## Run with a rendering device, not --headless.
func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("This test requires a rendering device for Terrain3D")
		quit(1)
		return
	WorldTravel.selection = MapCoordinates.block_at(121.475, 31.225)
	# Runtime load after autoloads initialize (GECS scripts depend on ECS).
	var world = load("res://scripts/world/block_world.gd").new()
	root.add_child(world)
	current_scene = world
	var deadline := Time.get_ticks_msec() + 60000
	while not world.ready_for_world and Time.get_ticks_msec() < deadline:
		await process_frame
		if not world.error_message.is_empty():
			push_error(world.error_message)
			quit(1)
			return
	if not world.ready_for_world:
		push_error("World readiness timeout")
		quit(1)
		return
	var center: Vector2 = world.samples.extent_m * 0.5
	world.observer.position = Vector3(center.x, world.samples.ground_at(center.x, center.y) + 65, center.y + 20)
	world.observer.camera.rotation_degrees.x = -65
	world._field_requested = true
	await physics_frame
	await physics_frame
	if not is_instance_valid(world.field_site):
		push_error("Field startup failed: " + world.field_status.text)
		quit(1)
		return
	deadline = Time.get_ticks_msec() + 40000
	while world.field_site.simulation.delivered == 0 and Time.get_ticks_msec() < deadline:
		await physics_frame
	var simulation = world.field_site.simulation
	var passed: bool = simulation.delivered > 0 and simulation.accounted_stock() == 12 and simulation.transfers == 0
	print("TERRAIN_FIELD delivered=", simulation.delivered, " accounted=", simulation.accounted_stock(), " synthetic_transfers=", simulation.transfers)
	world._raid_requested = true
	deadline = Time.get_ticks_msec() + 20000
	while simulation.kills == 0 and Time.get_ticks_msec() < deadline:
		await physics_frame
	passed = passed and simulation.kills > 0 and simulation.accounted_stock() == 12
	print("TERRAIN_FIELD kills=", simulation.kills)
	world._focus_requested = true
	await physics_frame
	await physics_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	DirAccess.make_dir_recursive_absolute("res://.cache")
	image.save_png("res://.cache/field-terrain.png")
	world._stop_field()
	await process_frame
	passed = passed and not is_instance_valid(world.field_site)
	world._field_requested = true
	await physics_frame
	await physics_frame
	passed = passed and is_instance_valid(world.field_site)
	if is_instance_valid(world.field_site):
		passed = passed and world.field_site.simulation.accounted_stock() == 12
	world._stop_field()
	print("TERRAIN_FIELD result=", "PASS" if passed else "FAIL")
	world.free()
	quit(0 if passed else 1)
