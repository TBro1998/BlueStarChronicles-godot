class_name ShanghaiPreview
extends Node3D

const BASE := "787b8f4a17d0a2bdce274d590e260aefd8a546e7fc1d9b376c4f264c8c60f5b5"
const WATER := "48724339bc87f1f874fdd3672332c6f0189ea2a20b4a52157863464b37ff1ac3"
const DATA := "res://data/shanghai_preview/"
const COLORS := {10: Color("3f6947"), 20: Color("768a45"), 30: Color("91aa62"), 40: Color("c2b55d"), 50: Color("b7b8b5"), 60: Color("9b9180"), 70: Color("eef3f4"), 80: Color("606b63"), 90: Color("6d8973"), 95: Color("345e50"), 100: Color("a5a681")}

var samples: WorldSamples
var solid: VoxelLodTerrain
var water: VoxelLodTerrain
var observer: PreviewObserver
var manifest: Dictionary
var status: Label
var metrics: Label
var locations: OptionButton
var controls: HBoxContainer
var worker := Thread.new()
var started_ms := 0
var load_seconds := -1.0
var first_mesh_seconds := -1.0
var collision_seconds := -1.0
var frame_times := PackedFloat32Array()
var error_message := ""
var ready_for_preview := false
var elapsed := 0.0
var probe_index := 0
var terrain_texture: ImageTexture

func _ready() -> void:
	started_ms = Time.get_ticks_msec()
	_build_hud()
	_build_light()
	status.text = "Shanghai | Loading pinned offline snapshot..."
	var error := worker.start(_load_offline)
	if error != OK:
		_fail("Could not start offline loader: %s" % error_string(error))

func _load_json(path: String, expected_hash: String = "") -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"error": "Missing offline file: " + path}
	if not expected_hash.is_empty() and FileAccess.get_sha256(path) != expected_hash:
		return {"error": "SHA-256 mismatch: " + path}
	var parser := JSON.new()
	if parser.parse(FileAccess.get_file_as_string(path)) != OK or not parser.data is Dictionary:
		return {"error": "Invalid JSON: " + path}
	return parser.data

func _load_offline() -> Dictionary:
	var meta := _load_json(DATA + "manifest.json")
	if meta.has("error"):
		return meta
	if meta.get("snapshot_revision") != BASE or meta.get("water_revision") != WATER or meta.get("block_id") != "grid-v1/6029/2424":
		return {"error": "Preview manifest does not match locked Shanghai revisions"}
	var snapshot := _load_json(DATA + "snapshot.json", BASE)
	if snapshot.has("error"):
		return snapshot
	var solution := _load_json(DATA + "water.json", WATER)
	if solution.has("error"):
		return solution
	if solution.get("solver_version") != "game-static-water-v1":
		return {"error": "Expected explicit game-static water mode"}
	var loaded := WorldSamples.new()
	var result := loaded.configure({"revision": BASE, "snapshot": snapshot})
	if result == OK:
		result = loaded.configure_water({"revision": WATER, "solution": solution})
	if result != OK:
		return {"error": "Offline sample validation failed: " + error_string(result)}
	var cover: Dictionary = snapshot.landcover
	var image := Image.create(int(cover.width), int(cover.height), false, Image.FORMAT_RGB8)
	for z in int(cover.height):
		for x in int(cover.width):
			image.set_pixel(x, z, COLORS[int(cover.classes[z * int(cover.width) + x])])
	return {"samples": loaded, "manifest": meta, "image": image}

