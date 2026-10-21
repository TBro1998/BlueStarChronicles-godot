class_name PreviewInspection
extends Node

## Preloaded rather than referenced by global class name: `--script` runs (and the inspection
## runner) resolve `class_name` through the editor's class cache, which is not built when a
## headless tool runs straight from a fresh checkout.
const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
## An inspection run drives the camera itself, so it takes the pointer away from the observer
## through the authority rather than writing `mouse_mode` behind its back.
const Pointer = preload("res://scripts/player/pointer_authority.gd")

## Distances are streaming-bound now. At 1 m blocks the readable radius is about 144 m and the
## view node's own promise (`covers()`) is 112 m, so a viewpoint further than that from its
## target would inspect ground that is not loaded — the whole failure mode this route exists
## to catch. "far" is therefore the furthest a 112 m radius allows, and the route reports the
## distances it actually used instead of pretending to a 650 m view.
const NEAR_M := 38.0
const FAR_M := 80.0
## Per-view deadline. A voxel view either streams within a few seconds or it does not
## stream at all, so 12 s is generous; a longer deadline only stretches a failure out.
const TIMEOUT_SECONDS := 12.0
const STABLE_SECONDS := 0.75
const FOCUS_PROBES := [7, 13, 14, 21, 24]
var preview: ShanghaiPreview
var running := false
var focused := false
var results: Array[Dictionary] = []
var output_dir := ""
var current_id := ""
var failure := ""

func start(host: ShanghaiPreview, focus: bool = false) -> bool:
	if running or not host.ready_for_preview:
		return false
	if DisplayServer.get_name() == "headless":
		failure = "Inspection requires a rendered viewport"
		return false
	preview = host
	focused = focus
	output_dir = "user://preview-inspections/%s-%d" % [Time.get_datetime_string_from_system().replace(":", "-"), Time.get_ticks_msec()]
	var error := DirAccess.make_dir_recursive_absolute(output_dir)
	if error != OK:
		failure = error_string(error)
		return false
	results.clear()
	Pointer.resolve(get_tree()).release_all()
	preview.observer.set_process_unhandled_input(false)
	preview.controls.visible = false
	running = true
	_save()
	if not failure.is_empty():
		return false
	_run.call_deferred()
	return true

func summary() -> Dictionary:
	return {"running": running, "current_id": current_id, "completed": results.size(), "output_dir": output_dir, "failure": failure, "focused": focused}

func _run() -> void:
	var indices: Array = FOCUS_PROBES if focused else range(preview.manifest.water_probes.size())
	# `--inspect-limit N` stops after N views. A route is 157 views and each one waits for a
	# streaming radius, so a partial run is the only way to iterate on the first few without
	# discarding what they already proved. A partial run is never a full-route pass: the report
	# records `expected_count` from the route, so the reviewer sees it is incomplete.
	var limit := _limit()
	if limit > 0:
		indices = indices.slice(0, limit)
	for index in indices:
		for view in ["near", "far"]:
			preview.go_to_probe(index)
			var point: Array = preview.manifest.water_probes[index].node
			var size: Array = preview.manifest.water_grid_size
			var target := Vector3(float(point[0]) / (size[0] - 1) * preview.samples.extent_m.x, 0, float(point[1]) / (size[1] - 1) * preview.samples.extent_m.y)
			target.y = preview.samples.water_column_at(target.x, target.z).y
			_place(target, NEAR_M if view == "near" else FAR_M)
			await _inspect("water-%02d-%s" % [index + 1, view], target, false, true)
			if not failure.is_empty():
				return
	if not focused:
		var corner_index := 0
		for corner in [Vector2(4, 4), Vector2(preview.samples.extent_m.x - 8, 4), preview.samples.extent_m - Vector2(4, 4), Vector2(4, preview.samples.extent_m.y - 8)]:
			corner_index += 1
			var target := Vector3(corner.x, preview.samples.ground_at(corner.x, corner.y), corner.y)
			_place(target, 45.0)
			await _inspect("corner-%02d" % corner_index, target, false, false)
			if not failure.is_empty():
				return
		preview.go_to_probe(0)
		preview.go_to_shore()
		await _inspect("shore-return", preview.observer.position, true, false)
		if not failure.is_empty():
			return
	running = false
	current_id = ""
	_save()
	print("INSPECTION complete ", ProjectSettings.globalize_path(output_dir))
	# A headless-driven run has to be able to end. The scene keeps streaming voxel blocks on its
	# own threads, so an unattended process never quits by itself and a CI step would wait for
	# its own timeout instead of reading the report it just wrote.
	if "--inspect-exit" in OS.get_cmdline_user_args():
		await get_tree().process_frame
		get_tree().quit(0 if failure.is_empty() else 1)

