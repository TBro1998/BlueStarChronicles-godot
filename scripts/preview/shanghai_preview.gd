class_name ShanghaiPreview
extends Node3D

const BASE := "787b8f4a17d0a2bdce274d590e260aefd8a546e7fc1d9b376c4f264c8c60f5b5"
const WATER := "48724339bc87f1f874fdd3672332c6f0189ea2a20b4a52157863464b37ff1ac3"
const DATA := "res://data/shanghai_preview/"
var samples: WorldSamples
var ground: GeographicTerrain
var water_geometry: GeographicWaterMesh
var solid: Terrain3D
var water: MeshInstance3D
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
var uploaded_frame := 0

func _ready() -> void:
	started_ms = Time.get_ticks_msec()
	_build_hud()
	_build_light()
	status.text = "Shanghai | Preparing pinned Terrain3D heightfield..."
	var error := worker.start(_load_offline)
	if error != OK:
		_fail("Loader: " + error_string(error))

func _load_json(path: String, expected_hash: String = "") -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"error": "Missing file: " + path}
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
		return {"error": "Pinned manifest mismatch"}
	var snapshot := _load_json(DATA + "snapshot.json", BASE)
	if snapshot.has("error"):
		return snapshot
	var solution := _load_json(DATA + "water.json", WATER)
	if solution.has("error"):
		return solution
	if solution.get("solver_version") != "game-static-water-v1":
		return {"error": "Expected explicit game-static mode"}
	var source := WorldSamples.new()
	var result := source.configure({"revision": BASE, "snapshot": snapshot})
	if result == OK:
		result = source.configure_water({"revision": WATER, "solution": solution})
	var terrain := GeographicTerrain.new()
	var surface := GeographicWaterMesh.new()
	if result == OK:
		result = terrain.configure(source)
	if result == OK:
		result = surface.configure(source, solution)
	if result != OK:
		return {"error": "Geographic data preparation: " + error_string(result)}
	return {"samples": source, "manifest": meta, "ground": terrain, "water": surface}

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
	if first_mesh_seconds < 0.0 and local_mesh_ready(observer.position):
		first_mesh_seconds = _seconds()
	if collision_seconds < 0.0 and not observer.floor_hit(observer.position).is_empty():
		collision_seconds = _seconds()
	elapsed += delta
	if elapsed >= 0.5:
		elapsed = 0.0
		metrics.text = "%s | %.0f FPS | %.0f MiB | %d regions | %.1f m grid\nX %.1f Y %.1f Z %.1f | Collision %s" % ["WALK" if observer.walking else "FLY", Engine.get_frames_per_second(), OS.get_static_memory_usage() / 1048576.0, solid.data.get_region_count(), ground.SPACING, observer.position.x, observer.position.y, observer.position.z, "ready" if collision_seconds >= 0 else "waiting"]

func _finish_loading(loaded: Dictionary) -> void:
	samples = loaded.samples
	manifest = loaded.manifest
	ground = loaded.ground
	water_geometry = loaded.water
	solid = ground.create_terrain()
	add_child(solid)
	var result := ground.upload(solid)
	if result != OK:
		_fail("Terrain3D region upload: " + error_string(result))
		return
	water = water_geometry.create_instance()
	add_child(water)
	observer = PreviewObserver.new()
	observer.name = "Observer"
	observer.samples = samples
	observer.ground = ground
	add_child(observer)
	solid.set_camera(observer.camera)
	for index in manifest.water_probes.size():
		locations.add_item("Water %02d" % (index + 1))
	go_to_probe(0)
	load_seconds = _seconds()
	uploaded_frame = Engine.get_process_frames()
	ready_for_preview = true
	controls.visible = true
	status.text = "Shanghai | Terrain3D 1.0.2 | Static water | Pinned input"
	print("PREVIEW Terrain3D loaded seconds=", load_seconds, " regions=", ground.regions.size(), " water_triangles=", water_geometry.vertices.size() / 3)
	if "--inspect-preview-focus" in OS.get_cmdline_user_args():
		start_inspection.call_deferred(true)
	elif "--inspect-preview" in OS.get_cmdline_user_args():
		start_inspection.call_deferred()

