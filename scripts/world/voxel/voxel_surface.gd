class_name VoxelSurface
extends RefCounted
## Metre-resolution reads of the live voxel world, for code that used to ask a heightfield.
##
## The ground is a smooth distance field; plants, water and placed blocks are blocks on a second
## layer (see `VoxelWorldNode`). A column's height is therefore the surface of the smooth ground,
## or the top face of a placed block standing above it, whichever is higher. It is a whole number
## only where a block decides it.
##
## One ray per column would put thousands of physics queries on every step, so heights are cached
## per metre and the cache is dropped when the world changes. `-INF` marks a column with nothing
## to stand on in the scanned range, so a caller can tell 'no ground' from 'ground at zero'.

## Block ids a body stands on when they sit on the object layer, and the materials of the smooth
## ground. Plants, water and air are not ground: a player must not stand on a leaf.
##
## This list is one half of a contract: `VoxelBlockLibrary._model_for` disables the collider of
## exactly the object-layer ids excluded here (WATER, CROP_WHEAT, CROP_RICE, BUSH, LEAVES).
const GROUND_IDS := [
	VoxelBlockCatalog.STONE, VoxelBlockCatalog.DIRT, VoxelBlockCatalog.GRASS,
	VoxelBlockCatalog.SAND, VoxelBlockCatalog.GRAVEL, VoxelBlockCatalog.CLAY,
	VoxelBlockCatalog.BEDROCK, VoxelBlockCatalog.SNOW, VoxelBlockCatalog.ROCK,
	VoxelBlockCatalog.RUIN_CONCRETE, VoxelBlockCatalog.RUIN_REBAR, VoxelBlockCatalog.RUIN_SLAG,
	VoxelBlockCatalog.RUBBLE, VoxelBlockCatalog.COMPACTED,
	VoxelBlockCatalog.BLOCK_FLOOR, VoxelBlockCatalog.BLOCK_WALL, VoxelBlockCatalog.BLOCK_WINDOW,
	VoxelBlockCatalog.BLOCK_DOOR, VoxelBlockCatalog.BLOCK_BEAM,
	VoxelBlockCatalog.RUIN_WALL, VoxelBlockCatalog.RUIN_FRAME,
]

## One ray per column from above the tallest useful height down to the diggable floor.
const SCAN_TOP := 96.0
const SCAN_BOTTOM := -24.0
## Non-ground blocks that may sit above the ground in one column: a trunk and its crown are six
## metres, a crop is one. Bounds the walk down from an object-layer hit.
const MAX_SKIPS := 24
## Returned by `top_block()` for a column with no ground, instead of a magic number at the call
## site.
const NO_BLOCK := -2147483648

var terrain: VoxelWorldNode
var samples: WorldSamples
var reads := 0
var misses := 0
## Columns asked about outside the streaming radius. Reported so a run can prove the
## authority never quietly navigated on unloaded ground.
var uncovered := 0
## Bumped by `invalidate()`. Callers that cache derived geometry compare it instead of
## re-reading the world.
var revision := 0

var _cache: Dictionary = {}
## Columns whose ground has water standing on it, filled by the same probe as `_cache` and dropped
## with it: `Vector2i -> true`. Water is not ground, so it never changes a height, but a body
## routed across it would be walking into a stream.
var _water: Dictionary = {}

func bind(node: VoxelWorldNode, source: WorldSamples = null) -> bool:
	terrain = node
	samples = source
	invalidate()
	return terrain != null and terrain.configured

## Called after any voxel edit, on either side. Dropping the whole cache is correct for the edit
## sizes this project produces (a dig, a placed block, a flattened pad).
func invalidate() -> void:
	_cache.clear()
	_water.clear()
	reads = 0
	misses = 0
	uncovered = 0
	revision += 1

## Forget the cached heights but keep the run counters. Prefer `refresh_area()` when the caller
## knows what it changed: this drops every column in the block.
func refresh() -> void:
	_cache.clear()
	_water.clear()
	revision += 1