func _limit() -> int:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--inspect-limit="):
			return int(argument.get_slice("=", 1))
	return 0

func _place(target: Vector3, distance: float) -> void:
	preview.observer.set_flying()
	preview.observer.position = target + Vector3(-distance * 0.6, distance * 0.65, distance * 0.65)
	preview.observer.position.x = clampf(preview.observer.position.x, 4, preview.samples.extent_m.x - 8)
	preview.observer.position.z = clampf(preview.observer.position.z, 4, preview.samples.extent_m.y - 8)
	preview.observer.camera.look_at(target)

## Readiness for one point, used by the route. A point is ready when streaming covers it and
## its voxel column has a top; the mesh-block part is checked too, because the camera can be
## looking at a column that is generated but whose block has not been meshed yet.
func _point_ready(point: Vector3) -> bool:
	if preview.surface == null or preview.solid == null:
		return false
	if not preview.solid.covers(point):
		return false
	var mesh_block := preview.solid.voxel_to_mesh_block_position(Vector3i(floori(point.x), 0, floori(point.z)), 0)
	if not preview.solid.debug_get_mesh_block_info(mesh_block, 0).get("meshed", false):
		return false
	return is_finite(preview.surface.height_at(point.x, point.z))

func _local_state() -> Dictionary:
	var pos := preview.observer.position
	var mesh := preview.local_mesh_ready(pos)
	var hit := preview.observer.floor_hit(pos)
	# Collision readiness asks whether the camera's column has a collider, not whether that
	# collider is exactly the ground. The camera flies in at 26-55 m and often ends up over a
	# tree crown or a roof, which is a legitimate surface above the ground; demanding equality
	# with the voxel ground failed 9 of 157 views for that reason alone. A collider below the
	# ground is the real failure, and so is no collider at all.
	var surface_height := preview.surface.stand_height(pos.x, pos.z) if preview.surface != null else -INF
	var collision := not hit.is_empty() and is_finite(surface_height) \
		and float(hit.position.y) >= surface_height - 2.0
	return {"mesh": mesh, "collision": collision}

