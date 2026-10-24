class_name GrassField
extends Node3D
## The drawn grass: blades standing on every grass metre of the voxel world, streamed around
## the camera in tiles.
##
## ## Why this is not a block
##
## Grass is a *surface* of the ground, not an object in it. A blade of grass is not something a
## player walks into, chops, or stands on, and giving every grass metre its own block would add
## two million ids to the save, the sync log and the navigation grid for a decoration. So the
## ground stays `DIRT` — the block a player can dig — and the blades are drawn on top of it.
##
## What a player actually harvests is `GRASS_TUFT`, the sparse modelled clump the generator
## places. That split is deliberate: without it, the drawn grass and the cut grass would be two
## different objects, and cutting a tuft would leave a bald patch of blades floating beside it.
##
## ## Where blades may grow
##
## Every land surface is `DIRT`, so the cover class decides *whether* a metre is grassland
## (`VoxelBlockCatalog.grows_grass`) and the live world decides whether it still is: the ground
## block is `DIRT` at the generated surface metre, and the metre above is air. Reading the blocks
## is what keeps the field honest after an edit — dig a metre down, or place a floor on it, and
## the blades over it disappear on the next rebuild, without the field needing an edit callback.
## Soil under a crop, a tuft or a trunk does not grow blades, because that metre is not air.
##
## The ground block is read with `block_at`, not `top_block`: `top_block` returns the *height*
## of the top voxel, and comparing that to a block id once drew blades only where the ground
## happened to sit at y = 3.
##
## ## Streaming
##
## Tiles are built near the focus first, at most a couple per frame, and dropped beyond the
## radius. Each tile is one `MultiMesh`, so a full field is a few dozen draw calls. The tile
## cache is keyed by tile coordinate alone: a rebuild only happens when the camera crosses a
## tile border or when `invalidate()` is called after an edit.

## Plugin node that draws the blades. It owns the wind shader, the multi-mesh buffer and the
## texture atlas; this file only decides where each instance stands.
const Grass = preload("res://addons/simplegrasstextured/grass.gd")
## Path-only copy of the plugin's default material, under `scripts/` so it is versioned. The
## plugin's own copy hard-codes a `uid://` for its shader; `addons/` and `*.uid` are both
## gitignored, so `.uid` files are regenerated on every clone and those hard-coded ids stop
## matching — leaving a page of "invalid UID" warnings that GUT counts as unexpected errors.
## A resource that references its shader by path cannot fall out of sync that way.
const MaterialPath = preload("res://scripts/art/grass_material.tres")
const PluginMaterialPath := "res://addons/simplegrasstextured/materials/grass.tres"


## Point the plugin's material path at the versioned copy before any `Grass` node is built.
## The plugin loads that exact path in a member initializer, so the only way to keep it from
## parsing the stale file is to already own the key in the resource cache.
##
## Idempotent and cheap after the first call: `has_cached` answers without touching disk.
static func install_material() -> void:
	if not ResourceLoader.has_cached(PluginMaterialPath):
		MaterialPath.take_over_path(PluginMaterialPath)

## Metres per tile. Matches the old vegetation tile so the density constants below are the
## ones that were tuned against a visible world.
const TILE := 24.0
## Tiles kept around the focus, in each direction. 2 gives a 120 m square, which covers the
## 144 m readable radius without asking the field for ground the voxel stream does not have.
const RADIUS := 2
## Candidate blades per square metre. One metre of grass is a clump of a few blades, not a
## lawn; the plugin's own mesh is a small fan, so density is what makes a field read as grass.
const BLADES_PER_M2 := 5.0
## Blades are skipped on a metre whose slope is steeper than this, in metres per metre. A blade
## standing on a cliff face reads as a texture bug rather than a grass.
const MAX_SLOPE := 1.0
## Refuse to build a tile that would need more instances than this. A pathological density
## setting must not stall a frame allocating a hundred thousand transforms.
const MAX_BLADES_PER_TILE := 6000