func local_mesh_ready(point: Vector3) -> bool:
	return ready_for_preview and Engine.get_process_frames() > uploaded_frame + 2 and ground.contains(point) and solid.is_visible_in_tree() and solid.data.has_regionp(point) and is_finite(solid.data.get_height(point))

func streaming_diagnostics() -> Dictionary:
	return {"backend": "Terrain3D", "regions": solid.data.get_region_count() if solid != null else 0, "water_triangles": water_geometry.vertices.size() / 3 if water_geometry != null else 0, "grid_spacing_m": GeographicTerrain.SPACING}

func inspect_target(target: Vector3, require_water: bool = true, maximum_lod: int = 1) -> Dictionary:
	if not ready_for_preview:
		return {"error": "Preview is not ready"}
	return PreviewReadiness.target_state(self, target, require_water, maximum_lod)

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
	observer.position.x = clampf(observer.position.x, 4.0, samples.extent_m.x - 8.0)
	observer.position.z = clampf(observer.position.z, 4.0, samples.extent_m.y - 8.0)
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
			if not ground.contains(point):
				continue
			var column := samples.water_column_at(point.x, point.z)
			if column.x > 12.0:
				observer.set_flying()
				observer.position = Vector3(point.x, column.z + 8.0, point.z)
				return

func _build_light() -> void:
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("b9d2dd")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color("dce7ec")
	settings.ambient_light_energy = 0.65
	environment.environment = settings
	add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, -30, 0)
	sun.light_energy = 1.4
	sun.shadow_enabled = true
	add_child(sun)

func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var rows := VBoxContainer.new()
	rows.position = Vector2(12, 12)
	layer.add_child(rows)
	status = Label.new()
	rows.add_child(status)
	metrics = Label.new()
	rows.add_child(metrics)
	controls = HBoxContainer.new()
	controls.visible = false
	rows.add_child(controls)
	locations = OptionButton.new()
	locations.item_selected.connect(go_to_probe)
	controls.add_child(locations)
	_button("Shore", go_to_shore)
	_button("Walk", func(): status.text = "Walking" if observer.try_walk() else "Choose dry ground and wait for collision")
	_button("Fly", func(): observer.set_flying())
	_button("Report", save_report)
	var border := CheckButton.new()
	border.text = "Regions"
	border.toggled.connect(func(value: bool): solid.show_region_grid = value)
	controls.add_child(border)

func _button(text: String, callback: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.pressed.connect(callback)
	controls.add_child(button)

func report() -> Dictionary:
	var sorted := frame_times.duplicate()
	sorted.sort()
	return {"schema_version": 3, "backend": "Terrain3D", "plugin_version": solid.version if solid != null else "", "generator_version": GeographicTerrain.VERSION, "grid_spacing_m": GeographicTerrain.SPACING, "terrain_revision": ground.revision if ground != null else "", "base_revision": BASE, "water_revision": WATER, "mode": "game-static", "error": error_message, "offline_load_seconds": load_seconds, "first_local_mesh_seconds": first_mesh_seconds, "first_collision_seconds": collision_seconds, "frame_ms_p95": sorted[mini(int(sorted.size() * 0.95), sorted.size() - 1)] if not sorted.is_empty() else 0.0, "frame_sample_count": sorted.size(), "engine_static_bytes": OS.get_static_memory_usage(), "render_video_memory_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED), "terrain": streaming_diagnostics(), "water_solid_collision": false, "landed": observer.landed if observer != null else false, "visual_acceptance": "pending_manual_review", "playable_admission": false}

func save_report() -> void:
	var file := FileAccess.open("user://shanghai-preview-report.json", FileAccess.WRITE)
	if file == null:
		_fail("Report: " + error_string(FileAccess.get_open_error()))
		return
	file.store_string(JSON.stringify(report(), "\t"))
	status.text = "Report saved to user://shanghai-preview-report.json"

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
