extends SceneTree
## Isolated visual fixture only. No identity, network, economic writes or main-scene change.
func _initialize() -> void:
	_run.call_deferred()

func _capture(path: String) -> void:
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(path)

func _run() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("Requires a real renderer")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("res://.cache/outpost-presentation")
	root.size = Vector2i(1152, 768)
	# Compile after autoload initialization (the lobby depends on Nakama).
	var fixture := GDScript.new()
	fixture.source_code = 'extends "res://scripts/world/colony_lobby.gd"\nfunc _ready() -> void:\n\t_build_ui()\n'
	if fixture.reload() != OK:
		quit(1)
		return
	var lobby = fixture.new()
	lobby.selection = {"block_id": "grid-v1/3009/1214"}
	root.add_child(lobby)
	lobby.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	lobby.summary.text = "视觉检查夹具（非联网验收）\n在现场放置据点核心，消耗人物背包 4 废料；施工完成后建立据点。\n物资随人物跨区携带，菜单不提供装卸。"
	lobby.message.text = "正式界面仅保留部署主星舰、返回主星舰、登记居民、入场和刷新。"
	await _capture("res://.cache/outpost-presentation/lobby.png")
	lobby.free()
	var stage := Node3D.new()
	root.add_child(stage)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	world.environment.background_mode = Environment.BG_COLOR
	world.environment.background_color = Color("17211e")
	world.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	world.environment.ambient_light_color = Color.WHITE
	world.environment.ambient_light_energy = 0.6
	stage.add_child(world)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45, -30, 0)
	sun.light_energy = 1.5
	stage.add_child(sun)
	var camera := Camera3D.new()
	stage.add_child(camera)
	camera.position = Vector3(16, 13, 24)
	camera.look_at(Vector3(12, 1, 12))
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 19
	camera.current = true
	var floor_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(80, 80)
	floor_mesh.mesh = plane
	var floor_material := StandardMaterial3D.new()
	floor_material.albedo_color = Color("59665e")
	floor_mesh.material_override = floor_material
	stage.add_child(floor_mesh)
	var site := ConstructionSite.new()
	stage.add_child(site)
	site.install({"schema": 1, "revision": 6, "collision_revision": 2, "buildings": {
		"building": {"type": "outpost_core", "cell": [4, 6], "rotation": 0, "height": 0, "status": "constructing", "progress": 2},
		"complete": {"type": "outpost_core", "cell": [8, 6], "rotation": 0, "height": 0, "status": "completed", "progress": 5}}}, Vector2.ZERO)
	await _capture("res://.cache/outpost-presentation/core.png")
	print("OUTPOST_PRESENTATION captured lobby and construction/completed core; fixture only")
	stage.free()
	quit(0)
