extends SceneTree

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var samples := WorldSamples.new()
	var envelope := {"revision": "a".repeat(64), "snapshot": {"schema_version": 1, "block_id": "vegetation-preview", "bbox": [0,0,0.001,0.001], "terrain": {"layout": "north_to_south_row_major_nodes", "width": 2,"height": 2,"values_m": [0,0,0,0]}, "landcover": {"layout": "north_to_south_row_major_cells", "width": 3,"height": 1,"classes": [10,30,40]}}}
	assert(samples.configure(envelope) == OK)
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(120,120)
	ground.mesh = plane
	ground.position = Vector3(55, -0.02,55)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("777c61")
	ground.material_override = material
	scene.add_child(ground)
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = Vector3(56,70,112)
	camera.look_at(Vector3(56,0,52))
	camera.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50,-35,0)
	sun.shadow_enabled = true
	scene.add_child(sun)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("b9d2dd")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_energy = 0.6
	scene.add_child(environment)
	var plants = load("res://scripts/world/land_cover_vegetation.gd").new()
	plants.samples = samples
	scene.add_child(plants)
	plants.set_process(false)
	for z in range(1,4):
		for x in range(0,5): plants._tile(Vector2i(x,z))
	for entry in [["FOREST", 18], ["MEADOW", 55], ["CROPS", 92]]:
		var label := Label3D.new()
		label.text = entry[0]
		label.position = Vector3(entry[1],4,30)
		label.font_size = 64
		label.pixel_size = 0.035
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		scene.add_child(label)
	await create_timer(2).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://world-generation-preview.png")
	quit()
