extends SceneTree
## Visual check of the modelled vegetation blocks next to their cube neighbours: one strip per
## plant, read from the same generator the world uses, so what is rendered is the world's own
## output rather than a restaging of it.
##
## Run with a renderer, not --headless:
##   godot --path . --script tools/preview_vegetation_models.gd
##
## Writes res://.cache/vegetation-models/preview.png

const WorldSamples = preload("res://scripts/world/world_samples.gd")
const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")
const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")

const OUT := "res://.cache/vegetation-models/preview.png"
const GROUND := 8

## A flat block of one land-cover class per strip, so each plant stands on the soil it actually
## grows on: forest for trees, cropland for wheat and rice, grassland for tufts and bushes.
class StripSamples extends WorldSamples:
	func _init() -> void:
		block_id = "vegetation-preview"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, z: float) -> int:
		if z < 64.0: return 10
		if z < 128.0: return 30
		if z < 192.0: return 40
		return 90
	func ground_at(_x: float, _z: float) -> float: return float(GROUND)
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100.0, 0.0, float(GROUND))

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var samples := StripSamples.new()
	var generator: VoxelGeneratorScript = Generator.new()
	assert(generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	assert(stream.configure(Stream.directory_for("vegetation-preview"), "vegetation-preview", generator) == OK)
	var terrain: VoxelWorldNode = WorldNode.new()
	assert(terrain.configure(stream, WorldNode.bounds_for(samples), generator) == OK)
	scene.add_child(terrain)
	terrain.follow(Vector3(128, GROUND, 128))
	# Blocks have to exist before they can be edited: `write()` refuses a metre whose data block
	# has not streamed yet ("Area not editable"), which a fixed wait does not reliably avoid
	# because meshing runs on worker threads.
	for _attempt in 240:
		await process_frame
		var ready := true
		for z in range(146, 156):
			for x in range(118, 132):
				if not terrain.covers(Vector3(x, GROUND, z)) or terrain.column_top(x, z) < float(GROUND) - 0.5:
					ready = false
		if ready:
			break
	# A short trunk of stacked segments with a leaf crown, which is what a tree looks like in
	# this world: six TRUNK metres and a clump of LEAVES above them.
	for dy in 5:
		terrain.write(Vector3i(128, GROUND + dy, 152), Catalog.TRUNK)
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			terrain.write(Vector3i(128 + dx, GROUND + 5, 152 + dz), Catalog.LEAVES)
			terrain.write(Vector3i(128 + dx, GROUND + 6, 152 + dz), Catalog.LEAVES)
	# One of every other modelled plant, one metre apart, so the models can be compared against
	# each other and against the cube ground they stand on.
	var row := [Catalog.CROP_WHEAT, Catalog.CROP_RICE, Catalog.BUSH, Catalog.STUMP,
		Catalog.GRASS_TUFT]
	for i in row.size():
		terrain.write(Vector3i(124 + i * 2, GROUND, 150), row[i])
		terrain.write(Vector3i(124 + i * 2, GROUND, 149), row[i])
		terrain.write(Vector3i(124 + i * 2, GROUND, 151), row[i])
	# The same plants standing in a real field, as the generator plants them.
	for z in range(140, 148):
		for x in range(112, 126):
			var block := Catalog.CROP_WHEAT if (x / 2 + z) % 3 != 0 else Catalog.CROP_RICE
			terrain.write(Vector3i(x, GROUND, z), block)
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = Vector3(124, GROUND + 1.0, 153)
	camera.look_at(Vector3(124, GROUND + 0.3, 150))
	camera.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.2
	scene.add_child(sun)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("b9d2dd")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	# White, like `block_session._build_view()`: the default ambient colour is nearly black,
	# and a single-sided leaf face turned away from the sun then renders as a black patch.
	environment.environment.ambient_light_color = Color.WHITE
	environment.environment.ambient_light_energy = 0.7
	scene.add_child(environment)
	for _attempt in 240:
		await process_frame
		if terrain.covers(Vector3(128, GROUND, 150)) and terrain.column_top(128, 150) > float(GROUND) - 0.5:
			break
	await create_timer(1.6).timeout
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT.get_base_dir()))
	await RenderingServer.frame_post_draw
	var error := root.get_texture().get_image().save_png(OUT)
	print("PREVIEW_WRITTEN ", OUT, " error=", error)
	quit()
