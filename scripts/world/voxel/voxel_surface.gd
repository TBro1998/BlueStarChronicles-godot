class_name VoxelSurface
extends RefCounted
## Metre-resolution reads of the live voxel world, for code that used to ask a heightfield.
##
## The navigation grid, the build preflight and the actor fall guard all need "how high is
## the ground at this metre" many times per frame. Answering each of those with a raycast
## would put thousands of physics queries on every step, so this caches one column top per
## metre and invalidates the cache when the world changes.
##
## Cached heights are the *block top* in metres: the highest solid voxel's y plus one, which
## is exactly the surface a body stands on. `-INF` marks a column with nothing solid in the
## scanned range, so a caller can tell "no ground" from "ground at zero".

## Voxel ids the world stands on. Plants, water and air are not ground: a wheat field is
## DIRT underneath, and a player must not be able to stand on a leaf.
##
## This list is one half of a contract: `VoxelBlockLibrary._model_for` disables the collider of
## exactly the ids excluded here (WATER, CROP_WHEAT, CROP_RICE, BUSH, LEAVES). Adding an id to
## one side without the other reintroduces the mismatch this pair exists to prevent — the
## reader reporting soil while physics stops the player a metre above it.
const GROUND_IDS := [
	VoxelBlockCatalog.STONE, VoxelBlockCatalog.DIRT, VoxelBlockCatalog.GRASS,
	VoxelBlockCatalog.SAND, VoxelBlockCatalog.GRAVEL, VoxelBlockCatalog.CLAY,
	VoxelBlockCatalog.BEDROCK, VoxelBlockCatalog.SNOW, VoxelBlockCatalog.ROCK,
	VoxelBlockCatalog.RUIN_CONCRETE, VoxelBlockCatalog.RUIN_REBAR, VoxelBlockCatalog.RUIN_SLAG,
	VoxelBlockCatalog.RUBBLE, VoxelBlockCatalog.COMPACTED,
	VoxelBlockCatalog.BLOCK_FLOOR, VoxelBlockCatalog.BLOCK_WALL, VoxelBlockCatalog.BLOCK_WINDOW,
	VoxelBlockCatalog.BLOCK_DOOR, VoxelBlockCatalog.BLOCK_BEAM,
]

## One ray per column from above the tallest useful height down to the diggable floor.
const SCAN_TOP := 96.0
const SCAN_BOTTOM := -24.0
## Non-ground blocks that may sit above the ground in one column. A trunk plus its crown is
## six metres, a crop is one; five skips covers a trunk over a dug stump with margin. Water is
## the outlier: the block's deepest water column is bounded by `SCAN_BOTTOM`, so a harbour
## column can be twenty metres of `WATER` over its bed. Skipping is bounded by that instead of
## by the canopy height, and the cost stays affordable because only a finite answer is cached.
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
## One tool per surface: `get_voxel_tool()` allocates a fresh object and the surface is
## created once per authority/actor, so this keeps the per-column cost to the raycast.
var _tool: VoxelTool

func bind(node: VoxelWorldNode, source: WorldSamples = null) -> bool:
	terrain = node
	samples = source
	_tool = terrain.tool() if terrain != null else null
	invalidate()
	return terrain != null and terrain.configured

## Called after any voxel edit, on either side. Dropping the whole cache is correct for the
## edit sizes this project produces (a dig, a placed block, a flattened pad); a per-column
## invalidation would be more code than it saves.
func invalidate() -> void:
	if terrain != null:
		_tool = terrain.tool()
	_cache.clear()
	_water.clear()
	reads = 0
	misses = 0
	uncovered = 0
	revision += 1

## Forget the cached heights but keep the run counters. After an edit the world moved, not
## the measurement: resetting the counters would lose how many columns the edit actually
## caused to be re-read.
##
## Prefer `refresh_area()` when the caller knows what it changed: this drops every column in
## the block, which for a single dig throws away thousands of still-valid reads (the field
## grid is 4442 columns and one swing touches 27 metres).
func refresh() -> void:
	if terrain != null:
		_tool = terrain.tool()
	_cache.clear()
	_water.clear()
	revision += 1

## Forget only the columns within `radius` metres of `center`. This is what an edit should
## call: a dig, a placed block or a felled tree changes a handful of columns, and the rest of
## the cache is still the world.
##
## A slightly generous radius is correct here: keeping a stale column is a real error (the
## caller would read a surface that no longer exists), while re-reading a correct one only
## costs a raycast.
func refresh_area(center: Vector3, radius: float) -> int:
	if terrain != null:
		_tool = terrain.tool()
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
## A column outside streaming is *not* the same answer as a column of air, but the voxel
## API cannot tell them apart: outside a viewer's radius every read is empty. So an
## uncovered column reports `-INF` and increments `uncovered` instead of being cached, and
## `stand_height()` is the accessor for callers that need a usable ground level.
func height_at(x: float, z: float) -> float:
	var column := Vector2i(floori(x), floori(z))
	if _cache.has(column):
		return _cache[column]
	if not covers(x, z):
		uncovered += 1
		return -INF
	var height := _probe(column)
	# Cache hits only. "No ground" here has three possible causes — the block has not generated,
	# the ground is genuinely below the scan, or the column's bed sits under water below the
	# scanned band — and the voxel API cannot separate them. Caching the miss froze the first
	# of those into every later read, which is how a shore column kept reporting "no ground"
	# after a single read during streaming.
	if is_finite(height):
		_cache[column] = height
	return height