## Forget only the columns within `radius` metres of `center`. A slightly generous radius is
## correct here: keeping a stale column is a real error, while re-reading a correct one only
## costs a raycast. A carve rounds the ground around the metres it opens, so callers pass the
## swing radius plus a metre.
func refresh_area(center: Vector3, radius: float) -> int:
	var reach := ceili(maxf(radius, 1.0)) + 1
	var dropped := 0
	var ox := floori(center.x)
	var oz := floori(center.z)
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			if Vector2(dx, dz).length() > float(reach):
				continue
			var column := Vector2i(ox + dx, oz + dz)
			_water.erase(column)
			if _cache.erase(column):
				dropped += 1
	if dropped > 0:
		revision += 1
	return dropped

## Surface height in metres at one metre column, or `-INF` when the column has no ground.
##
## A column outside streaming is not the same answer as a column of air, but the voxel API cannot
## tell them apart: outside a viewer's radius every read is empty. So an uncovered column reports
## `-INF` and increments `uncovered` instead of being cached, and `stand_height()` is the
## accessor for callers that need a usable ground level.
func height_at(x: float, z: float) -> float:
	var column := Vector2i(floori(x), floori(z))
	if _cache.has(column):
		return _cache[column]
	if not covers(x, z):
		uncovered += 1
		return -INF
	var height := _probe(column)
	# Cache hits only: 'no ground' can mean not generated yet, and caching the miss froze that
	# into every later read.
	if is_finite(height):
		_cache[column] = height
	return height

## Ground level a body may stand on at this metre: the voxel surface where streaming covers the
## column, the OSM surface elsewhere. Treating the uncovered part as a hole would wall the field
## in at exactly the radius where blocks stop being generated.
func stand_height(x: float, z: float) -> float:
	var height := height_at(x, z)
	if is_finite(height):
		return height
	# The generator's own column height: dug under water, the source terrain elsewhere.
	return VoxelWorldGenerator.column_height(samples, floori(x), floori(z)) if samples != null else 0.0

## Surface a fallen body is put back on: `height_at()` where the streaming radius covers the
## column, and otherwise the voxels themselves wherever any viewer has loaded them. `-INF` when
## the column is not loaded, which also means it has no collider.
func seat_height(x: float, z: float) -> float:
	var height := height_at(x, z)
	if is_finite(height) or terrain == null:
		return height
	if not terrain.loaded(Vector3(x, 0.0, z)) and (samples == null
			or not terrain.loaded(Vector3(x, samples.ground_at(x, z), z))):
		return -INF
	return _probe(Vector2i(floori(x), floori(z)))

## Whether the streaming radius covers this point. Ask before interpreting an empty read as air.
##
## Two heights are checked: the y=0 data block holds the land surface for most of the block, but
## the harbour bed sits below zero in the block underneath. The OSM elevation says which block
## the natural surface is in, so it decides the second probe.
func covers(x: float, z: float) -> bool:
	if terrain == null:
		return false
	if terrain.covers(Vector3(x, 0.0, z)):
		return true
	if samples == null:
		return false
	return terrain.covers(Vector3(x, samples.ground_at(x, z), z))

## The highest metre a body stands on in the column (its y), or `NO_BLOCK` when there is none.
func top_block(x: float, z: float) -> int:
	var top := height_at(x, z)
	if not is_finite(top):
		return NO_BLOCK
	return VoxelBlockCatalog.surface_of(top)

func has_ground(x: float, z: float) -> bool:
	return is_finite(height_at(x, z))

## Whether water stands on the ground of this column, a sea or a stream a player let out. Read
## from the blocks, unlike `wet()`, so it follows the water as it flows. Cached with the height.
func water_over(x: float, z: float) -> bool:
	if not is_finite(height_at(x, z)):
		return false
	return _water.has(Vector2i(floori(x), floori(z)))

## Whether the metre column is water rather than standable ground, from the OSM water solution.
func wet(x: float, z: float) -> bool:
	if samples == null:
		return false
	return samples.water_column_at(x, z).x < 1.0

