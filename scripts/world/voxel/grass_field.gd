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
## The ground block is read as a block, not through `top_block`: `top_block` returns the *height*
## of the top voxel, and comparing that to a block id once drew blades only where the ground
## happened to sit at y = 3.
##
## ## Streaming
##
## Tiles are built near the focus first and dropped beyond the radius. Each tile is one
## `MultiMesh`, so a full field is a few dozen draw calls. The tile cache is keyed by tile
## coordinate alone: a rebuild only happens when the camera crosses a tile border or when
## `invalidate()` is called after an edit.
##
## Reading a tile's ground is the expensive part, and none of it happens on the main thread. A
## per-column raycast cost 0.4 s to over 1 s per tile (`tools/benchmark_voxel_walk.gd`), which a
## player walking across a tile border felt as a stall. A tile is now one bulk
## `VoxelSurface.read_columns()` plus the blade placement, both on a `WorkerThreadPool` task; the
## main thread only checks that the ground is streamed, starts the task, and copies the finished
## instance buffer into the tile's `MultiMesh`. The old tile stays drawn until its replacement
## lands, so an edit never blinks the field.
##
## A tile whose ground is not streamed yet is not built at all, rather than built empty: an empty
## tile would sit in the cache as "no grass here" until the next edit.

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
## Tile reads running at once. Two keep the field filling faster than a player can sprint
## without taking the pool away from anything else that uses it.
const MAX_JOBS := 2
## How long a tile whose ground was not streamed yet waits before it is asked for again.
const RETRY_MSEC := 400
## Band read around the tile's generated surface, in metres below its lowest and above its
## highest column. Blades only stand on the undug surface metre, so nothing outside this band can
## grow grass; the band is what is left of the scan once that is used. Above: a tree is at most
## about ten metres, and the scan walks down through it to the ground. Below: room for the read
## to see that a column was dug, rather than lose the column.
const BAND_BELOW := 8
const BAND_ABOVE := 16

## Reads the world: `read_columns`, `covers`, `samples`. Optional — without it the field draws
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
## Tiles in flight: key -> job dictionary, and key -> pool task id. Kept apart because the
## worker writes its results into the job while it runs; the main thread reads the job only
## once the task has completed, and never writes to it after the task started.
var _jobs: Dictionary = {}
var _tasks: Dictionary = {}
## Bumped by every invalidation. A job carries the value it was started under.
var _stamp := 0
## Tiles whose blades predate an edit: key -> the stamp of that edit. A job started at or after
## that stamp read the edited world and clears the entry; an older job's result is still drawn,
## since it is newer than what is on screen, but the tile stays here and is read again. Dropping
## older results instead would starve a tile under steady edits — flowing water sends several
## batches a second — because every read would be stale by the time it landed.
var _dirty_at: Dictionary = {}
## Tiles whose ground was not streamed yet: key -> earliest msec to ask again.
var _retry_at: Dictionary = {}
## Tile offsets inside the window, nearest first, so the ground under the player fills in first.
var _order: Array[Vector2i] = []

func _ready() -> void:
	install_material()
	add_to_group("grass_field")
	name = "GrassField"
	for dz in range(-RADIUS, RADIUS + 1):
		for dx in range(-RADIUS, RADIUS + 1):
			_order.append(Vector2i(dx, dz))
	_order.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.length_squared() < b.length_squared())

## A task still holds the surface and its voxel tool. Waiting here keeps the terrain alive until
## every read against it has returned: the session frees its children only after they all left
## the tree.
func _exit_tree() -> void:
	for key: Vector2i in _tasks:
		WorkerThreadPool.wait_for_task_completion(_tasks[key])
	_tasks.clear()
	_jobs.clear()

## What the field is currently drawing, for a report or an acceptance check.
func stats() -> Dictionary:
	return {"tiles": tiles.size(), "instances": _instances, "center": center, "jobs": _jobs.size()}

## Blades placed in one tile, from the field's own record rather than from its `MultiMesh`.
func count_for(key: Vector2i) -> int:
	return int(_counted.get(key, 0))

## Rebuild everything in range. Call after an edit that could change which metres are grass
## when the caller cannot say where it was, such as a flattened pad. It costs the main thread
## nothing: every tile is re-read on a worker, and each one keeps drawing its old blades until
## the new ones are ready.
func invalidate() -> void:
	_dirty = true