## Ground level a body may stand on at this metre: the voxel surface where streaming covers
## the column, the OSM surface elsewhere. Callers that path across the edge of the
## streamed area need this; treating the uncovered part as a hole would wall the field in at
## exactly the radius where blocks stop being generated.
func stand_height(x: float, z: float) -> float:
	var height := height_at(x, z)
	if is_finite(height):
		return height
	return samples.ground_at(x, z) if samples != null else 0.0

## Surface a fallen body is put back on: `height_at()` where the streaming radius covers the
## column, and otherwise the voxels themselves wherever any viewer has loaded them. Only for
## that one caller — the radius is what navigation relies on, and this deliberately ignores it,
## because the server's own radius ends long before the block edge while each body streams the
## ground under it. `-INF` when the column is not loaded, which also means it has no collider.
func seat_height(x: float, z: float) -> float:
	var height := height_at(x, z)
	if is_finite(height) or terrain == null:
		return height
	if not terrain.loaded(Vector3(x, 0.0, z)) and (samples == null
			or not terrain.loaded(Vector3(x, samples.ground_at(x, z), z))):
		return -INF
	return _probe(Vector2i(floori(x), floori(z)))

## Whether the streaming radius covers this point. Ask before interpreting an empty read as
## air, because outside it the answer is always empty.
##
## Two heights are checked, not one. The y=0 data block holds the land surface for most of the
## block, but the harbour bed sits below zero and lives in the block underneath: asking only
## about y=0 calls a loaded shore column "uncovered", and the column then reads as empty even
## though its sand is there. The OSM elevation says which block the natural surface is in, so it
## decides the second probe instead of guessing a band.
func covers(x: float, z: float) -> bool:
	if terrain == null:
		return false
	if terrain.covers(Vector3(x, 0.0, z)):
		return true
	if samples == null:
		return false
	return terrain.covers(Vector3(x, samples.ground_at(x, z), z))

## Highest ground voxel in the column (its y), or `NO_BLOCK` when there is none. Used where
## the caller needs the block itself rather than its top face.
func top_block(x: float, z: float) -> int:
	var top := height_at(x, z)
	if not is_finite(top):
		return NO_BLOCK
	return floori(top) - 1

func has_ground(x: float, z: float) -> bool:
	return is_finite(height_at(x, z))

## Whether water stands on the ground of this column — a sea, or a stream a player let out. Read
## from the blocks, unlike `wet()`, so it follows the water as it flows. Cached with the height;
## an uncovered column answers false, the same "not known here" `height_at` gives it.
func water_over(x: float, z: float) -> bool:
	if not is_finite(height_at(x, z)):
		return false
	return _water.has(Vector2i(floori(x), floori(z)))

## Whether the metre column is water rather than standable ground. Read from the OSM water
## solution, not from voxels: water is a rendering and gameplay class here, and the ocean
## does not move when a player digs a ditch next to it.
func wet(x: float, z: float) -> bool:
	if samples == null:
		return false
	return samples.water_column_at(x, z).x < 1.0

## The voxel block standing in one metre cell, through the shared tool. Only for callers
## that need a specific block (mining, harvest); never in a per-frame loop.
func block_at(at: Vector3i) -> int:
	if terrain != null and _tool == null: _tool = terrain.tool()
	var editor := _tool
	if editor == null:
		return VoxelBlockCatalog.AIR
	return editor.get_voxel(at)

func _probe(column: Vector2i) -> float:
	if terrain != null and _tool == null: _tool = terrain.tool()
	var editor := _tool
	if editor == null:
		misses += 1
		return -INF
	reads += 1
	var hit: VoxelRaycastResult = editor.raycast(Vector3(column.x + 0.5, SCAN_TOP, column.y + 0.5),
		Vector3.DOWN, SCAN_TOP - SCAN_BOTTOM, 0xFFFFFFFF)
	if hit == null:
		misses += 1
		return -INF
	# Walk down from the hit one metre at a time rather than re-casting. A ray that starts
	# on a block boundary, or inside a block, *skips* that block — so re-casting from
	# `hit.position.y` or `hit.position.y - 0.5` silently dropped the block under every
	# skip, and a lake two metres deep lost its bed: the reported surface landed a metre
	# below the collider. `get_voxel` has no such edge case.
	#
	# One walk, not a loop of walks: this used to be wrapped in `for _attempt in MAX_SKIPS + 1`
	# whose body always broke on its first pass, so the nesting only made the bound look like
	# a retry budget it never was. `MAX_SKIPS` bounds the metres walked down instead.
	var y := hit.position.y
	for _step in MAX_SKIPS + 1:
		var block := editor.get_voxel(Vector3i(column.x, y, column.y))
		if stands_on(block):
			# The metre on top of the ground: the ray passes through water (it has no collider),
			# so whether water stands here is only known by asking for it.
			if VoxelBlockCatalog.is_water(editor.get_voxel(Vector3i(column.x, y + 1, column.y))):
				_water[column] = true
			else:
				_water.erase(column)
			# Block top in metres, matching one voxel per metre.
			return float(y + 1)
		# A tree crown, a crop row, a bush or water is not ground.
		y -= 1
		if y < SCAN_BOTTOM:
			break
	misses += 1
	return -INF

