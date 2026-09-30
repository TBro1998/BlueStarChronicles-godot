extends Node3D
## Isolated graphics/input fixture. No identity, backend, production or saved state.
const Controller = preload("res://scripts/player/top_down_controller.gd")
var rig: Node3D
var player: ArenaActor
var tick := 0
var checks: Array[String] = []
var failures: Array[String] = []
var capture_directory := ""

func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("This is a graphics fixture; use test_top_down_modes.gd for headless tests")
		get_tree().quit(2)
		return
	DisplayServer.window_set_size(Vector2i(1152, 768))
	DisplayServer.window_set_title("M1 | isolated camera and input fixture")
	_box("Slope", Vector3(0, -0.6, 0), Vector3(80, 1, 80), Color("657a6c"), true).rotation.z = deg_to_rad(4)
	_box("Warehouse", Vector3(-7, 2, 0), Vector3(6, 4, 5), Color("bf9971"))
	_box("Mothership mass", Vector3(0, 5, 5), Vector3(7, 10, 4), Color("829cab"))
	_box("Raised target", Vector3(8, 2.5, -3), Vector3(3, 5, 3), Color("d2ac65"))
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -30, 0)
	sun.shadow_enabled = true
	add_child(sun)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("a3bdcb")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_color = Color.WHITE
	environment.environment.ambient_light_energy = 0.6
	add_child(environment)
	player = ArenaActor.new()
	player.setup(1, 0, false)
	player.position = Vector3(0, 1, 0)
	player.hide_local_visual = false
	add_child(player)
	player._create_visual()
	var camera := Camera3D.new()
	camera.fov = 50
	camera.far = preload("res://scripts/player/equipment.gd").CAMERA_FAR
	add_child(camera)
	camera.current = true
	rig = Controller.new()
	rig.camera = camera
	add_child(rig)
	rig.bind_player(player, true)
	var layer := CanvasLayer.new()
	add_child(layer)
	var label := Label.new()
	label.position = Vector2(20, 20)
	label.text = "M1 / ISOLATED FIXTURE — NOT NORMAL ENTRY\nWASD move · Q/E orbit · wheel zoom · F1/F2/F3 modes\nNo backend / no resource settlement / no saved state"
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", 18)
	layer.add_child(label)
	var residents = load("res://scripts/network/online_residents.gd").new()
	add_child(residents)
	rig.attach_management(residents)
	residents.update_view({"inventory": {"scrap": 12}, "delivered": 12, "checkpoint": 1, "source": Vector3(-4, 0, -6), "depot": Vector3(5, 0, 0), "can_assign": false,
		"resources": {"scrap": 88}, "batch_stock": 6,
		"units": {"fixture-resident": {"position": Vector3(4, 0, -4), "cargo": 1, "activity": "carrying", "work": "gather_scrap"}}})
	# Static fixture projection, not a simulated stream or a production clock.
	residents.set_process(false)
	residents.feedback.text = "隔离夹具只读投影，不是在线生产结果。"
	if "--capture" in OS.get_cmdline_user_args(): _capture_sequence()

func _box(title: String, at: Vector3, size: Vector3, color: Color, ground: bool = false) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = at
	var shape := CollisionShape3D.new()
	var collision := BoxShape3D.new()
	collision.size = size
	shape.shape = collision
	body.add_child(shape)
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mesh.mesh = box
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	mesh.material_override = material
	body.add_child(mesh)
	body.add_to_group("planning_ground" if ground else "camera_occluder")
	add_child(body)
	if not ground:
		var caption := Label3D.new()
		caption.text = title
		caption.position.y = size.y * 0.5 + 0.5
		caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		caption.font_size = 36
		body.add_child(caption)
	return body

func _physics_process(delta: float) -> void:
	if player == null: return
	tick += 1
	player.controls._gather(delta, tick)
	player.controls.command_tick = tick
	player._rollback_tick(delta, tick, true)
	player._publish_visual()