## What stands in one metre cell, through the world node: the object layer's block when it holds
## one, otherwise the ground's material where the ground fills the metre. Only for callers that
## need a specific block (mining, harvest); never in a per-frame loop.
func block_at(at: Vector3i) -> int:
	if terrain == null:
		return VoxelBlockCatalog.AIR
	return terrain.block_at(at)

func _probe(column: Vector2i) -> float:
	if terrain == null:
		misses += 1
		return -INF
	reads += 1
	# The smooth ground first: a refined ray gives the surface to a centimetre.
	var top := terrain.ground_top(column.x, column.y)
	var lowest: int = floori(top) if is_finite(top) else int(SCAN_BOTTOM)
	# A placed floor or wall stands above it. Walk down from the object layer's first hit one
	# metre at a time rather than re-casting: a ray that starts on a block boundary skips that
	# block, and `get_voxel` has no such edge case.
	var blocks := terrain.object_tool() if terrain.may_hold_blocks(column.x, column.y) else null
	if blocks != null:
		var hit: VoxelRaycastResult = blocks.raycast(Vector3(column.x + 0.5, SCAN_TOP, column.y + 0.5),
			Vector3.DOWN, SCAN_TOP - SCAN_BOTTOM, 0xFFFFFFFF)
		if hit != null:
			var y: int = hit.position.y
			for _step in MAX_SKIPS + 1:
				if stands_on(terrain.object_block(Vector3i(column.x, y, column.y))):
					top = maxf(top, float(y + 1))
					break
				# A tree crown, a crop row, a bush or water is not ground.
				y -= 1
				if y < lowest:
					break
	if not is_finite(top):
		misses += 1
		return -INF
	# The ray passes through water (it has no collider), so whether water stands here is only
	# known by asking the metre above the surface.
	var over := VoxelBlockCatalog.surface_of(top) + 1
	if VoxelBlockCatalog.is_water(terrain.object_block(Vector3i(column.x, over, column.y))):
		_water[column] = true
	else:
		_water.erase(column)
	return top

## Tools for `read_columns()`, made on the main thread: the ground tool, the object tool and the
## voxel format that sizes a buffer for the ground. Null when no terrain is bound, which sends
## `read_columns()` to the per-column reads instead.
func reader() -> Variant:
	return terrain.reader() if terrain != null else null