## Tool for `read_columns()`, made on the main thread. Null when no terrain is bound, which
## sends `read_columns()` to the per-column reads instead.
func reader() -> VoxelTool:
	return terrain.tool() if terrain != null else null

## Column tops for a rectangle of metres in one bulk read, for callers that want hundreds of
## columns at once and must not pay for them on the main thread.
##
## `height_at()` costs one `VoxelTool.raycast` per column, measured at 0.65 ms to over 1.5 ms on
## the streamed terrain (`tools/benchmark_voxel_walk.gd`): a 24 m square is 400 ms or more, which
## is a visible stall every time a caller crosses into new ground. `VoxelTool.copy()` takes the
## whole box in one call (43 ms for 25 x 120 x 25) and the scan below runs on a plain buffer. The
## copy locks the terrain's blocks itself, so this may run on a worker thread given an `editor`
## from `reader()`; nothing here touches the cache or the counters the main thread owns.
##
## Returns `{"heights": PackedFloat32Array, "blocks": PackedInt32Array, "above":
## PackedInt32Array, "complete": bool}`, row by row (`x + z * size.x`). `heights` is what
## `height_at()` answers (`-INF` without ground), `blocks` the ground block itself and `above` the
## metre on top of it, both `NO_BLOCK` without ground. `missing` counts the columns that read as
## air from the top of the scan to the bottom, and `complete` is `missing == 0`. Over the full
## height the world has ground or bedrock under every metre, so a missing column there was not
## streamed yet and the caller should ask again later.
##
## `low` and `high` narrow the scanned band, in metres. The copy holds the terrain's block locks
## while it runs, and the full 120 m is mostly air above the ground: a caller that only cares
## about the natural surface can ask for a band around it and keep the locks short. A column
## whose ground is outside the band then reads as missing, the same as one not streamed.
func read_columns(origin: Vector2i, size: Vector2i, editor: VoxelTool = null,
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
					blocks[index] = block_at(Vector3i(origin.x + x, floori(top) - 1, origin.y + z))
					above[index] = block_at(Vector3i(origin.x + x, floori(top), origin.y + z))
		return {"heights": heights, "blocks": blocks, "above": above, "complete": true, "missing": 0}
	var bottom := maxi(low, int(SCAN_BOTTOM))
	var span := mini(high, int(SCAN_TOP)) - bottom
	if span <= 0:
		return {"heights": heights, "blocks": blocks, "above": above, "complete": false, "missing": count}
	var box := VoxelBuffer.new()
	box.create(size.x, span, size.y)
	editor.copy(Vector3i(origin.x, bottom, origin.y), box, 1 << VoxelWorldGenerator.CHANNEL)
	var missing := 0
	for z in size.y:
		for x in size.x:
			var index := x + z * size.x
			heights[index] = -INF
			blocks[index] = NO_BLOCK
			above[index] = NO_BLOCK
			# Same walk as `_probe`: the first non-air metre from the top starts a bounded descent
			# through crowns, crops and water to the first block a body stands on.
			var y := span - 1
			while y >= 0 and box.get_voxel(x, y, z, VoxelWorldGenerator.CHANNEL) == VoxelBlockCatalog.AIR:
				y -= 1
			if y < 0:
				missing += 1
				continue
			for _step in MAX_SKIPS + 1:
				var block := box.get_voxel(x, y, z, VoxelWorldGenerator.CHANNEL)
				if stands_on(block):
					heights[index] = float(bottom + y + 1)
					blocks[index] = block
					above[index] = VoxelBlockCatalog.AIR
					if y + 1 < span:
						above[index] = box.get_voxel(x, y + 1, z, VoxelWorldGenerator.CHANNEL)
					break
				y -= 1
				if y < 0:
					break
	return {"heights": heights, "blocks": blocks, "above": above, "complete": missing == 0,
		"missing": missing}

## True when `id` may be stood on. Exposed so the authority and the actor guard share one
## definition instead of each keeping its own list.
static func stands_on(id: int) -> bool:
	return id in GROUND_IDS