func _key(code: int, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.keycode = code
	event.pressed = pressed
	Input.parse_input_event(event)

func _check(value: bool, description: String) -> void:
	if not value:
		push_error("M1_FIXTURE_FAILED " + description)
		failures.append(description)
	checks.append(description)
	print("M1_FIXTURE_CHECK ", description, " ", value)

func _shot(name: String) -> void:
	await get_tree().create_timer(0.2).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(capture_directory + "/" + name + ".png")

func _capture_sequence() -> void:
	capture_directory = "res://.cache/m1/fixture-%d" % int(Time.get_unix_time_from_system() * 1000)
	DirAccess.make_dir_recursive_absolute(capture_directory)
	print("M1_FIXTURE_OUTPUT ", capture_directory)
	await get_tree().create_timer(1.0).timeout
	Input.warp_mouse(Vector2(750, 620))
	await _shot("fixture-action-occlusion")
	_check(not rig.faded.is_empty(), "mothership occluder fades without moving actor")
	var before := player.position
	_key(KEY_W, true)
	await get_tree().create_timer(0.35).timeout
	_key(KEY_W, false)
	_check(player.position.distance_to(before) > 0.5, "action input moves fixture player")
	_key(KEY_F2, true)
	_key(KEY_F2, false)
	await get_tree().create_timer(0.2).timeout
	_check(rig.state.mode == rig.ModeState.Mode.BUILD, "unhandled key selects build")
	before = player.position
	_key(KEY_W, true)
	await get_tree().create_timer(0.2).timeout
	_key(KEY_W, false)
	_check(Vector2(player.position.x, player.position.z).distance_to(Vector2(before.x, before.z)) < 0.01, "build does not move actor")
	await _shot("fixture-build-preview")
	_key(KEY_F3, true)
	_key(KEY_F3, false)
	await get_tree().create_timer(0.2).timeout
	_check(rig.management.panel.visible, "management reveals existing read-only projection")
	await _shot("fixture-management")
	_key(KEY_F1, true)
	_key(KEY_F1, false)
	_key(KEY_W, true)
	await get_tree().process_frame
	rig._notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	_check(rig.sample_input().direction == Vector2.ZERO, "focus loss clears intent")
	_key(KEY_W, false)
	rig._notification(NOTIFICATION_APPLICATION_FOCUS_IN)
	# Deliver a real GUI click through the viewport, not a direct mode method call.
	var button: Button = rig.mode_buttons[1]
	var point := button.get_global_rect().get_center()
	Input.warp_mouse(point)
	await get_tree().process_frame
	for pressed in [true, false]:
		var click := InputEventMouseButton.new()
		click.position = point
		click.global_position = point
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = pressed
		Input.parse_input_event(click)
		await get_tree().process_frame
	_check(rig.state.mode == rig.ModeState.Mode.BUILD, "GUI click selects mode without world action")
	_check(rig.sample_input().direction == Vector2.ZERO, "intentional build mode disables player movement")
	# A roof taller than the old +128m ray origin; camera centre misses its lip.
	rig.state.set_mode(rig.ModeState.Mode.ACTION)
	rig.yaw = PI
	await get_tree().create_timer(0.3).timeout
	var before_cliff := player.position
	var orbit_position: Vector3 = rig.camera.global_position
	var cliff := _box("Extreme 300m cliff lip", Vector3(orbit_position.x + 0.9, 150, orbit_position.z), Vector3(0.4, 300, 4), Color("637789"), true)
	await get_tree().create_timer(0.3).timeout
	print("M1_EXTREME_CAMERA ", JSON.stringify({"camera_y": rig.camera.global_position.y, "roof_y": 300.0, "tolerance": 0.01}))
	_check(rig.camera.global_position.y >= 301.99, "300m cliff edge preserves 2m camera footprint clearance")
	_check(rig.silhouette.scale.x >= 10.0, "extreme camera height retains readable local marker")
	_check(Vector2(player.position.x, player.position.z).distance_to(Vector2(before_cliff.x, before_cliff.z)) < 0.01, "extreme clearance never teleports player")
	await _shot("fixture-extreme-cliff")
	cliff.queue_free()
	await get_tree().create_timer(0.3).timeout
	_check(rig.camera.global_position.y < 100.0, "leaving cliff restores bounded orbit")
	var report := FileAccess.open(capture_directory + "/fixture-report.json", FileAccess.WRITE)
	report.store_string(JSON.stringify({"renderer": RenderingServer.get_current_rendering_method(), "scope": "isolated graphics fixture only; screenshots require review", "passed": failures.is_empty(), "checks": checks, "failures": failures}, "  "))
	report.close()
	get_tree().quit(0 if failures.is_empty() else 1)
