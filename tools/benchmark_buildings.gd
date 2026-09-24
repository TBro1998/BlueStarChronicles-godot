extends Node3D
## Presentation/collision diagnostic only; no economy, admission, or live saves.
var results: Array = []

func stats(values: Array) -> Dictionary:
	var ordered := values.duplicate()
	ordered.sort()
	return {"samples": ordered.size(), "p95_ms": ordered[int(ceil(ordered.size() * 0.95)) - 1], "max_ms": ordered.back()}

func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1 or DisplayServer.get_name() == "headless":
		push_error("Building frame benchmark requires a graphical display and output path")
		get_tree().quit(1)
		return
	if FileAccess.file_exists(args[0]):
		push_error("Refusing to overwrite existing building benchmark evidence")
		get_tree().quit(1)
		return
	var camera := Camera3D.new()
	add_child(camera)
	camera.position = Vector3(24, 65, 65)
	camera.look_at(Vector3(24, 0, 24))
	camera.current = true
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-60, -25, 0)
	add_child(light)
	var site := ConstructionSite.new()
	add_child(site)
	for count in [1, 8, 32, 64]:
		var state := {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {}}
		for i in count:
			state.buildings["bench-%d" % i] = {"cell": [int(i % 8) * 3, int(i / 8) * 3], "rotation": i % 2, "height": 0.0, "status": "completed", "progress": 5}
		var installs: Array = []
		for i in 20:
			var start := Time.get_ticks_usec()
			site.install(state, Vector2.ZERO)
			installs.append((Time.get_ticks_usec() - start) / 1000.0)
			await get_tree().process_frame
		var saved := site.snapshot()
		site.restore(saved)
		if site.snapshot() != saved or site.bodies.size() != count:
			push_error("Construction snapshot/collider mismatch")
			get_tree().quit(1)
			return
		await get_tree().physics_frame
		var hit := get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(0, 10, 0), Vector3(0, -1, 0), 1))
		if hit.is_empty():
			push_error("Installed construction collider missing")
			get_tree().quit(1)
			return
		var frames: Array = []
		var refresh: Array = []
		var last := Time.get_ticks_usec()
		var next_refresh := last
		for frame in 360:
			await get_tree().process_frame
			var now := Time.get_ticks_usec()
			if frame >= 60: frames.append((now - last) / 1000.0)
			last = now
			if now >= next_refresh:
				var started := Time.get_ticks_usec()
				site.refresh(state)
				if frame >= 60: refresh.append((Time.get_ticks_usec() - started) / 1000.0)
				next_refresh = now + 200000
		var row := {"buildings": count, "colliders": site.bodies.size(), "snapshot_restored": true, "collision_hit": true,
			"install": stats(installs), "refresh": stats(refresh), "frame": stats(frames), "gpu_allocated_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)}
		results.append(row)
		print("BUILDING_BENCH ", JSON.stringify(row))
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(args[0].get_basename() + "-%d.png" % count)
	var file := FileAccess.open(args[0], FileAccess.WRITE)
	if file == null:
		get_tree().quit(1)
		return
	file.store_string(JSON.stringify({"engine": Engine.get_version_info().string, "display": DisplayServer.get_name(), "renderer": RenderingServer.get_current_rendering_method(), "adapter": RenderingServer.get_video_adapter_name(), "viewport": [get_viewport().size.x, get_viewport().size.y], "scope": "construction presentation/collision only; not normal-entry or economic capacity", "results": results}, "  "))
	get_tree().quit()
