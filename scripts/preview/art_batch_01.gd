extends Node3D
## Offline inspection: Q/E orbit, wheel zoom, Space cycle poses, Tab catalogue.
## -- --art-capture records reproducible screenshots and performance JSON then quits.
const Art = preload("res://scripts/art/batch_01.gd")
var camera: Camera3D
var actors: Array[Node3D] = []
var gallery: Node3D
var vignette: Node3D
var yaw := 0.45
var distance := 22.0
var catalogue := false
var time := 0.0
var capture := false
var pose_index := 0
var captured := false
var frame_msec: Array[float] = []

func _ready() -> void:
	capture = "--art-capture" in OS.get_cmdline_user_args()
	DisplayServer.window_set_size(Vector2i(1440, 960))
	var environment := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("1b2933")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("bdcede")
	env.ambient_light_energy = 0.65
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.environment = env
	add_child(environment)
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-52, -32, 0)
	light.light_energy = 1.8
	light.shadow_enabled = true
	add_child(light)
	camera = Camera3D.new()
	camera.name = "InspectionCamera"
	camera.fov = 50
	camera.current = true
	add_child(camera)
	var floor_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(100, 100)
	floor_mesh.mesh = plane
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("39464a")
	material.roughness = 1.0
	floor_mesh.material_override = material
	floor_mesh.position.y = -0.025
	add_child(floor_mesh)
	vignette = Node3D.new()
	vignette.name = "ProductionDefenseLoop"
	add_child(vignette)
	_stage()
	gallery = Node3D.new()
	gallery.name = "Catalogue33"
	add_child(gallery)
	var index := 0
	for id: String in Art.manifest().assets:
		var anchor := Node3D.new()
		anchor.name = id
		anchor.position = Vector3(float(index % 7) * 4.7 - 14.1, 0, float(index / 7) * 4.0 - 8.0)
		gallery.add_child(anchor)
		if not Art.manifest().assets[id].animations.is_empty():
			var actor := Art.actor(id, anchor)
			actors.append(actor)
		else: Art.prop(id, anchor)
		Art.proxy(id, anchor)
		_caption(anchor, id, Vector3(0, 0.03, 1.25), 24)
		index += 1
	gallery.hide()
	_update_camera()

func _caption(parent: Node3D, text: String, at: Vector3, font_size: int) -> void:
	var label := Label3D.new()
	label.text = text
	label.position = at
	label.font_size = font_size
	label.pixel_size = 0.009
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.modulate = Color("d8e7df")
	label.no_depth_test = true
	parent.add_child(label)

func _stage() -> void:
	Art.prop("scrap_store", vignette, Vector3(-1.7, 0, -2.0))
	Art.prop("processing_station", vignette, Vector3(1.5, 0, -2.0))
	Art.prop("delivery_point", vignette, Vector3(-4.5, 0, 1.8))
	Art.prop("construction_frame", vignette, Vector3(4.5, 0, -2.1))
	Art.prop("construction_props", vignette, Vector3(4.5, 0, -3.9))
	Art.prop("scrap_large", vignette, Vector3(-5.2, 0, -2.5))
	Art.prop("scrap_small", vignette, Vector3(-4.2, 0, -3.8))
	Art.prop("alloy", vignette, Vector3(0.6, 0, -1.9))
	Art.prop("rack", vignette, Vector3(-1.9, 0, -4.0))
	Art.prop("crate_finished", vignette, Vector3(-.7, 0, -.5))
	var commander := Art.actor("commander", vignette, Vector3(0, 0, 2.5))
	commander.rotation.y = -PI / 2.0
	commander.play_pose("aim")
	actors.append(commander)
	var worker := Art.actor("resident_worker", vignette, Vector3(-3.0, 0, .6))
	worker.play_pose("carry_walk")
	var cargo := Art.prop("crate_raw", worker, Vector3(0, .85, -.48))
	cargo.scale = Vector3.ONE * .8
	actors.append(worker)
	var technician := Art.actor("resident_technician", vignette, Vector3(1.5, 0, -.7))
	technician.play_pose("process")
	actors.append(technician)
	var medic := Art.actor("resident_medic", vignette, Vector3(-1.5, 0, 1.6))
	medic.play_pose("walk")
	actors.append(medic)
	var enemy := Art.actor("enemy_melee", vignette, Vector3(4.3, 0, 2.5))
	enemy.rotation.y = PI / 2.0
	enemy.play_pose("attack")
	actors.append(enemy)
	for i in range(24):
		var angle := float(i) * TAU / 24.0
		var id: String = ["grass_sparse", "grass_dense", "grass_dry", "bush_a", "rock_small", "rock_medium"][i % 6]
		Art.prop(id, vignette, Vector3(cos(angle) * 8.0, 0, sin(angle) * 5.6))
	_caption(vignette, "BLUE STAR / FIELD OPERATIONS 01", Vector3(0, .05, -6.3), 44)
	_caption(vignette, "RECOVER    /    HAUL    /    BUILD    /    PROCESS    /    DEFEND", Vector3(0, .05, 6.5), 26)

