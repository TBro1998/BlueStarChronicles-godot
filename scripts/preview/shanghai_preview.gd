class_name ShanghaiPreview
extends Node3D
## The Shanghai block as the game actually draws it: the same 1 m voxel world the session
## builds, with the pinned OSM water surface on top.
##
## This scene used to build a Terrain3D heightfield. It no longer does: the session has no
## heightfield, so a preview that measured one was measuring a surface no player stands on.
## What replaced it is `VoxelWorldNode` — the identical node, generator and mesher the
## client and the server run — plus a `VoxelSurface` for the metre-level reads the observer
## and the readiness checks need.
##
## The water stays `GeographicWaterMesh`: water is a static solved surface here, not voxels,
## and the world generator only fills `WATER` blocks under it. Both are read from the same
## pinned revisions, so the preview cannot drift from the deployed block.

const BASE := "618cc8539bd72c3154b0184b9f236b87ce4d3f14bdf6550fda354ba9f0580309"
const WATER := "827488bf4228ea8ab417410c1a656f8732df92b6b89b82d4dacef4b8671fda9c"
const DATA := "res://data/shanghai_preview/"
const Pointer = preload("res://scripts/player/pointer_authority.gd")

## Streaming radius in 32 m mesh blocks. 4 is the largest radius `VoxelWorldNode` accepts, and
## the measured readable radius is about 144 m at every setting (see `MAX_VIEW_BLOCKS`): so this
## is as much world as a 1 m voxel preview can show, and the inspection route's view distances
## are sized to fit inside it rather than to reach a kilometre.
const VIEW_BLOCKS := 4

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

var samples: WorldSamples
## Voxel terrain. Named `solid` because that is what the inspection helpers and the observer
## treat it as: the one surface a body can stand on.
var solid: VoxelWorldNode
var surface: VoxelSurface
var water_geometry: GeographicWaterMesh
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
	status.text = "Shanghai | Preparing pinned voxel world..."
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

## Off-thread half of the load: verify the pinned input, build the world data and the water
## surface. The voxel nodes themselves are built on the main thread, because attaching a
## `VoxelLodTerrain` starts streaming threads that must see a tree.
func _load_offline() -> Dictionary:
	var meta := _load_json(DATA + "manifest.json")
	if meta.has("error"):
		return meta
	if meta.get("snapshot_revision") != BASE or meta.get("water_revision") != WATER or meta.get("block_id") != "grid-v1/3014/1212":
		return {"error": "Pinned manifest mismatch"}
	var snapshot := _load_json(DATA + "snapshot.json", BASE)
	if snapshot.has("error"):
		return snapshot
	var solution := _load_json(DATA + "water.json", WATER)
	if solution.has("error"):
		return solution
	if solution.get("solver_version") != "game-static-water-v2":
		return {"error": "Expected explicit game-static mode"}
	var source := WorldSamples.new()
	var result := source.configure({"revision": BASE, "snapshot": snapshot})
	if result == OK:
		result = source.configure_water({"revision": WATER, "solution": solution})
	var water_surface := GeographicWaterMesh.new()
	if result == OK:
		result = water_surface.configure(source, solution)
	if result != OK:
		return {"error": "Geographic data preparation: " + error_string(result)}
	return {"samples": source, "manifest": meta, "water": water_surface}

func _process(delta: float) -> void:
	if worker.is_started() and not worker.is_alive():
		var loaded: Dictionary = worker.wait_to_finish()
		if loaded.has("error"):
			_fail(loaded.error)
		else:
			_finish_loading(loaded)
	if not ready_for_preview:
		return
	# The viewer follows the observer: outside its radius every voxel read is empty, which is
	# indistinguishable from air, so the streaming centre has to be where the camera is.
	solid.follow(observer.position)
	if frame_times.size() < 18000:
		frame_times.append(delta * 1000.0)
	if first_mesh_seconds < 0.0 and local_mesh_ready(observer.position):
		first_mesh_seconds = _seconds()
	if collision_seconds < 0.0 and not observer.floor_hit(observer.position).is_empty():
		collision_seconds = _seconds()
	elapsed += delta
	if elapsed >= 0.5:
		elapsed = 0.0
		metrics.text = "%s | %.0f FPS | %.0f MiB | %d mesh blocks | %.0f m radius\nX %.1f Y %.1f Z %.1f | Collision %s" % [
			"WALK" if observer.walking else "FLY", Engine.get_frames_per_second(),
			OS.get_static_memory_usage() / 1048576.0, solid.debug_get_mesh_block_count(),
			VIEW_BLOCKS * solid.get_mesh_block_size(),
			observer.position.x, observer.position.y, observer.position.z,
			"ready" if collision_seconds >= 0 else "waiting"]

func _finish_loading(loaded: Dictionary) -> void:
	samples = loaded.samples
	manifest = loaded.manifest
	water_geometry = loaded.water
	if not _build_voxel_world():
		return
	water = water_geometry.create_instance()
	add_child(water)
	observer = PreviewObserver.new()
	observer.name = "Observer"
	observer.samples = samples
	observer.solid = solid
	observer.surface = surface
	add_child(observer)
	for index in manifest.water_probes.size():
		locations.add_item("Water %02d" % (index + 1))
	go_to_probe(0)
	uploaded_frame = Engine.get_process_frames()
	ready_for_preview = true
	load_seconds = _seconds()
	controls.visible = true
	status.text = "Shanghai | godot_voxel 1 m | Static water | Pinned input"
	print("PREVIEW voxel loaded seconds=", load_seconds, " mesh_block=", solid.get_mesh_block_size(),
		" radius_m=", VIEW_BLOCKS * solid.get_mesh_block_size(),
		" water_triangles=", water_geometry.vertices.size() / 3)
	if "--inspect-preview-focus" in OS.get_cmdline_user_args():
		start_inspection.call_deferred(true)
	elif "--inspect-preview" in OS.get_cmdline_user_args():
		start_inspection.call_deferred()

