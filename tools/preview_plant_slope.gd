extends SceneTree
## Visual check that plants stand on smooth ground: a 40 % hillside (about 22 degrees, under the
## generator's plant slope limit), forest on one half and cropland on the other, seen side-on and
## close. What to look for: every trunk, crop, tuft and bush meets the slope; none hangs over its
## downhill side.
##
## Run with a renderer, not `--headless`:
##   godot --path . --script tools/preview_plant_slope.gd --resolution 1152x648

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

const OUT := "res://.cache/previews/plant-slope-preview.png"
const GRADE := 0.4

class SlopeSamples extends WorldSamples:
	func _init() -> void:
		block_id = "plant-slope-preview"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, z: float) -> int: return 10 if z < 128.0 else 40
	func height_at(x: float, _z: float) -> float: return 60.0 - x * GRADE
	func ground_at(x: float, z: float) -> float: return height_at(x, z)
	func water_column_at(x: float, z: float) -> Vector3:
		return Vector3(100.0, height_at(x, z), height_at(x, z))

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var samples := SlopeSamples.new()
	var generator: VoxelGeneratorScript = Generator.new()
	assert(generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	assert(stream.configure(Stream.directory_for("plant-slope-preview"), "plant-slope-preview", generator) == OK)
	var terrain: VoxelWorldNode = WorldNode.new()
	assert(terrain.configure(stream, WorldNode.bounds_for(samples), generator) == OK)
	scene.add_child(terrain)
	var focus := Vector3(128, 60.0 - 128.0 * GRADE, 128)
	terrain.follow(focus)
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = focus + Vector3(0, 3, 14)
	camera.look_at(focus + Vector3(0, 0, 0))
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
