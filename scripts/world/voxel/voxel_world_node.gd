class_name VoxelWorldNode
extends VoxelLodTerrain
## The voxel world: one node that replaces the old Terrain3D surface and the surface rubble
## decal at once. Every block is 1 m, so `mesh_block_size` and `lod_distance` are in metres.
##
## LOD is pinned to a single level for now. GodotVoxel remeshes block seams when a viewer
## crosses an LOD boundary, which is the one place a blocky world visibly breaks, and the
## player digs in the near field where resolution must not change. Raising `lod_count` is a
## separate decision that needs a seam and distance-budget measurement first.
##
## The node owns no stream and no generator by itself: `configure()` wires in the
## blocky mesher for this project's block catalog and installs the caller's stream and
## generator, so the same node serves the live client and the dedicated server.

const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")

## Voxel count per side of one data block at LOD 0. VoxelLodTerrain fixes this at 16; only
## the *mesh* block size is configurable. The archive format records it so a buffer from a
## different LOD (8 at LOD 1) is rejected instead of silently mis-indexed.
const DATA_BLOCK_SIZE := 16

## Player reach for mining and placing, in metres. Voxel LOD 0 is 1 m, so this is also the
## maximum number of blocks a single dig can span.
const DIG_REACH := 5.0

## Vertical extent of the editable world relative to the block's own datum. The Shanghai
## block tops out near +40 m and the sea bed is slightly below zero, so this leaves room to
## dig down and build up without letting a player leave the world.
const FLOOR_MARGIN := -32.0
const CEILING_MARGIN := 96.0

var library: VoxelBlockyLibrary
var blocky_mesher: VoxelMesherBlocky
var configured := false

## Build the mesher and, when given, the streaming backend and generator. `world_bounds` must
## be the block extent in metres (0..extent.x, FLOOR..CEILING, 0..extent.y).
func configure(stream: VoxelStream, world_bounds: AABB,
		generator: VoxelGeneratorScript = null) -> Error:
	var issue := Library.validate(_ensure_library())
	if not issue.is_empty():
		return ERR_INVALID_DATA
	var source_material := Library.create_material()
	set_material(source_material)
	# One LOD level only keeps digging at full resolution and removes seam remeshing.
	set_lod_count(1)
	# 32 m mesh blocks built from 2x2x2 data blocks: fewer draw calls, same 1 m resolution.
	set_mesh_block_size(32)
	set_view_distance(2)
	set_streaming_system(1)
	set_generate_collisions(true)
	set_collision_layer(1)
	set_collision_mask(2)
	# Blocks are one metre, so the draw distance is a metre count, not a voxel count.
	set_lod_distance(512.0)
	set_voxel_bounds(world_bounds)
	set_mesher(blocky_mesher)
	if generator != null:
		set_generator(generator)
	if stream != null:
		set_stream(stream)
	configured = true
	return OK

func _ensure_library() -> VoxelBlockyLibrary:
	if library != null:
		return library
	library = Library.build()
	blocky_mesher = VoxelMesherBlocky.new()
	blocky_mesher.library = library
	# Ambient occlusion is what makes a blocky surface readable without textures. It stays
	# on: the alternative, flat per-face colour, reads as a grey mass at 1 m scale.
	blocky_mesher.occlusion_enabled = true
	blocky_mesher.occlusion_darkness = 0.7
	return library

## World-space AABB covering one OSM block plus the diggable depth and build headroom.
static func bounds_for(samples: WorldSamples) -> AABB:
	if samples == null:
		return AABB()
	return AABB(Vector3(0, FLOOR_MARGIN, 0),
		Vector3(samples.extent_m.x, CEILING_MARGIN - FLOOR_MARGIN, samples.extent_m.y))

## Voxel tool for raycasting and editing at LOD 0. Callers must not cache it across frames:
## the terrain may swap it when the streaming backend changes.
##
## The tool's defaults are wrong for a blocky world: channel 1 and MODE_ADD. Channel 0 is
## where the block id lives, and MODE_ADD would add to the numeric id instead of replacing
## it, so a dig would blend two block ids into a nonexistent one. Both are set here rather
## than at each call site so no path can edit the world with raw defaults.
func tool() -> VoxelTool:
	var editor := get_voxel_tool()
	if editor == null:
		return null
	editor.set_channel(VoxelWorldGenerator.CHANNEL)
	editor.set_mode(VoxelTool.MODE_SET)
	return editor

## First solid block hit by a view ray, plus the empty metre in front of it for placement.
## Returns {} when nothing is in range. The caller supplies the eye position and direction so
## this stays usable from the client, the server and headless tests alike.
func aim(eye: Vector3, direction: Vector3, reach := DIG_REACH) -> Dictionary:
	var editor := tool()
	if editor == null:
		return {}
	editor.set_raycast_normal_enabled(true)
	var hit: VoxelRaycastResult = editor.raycast(eye, direction.normalized(), reach, 0xFFFFFFFF)
	if hit == null:
		return {}
	var block := editor.get_voxel(hit.position)
	return {"position": hit.position, "normal": hit.normal, "previous": hit.previous_position,
		"block": block, "distance": eye.distance_to(Vector3(hit.position) + Vector3.ONE * 0.5)}

## Remove one block. Returns what was removed so authority can credit the matching resource;
## {} means the target was air or outside the editable area.
func dig(at: Vector3i) -> Dictionary:
	var editor := tool()
	if editor == null or not editor.is_area_editable(AABB(Vector3(at), Vector3.ONE)):
		return {}
	var block := editor.get_voxel(at)
	if block == VoxelBlockCatalog.AIR:
		return {}
	editor.set_voxel(at, VoxelBlockCatalog.AIR)
	return {"block": block, "position": at, "yield": VoxelBlockCatalog.yield_of(block)}

## Place one block. `previous` is the metre in front of the face the player aimed at, which
## is what `aim()` returns; placing into the hit block itself would erase it.
func place(at: Vector3i, block: int) -> bool:
	var editor := tool()
	if editor == null or block <= VoxelBlockCatalog.AIR or block > VoxelBlockCatalog.MAX_ID:
		return false
	if not editor.is_area_editable(AABB(Vector3(at), Vector3.ONE)):
		return false
	if editor.get_voxel(at) != VoxelBlockCatalog.AIR:
		return false
	editor.set_voxel(at, block)
	return true
