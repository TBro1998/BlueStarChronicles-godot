class_name VoxelObjectLayer
extends VoxelLodTerrain
## The blocky half of the voxel world: plants, water and everything a player places, drawn by
## `VoxelMesherBlocky` from the block catalog, over the smooth ground `VoxelWorldNode` draws.
##
## It is a child of the ground node and cancels the ground's half-metre offset, so its voxel
## (x, y, z) is the metre cube [x, x + 1) — the same metre the ground's voxel (x, y, z) is the
## centre of. Every per-metre question is therefore answered at the same integer coordinate in
## both layers, and `VoxelWorldNode.block_at()` can combine them without converting anything.
##
## Viewers are global to the voxel engine, so the ground's viewers stream this layer too; it owns
## no viewer of its own.

const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")

var library: VoxelBlockyLibrary
var blocky_mesher: VoxelMesherBlocky
## The block library's own report (unreadable atlas, missing material).
var library_issues: Array[String] = []
## The drawn model of every plant id, from the library builder. See `PlantField`.
var plant_meshes: Dictionary = {}

## Build the blocky library and mesher. Separate from `setup()` because `VoxelWorldNode` checks
## the library before it touches either terrain.
func build_library(atlas: Texture2D) -> String:
	var builder := Library.new()
	library = builder.build(true, atlas)
	library_issues = builder.issues.duplicate()
	plant_meshes = builder.plant_meshes
	blocky_mesher = VoxelMesherBlocky.new()
	blocky_mesher.library = library
	# Ambient occlusion is what makes a blocky surface readable without textures. It stays
	# on: the alternative, flat per-face colour, reads as a grey mass at 1 m scale.
	blocky_mesher.occlusion_enabled = true
	blocky_mesher.occlusion_darkness = 0.7
	return Library.validate(library)

func setup(stream: VoxelStream, world_bounds: AABB, generator: VoxelGeneratorScript,
		view_blocks: int) -> void:
	name = "Objects"
	# The parent stands half a metre off the grid; this layer stands on it.
	position = -Vector3.ONE * 0.5
	# Every model carries its own material; see `VoxelWorldNode.configure()` for why a
	# terrain-wide material would repaint water and plants.
	set_material(null)
	# A blocky layer cannot change resolution with distance without visibly breaking its block
	# seams, and it only holds things a player works on up close.
	set_lod_count(1)
	set_mesh_block_size(32)
	set_view_distance(view_blocks)
	set_streaming_system(1)
	set_generate_collisions(true)
	set_collision_layer(1)
	set_collision_mask(2)
	set_lod_distance(512.0)
	set_voxel_bounds(world_bounds)
	set_mesher(blocky_mesher)
	if generator != null:
		set_generator(generator)
	if stream != null:
		set_stream(stream)

## Tool for block ids at LOD 0, channel 0, `MODE_SET`. The defaults (channel 1, `MODE_ADD`)
## would add to a numeric id instead of replacing it.
func tool() -> VoxelTool:
	var editor := get_voxel_tool()
	if editor == null:
		return null
	editor.set_channel(VoxelWorldGenerator.CHANNEL)
	editor.set_mode(VoxelTool.MODE_SET)
	return editor