## Rebuild only the tiles these metres touch. What an edit batch should call: a dig or a metre of
## water changes one or two tiles, and re-reading all twenty-five for it would keep the workers
## busy for nothing.
##
## A metre also belongs to the tiles west and north of it, because their edge columns measure
## their slope against it.
func invalidate_at(positions: Array) -> void:
	if positions.is_empty():
		return
	_stamp += 1
	for at: Vector3i in positions:
		for column: Vector2i in [Vector2i(at.x, at.z), Vector2i(at.x - 1, at.z), Vector2i(at.x, at.z - 1)]:
			_dirty_at[Vector2i(floori(column.x / TILE), floori(column.y / TILE))] = _stamp

## True when every tile in range is built from the current world and nothing is in flight. For
## tests and acceptance runs, which must not compare a half-built field against a whole one.
func settled() -> bool:
	if surface == null:
		return true
	if _order.is_empty() or _dirty or not _jobs.is_empty():
		return false
	for offset: Vector2i in _order:
		if not tiles.has(last_tile + offset) or _dirty_at.has(last_tile + offset):
			return false
	return true

func _process(_delta: float) -> void:
	if surface == null:
		return
	center = focus.call() if focus.is_valid() else _camera_position()
	var tile := Vector2i(floori(center.x / TILE), floori(center.z / TILE))
	if tile != last_tile:
		last_tile = tile
		for key: Vector2i in tiles.keys():
			if not _in_range(key):
				_drop(key)
		for key: Vector2i in _retry_at.keys():
			if not _in_range(key):
				_retry_at.erase(key)
		for key: Vector2i in _dirty_at.keys():
			if not _in_range(key):
				_dirty_at.erase(key)
	if _dirty:
		_dirty = false
		_stamp += 1
		_retry_at.clear()
		for key: Vector2i in tiles:
			_dirty_at[key] = _stamp
		for key: Vector2i in _jobs:
			_dirty_at[key] = _stamp
	_collect()
	_dispatch()

func _in_range(key: Vector2i) -> bool:
	return absi(key.x - last_tile.x) <= RADIUS and absi(key.y - last_tile.y) <= RADIUS

func _drop(key: Vector2i) -> void:
	var node: Node3D = tiles[key]
	_instances -= int(_counted.get(key, 0))
	_counted.erase(key)
	node.queue_free()
	tiles.erase(key)

## Take in finished tiles that are still in range. See `_dirty_at` for what happens to a result
## read before the latest edit.
func _collect() -> void:
	for key: Vector2i in _tasks.keys():
		var task: int = _tasks[key]
		if not WorkerThreadPool.is_task_completed(task):
			continue
		WorkerThreadPool.wait_for_task_completion(task)
		_tasks.erase(key)
		var job: Dictionary = _jobs[key]
		_jobs.erase(key)
		if not _in_range(key):
			continue
		if not job.complete:
			_retry_at[key] = Time.get_ticks_msec() + RETRY_MSEC
			continue
		_place(key, job.buffer, int(job.count))
		if int(_dirty_at.get(key, -1)) <= int(job.stamp):
			_dirty_at.erase(key)

## Start reads for the nearest tiles that need one, up to `MAX_JOBS` at a time.
func _dispatch() -> void:
	var now := Time.get_ticks_msec()
	for offset: Vector2i in _order:
		if _jobs.size() >= MAX_JOBS:
			return
		var key := last_tile + offset
		if _jobs.has(key) or (tiles.has(key) and not _dirty_at.has(key)):
			continue
		if now < int(_retry_at.get(key, 0)):
			continue
		if not _streamed(key):
			_retry_at[key] = now + RETRY_MSEC
			continue
		_retry_at.erase(key)
		var job := {"key": key, "stamp": _stamp, "surface": surface,
			"editor": surface.reader(), "complete": false, "buffer": PackedFloat32Array(), "count": 0}
		_jobs[key] = job
		_tasks[key] = WorkerThreadPool.add_task(_read_tile.bind(job), false, "GrassField tile")