## Column tops for a rectangle of metres in one bulk read, for callers that want hundreds of
## columns at once and must not pay for them on the main thread. `editor` is what `reader()`
## returned; the copies lock the terrain's blocks themselves, so this may run on a worker thread,
## and nothing here touches the cache or the counters the main thread owns.
##
## Returns `{"heights": PackedFloat32Array, "blocks": PackedInt32Array, "above":
## PackedInt32Array, "complete": bool, "missing": int}`, row by row (`x + z * size.x`). `heights`
## is what `height_at()` answers (`-INF` without ground), `blocks` the id the body stands on
## (the ground's material, or a placed block) and `above` the metre over its top, both
## `NO_BLOCK` without ground. `missing` counts columns with nothing to stand on in the band,
## which over the full height means the block was not streamed yet.
##
## `low` and `high` narrow the scanned band, in metres: the copies hold block locks while they
## run and most of the full height is sky. A column whose ground is outside the band reads as
## missing, the same as one not streamed.
func read_columns(origin: Vector2i, size: Vector2i, editor: Variant = null,
		low := int(SCAN_BOTTOM), high := int(SCAN_TOP)) -> Dictionary:
	var count := size.x * size.y
	var heights := PackedFloat32Array()
	heights.resize(count)
	var blocks := PackedInt32Array()
	blocks.resize(count)
	var above := PackedInt32Array()
	above.resize(count)
	if editor == null:
		for z in size.y:
			for x in size.x:
				var index := x + z * size.x
				var top := height_at(float(origin.x + x) + 0.5, float(origin.y + z) + 0.5)
				heights[index] = top
				blocks[index] = NO_BLOCK
				above[index] = NO_BLOCK
				if is_finite(top):
					var metre := VoxelBlockCatalog.surface_of(top)
					blocks[index] = block_at(Vector3i(origin.x + x, metre, origin.y + z))
					above[index] = block_at(Vector3i(origin.x + x, metre + 1, origin.y + z))
		return {"heights": heights, "blocks": blocks, "above": above, "complete": true, "missing": 0}
	var ground_tool: VoxelTool = editor[0]
	var object_tool: VoxelTool = editor[1]
	var voxel_format: VoxelFormat = editor[2]
	var bottom := maxi(low, int(SCAN_BOTTOM))
	var span := mini(high, int(SCAN_TOP)) - bottom
	if span <= 0 or ground_tool == null or object_tool == null or voxel_format == null:
		return {"heights": heights, "blocks": blocks, "above": above, "complete": false, "missing": count}
	var extent := Vector3i(size.x, span, size.y)
	var start := Vector3i(origin.x, bottom, origin.y)
	var ground_box := voxel_format.create_buffer(extent)
	ground_tool.copy(start, ground_box, (1 << VoxelWorldGenerator.SDF_CHANNEL) | (1 << VoxelWorldGenerator.MATERIAL_CHANNEL))
	var object_box := VoxelBuffer.new()
	object_box.create(extent.x, extent.y, extent.z)
	object_tool.copy(start, object_box, 1 << VoxelWorldGenerator.CHANNEL)
	var missing := 0
	for z in size.y:
		for x in size.x:
			var index := x + z * size.x
			heights[index] = -INF
			blocks[index] = NO_BLOCK
			above[index] = NO_BLOCK
			# The smooth ground: the highest voxel whose distance is negative, and the surface
			# where the distance crosses zero on the way up to its neighbour.
			var y := span - 1
			while y >= 0 and ground_box.get_voxel_f(x, y, z, VoxelWorldGenerator.SDF_CHANNEL) >= 0.0:
				y -= 1
			var top := -INF
			var stands := NO_BLOCK
			if y >= 0:
				var inside := ground_box.get_voxel_f(x, y, z, VoxelWorldGenerator.SDF_CHANNEL)
				var outside := inside
				if y + 1 < span:
					outside = ground_box.get_voxel_f(x, y + 1, z, VoxelWorldGenerator.SDF_CHANNEL)
				var gap := outside - inside
				var fraction := 0.5 if gap <= 0.0001 else clampf(-inside / gap, 0.0, 1.0)
				top = float(bottom + y) + 0.5 + fraction
				stands = ground_box.get_voxel(x, y, z, VoxelWorldGenerator.MATERIAL_CHANNEL)
			# A placed block standing above it: first non-air metre from the top starts a bounded
			# descent through crowns, crops and water to the first block a body stands on.
			var oy := span - 1
			while oy >= 0 and object_box.get_voxel(x, oy, z, VoxelWorldGenerator.CHANNEL) == VoxelBlockCatalog.AIR:
				oy -= 1
			var walked := 0
			while oy >= 0 and walked <= MAX_SKIPS:
				var block := object_box.get_voxel(x, oy, z, VoxelWorldGenerator.CHANNEL)
				if stands_on(block):
					var block_top := float(bottom + oy + 1)
					if block_top > top:
						top = block_top
						stands = block
					break
				oy -= 1
				walked += 1
			if not is_finite(top):
				missing += 1
				continue
			heights[index] = top
			blocks[index] = stands
			above[index] = VoxelBlockCatalog.AIR
			var over := VoxelBlockCatalog.surface_of(top) + 1 - bottom
			if over >= 0 and over < span:
				above[index] = object_box.get_voxel(x, over, z, VoxelWorldGenerator.CHANNEL)
	return {"heights": heights, "blocks": blocks, "above": above, "complete": missing == 0,
		"missing": missing}

## True when `id` may be stood on. Exposed so the authority and the actor guard share one
## definition instead of each keeping its own list.
static func stands_on(id: int) -> bool:
	return id in GROUND_IDS
