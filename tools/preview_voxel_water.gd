extends SceneTree
## Graphic check for flowing water: a pool on a ledge breached on one side, settled by the real
## `VoxelWater` rule, meshed by the real block library and photographed.
##
## What to look for: the pool is flat and just short of its rim; the stream leaving the breach
## slopes down one level per metre; the fall is a full column; the water spreads out where it
## lands and thins to nothing seven metres on.
##
## Run: godot --path . --script res://tools/preview_voxel_water.gd [-- --out=user://voxel_water.png]

const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")
const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")
const Water = preload("res://scripts/world/voxel/voxel_water.gd")
const C = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

## Buffer edge in voxels. The mesher treats the outer metre as padding, so the scene lives inside.
const SIZE := Vector3i(36, 16, 36)
const FLOOR := 3
const LEDGE := 8

var buffer: VoxelBuffer
var out_path := "user://voxel_water.png"

func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="): out_path = arg.get_slice("=", 1)
	_run.call_deferred()

func _read(at: Vector3i) -> int:
	if at.x < 0 or at.y < 0 or at.z < 0 or at.x >= SIZE.x or at.y >= SIZE.y or at.z >= SIZE.z:
		return C.BEDROCK
	return buffer.get_voxel(at.x, at.y, at.z, 0)

## Inside the padding only, so nothing is written where the mesher would not draw it.
func _editable(at: Vector3i) -> bool:
	return at.x >= 1 and at.z >= 1 and at.y >= 1 and at.x < SIZE.x - 1 and at.z < SIZE.z - 1 and at.y < SIZE.y - 1

func _run() -> void:
	buffer = VoxelBuffer.new()
	buffer.create(SIZE.x, SIZE.y, SIZE.z)
	buffer.fill(C.AIR, 0)
	for z in SIZE.z:
		for x in SIZE.x:
			# Low ground everywhere, a ledge in the back third.
			var top := LEDGE if z < 13 else FLOOR
			for y in top + 1:
				buffer.set_voxel(C.STONE if y < top else C.DIRT, x, y, z, 0)
	# A pool on the ledge: a 7 x 5 basin one metre deep, filled with sources.
	for z in range(4, 9):
		for x in range(14, 21):
			buffer.set_voxel(C.WATER, x, LEDGE, z, 0)
	# The breach: a channel cut from the pool's front edge to the ledge's lip.
	for z in range(9, 13):
		buffer.set_voxel(C.AIR, 17, LEDGE, z, 0)
	var water := Water.new(_read, _editable)
	water.disturb(Vector3i(17, LEDGE, 9))
	var steps := 0
	while water.pending() > 0 and steps < 400:
		for edit: Dictionary in water.step():
			var at: Vector3i = edit.position
			buffer.set_voxel(int(edit.block), at.x, at.y, at.z, 0)
		steps += 1
	print("WATER_PREVIEW settled steps=", steps, " moved=", water.moved)
	var library := Library.new().build(true, load(Tiles.TEXTURE_PATH) as Texture2D)
	var mesher := VoxelMesherBlocky.new()
	mesher.library = library
	mesher.occlusion_enabled = true
	var mesh: Mesh = mesher.build_mesh(buffer, library.get_materials(), {})
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	root.add_child(instance)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.shadow_enabled = true
	root.add_child(sun)
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("aac9db")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color.WHITE
	settings.ambient_light_energy = 0.6
	environment.environment = settings
	root.add_child(environment)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.position = Vector3(31, 17, 33)
	camera.look_at(Vector3(17, 5, 13))
	camera.current = true
	for _frame in 30:
		await process_frame
	var image := root.get_viewport().get_texture().get_image()
	image.save_png(out_path)
	print("WATER_PREVIEW saved ", ProjectSettings.globalize_path(out_path))
	quit(0)