func _update_camera() -> void:
	var focus := Vector3(0, .5, 0)
	var pitch := deg_to_rad(55)
	camera.position = focus + Vector3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * distance
	camera.look_at(focus)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_Q: yaw -= PI / 12
			KEY_E: yaw += PI / 12
			KEY_TAB:
				catalogue = not catalogue
				gallery.visible = catalogue
				vignette.visible = not catalogue
				distance = 46.0 if catalogue else 22.0
			KEY_SPACE:
				pose_index += 1
				for actor in actors:
					var clips: PackedStringArray = actor.player.get_animation_list()
					actor.play_pose(clips[pose_index % clips.size()], true)
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP: distance = maxf(8, distance - 2)
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN: distance = minf(60, distance + 2)
	_update_camera()

func _process(delta: float) -> void:
	time += delta
	if time > 1.0: frame_msec.append(delta * 1000.0)
	if capture and time > 3.0 and not captured:
		captured = true
		_capture()

func _capture() -> void:
	var folder := ProjectSettings.globalize_path("res://art/previews/batch_01/")
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(folder + "godot_loop.png")
	var report := {"renderer": RenderingServer.get_current_rendering_method(), "resolution": str(get_viewport().get_visible_rect().size),
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"rendered_primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
		"fps": Engine.get_frames_per_second(), "frame_samples": frame_msec.size()}
	frame_msec.sort()
	if not frame_msec.is_empty(): report["frame_p95_ms"] = frame_msec[int(frame_msec.size() * .95)]
	gallery.show(); vignette.hide(); distance = 47.0; yaw = 0.0; _update_camera()
	await get_tree().create_timer(.5).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(folder + "godot_catalogue.png")
	gallery.hide(); vignette.show(); distance = 16.0; yaw = -1.05; _update_camera()
	await get_tree().create_timer(.5).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(folder + "godot_close.png")
	distance = 44.0; yaw = 1.5; _update_camera()
	await get_tree().create_timer(.5).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(folder + "godot_far.png")
	var file := FileAccess.open(folder + "godot_performance.json", FileAccess.WRITE)
	file.store_string(JSON.stringify(report, "\t") + "\n")
	# Review every action at a meaningful mid-pose, with imported GLB skins.
	vignette.hide()
	var poses := Node3D.new()
	add_child(poses)
	var index := 0
	for id in ["commander", "resident_worker", "resident_technician", "resident_medic", "enemy_melee"]:
		for spec: Dictionary in Art.manifest().assets[id].animations:
			var actor := Art.actor(id, poses, Vector3(float(index % 7) * 3.5 - 10.5, 0, float(index / 7) * 3.4 - 6.8))
			actor.rotation.y = PI
			actor.play_pose(spec.name, true)
			actor.player.advance(float(spec.duration) * .4)
			actor.player.pause()
			_caption(poses, id.trim_prefix("resident_") + " / " + spec.name, actor.position + Vector3(0, .05, 1.0), 22)
			index += 1
	distance = 37; yaw = 0; _update_camera()
	await get_tree().create_timer(.4).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(folder + "godot_poses.png")
	poses.queue_free()
	# Bounded resident stress sample, measured independently from the art vignette.
	var stress := Node3D.new()
	add_child(stress)
	for i in range(64):
		var actor := Art.actor(Art.resident_id(str(i)), stress, Vector3(float(i % 8) * 1.5 - 5.25, 0, float(i / 8) * 1.5 - 5.25))
		actor.play_pose("walk")
	distance = 22; yaw = .45; _update_camera()
	frame_msec.clear()
	await get_tree().create_timer(2.0).timeout
	await RenderingServer.frame_post_draw
	frame_msec.sort()
	var stress_report := {"count": 64, "renderer": RenderingServer.get_current_rendering_method(),
		"fps": Engine.get_frames_per_second(), "frame_p95_ms": frame_msec[int(frame_msec.size() * .95)],
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"rendered_primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)}
	var stress_file := FileAccess.open(folder + "godot_stress.json", FileAccess.WRITE)
	stress_file.store_string(JSON.stringify(stress_report, "\t") + "\n")
	get_viewport().get_texture().get_image().save_png(folder + "godot_stress.png")
	print("BSC_ART_CAPTURE ", JSON.stringify(report), " STRESS ", JSON.stringify(stress_report))
	get_tree().quit()
