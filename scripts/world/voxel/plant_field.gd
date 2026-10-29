class_name PlantField
extends Node3D
## The drawn plants: every tree, crop, tuft, bush and stump of the object layer, standing on the
## smooth ground's real surface instead of on the floor of the metre their block occupies.
##
## ## Why the blocks are not drawn
##
## A plant is a block on the object layer, and that stays: the block is what the crosshair hits,
## what a trunk collides with, what the harvest layer fells, what the edit log syncs and what the
## server reasons about without drawing anything. But a block model can only sit on its metre's
## floor, while the ground is a signed distance field whose surface stands anywhere inside a
## metre — up to half a metre above or below that floor — so plants hung over the downhill side
## of every slope. The blocks therefore wear an invisible mesh (`VoxelBlockLibrary`), and this
## field draws the same models where the ground actually is.
##
## This is the job godot_voxel's `VoxelInstancer` does for smooth terrain, with one difference
## that rules the instancer out: the instancer decides by itself where things grow, on meshes the
## server never builds. Here the blocks decide, on both ends, and this only draws them.
##
## ## How a plant finds the ground
##
## Every plant is lifted or lowered by the gap between the ground's surface at its *anchor*
## column and the floor of the lowest plant block standing there. A crop, a tuft, a bush or a stump
## is its own anchor. A trunk and its whole crown share the trunk's column, so a tree moves as one
## piece; leaves find their trunk among the columns within the canopy radius, and fall back to
## their own column once the trunk has been felled.
##
## ## Streaming
##
## The same tiles as `GrassField`: built near the focus first, on worker threads, one bulk copy of
## both layers per tile, and the old tile kept on screen until its replacement lands. Every edit
## reaches `invalidate_at()` through `VoxelWorldNode`, which is the one gate every write passes.

const Vegetation = preload("res://scripts/world/voxel/voxel_block_vegetation.gd")

## Metres per tile.
const TILE := 24
## Tiles kept around the focus in each direction. Five covers the 144 m readable radius, which is
## as far as the blocks used to be drawn.
const RADIUS := 5
## Columns read past each side of a tile, so a leaf at the tile's edge can find a trunk standing in
## the next tile.
const MARGIN := 2
## Canopy radius the generator writes around a trunk (`VoxelObjectGenerator._place_tree`).
const CANOPY := 2
## Read band around the tile's natural surface, in metres. Above: a seven-metre trunk and the
## crown over it. Below: room to find ground a little lower than the natural surface.
const BAND_BELOW := 6
const BAND_ABOVE := 14
## The ground is read in a narrower band than the plants: only the surface under them matters, and
## the copy is most of a tile's cost (measured 12 to 98 ms per layer for the full band).
const GROUND_BELOW := 3
const GROUND_ABOVE := 3
## Furthest a plant is moved to meet the ground. A plant whose ground is further off than this
## has lost its ground, and the dig that took it also removed the plant (`VoxelWorldNode.carve`);
## this only bounds what a stale tile can show in between.
const MAX_LIFT := 1.0
const MAX_JOBS := 4
const RETRY_MSEC := 400

## Plant ids this field draws. A plant that is not here, or whose model failed to load, is drawn
## by the blocky mesher as before.
const PLANTS := [VoxelBlockCatalog.TRUNK, VoxelBlockCatalog.LEAVES, VoxelBlockCatalog.CROP_WHEAT,
	VoxelBlockCatalog.CROP_RICE, VoxelBlockCatalog.STUMP, VoxelBlockCatalog.BUSH,
	VoxelBlockCatalog.GRASS_TUFT]
## Plants whose column is the anchor of a tree.
const TREE_BASE := [VoxelBlockCatalog.TRUNK, VoxelBlockCatalog.STUMP]

var terrain: VoxelWorldNode
## `{id: ArrayMesh}`: the drawn model of every plant.
var meshes: Dictionary = {}
## Streamed centre. Falls back to the terrain's streaming centre.
var focus: Callable
var tiles: Dictionary = {}
var last_tile := Vector2i(-99999, -99999)
var _counted: Dictionary = {}
var _instances := 0
var _jobs: Dictionary = {}
var _tasks: Dictionary = {}
var _stamp := 0
var _dirty_at: Dictionary = {}
var _retry_at: Dictionary = {}
var _order: Array[Vector2i] = []

func _ready() -> void:
	name = "PlantField"
	add_to_group("plant_field")
	for dz in range(-RADIUS, RADIUS + 1):
		for dx in range(-RADIUS, RADIUS + 1):
			_order.append(Vector2i(dx, dz))
	_order.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.length_squared() < b.length_squared())