## The same assembly `block_session.gd` performs, at the same resolution, so the preview cannot
## pass while the session's terrain is broken. The archive is a throwaway directory: a preview
## must never write into the world a played session reads.
func _build_voxel_world() -> bool:
	var generator: VoxelGeneratorScript = Generator.new()
	if generator.configure(samples) != OK:
		_fail("Voxel generator rejected the block")
		return false
	var stream: VoxelStreamScript = Stream.new()
	if stream.configure("user://voxel-preview/shanghai", "grid-v1/3014/1212", generator) != OK:
		_fail("Voxel archive unavailable")
		return false
	solid = WorldNode.new()
	solid.name = "VoxelWorld"
	solid.add_to_group("planning_ground")
	var configured := solid.configure(stream, WorldNode.bounds_for(samples), generator, VIEW_BLOCKS)
	if configured != OK:
		_fail("Voxel terrain configuration failed: " + error_string(configured))
		return false
	add_child(solid)
	surface = VoxelSurface.new()
	surface.bind(solid, samples)
	return true

## Whether this world point has finished streaming *and* has a real column top. Both halves
## matter: a freshly moved viewer reports inside `covers()` while its blocks are still being
## generated, and a read in that window returns air rather than "not ready".
func local_mesh_ready(point: Vector3) -> bool:
	if not ready_for_preview or solid == null or surface == null:
		return false
	if Engine.get_process_frames() <= uploaded_frame + 2:
		return false
	if not solid.covers(point):
		return false
	# One settle frame past the viewer move before the answer is trusted: the request is
	# queued on the streaming thread, so the frame the viewer moved still reads the old world.
	return is_finite(surface.height_at(point.x, point.z))

func streaming_diagnostics() -> Dictionary:
	return {"backend": "godot_voxel", "mesh_blocks": solid.debug_get_mesh_block_count() if solid != null else 0,
		"data_blocks": solid.debug_get_data_block_count() if solid != null else 0,
		"view_blocks": VIEW_BLOCKS, "mesh_block_size_m": solid.get_mesh_block_size() if solid != null else 0,
		"water_triangles": water_geometry.vertices.size() / 3 if water_geometry != null else 0,
		"grid_spacing_m": 1}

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
	observer.position = target + Vector3(0, 2.0, 0)
	observer.rotation = Vector3.ZERO
	observer.camera.rotation = Vector3.ZERO
	locations.select(probe_index)

func go_to_shore() -> void:
	if observer == null:
		return
	var center := observer.position
	for radius in range(0, 600, 8):
		for step in 16:
			var angle := TAU * float(step) / 16.0
			var point := center + Vector3(cos(angle), 0, sin(angle)) * radius
			if point.x < 2.0 or point.z < 2.0 or point.x > samples.extent_m.x - 8.0 or point.z > samples.extent_m.y - 8.0:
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
	_button("Dig", _dig_at_view)
	_button("Place", _place_at_view)
	_button("Report", save_report)

## One dig from the camera, through the same call the session's controller uses. Kept here so
## the preview can prove a block edit is visible at all, without a server.
func _dig_at_view() -> void:
	if surface == null or observer == null:
		return
	var eye := observer.camera.global_position
	var hit := solid.aim(eye, -observer.camera.global_basis.z)
	if hit.is_empty():
		status.text = "Dig | nothing in reach"
		return
	var removed := solid.dig(hit.position)
	surface.invalidate()
	status.text = "Dig | %s -> %s" % [str(hit.position), "air" if not removed.is_empty() else "refused"]

func _place_at_view() -> void:
	if surface == null or observer == null:
		return
	var eye := observer.camera.global_position
	var hit := solid.aim(eye, -observer.camera.global_basis.z)
	if hit.is_empty() or not hit.has("previous"):
		status.text = "Place | nothing in reach"
		return
	var placed := solid.place(hit.previous, VoxelBlockCatalog.BLOCK_FLOOR)
	surface.invalidate()
	status.text = "Place | %s -> %s" % [str(hit.previous), "floor" if placed else "refused"]

func _button(text: String, callback: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.pressed.connect(callback)
	controls.add_child(button)

## Terrain identity for the report and the reviewer. The voxel world's is the generator plus
## the block it was built for; there is no heightfield revision any more.
func terrain_revision() -> String:
	return "%s|voxel-1m|%s" % [BASE, samples.revision if samples != null else ""]

func report() -> Dictionary:
	var sorted := frame_times.duplicate()
	sorted.sort()
	return {"schema_version": 4, "backend": "godot_voxel", "plugin_version": "godot_voxel", "generator_version": Generator.VERSION,
		"grid_spacing_m": 1, "terrain_revision": terrain_revision(), "base_revision": BASE,
		"water_revision": WATER, "mode": "game-static", "error": error_message,
		"offline_load_seconds": load_seconds, "first_local_mesh_seconds": first_mesh_seconds,
		"first_collision_seconds": collision_seconds,
		"frame_ms_p95": sorted[mini(int(sorted.size() * 0.95), sorted.size() - 1)] if not sorted.is_empty() else 0.0,
		"frame_sample_count": sorted.size(), "engine_static_bytes": OS.get_static_memory_usage(),
		"render_video_memory_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED),
		"terrain": streaming_diagnostics(), "water_solid_collision": false,
		"landed": observer.landed if observer != null else false,
		"visual_acceptance": "pending_manual_review", "playable_admission": false}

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
	Pointer.resolve(get_tree()).release_all()
