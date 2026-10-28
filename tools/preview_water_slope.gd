extends SceneTree
## Visual check of water that follows a sloping terrain: a 20 m river running down a 6 % grade,
## close up, so every metre the surface crosses is in frame. What to look for: the surface is one
## continuous slope, with no one-metre steps and no light slivers where a level crosses a metre.
##
## Run with a renderer, not `--headless`:
##   godot --path . --script tools/preview_water_slope.gd --resolution 1152x648

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

const OUT := "res://.cache/previews/water-slope-preview.png"
const GRADE := 0.06
const HALF_WIDTH := 10.0

class SlopeSamples extends WorldSamples:
	func _init() -> void:
		block_id = "water-slope-preview"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return 30
	func height_at(x: float, _z: float) -> float: return 20.0 - x * GRADE
	func ground_at(x: float, z: float) -> float: return height_at(x, z)
	func water_column_at(x: float, z: float) -> Vector3:
		return Vector3(absf(z - 128.0) - HALF_WIDTH, height_at(x, z), height_at(x, z))

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var samples := SlopeSamples.new()
	var generator: VoxelGeneratorScript = Generator.new()
	assert(generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	assert(stream.configure(Stream.directory_for("water-slope-preview"), "water-slope-preview", generator) == OK)
	var terrain: VoxelWorldNode = WorldNode.new()
	assert(terrain.configure(stream, WorldNode.bounds_for(samples), generator) == OK)
	scene.add_child(terrain)
	var focus := Vector3(128, 20.0 - 128.0 * GRADE, 128)
	terrain.follow(focus)
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = focus + Vector3(-14, 7, 16)
	camera.look_at(focus + Vector3(6, -1, 0))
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
	for _attempt in 240:
		await process_frame
		if terrain.covers(focus):
			break
	# Meshes build on worker threads after the data arrives.
	await create_timer(8.0).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(OUT)
	print("PREVIEW_WRITTEN ", OUT)
	quit()