func _exit_tree() -> void:
	for key: Vector2i in _tasks:
		WorkerThreadPool.wait_for_task_completion(_tasks[key])
	_tasks.clear()
	_jobs.clear()

func stats() -> Dictionary:
	return {"tiles": tiles.size(), "instances": _instances, "jobs": _jobs.size()}

## Read again every tile a change at these metres can move a plant in: the tiles within the canopy
## radius, because a leaf takes its height from a trunk up to two metres away.
func invalidate_at(positions: Array) -> void:
	if positions.is_empty():
		return
	_stamp += 1
	for at: Vector3i in positions:
		for dz in [-CANOPY, CANOPY]:
			for dx in [-CANOPY, CANOPY]:
				_dirty_at[Vector2i(floori(float(at.x + dx) / TILE), floori(float(at.z + dz) / TILE))] = _stamp

func invalidate() -> void:
	_stamp += 1
	for key: Vector2i in tiles:
		_dirty_at[key] = _stamp

## True when every tile in range is built from the current world and nothing is in flight.
func settled() -> bool:
	if _order.is_empty() or not _jobs.is_empty():
		return false
	for offset: Vector2i in _order:
		var key := last_tile + offset
		if not tiles.has(key) or _dirty_at.has(key):
			return false
	return true

func _process(_delta: float) -> void:
	if terrain == null or terrain.ground_generator == null:
		return
	var center: Vector3 = focus.call() if focus.is_valid() else terrain.follow_point
	var tile := Vector2i(floori(center.x / TILE), floori(center.z / TILE))
	if tile != last_tile:
		last_tile = tile
		for key: Vector2i in tiles.keys():
			if not _in_range(key):
				_drop(key)
		for table: Dictionary in [_retry_at, _dirty_at]:
			for key: Vector2i in table.keys():
				if not _in_range(key):
					table.erase(key)
	_collect()
	_dispatch()

func _in_range(key: Vector2i) -> bool:
	return absi(key.x - last_tile.x) <= RADIUS and absi(key.y - last_tile.y) <= RADIUS

func _drop(key: Vector2i) -> void:
	_instances -= int(_counted.get(key, 0))
	_counted.erase(key)
	(tiles[key] as Node).queue_free()
	tiles.erase(key)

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
		_place(key, job.buffers)
		if int(_dirty_at.get(key, -1)) <= int(job.stamp):
			_dirty_at.erase(key)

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
		if _outside(key):
			# Past the block's edge there is no world and nothing grows: an empty tile, so the
			# field can still report itself settled at the map's border.
			_place(key, {})
			_dirty_at.erase(key)
			continue
		if not _streamed(key):
			_retry_at[key] = now + RETRY_MSEC
			continue
		_retry_at.erase(key)
		var samples := terrain.ground_generator.samples
		var origin := key * TILE - Vector2i.ONE * MARGIN
		var size := Vector2i.ONE * (TILE + 2 * MARGIN)
		var band := _band(samples, origin, size)
		var job := {"key": key, "stamp": _stamp, "reader": terrain.reader(), "origin": origin,
			"size": size, "band": band,
			"ground_band": Vector2i(band.x + BAND_BELOW - GROUND_BELOW, band.y - BAND_ABOVE + GROUND_ABOVE),
			"complete": false, "buffers": {}}
		_jobs[key] = job
		_tasks[key] = WorkerThreadPool.add_task(_read_tile.bind(job), false, "PlantField tile")

## Whether a tile lies wholly outside the block.
func _outside(key: Vector2i) -> bool:
	var extent := terrain.ground_generator.samples.extent_m
	return key.x * TILE >= extent.x or key.y * TILE >= extent.y or (key.x + 1) * TILE <= 0 or (key.y + 1) * TILE <= 0

## Whether both layers hold the tile, one probe per 8 m at the natural surface. Probes past the
## block's edge are skipped: nothing is ever streamed there.
func _streamed(key: Vector2i) -> bool:
	var samples := terrain.ground_generator.samples
	for pz in range(0, TILE + 1, 8):
		for px in range(0, TILE + 1, 8):
			var x := float(key.x * TILE + px) + 0.5
			var z := float(key.y * TILE + pz) + 0.5
			if x < 0.0 or z < 0.0 or x >= samples.extent_m.x or z >= samples.extent_m.y:
				continue
			if not terrain.loaded(Vector3(x, VoxelWorldGenerator.column_height(samples, floori(x), floori(z)), z)):
				return false
	return true

