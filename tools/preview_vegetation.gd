extends SceneTree
## Offline catalogue + 25-tile real-renderer stress check. No server or save access.
const Art = preload("res://scripts/art/vegetation_art.gd")
const Plants = preload("res://scripts/world/land_cover_vegetation.gd")
const OUT := "res://art/previews/vegetation/"

class FlatSamples extends WorldSamples:
	var crops_only := false
	func _init() -> void:
		block_id = "vegetation-preview"
		extent_m = Vector2(512, 512)
	func class_at(x: float, _z: float) -> int: return 40 if crops_only or x > 65 else 10
	func ground_at(_x: float, _z: float) -> float: return 0.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100, 0, 0)

func _initialize() -> void: call_deferred("run")

func ground(parent: Node3D, size: Vector2, at: Vector3) -> void:
	var node := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = size
	node.mesh = plane
	node.position = at
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color("686a52")
	mat.roughness = 1.0
	node.material_override = mat
	parent.add_child(node)

func asset(parent: Node3D, id: String, at: Vector3) -> void:
	for part in Art.parts(id).values():
		var instance := MeshInstance3D.new()
		instance.mesh = part
		instance.position = at
		parent.add_child(instance)

func label(parent: Node3D, text: String, at: Vector3) -> void:
	var node := Label3D.new()
	node.text = text
	node.position = at
	node.font_size = 40
	node.pixel_size = .008
	node.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	parent.add_child(node)

func capture(name: String) -> void:
	await create_timer(.6).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(OUT + name + ".png")

func run() -> void:
	DirAccess.make_dir_recursive_absolute(OUT)
	root.size = Vector2i(1440, 960)
	var scene := Node3D.new()
	root.add_child(scene)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("25353e")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_color = Color("b9ceda")
	environment.environment.ambient_light_energy = .65
	scene.add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, -30, 0)
	sun.light_energy = 1.3
	sun.shadow_enabled = true
	scene.add_child(sun)
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 22
	scene.add_child(camera)
	camera.position = Vector3(17, 16, 24)
	camera.look_at(Vector3(6, 2, 2))
	camera.current = true
	var gallery := Node3D.new()
	scene.add_child(gallery)
	ground(gallery, Vector2(23, 17), Vector3(6, -.03, 2))
	for i in 3:
		var id: String = ["oak", "pine", "dead_tree"][i]
		asset(gallery, id, Vector3(i*6,0,0))
		label(gallery, id.to_upper(), Vector3(i*6, 8.3, 0))
	for x in 5:
		for z in 3:
			asset(gallery, "wheat", Vector3(x*.5-1, 0, 5+z*.55))
	for x in 3:
		for z in 2: asset(gallery, "maize", Vector3(5+x*.75,0,5+z*.8))
	asset(gallery, "stump", Vector3(12,0,5.5))
	label(gallery, "WHEAT / 1.05m", Vector3(0,.4,7.6))
	label(gallery, "MAIZE / 1.9m", Vector3(6,.4,7.6))
	label(gallery, "FELLED STUMP", Vector3(12,.4,7.6))
	await capture("godot_catalogue")
	gallery.queue_free()
	await process_frame
	ground(scene, Vector2(180,180), Vector3(65,-.03,65))
	camera.size = 86
	camera.position = Vector3(72,70,125)
	camera.look_at(Vector3(65,0,66))
	var samples := FlatSamples.new()
	var plants := Plants.new()
	plants.samples = samples
	plants.center = Vector3(65,0,65)
	scene.add_child(plants)
	plants.set_process(false)
	for z in range(0,5):
		for x in range(0,5):
			var key := Vector2i(x,z)
			plants.tiles[key] = plants._tile(key)
	await capture("godot_world")
	camera.size = 28
	camera.position = Vector3(77,23,80)
	camera.look_at(Vector3(65,1,62))
	await capture("godot_close")
	# Worst-case farmland, all 25 tiles resident. Keep existing resource density.
	plants.free()
	plants = Plants.new()
	samples.crops_only = true
	plants.samples = samples
	plants.center = Vector3(60,0,60)
	scene.add_child(plants)
	plants.set_process(false)
	for z in 5:
		for x in 5:
			var key := Vector2i(x,z)
			plants.tiles[key] = plants._tile(key)
	camera.size = 120
	camera.position = Vector3(60,100,125)
	camera.look_at(Vector3(60,0,60))
	await create_timer(2).timeout
	var timings: Array[float] = []
	var last := Time.get_ticks_usec()
	for i in 180:
		await process_frame
		var now := Time.get_ticks_usec()
		timings.append((now-last)/1000.0)
		last = now
	timings.sort()
	var crops := 0
	var low_tiles := 0
	for tile: Node3D in plants.tiles.values():
		crops += tile.get_node("crop").multimesh.instance_count
		if tile.get_meta("crop_low", false): low_tiles += 1
	var report := {"renderer": RenderingServer.get_current_rendering_method(),
		"resolution": [root.size.x, root.size.y], "tiles": plants.tiles.size(), "crop_instances": crops,
		"crop_low_tiles": low_tiles, "frame_ms_median": timings[90], "frame_ms_p95": timings[171],
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
		"note": "Local GPU, 25 farmland tiles, shadows and existing SimpleGrassTextured enabled; vsync may cap FPS."}
	FileAccess.open(OUT + "godot_performance.json", FileAccess.WRITE).store_string(JSON.stringify(report,"\t") + "\n")
	await capture("godot_stress")
	print("VEGETATION_PREVIEW_OK ", JSON.stringify(report))
	scene.queue_free()
	await process_frame
	quit()