func _process(delta: float) -> void:
	if worker.is_started() and not worker.is_alive():
		var loaded: Dictionary = worker.wait_to_finish()
		if loaded.has("error"):
			_fail(loaded.error)
		else:
			_finish_loading(loaded)
	if not ready_for_preview:
		return
	if frame_times.size() < 18000:
		frame_times.append(delta * 1000.0)
	elapsed += delta
	if first_mesh_seconds < 0.0 and solid.is_area_meshed(AABB(Vector3(observer.position.x, samples.ground_at(observer.position.x, observer.position.z) - 1.0, observer.position.z), Vector3(2, 2, 2)), 0):
		first_mesh_seconds = _seconds()
		print("PREVIEW first_local_mesh_seconds=", first_mesh_seconds)
	if collision_seconds < 0.0 and not observer.floor_hit(observer.position).is_empty():
		collision_seconds = _seconds()
		print("PREVIEW first_collision_seconds=", collision_seconds)
	if elapsed >= 0.5:
		elapsed = 0.0
		_update_metrics()

func _finish_loading(loaded: Dictionary) -> void:
	samples = loaded.samples
	manifest = loaded.manifest
	terrain_texture = ImageTexture.create_from_image(loaded.image)
	var ground_generator := GeographicVoxelGenerator.new()
	var water_generator := GeographicWaterGenerator.new()
	water_generator.surface_only = true
	if ground_generator.configure(samples) != OK or water_generator.configure(samples) != OK:
		_fail("Could not configure pinned voxel generators")
		return
	solid = _terrain("SolidTerrain", ground_generator, "res://shaders/preview_terrain.gdshader", true)
	water = _terrain("WaterSurface", water_generator, "res://shaders/preview_water.gdshader", false)
	observer = PreviewObserver.new()
	observer.name = "Observer"
	observer.samples = samples
	add_child(observer)
	for index in manifest.water_probes.size():
		locations.add_item("Water %02d | %d nodes" % [index + 1, manifest.water_probes[index].wet_nodes])
	go_to_probe(0)
	load_seconds = _seconds()
	ready_for_preview = true
	controls.visible = true
	status.text = "Shanghai | grid-v1/6029/2424 | Game-static water | Offline"
	print("PREVIEW loaded base=", BASE, " water=", WATER, " extent=", samples.extent_m, " seconds=", load_seconds)
	if "--inspect-preview-focus" in OS.get_cmdline_user_args():
		start_inspection.call_deferred(true)
	elif "--inspect-preview" in OS.get_cmdline_user_args():
		start_inspection.call_deferred()

func _terrain(node_name: String, generator: VoxelGenerator, shader_path: String, collisions: bool) -> VoxelLodTerrain:
	var terrain := VoxelLodTerrain.new()
	terrain.name = node_name
	# A 32 m root stride can miss small isolated water bodies before subdivision.
	terrain.lod_count = 6 if collisions else 4
	terrain.lod_distance = 64.0
	terrain.view_distance = 1024
	# Voxel bounds round to the largest LOD block; shaders clip the exact geographic rectangle.
	terrain.voxel_bounds = AABB(Vector3(0, -512, 0), Vector3(ceilf(samples.extent_m.x / 512.0) * 512.0, 1024, ceilf(samples.extent_m.y / 512.0) * 512.0))
	terrain.generate_collisions = collisions
	terrain.collision_layer = 1 if collisions else 0
	terrain.collision_mask = 2 if collisions else 0
	terrain.collision_lod_count = 2
	terrain.collision_update_delay = 0
	var format := VoxelFormat.new()
	format.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_32_BIT)
	if collisions:
		format.set_channel_depth(VoxelBuffer.CHANNEL_DATA6, VoxelBuffer.DEPTH_32_BIT)
	terrain.format = format
	terrain.generator = generator
	var mesher := VoxelMesherTransvoxel.new()
	mesher.transitions_enabled = true
	terrain.mesher = mesher
	var material := ShaderMaterial.new()
	material.shader = load(shader_path)
	material.set_shader_parameter("block_extent", samples.extent_m)
	if collisions:
		material.set_shader_parameter("cover_map", terrain_texture)
	terrain.material = material
	add_child(terrain)
	return terrain