## Read band, from a sparse sample of the natural surface: plants stand on it, and edits that move
## it by more than `BAND_BELOW` also uproot what stood there.
static func _band(samples: WorldSamples, origin: Vector2i, size: Vector2i) -> Vector2i:
	var lowest := INF
	var highest := -INF
	for z in range(0, size.y + 1, 4):
		for x in range(0, size.x + 1, 4):
			var height := VoxelWorldGenerator.column_height(samples, origin.x + mini(x, size.x - 1), origin.y + mini(z, size.y - 1))
			lowest = minf(lowest, height)
			highest = maxf(highest, height)
	return Vector2i(floori(lowest) - BAND_BELOW, ceili(highest) + BAND_ABOVE)

## Worker side of one tile: copy both layers once, then place every plant from the copies.
static func _read_tile(job: Dictionary) -> void:
	var reader: Array = job.reader
	var ground_tool: VoxelTool = reader[0]
	var object_tool: VoxelTool = reader[1]
	var voxel_format: VoxelFormat = reader[2]
	if ground_tool == null or object_tool == null or voxel_format == null:
		return
	var origin: Vector2i = job.origin
	var size: Vector2i = job.size
	var band: Vector2i = job.band
	var ground_band: Vector2i = job.ground_band
	var start := Vector3i(origin.x, band.x, origin.y)
	var ground_box := voxel_format.create_buffer(Vector3i(size.x, ground_band.y - ground_band.x, size.y))
	ground_tool.copy(Vector3i(origin.x, ground_band.x, origin.y), ground_box, 1 << VoxelWorldGenerator.SDF_CHANNEL)
	var object_box := VoxelBuffer.new()
	object_box.create(size.x, band.y - band.x, size.y)
	object_tool.copy(start, object_box, 1 << VoxelWorldGenerator.CHANNEL)
	var placed := place(ground_box, ground_band.x, object_box, start, MARGIN, TILE)
	var buffers := {}
	for id: int in placed:
		buffers[id] = _pack(placed[id], VoxelBlockCatalog.color_of(id))
	job.buffers = buffers
	job.complete = true

## Transforms and one colour in the layout `MultiMesh.buffer` takes for `TRANSFORM_3D` with
## colours: twelve floats of basis rows and origin, then four of colour, per instance. Packed on
## the worker so the main thread hands the whole tile over in one assignment per plant id.
static func _pack(transforms: Array[Transform3D], tint: Color) -> PackedFloat32Array:
	var buffer := PackedFloat32Array()
	buffer.resize(transforms.size() * 16)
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
		buffer[i + 12] = tint.r
		buffer[i + 13] = tint.g
		buffer[i + 14] = tint.b
		buffer[i + 15] = tint.a
		i += 16
	return buffer

## Where every plant in the inner `tile` x `tile` columns of two copies stands, as
## `{id: Array[Transform3D]}` in world metres. `start` is the world metre of the object copy's
## first voxel and `ground_y` the world metre of the ground copy's first layer (it is read in a
## narrower band); `margin` columns on each side are read only to find trunks. Pure, so a test can run it
## on hand-made buffers.
##
## Worker time is the whole cost of the field, so this reads the object copy as raw bytes (16-bit
## ids, ZXY order: `y + sy * (x + sx * z)`) instead of one `get_voxel` call per voxel — measured
## 30 to 230 ms a tile that way — and reads the ground only in the columns a plant is anchored to.
static func place(ground_box: VoxelBuffer, ground_y: int, object_box: VoxelBuffer, start: Vector3i,
		margin: int, tile: int) -> Dictionary:
	var placed: Dictionary = {}
	if object_box.is_uniform(VoxelWorldGenerator.CHANNEL) 			and object_box.get_voxel(0, 0, 0, VoxelWorldGenerator.CHANNEL) == VoxelBlockCatalog.AIR:
		return placed
	var size := object_box.get_size()
	var bytes := object_box.get_channel_as_byte_array(VoxelWorldGenerator.CHANNEL)
	var wide := bytes.size() >= size.x * size.y * size.z * 2
	var plant := _plant_table()
	var columns := size.x * size.z
	var bases := PackedInt32Array()
	var trunks := PackedByteArray()
	bases.resize(columns)
	bases.fill(-1)
	trunks.resize(columns)
	# The lowest plant block in each column is what stands on the ground.
	for z in size.z:
		for x in size.x:
			var first := size.y * (x + size.x * z)
			for y in size.y:
				var block := _id_at(bytes, first + y, wide)
				# Leaves hang from a trunk; they are never what stands on the ground.
				if block < 256 and plant[block] == 1 and block != VoxelBlockCatalog.LEAVES:
					bases[x + z * size.x] = y
					trunks[x + z * size.x] = 1 if block in TREE_BASE else 0
					break
	var tops := {}
	for z in range(margin, mini(margin + tile, size.z)):
		for x in range(margin, mini(margin + tile, size.x)):
			var first := size.y * (x + size.x * z)
			for y in size.y:
				var block := _id_at(bytes, first + y, wide)
				if block >= 256 or plant[block] == 0:
					continue
				var anchor := x + z * size.x
				if block == VoxelBlockCatalog.LEAVES:
					anchor = _trunk_near(trunks, size, x, z, anchor)
				var lift := 0.0
				if bases[anchor] >= 0:
					if not tops.has(anchor):
						tops[anchor] = _ground_top(ground_box, anchor % size.x, anchor / size.x, ground_box.get_size().y, ground_y)
					var top: float = tops[anchor]
					if is_finite(top):
						lift = clampf(top - float(start.y + bases[anchor]), -MAX_LIFT, MAX_LIFT)
				var at := Vector3(start.x + x, float(start.y + y) + lift, start.z + z)
				if not placed.has(block):
					placed[block] = [] as Array[Transform3D]
				(placed[block] as Array[Transform3D]).append(Transform3D(Basis.IDENTITY, at))
	return placed