func _inspect(id: String, target: Vector3, walk: bool, require_water: bool) -> void:
	current_id = id
	var started := Time.get_ticks_msec()
	var local_ready_seconds := -1.0
	var target_ready_seconds := -1.0
	var stable_since := -1.0
	var stable := false
	var local: Dictionary
	var coverage: Dictionary
	var timeline: Array[Dictionary] = []
	var next_diagnostic_seconds := 0.0
	await get_tree().physics_frame
	while (Time.get_ticks_msec() - started) / 1000.0 < TIMEOUT_SECONDS:
		var seconds := (Time.get_ticks_msec() - started) / 1000.0
		local = _local_state()
		coverage = PreviewReadiness.target_state(preview, target, require_water, 3 if id.ends_with("-far") else 1)
		if seconds >= next_diagnostic_seconds:
			timeline.append(_diagnostic_sample(target, seconds, local, coverage))
			next_diagnostic_seconds = seconds + 1.0
		if local.mesh and local.collision and local_ready_seconds < 0:
			local_ready_seconds = seconds
		if coverage.ready and target_ready_seconds < 0:
			target_ready_seconds = seconds
		if local.mesh and local.collision and coverage.ready:
			if stable_since < 0:
				stable_since = seconds
			stable = seconds - stable_since >= STABLE_SECONDS
			if stable:
				break
		else:
			stable_since = -1.0
		await get_tree().create_timer(0.1).timeout
	var ready_seconds := (Time.get_ticks_msec() - started) / 1000.0
	var walk_entered := preview.observer.try_walk() if walk else false
	var frames: Array[float] = []
	var sample_started := Time.get_ticks_msec()
	var previous := Time.get_ticks_usec()
	while Time.get_ticks_msec() - sample_started < 2000:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		frames.append((now - previous) / 1000.0)
		previous = now
	frames.sort()
	await RenderingServer.frame_post_draw
	# Recheck at capture time, since a previously visible LOD may have been replaced.
	local = _local_state()
	coverage = PreviewReadiness.target_state(preview, target, require_water, 3 if id.ends_with("-far") else 1)
	var image := get_viewport().get_texture().get_image()
	var screenshot := id + ".png"
	var image_error := image.save_png(output_dir.path_join(screenshot))
	var pos := preview.observer.position
	var row := {"id": id, "target": [target.x, target.y, target.z], "position": [pos.x, pos.y, pos.z], "local_mesh_ready": local.mesh, "local_collision_ready": local.collision, "local_ready_seconds": local_ready_seconds, "target_ready_seconds": target_ready_seconds, "target_coverage": coverage, "readiness_seconds": ready_seconds, "stable_ready": stable, "timed_out": not stable, "frame_ms_p95": frames[mini(int(frames.size() * 0.95), frames.size() - 1)] if not frames.is_empty() else -1, "frame_sample_count": frames.size(), "engine_static_bytes": OS.get_static_memory_usage(), "render_video_memory_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED), "viewport_size": [image.get_width(), image.get_height()], "screenshot": screenshot if image_error == OK else "", "screenshot_error": error_string(image_error), "walk_requested": walk, "walk_entered": walk_entered, "on_floor": preview.observer.is_on_floor() if walk else false, "visual_review": "pending", "notes": ""}
	# Do not sample diagnostics inside the two-second frame timing window.
	timeline.append(_diagnostic_sample(target, (Time.get_ticks_msec() - started) / 1000.0, local, coverage))
	row["diagnostic_timeline"] = timeline
	results.append(row)
	if image_error != OK:
		failure = "Screenshot failed: " + error_string(image_error)
		running = false
	_save()
	print("INSPECTION ", id, " stable=", stable, " target=", coverage.ready, " seconds=", ready_seconds)

func _diagnostic_sample(target: Vector3, seconds: float, local: Dictionary, coverage: Dictionary) -> Dictionary:
	var started := Time.get_ticks_usec()
	var streaming := preview.streaming_diagnostics()
	var neighborhood := PreviewReadiness.neighborhood_state(preview, target)
	return {"seconds": seconds, "local_mesh_ready": local.mesh, "local_collision_ready": local.collision,
		"target_ready": coverage.ready, "streaming": streaming, "neighborhood": neighborhood,
		"diagnostic_usec": Time.get_ticks_usec() - started}

func _save() -> void:
	var report := {"schema_version": 4, "backend": "godot_voxel", "plugin_version": "godot_voxel",
		"generator_version": Generator.VERSION, "grid_spacing_m": 1,
		"terrain_revision": preview.terrain_revision(),
		"view_distance_m": {"near": NEAR_M, "far": FAR_M},
		"route_version": "shanghai-focus-v3" if focused else "shanghai-inspection-v3", "timeout_seconds": TIMEOUT_SECONDS, "stable_seconds": STABLE_SECONDS, "target_radius_m": 16.0, "base_revision": preview.BASE, "water_revision": preview.WATER, "expected_count": FOCUS_PROBES.size() * 2 if focused else preview.manifest.water_probes.size() * 2 + 5, "completed_count": results.size(), "running": running, "failure": failure, "visual_acceptance": "pending_manual_review", "playable_admission": false, "results": results}
	var file := FileAccess.open(output_dir.path_join("report.json"), FileAccess.WRITE)
	if file == null:
		failure = "Report write failed: " + error_string(FileAccess.get_open_error())
		running = false
		push_error(failure)
	else:
		file.store_string(JSON.stringify(report, "\t"))
	if not running:
		preview.observer.set_process_unhandled_input(true)
		preview.controls.visible = true