## Reads the world: `top_block`, `block_at`, `covers`. Optional — without it the field draws
## nothing, which is the state every headless run is in.
var surface: VoxelSurface
## Streamed centre. Falls back to the active camera when unset.
var focus: Callable
var center := Vector3.ZERO
var tiles: Dictionary = {}
var last_tile := Vector2i(-99999, -99999)
## Set when the world changed under the field, so the next frame rebuilds what it kept.
var _dirty := false
## Blades placed per tile, by tile key. The field's own record of what it drew: a `MultiMesh`
## in a headless run keeps no transforms, so counting through it is not possible there.
var _counted: Dictionary = {}
var _instances := 0

func _ready() -> void:
	install_material()
	add_to_group("grass_field")
	name = "GrassField"

## What the field is currently drawing, for a report or an acceptance check.
func stats() -> Dictionary:
	return {"tiles": tiles.size(), "instances": _instances, "center": center}

## Blades placed in one tile, from the field's own record rather than from its `MultiMesh`.
func count_for(key: Vector2i) -> int:
	return int(_counted.get(key, 0))

## Rebuild everything on the next frame. Call after an edit that could change which metres are
## grass: a dig, a place, a felled tree.
##
## A whole-field rebuild rather than a per-tile patch, because the caller cannot cheaply say
## *which* tile an edit touched, and the tiles near the camera are rebuilt within a frame or two
## anyway. Only the tiles in range are rebuilt, so this costs what one camera move costs.
func invalidate() -> void:
	_dirty = true

func _process(_delta: float) -> void:
	if surface == null:
		return
	center = focus.call() if focus.is_valid() else _camera_position()
	var tile := Vector2i(floori(center.x / TILE), floori(center.z / TILE))
	if tile != last_tile:
		last_tile = tile
		for key: Vector2i in tiles.keys():
			if absi(key.x - tile.x) > RADIUS or absi(key.y - tile.y) > RADIUS:
				var node: Node3D = tiles[key]
				_instances -= int(_counted.get(key, 0))
				_counted.erase(key)
				node.queue_free()
				tiles.erase(key)
	if _dirty:
		_dirty = false
		for key: Vector2i in tiles:
			_replace(key)
	# At most two tiles per frame: a tile is a few thousand transforms and building it is a
	# visible hitch if several land in the same frame.
	var built := 0
	for dz in range(-RADIUS, RADIUS + 1):
		for dx in range(-RADIUS, RADIUS + 1):
			var key := Vector2i(tile.x + dx, tile.y + dz)
			if tiles.has(key):
				continue
			tiles[key] = _build(key)
			built += 1
			if built == 2:
				return

func _replace(key: Vector2i) -> void:
	var old: Node3D = tiles[key]
	_instances -= int(_counted.get(key, 0))
	var node := _build(key)
	tiles[key] = node
	old.queue_free()

func _camera_position() -> Vector3:
	var camera := get_viewport().get_camera_3d()
	return camera.global_position if camera != null else Vector3.ZERO

## One tile of blades, or an empty node when the tile holds no grass.
func _build(key: Vector2i) -> Node3D:
	var root := Node3D.new()
	root.name = "Grass_%d_%d" % [key.x, key.y]
	root.position = Vector3(key.x * TILE, 0.0, key.y * TILE)
	add_child(root)
	var transforms := blades_for(key)
	if transforms.is_empty():
		return root
	var grass := Grass.new()
	grass.name = "Blades"
	# Wind and interaction are per-instance effects the plugin drives from its own singleton;
	# neither is needed for a field that only has to stand still and look like grass.
	grass.interactive = false
	grass.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The blades stop being worth drawing well before the voxel world does: they are a texture
	# at that distance, and the terrain's own grass colour is already under them.
	grass.visibility_range_end = RADIUS * TILE * 1.5
	grass.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	root.add_child(grass)
	# The plugin's painting buffer is editor-only; a runtime field fills its `MultiMesh`
	# directly, which is the same buffer the plugin would have filled.
	grass.multimesh.instance_count = transforms.size()
	for i in transforms.size():
		grass.multimesh.set_instance_transform(i, transforms[i])
	_instances += transforms.size()
	_counted[key] = transforms.size()
	return root