func streaming_diagnostics() -> Dictionary:
	if not ready_for_preview:
		return {"error": "Preview is not ready"}
	return {"engine": VoxelEngine.get_stats(), "thread_count": VoxelEngine.get_thread_count(),
		"solid": solid.get_statistics(), "water": water.get_statistics(),
		"solid_mesh_blocks": solid.debug_get_mesh_block_count(), "water_mesh_blocks": water.debug_get_mesh_block_count(),
		"solid_data_blocks": solid.debug_get_data_block_count(), "water_data_blocks": water.debug_get_data_block_count()}

func inspect_target(target: Vector3, require_water: bool = true, maximum_lod: int = 1) -> Dictionary:
	if not ready_for_preview:
		return {"error": "Preview is not ready"}
	return load("res://scripts/preview/preview_readiness.gd").target_state(self, target, require_water, maximum_lod)

func start_inspection(focused: bool = false) -> Dictionary:
	if not ready_for_preview:
		return {"error": "Preview is not ready"}
	if has_node("Inspection"):
		var previous := get_node("Inspection")
		if previous.running:
			return previous.summary()
		remove_child(previous)
		previous.queue_free()
	var inspection: Node = load("res://scripts/preview/preview_inspection.gd").new()
	inspection.name = "Inspection"
	add_child(inspection)
	inspection.start(self, focused)
	return inspection.summary()

func go_to_probe(index: int) -> void:
	if observer == null:
		return
	probe_index = clampi(index, 0, manifest.water_probes.size() - 1)
	var point: Array = manifest.water_probes[probe_index].node
	var size: Array = manifest.water_grid_size
	var target := Vector3(float(point[0]) / (size[0] - 1) * samples.extent_m.x, 0, float(point[1]) / (size[1] - 1) * samples.extent_m.y)
	target.y = samples.water_column_at(target.x, target.z).y
	observer.set_flying()
	var distance := 350.0 if probe_index < 2 else 65.0
	observer.position = target + Vector3(-distance * 0.6, distance * 0.65, distance * 0.65)
	observer.position.x = clampf(observer.position.x, 4.0, samples.extent_m.x - 4.0)
	observer.position.z = clampf(observer.position.z, 4.0, samples.extent_m.y - 4.0)
	observer.camera.look_at(target)
	locations.select(probe_index)

func go_to_shore() -> void:
	if observer == null:
		return
	var center := observer.position
	for radius in range(0, 600, 8):
		for step in 16:
			var angle := TAU * float(step) / 16.0
			var point := center + Vector3(cos(angle), 0, sin(angle)) * radius
			if point.x < 4 or point.z < 4 or point.x > samples.extent_m.x - 4 or point.z > samples.extent_m.y - 4:
				continue
			var column := samples.water_column_at(point.x, point.z)
			if column.x > 12.0:
				observer.set_flying()
				observer.position = Vector3(point.x, column.z + 8.0, point.z)
				return

func _walk() -> void:
	if not observer.try_walk():
		status.text = "Walk unavailable: choose dry ground and wait for terrain collision"
	else:
		status.text = "Shanghai | Ground collision test"

func _build_light() -> void:
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("b9d2dd")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color("dce7ec")
	settings.ambient_light_energy = 0.65
	settings.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.environment = settings
	add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, -30, 0)
	sun.light_color = Color("fff4df")
	sun.light_energy = 1.4
	sun.shadow_enabled = true
	add_child(sun)

