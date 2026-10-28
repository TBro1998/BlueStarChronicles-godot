extends SceneTree
## Visual check of what the voxel generator puts on the ground: the same three land-cover
## bands (forest / meadow / cropland) that the old MultiMesh vegetation preview drew, now
## rendered as the blocks the world actually has. Forest and meadow must show trunks, crowns
## and bushes; cropland must show wheat and rice; a bare strip must show none of them.
##
## Run with a renderer, not `--headless`:
##   godot --path . --script tools/preview_world_generation.gd --resolution 1280x800
##
## The block archive is a throwaway directory, so a preview never touches the world a played
## session uses.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

const OUT := "res://world-generation-preview.png"
## One 8 m cell per band, so the trees have room for their canopy and the bands stay legible.
const BANDS := [10, 30, 40, 60]

class BandedSamples extends WorldSamples:
	func _init() -> void:
		block_id = "voxel-preview"
		extent_m = Vector2(256, 256)
	## Four 16 m wide strips, north to south: forest, shrubland, cropland, bare.
	func class_at(_x: float, z: float) -> int:
		return BANDS[clampi(int(z / 64.0), 0, BANDS.size() - 1)]
	func ground_at(x: float, z: float) -> float:
		# A steep mound in the meadow strip: its flanks are well past the grass threshold, so they
		# must read as bare rock while the flat top and the plain around it stay meadow.
		var d2 := (x - 128.0) * (x - 128.0) + (z - 100.0) * (z - 100.0)
		return 4.0 + 12.0 * exp(-d2 / 72.0)
	func water_column_at(x: float, z: float) -> Vector3: return Vector3(100.0, 0.0, ground_at(x, z))

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var samples := BandedSamples.new()
	var generator: VoxelGeneratorScript = Generator.new()
	assert(generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	assert(stream.configure(Stream.directory_for("preview"), "preview", generator) == OK)
	var terrain: VoxelWorldNode = WorldNode.new()
	assert(terrain.configure(stream, WorldNode.bounds_for(samples), generator) == OK)
	scene.add_child(terrain)
	# The viewer is what makes blocks exist: without it the terrain generates nothing at all.
	terrain.follow(Vector3(128, 4, 128))
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = Vector3(128, 22, 160)
	camera.look_at(Vector3(128, 8, 100))
	camera.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.shadow_enabled = true
	scene.add_child(sun)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("b9d2dd")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_energy = 0.6
	scene.add_child(environment)
	for entry in [["FOREST", 0], ["MEADOW", 1], ["CROPS", 2], ["BARE", 3]]:
		var label := Label3D.new()
		label.text = entry[0]
		label.position = Vector3(40, 12, 32 + int(entry[1]) * 64)
		label.font_size = 64
		label.pixel_size = 0.05
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		scene.add_child(label)
	# Streaming, meshing and collision all run on worker threads; a fixed wait would either
	# screenshot an empty world or flake. Poll until the bands have blocks.
	for _attempt in 240:
		await process_frame
		if terrain.covers(Vector3(128, 4, 128)) and terrain.column_top(128, 128) > 3.5:
			break
	await create_timer(10.0).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(OUT)
	print("PREVIEW_WRITTEN ", OUT)
	quit()