## Whether the voxel stream holds the ground under a whole tile, one probe per 8 m. Data blocks
## are 16 m, so this touches every block the tile reads. Cheap: a probe is a data block lookup,
## not a voxel read.
func _streamed(key: Vector2i) -> bool:
	for pz in range(0, int(TILE) + 1, 8):
		for px in range(0, int(TILE) + 1, 8):
			if not surface.covers(key.x * TILE + px + 0.5, key.y * TILE + pz + 0.5):
				return false
	return true

## Worker side of one tile: the bulk ground read and the blade placement. Static and fed only
## what the job carries, so nothing here can reach the scene tree or the field's own state.
##
## The read is a band around the tile's generated surface rather than the full world height: the
## copy holds the terrain's block locks while it runs, and a full-height copy of mostly air was
## measured holding them long enough to stall the terrain's own main-thread work (185 to 377 ms
## frames in `tools/benchmark_voxel_walk.gd`, against 45 ms without the field).
static func _read_tile(job: Dictionary) -> void:
	var source: VoxelSurface = job.surface
	var key: Vector2i = job.key
	var size := Vector2i(int(TILE) + 1, int(TILE) + 1)
	var band := _surface_band(source.samples, key * int(TILE), size)
	var columns := source.read_columns(key * int(TILE), size, job.editor, band.x, band.y)
	var transforms := _blades(key, columns, source.samples)
	job.buffer = _pack(transforms)
	job.count = transforms.size()
	# A tile that is not streamed reads as air everywhere. A dug column inside an otherwise
	# readable tile is just bare ground, and must not keep the tile from ever being built.
	job.complete = int(columns.missing) < columns.heights.size()

## Metres to read for one tile, from the generated surface of every column: the lowest surface
## minus `BAND_BELOW` to the highest plus `BAND_ABOVE`. Full height without samples. Every column
## rather than a sparse grid, because a skipped column on a slope would fall outside the band
## and lose its blades; 625 OSM samples are well under a millisecond on the worker.
static func _surface_band(samples: WorldSamples, origin: Vector2i, size: Vector2i) -> Vector2i:
	if samples == null:
		return Vector2i(int(VoxelSurface.SCAN_BOTTOM), int(VoxelSurface.SCAN_TOP))
	var lowest := 2147483647
	var highest := -2147483648
	for z in size.y:
		for x in size.x:
			var top := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(samples, origin.x + x, origin.y + z))
			lowest = mini(lowest, top)
			highest = maxi(highest, top)
	return Vector2i(lowest - BAND_BELOW, highest + BAND_ABOVE)

## The finished tile into the scene: one node, one `MultiMesh`, one buffer copy.
func _place(key: Vector2i, buffer: PackedFloat32Array, count: int) -> void:
	if tiles.has(key):
		_drop(key)
	var root := Node3D.new()
	root.name = "Grass_%d_%d" % [key.x, key.y]
	root.position = Vector3(key.x * TILE, 0.0, key.y * TILE)
	add_child(root)
	tiles[key] = root
	_counted[key] = count
	_instances += count
	if count == 0:
		return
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
	# directly, which is the same buffer the plugin would have filled. One buffer assignment
	# instead of a call per instance: a full tile is six thousand transforms.
	grass.multimesh.instance_count = count
	grass.multimesh.buffer = buffer

func _camera_position() -> Vector3:
	var camera := get_viewport().get_camera_3d()
	return camera.global_position if camera != null else Vector3.ZERO

## Blade transforms for one tile, in the tile's local space, read synchronously.
##
## Public because it is the field's own record of what it places, and the only one available to
## an acceptance run: a `MultiMesh` in a `--headless` run silently discards every transform it is
## given (measured — `set_instance_transform()` followed by `get_instance_transform()` returns
## the zero transform), so a test that reads the multi-mesh back is reading nothing. The field
## itself never calls this: it runs the same placement on a worker.
##
## Deterministic from the tile coordinate, so a tile rebuilt after a camera move holds the same
## blades in the same places rather than reshuffling in view. The hash is the project's own
## `stable_value`, not `hash()`, for the reason the catalog gives: a reshuffle would otherwise
## follow an engine upgrade.
func blades_for(key: Vector2i) -> Array[Transform3D]:
	var columns := surface.read_columns(key * int(TILE), Vector2i(int(TILE) + 1, int(TILE) + 1),
		surface.reader())
	return _blades(key, columns, surface.samples)