## One id from a raw channel: 16-bit little-endian, or 8-bit for a buffer created that way.
static func _id_at(bytes: PackedByteArray, index: int, wide: bool) -> int:
	if wide:
		return bytes[index * 2] | (bytes[index * 2 + 1] << 8)
	return bytes[index]

## `1` at every plant id: a byte lookup is what keeps the scan loop cheap.
static func _plant_table() -> PackedByteArray:
	var table := PackedByteArray()
	table.resize(256)
	for id: int in PLANTS:
		table[id] = 1
	return table

## The nearest trunk column within the canopy radius, or `own` when none stands there any more.
static func _trunk_near(trunks: PackedByteArray, size: Vector3i, x: int, z: int, own: int) -> int:
	var best := own
	var best_distance := 1 << 30
	for dz in range(-CANOPY, CANOPY + 1):
		for dx in range(-CANOPY, CANOPY + 1):
			var cx := x + dx
			var cz := z + dz
			if cx < 0 or cz < 0 or cx >= size.x or cz >= size.z:
				continue
			var index := cx + cz * size.x
			if trunks[index] == 0:
				continue
			var distance := dx * dx + dz * dz
			if distance < best_distance:
				best_distance = distance
				best = index
	return best

## Height of the smooth ground in one column of a copy, or `-INF`: the crossing between the highest
## voxel inside the ground and the open one above it, the same rule `VoxelWorldNode.ground_top`
## reads the live world with.
static func _ground_top(ground_box: VoxelBuffer, x: int, z: int, span: int, base_y: int) -> float:
	var y := span - 1
	while y >= 0 and ground_box.get_voxel_f(x, y, z, VoxelWorldGenerator.SDF_CHANNEL) >= 0.0:
		y -= 1
	if y < 0:
		return -INF
	var inside := ground_box.get_voxel_f(x, y, z, VoxelWorldGenerator.SDF_CHANNEL)
	var outside := inside
	if y + 1 < span:
		outside = ground_box.get_voxel_f(x, y + 1, z, VoxelWorldGenerator.SDF_CHANNEL)
	var gap := outside - inside
	var fraction := 0.5 if gap <= 0.0001 else clampf(-inside / gap, 0.0, 1.0)
	return float(base_y + y) + 0.5 + fraction

## A finished tile into the scene: one `MultiMeshInstance3D` per plant id, each filled with one
## buffer assignment.
func _place(key: Vector2i, buffers: Dictionary) -> void:
	if tiles.has(key):
		_drop(key)
	var root := Node3D.new()
	root.name = "Plants_%d_%d" % [key.x, key.y]
	add_child(root)
	tiles[key] = root
	var count := 0
	for id: int in buffers:
		var mesh: Mesh = meshes.get(id)
		var buffer: PackedFloat32Array = buffers[id]
		if mesh == null or buffer.is_empty():
			continue
		var multimesh := MultiMesh.new()
		multimesh.transform_format = MultiMesh.TRANSFORM_3D
		# The blocky mesher wrote each model's catalog colour into its vertices; the instance
		# colour is the same multiplier here.
		multimesh.use_colors = true
		multimesh.mesh = mesh
		multimesh.instance_count = buffer.size() / 16
		multimesh.buffer = buffer
		var drawn := MultiMeshInstance3D.new()
		drawn.multimesh = multimesh
		root.add_child(drawn)
		count += multimesh.instance_count
	_counted[key] = count
	_instances += count