## Blade transforms for one tile, in the tile's local space.
##
## Public because it is the field's own record of what it places, and the only one available to
## an acceptance run: a `MultiMesh` in a `--headless` run silently discards every transform it is
## given (measured — `set_instance_transform()` followed by `get_instance_transform()` returns
## the zero transform), so a test that reads the multi-mesh back is reading nothing.
##
## Deterministic from the tile coordinate, so a tile rebuilt after a camera move holds the same
## blades in the same places rather than reshuffling in view. The hash is the project's own
## `stable_value`, not `hash()`, for the reason the catalog gives: a reshuffle would otherwise
## follow an engine upgrade.
func blades_for(key: Vector2i) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	var per_metre := ceili(BLADES_PER_M2)
	for mz in int(TILE):
		var world_z := key.y * int(TILE) + mz
		for mx in int(TILE):
			var world_x := key.x * int(TILE) + mx
			if not surface.covers(float(world_x) + 0.5, float(world_z) + 0.5):
				continue
			var top := surface.height_at(float(world_x) + 0.5, float(world_z) + 0.5)
			if not is_finite(top):
				continue
			if not grows_blades(world_x, world_z, top):
				continue
			var ground := Vector3(world_x + 0.5, top, world_z + 0.5)
			if _slope(world_x, world_z) > MAX_SLOPE:
				continue
			for blade in per_metre:
				var roll := VoxelBlockCatalog.roll(Vector3i(world_x * 7 + blade, floori(top), world_z * 7 + 3))
				if roll > BLADES_PER_M2 / per_metre:
					continue
				var turn := VoxelBlockCatalog.roll(Vector3i(world_x, floori(top) + 11, world_z + blade * 5)) * TAU
				var spread := 0.16 + roll * 0.14
				var at := ground + Vector3((roll * 3.0 - 1.5) * 0.22, 0.0,
					(turn / TAU * 2.0 - 1.0) * 0.22)
				if out.size() >= MAX_BLADES_PER_TILE:
					return out
				out.append(Transform3D(Basis(Vector3.UP, turn).scaled(Vector3(spread, 0.55, spread)),
					at - Vector3(key.x * TILE, 0.0, key.y * TILE)))
	return out

## Whether the metre column standing at `top` carries blades: the ground block is undug `DIRT`
## under a grass cover class, and nothing stands on it.
##
## `top` is the stand height, so the ground block is the metre below it. `height_at` skips
## crops, tufts, trunks and water, which is why the metre above is read as a block rather than
## inferred from the height. Cover and the undug surface metre are read at the integer corner,
## the same coordinate the generator sampled when it wrote the column.
func grows_blades(world_x: int, world_z: int, top: float) -> bool:
	var samples := surface.samples
	if samples == null:
		return false
	if not VoxelBlockCatalog.grows_grass(samples.class_at(float(world_x), float(world_z))):
		return false
	var ground_y := floori(top) - 1
	# A column dug below the generated surface is bare soil, even though it is still dirt.
	if ground_y != VoxelBlockCatalog.surface_of(samples.ground_at(float(world_x), float(world_z))):
		return false
	if surface.block_at(Vector3i(world_x, ground_y, world_z)) != VoxelBlockCatalog.DIRT:
		return false
	return surface.block_at(Vector3i(world_x, ground_y + 1, world_z)) == VoxelBlockCatalog.AIR

## Height change per metre across one column, from the cached surface. Cheap enough to call per
## metre because `height_at` is a dictionary hit after the first read.
func _slope(x: int, z: int) -> float:
	var here := surface.height_at(float(x) + 0.5, float(z) + 0.5)
	if not is_finite(here):
		return INF
	var east := surface.height_at(float(x) + 1.5, float(z) + 0.5)
	var south := surface.height_at(float(x) + 0.5, float(z) + 1.5)
	var slope := 0.0
	if is_finite(east):
		slope = maxf(slope, absf(east - here))
	if is_finite(south):
		slope = maxf(slope, absf(south - here))
	return slope