func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	layer.add_child(margin)
	var rows := VBoxContainer.new()
	margin.add_child(rows)
	status = Label.new()
	status.add_theme_font_size_override("font_size", 18)
	status.add_theme_color_override("font_shadow_color", Color.BLACK)
	status.add_theme_constant_override("shadow_offset_x", 1)
	status.add_theme_constant_override("shadow_offset_y", 1)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(status)
	metrics = Label.new()
	metrics.add_theme_font_size_override("font_size", 15)
	metrics.add_theme_color_override("font_shadow_color", Color.BLACK)
	metrics.add_theme_constant_override("shadow_offset_x", 1)
	metrics.add_theme_constant_override("shadow_offset_y", 1)
	metrics.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(metrics)
	controls = HBoxContainer.new()
	controls.visible = false
	rows.add_child(controls)
	locations = OptionButton.new()
	locations.custom_minimum_size = Vector2(205, 36)
	locations.item_selected.connect(go_to_probe)
	controls.add_child(locations)
	_button("Shore", go_to_shore, "Move above nearest dry ground")
	_button("Walk", _walk, "Enter ground collision test")
	_button("Fly", func(): observer.set_flying(), "Free observation")
	_button("Report", save_report, "Write measured preview report to user data")
	var border := CheckButton.new()
	border.text = "Bounds"
	border.tooltip_text = "Voxel streaming bounds (aligned to LOD blocks)"
	border.toggled.connect(func(value: bool): solid.debug_draw_enabled = value; solid.debug_draw_volume_bounds = value)
	controls.add_child(border)

func _button(text: String, callback: Callable, tooltip: String) -> void:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tooltip
	button.custom_minimum_size.y = 36
	button.pressed.connect(callback)
	controls.add_child(button)

func _update_metrics() -> void:
	var mesh_time := "%.2fs" % first_mesh_seconds if first_mesh_seconds >= 0.0 else "Loading"
	var collision_time := "%.2fs" % collision_seconds if collision_seconds >= 0.0 else "Loading"
	metrics.text = "%s | %.0f FPS | Engine %.0f MiB | Mesh %s | Collision %s\nX %.1f  Y %.1f  Z %.1f | %s | Landed %s" % ["WALK" if observer.walking else "FLY", Engine.get_frames_per_second(), OS.get_static_memory_usage() / 1048576.0, mesh_time, collision_time, observer.position.x, observer.position.y, observer.position.z, "Waiting collision" if observer.collision_wait else "Streaming", observer.landed]
	if _seconds() > 60.0 and (first_mesh_seconds < 0.0 or collision_seconds < 0.0):
		status.text = "Shanghai | Streaming timeout: local mesh or collision is not ready"

func report() -> Dictionary:
	var sorted := frame_times.duplicate()
	sorted.sort()
	var p95 := sorted[mini(int(sorted.size() * 0.95), sorted.size() - 1)] if not sorted.is_empty() else 0.0
	return {"schema_version": 1, "base_revision": BASE, "water_revision": WATER, "mode": "game-static", "error": error_message, "offline_load_seconds": load_seconds, "first_local_mesh_seconds": first_mesh_seconds, "first_collision_seconds": collision_seconds, "elapsed_seconds": _seconds(), "fps": Engine.get_frames_per_second(), "frame_ms_p95": p95, "frame_sample_count": sorted.size(), "engine_static_bytes": OS.get_static_memory_usage(), "engine_peak_bytes": OS.get_static_memory_peak_usage(), "render_video_memory_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED), "solid_statistics": solid.get_statistics() if solid != null else {}, "water_statistics": water.get_statistics() if water != null else {}, "water_solid_collision": water.generate_collisions if water != null else false, "position": [observer.position.x, observer.position.y, observer.position.z] if observer != null else [], "landed": observer.landed if observer != null else false, "visual_acceptance": "pending_manual_review", "playable_admission": false}

func save_report() -> void:
	var path := "user://shanghai-preview-report.json"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		status.text = "Report failed: " + error_string(FileAccess.get_open_error())
		return
	file.store_string(JSON.stringify(report(), "\t"))
	status.text = "Report saved | " + path
	print("PREVIEW report=", ProjectSettings.globalize_path(path))

func _seconds() -> float:
	return (Time.get_ticks_msec() - started_ms) / 1000.0

func _fail(message: String) -> void:
	error_message = message
	status.text = "Shanghai preview failed | " + message
	push_error(message)

func _exit_tree() -> void:
	if worker.is_started():
		worker.wait_to_finish()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
