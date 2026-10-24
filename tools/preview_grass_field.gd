extends SceneTree
## Visual check of the drawn grass over a plain: blades on grass metres, none over a crop, a
## bare patch or a placed floor.
##
## Run with a renderer, not --headless:
##   godot --path . --script tools/preview_grass_field.gd
##
## Uses a stub surface rather than a streamed world on purpose. The field asks the world one
## question per metre, and a real voxel surface answers each of those with a raycast; a preview
## that streamed the world would spend longer generating terrain than drawing grass, and the
## shutter would catch a half-streamed plain.
##
## Writes res://.cache/grass-field/preview.png

const GrassFieldScript = preload("res://scripts/world/voxel/grass_field.gd")
const WorldSamples = preload("res://scripts/world/world_samples.gd")
const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

const OUT := "res://.cache/grass-field/preview.png"
const GROUND := 8

class PlainSamples extends WorldSamples:
	func _init() -> void:
		block_id = "grass-preview"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return 30
	func ground_at(_x: float, _z: float) -> float: return float(GROUND)
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100, 0, GROUND)

## Flat grassland dirt, except a wheat patch, a placed floor and a dug strip, so both rules are
## visible: blades stand on undug grassland dirt, and none of them stand on anything else.
class PlainSurface extends VoxelSurface:
	func _init() -> void:
		samples = PlainSamples.new()
	func covers(_x: float, _z: float) -> bool: return true
	func height_at(x: float, z: float) -> float:
		return float(GROUND if _dug(x, z) else GROUND + 1)
	func block_at(at: Vector3i) -> int:
		var x := float(at.x)
		var z := float(at.z)
		if z >= 8.0 and z < 12.0 and x >= 4.0 and x < 12.0 and at.y == GROUND + 1: return Catalog.CROP_WHEAT
		if z >= 8.0 and z < 12.0 and x >= 14.0 and x < 18.0 and at.y == GROUND: return Catalog.BLOCK_FLOOR
		var top := GROUND - 1 if _dug(x, z) else GROUND
		return Catalog.DIRT if at.y <= top else Catalog.AIR
	func _dug(x: float, z: float) -> bool:
		return z >= 8.0 and z < 12.0 and x >= 20.0 and x < 24.0

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var field = GrassFieldScript.new()
	field.surface = PlainSurface.new()
	field.focus = func() -> Vector3: return Vector3(14, GROUND, 10)
	scene.add_child(field)
	# A ground plane a shade under the blades: the field does not draw the terrain, only what
	# stands on it, so without this the blades float in the sky.
	var plane := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(64, 1, 64)
	plane.mesh = box
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.42, 0.52, 0.30)
	material.roughness = 0.95
	plane.material_override = material
	plane.position = Vector3(14, GROUND + 0.5, 10)
	scene.add_child(plane)
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = Vector3(14, GROUND + 3.2, 24)
	camera.look_at(Vector3(14, GROUND + 1.0, 10))
	camera.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -35, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.2
	scene.add_child(sun)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("b9d2dd")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_color = Color.WHITE
	environment.environment.ambient_light_energy = 0.75
	scene.add_child(environment)
	# The field builds two tiles per frame; wait until it has the whole window.
	for _attempt in 120:
		await process_frame
		if field.tiles.size() >= 25:
			break
	await create_timer(0.5).timeout
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT.get_base_dir()))
	await RenderingServer.frame_post_draw
	var error := root.get_texture().get_image().save_png(OUT)
	print("PREVIEW_WRITTEN ", OUT, " error=", error, " stats=", field.stats())
	quit()