## Placement from one tile's column read. `columns` spans the tile plus one metre east and
## south, so the slope at the tile's far edge has a neighbour to compare against.
static func _blades(key: Vector2i, columns: Dictionary, samples: WorldSamples) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	var heights: PackedFloat32Array = columns.heights
	var blocks: PackedInt32Array = columns.blocks
	var above: PackedInt32Array = columns.above
	var stride := int(TILE) + 1
	var per_metre := ceili(BLADES_PER_M2)
	for mz in int(TILE):
		var world_z := key.y * int(TILE) + mz
		for mx in int(TILE):
			var world_x := key.x * int(TILE) + mx
			var index := mx + mz * stride
			var top := heights[index]
			if not is_finite(top):
				continue
			if not _grows(samples, world_x, world_z, top, blocks[index], above[index]):
				continue
			if _slope(heights, index, stride) > MAX_SLOPE:
				continue
			var ground := Vector3(world_x + 0.5, top, world_z + 0.5)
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

## Transforms in the layout `MultiMesh.buffer` takes for `TRANSFORM_3D` without colours or custom
## data: twelve floats per instance, each basis row followed by one origin component.
static func _pack(transforms: Array[Transform3D]) -> PackedFloat32Array:
	var buffer := PackedFloat32Array()
	buffer.resize(transforms.size() * 12)
	var i := 0
	for t: Transform3D in transforms:
		buffer[i] = t.basis.x.x
		buffer[i + 1] = t.basis.y.x
		buffer[i + 2] = t.basis.z.x
		buffer[i + 3] = t.origin.x
		buffer[i + 4] = t.basis.x.y
		buffer[i + 5] = t.basis.y.y
		buffer[i + 6] = t.basis.z.y
		buffer[i + 7] = t.origin.y
		buffer[i + 8] = t.basis.x.z
		buffer[i + 9] = t.basis.y.z
		buffer[i + 10] = t.basis.z.z
		buffer[i + 11] = t.origin.z
		i += 12
	return buffer

## Whether the metre column standing at `top` carries blades: the ground block is undug `DIRT`
## under a grass cover class, and nothing stands on it.
##
## `top` is the stand height, so the ground block is the metre below it. `height_at` skips
## crops, tufts, trunks and water, which is why the metre above is read as a block rather than
## inferred from the height. Cover and the undug surface metre are read at the integer corner,
## the same coordinate the generator sampled when it wrote the column.
func grows_blades(world_x: int, world_z: int, top: float) -> bool:
	# The top solid metre of a smooth surface, not `floori(top) - 1`: the surface stands anywhere
	# inside a metre now, so those two differ whenever it is not a whole number.
	var ground_y := VoxelBlockCatalog.surface_of(top)
	return _grows(surface.samples, world_x, world_z, top,
		surface.block_at(Vector3i(world_x, ground_y, world_z)),
		surface.block_at(Vector3i(world_x, ground_y + 1, world_z)))

## `grows_blades` with the two blocks already read, so a worker can answer it from a bulk read.
static func _grows(samples: WorldSamples, world_x: int, world_z: int, top: float,
		ground: int, on_top: int) -> bool:
	if samples == null:
		return false
	if not VoxelBlockCatalog.grows_grass(samples.class_at(float(world_x), float(world_z))):
		return false
	# A column dug below the generated surface is bare ground, even though its material may still
	# be meadow: the skin metre went with the dig.
	if VoxelBlockCatalog.surface_of(top) != VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(samples, world_x, world_z)):
		return false
	# The meadow skin the terrain shader paints green on top; a pad (`FILL`) or a placed block is
	# a different material and carries no blades.
	return ground == VoxelBlockCatalog.GRASS and on_top == VoxelBlockCatalog.AIR

## Height change per metre across one column, against its east and south neighbours in the
## same read.
static func _slope(heights: PackedFloat32Array, index: int, stride: int) -> float:
	var here := heights[index]
	if not is_finite(here):
		return INF
	var east := heights[index + 1]
	var south := heights[index + stride]
	var slope := 0.0
	if is_finite(east):
		slope = maxf(slope, absf(east - here))
	if is_finite(south):
		slope = maxf(slope, absf(south - here))
	return slope
