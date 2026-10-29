class_name VoxelObjectGenerator
extends VoxelGeneratorScript
## The blocky layer over the smooth ground: trees, crops, tufts and bushes as real blocks that
## can be felled and cut, and the water of every sea, river and lake as `WATER` sources that the
## server's `VoxelWater` lets flow once something disturbs them.
##
## These stay blocks on purpose. A tree is three chops and one stump, a crop is one cut, and water
## moves a metre at a time; each of those is a per-metre fact the harvest protocol, the edit log
## and the flowing water already speak, and none of them is a surface. The ground they stand on is
## `VoxelWorldGenerator`'s distance field; this layer only reads its heights, through the same
## static `column_height()` the harvest layer and the drawn grass use.
##
## The layer is a `VoxelTerrain` with no offset, so voxel (x, y, z) here *is* the metre cube
## [x, x + 1) — the same metre the ground's voxel (x, y, z) is the centre of.
##
## Called on godot_voxel worker threads; read-only after `ground` is set.

const CHANNEL := VoxelWorldGenerator.CHANNEL
## Steepest ground a plant grows on, in metres of rise per metre. The ground is a smooth slope now,
## and a crop or a trunk on a bank steeper than 45 degrees reads as stuck to a wall.
const MAX_PLANT_SLOPE := 1.0
const TREE_CELL := VoxelWorldGenerator.TREE_CELL

## The ground generator this layer stands on. Set once by `VoxelWorldGenerator.objects()`.
var ground: VoxelWorldGenerator

func _get_used_channels_mask() -> int:
	return 1 << CHANNEL

func _generate_block(out_buffer: VoxelBuffer, origin_in_voxels: Vector3i, lod: int) -> void:
	out_buffer.fill(VoxelBlockCatalog.AIR, CHANNEL)
	if ground == null or not ground.is_configured() or lod != 0:
		return
	var size := out_buffer.get_size()
	_place_water(out_buffer, origin_in_voxels, size)
	# Walls before plants: a plant only fills an empty metre, so a wall is never overwritten.
	_place_ruins(out_buffer, origin_in_voxels, size)
	_place_trees(out_buffer, origin_in_voxels, size)
	_place_ground_cover(out_buffer, origin_in_voxels, size)

## Water from the dug bed up to the measured terrain, so it fills the hole it was dug into and its
## surface is flush with the land around it: full sources below, a partial still surface on top.
func _place_water(out_buffer: VoxelBuffer, origin: Vector3i, size: Vector3i) -> void:
	var samples := ground.samples
	for z in size.z:
		for x in size.x:
			var mx := origin.x + x
			var mz := origin.z + z
			if not ground.inside(float(mx) + 0.5, float(mz) + 0.5):
				continue
			var water := samples.water_column_at(float(mx) + 0.5, float(mz) + 0.5)
			if water.x >= 0.0:
				continue
			var bed := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(samples, mx, mz, water))
			var top := VoxelWorldGenerator.water_top(samples, mx, mz)
			# From the bed's own top metre, not the one above it: the ground is drawn by another
			# terrain, so this layer cannot cull a water face against it, and the water's underside
			# and its sides against a shallower neighbour were drawn through the surface as a
			# contour of bands. One metre into the bed puts every such face inside the ground.
			var low := maxi(bed, origin.y)
			var high := mini(top, origin.y + size.y - 1)
			if low > high:
				continue
			out_buffer.fill_area(VoxelBlockCatalog.WATER, Vector3i(x, low - origin.y, z),
				Vector3i(x + 1, high - origin.y + 1, z + 1), CHANNEL)
			# The top metre holds only as much water as the level reaches into it, so the surface
			# slopes between columns instead of stepping a metre where the level crosses one.
			if top == high and top >= low:
				out_buffer.set_voxel(VoxelWorldGenerator.water_top_block(samples, mx, mz),
					x, top - origin.y, z, CHANNEL)

## What is left standing of every building in this buffer: wall and rebar frame from the first
## empty metre above the ground (`VoxelWorldGenerator.remnant_at`). Nothing stands in water.
func _place_ruins(out_buffer: VoxelBuffer, origin: Vector3i, size: Vector3i) -> void:
	var samples := ground.samples
	for z in size.z:
		for x in size.x:
			var mx := origin.x + x
			var mz := origin.z + z
			var remnant := ground.remnant_at(mx, mz)
			if remnant.y <= 0:
				continue
			var water := samples.water_column_at(float(mx) + 0.5, float(mz) + 0.5)
			if water.x < 0.0:
				continue
			var base := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(samples, mx, mz, water)) + 1
			if base + remnant.y <= origin.y or base >= origin.y + size.y:
				continue
			for dy in remnant.y:
				_write(out_buffer, Vector3i(mx, base + dy, mz), remnant.x, origin, size)

## Trees are decided on a global 8 m grid and written only where they fall inside this buffer,
## so a trunk that straddles a chunk border is produced identically by both neighbours and
## never seams.
func _place_trees(out_buffer: VoxelBuffer, origin: Vector3i, size: Vector3i) -> void:
	var first := Vector2i(floori(float(origin.x) / TREE_CELL), floori(float(origin.z) / TREE_CELL))
	var last := Vector2i(floori(float(origin.x + size.x) / TREE_CELL), floori(float(origin.z + size.z) / TREE_CELL))
	for cz in range(first.y - 1, last.y + 1):
		for cx in range(first.x - 1, last.x + 1):
			_place_tree(out_buffer, Vector2i(cx, cz), origin, size)

## Where the tree of one 8 m cell stands, or `Vector2i(INVALID)` when the cell grows none. Static
## so the harvest layer resolves the same trunk without holding a generator: the decision reads
## only the cell, the land cover and the OSM water and ruins.
func tree_column(cell: Vector2i) -> Vector2i:
	var samples := ground.samples
	# Any land may carry a tree; the cover only sets how likely (`GROWTH`). The decision is made
	# on the 8 m cell centre only, so every column inside the cell makes the same call and a
	# tree cannot half-exist at a cell edge.
	var base := Vector2(cell) * TREE_CELL + Vector2.ONE * (TREE_CELL * 0.5)
	var cover := samples.class_at(base.x, base.y)
	var roll := VoxelBlockCatalog.roll(Vector3i(cell.x * 7 + 31, cell.y * 7 + 17, 0))
	if roll >= float(VoxelBlockCatalog.growth_of(cover).tree):
		return NO_TREE
	# Jitter stays inside the cell: a trunk that crossed into the neighbour's cell would
	# collide with that cell's own tree and break the "same tree from every chunk" guarantee.
	var at := base + Vector2(
		float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 11)) % 5) - 2.0,
		float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 23)) % 5) - 2.0)
	if not ground.inside(at.x, at.y):
		return NO_TREE
	# No trunk through a wreck, or standing in water.
	if samples.water_column_at(at.x, at.y).x < 0.0:
		return NO_TREE
	if ground.in_ruin(at.x, at.y):
		return NO_TREE
	# A tree on a road is the rare one that found a crack: three cells in four stay clear.
	if samples.road_at(at.x, at.y) >= 0 and VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 41)) % 4 != 0:
		return NO_TREE
	if steep(samples, floori(at.x), floori(at.y)):
		return NO_TREE
	return Vector2i(floori(at.x), floori(at.y))

const NO_TREE := Vector2i(-2147483648, -2147483648)

## Whether the ground at one column is too steep for a plant: the larger rise to its east and
## south neighbour, on the same column heights the ground is built from.
static func steep(samples: WorldSamples, x: int, z: int) -> bool:
	var here := VoxelWorldGenerator.column_height(samples, x, z)
	return absf(VoxelWorldGenerator.column_height(samples, x + 1, z) - here) > MAX_PLANT_SLOPE \
		or absf(VoxelWorldGenerator.column_height(samples, x, z + 1) - here) > MAX_PLANT_SLOPE

func _place_tree(out_buffer: VoxelBuffer, cell: Vector2i, origin: Vector3i, size: Vector3i) -> void:
	var column := tree_column(cell)
	if column == NO_TREE:
		return
	# The trunk starts on the first empty metre above the ground and its foot reaches half a
	# metre into the slope, so it stands on the smooth surface rather than hovering over it.
	var base := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(ground.samples, column.x, column.y)) + 1
	var trunk := VoxelBlockCatalog.trunk_height(column)
	# Trunk first, crown second, and the crown only fills empty metres: `_write` for the
	# trunk makes it solid, so the canopy can never eat the top of the trunk.
	for dy in range(0, trunk):
		_write(out_buffer, Vector3i(column.x, base + dy, column.y), VoxelBlockCatalog.TRUNK, origin, size)
	# A squashed crown reads as a canopy at one voxel per metre without a full sphere of leaves.
	for dy in range(maxi(0, trunk - 2), trunk + 3):
		var radius := 2 if dy < trunk else 1
		for dz in range(-radius, radius + 1):
			for dx in range(-radius, radius + 1):
				if absi(dx) == radius and absi(dz) == radius: continue
				if dy >= trunk and absi(dx) + absi(dz) > radius + 1: continue
				_write_if_empty(out_buffer, Vector3i(column.x + dx, base + dy, column.y + dz),
					VoxelBlockCatalog.LEAVES, origin, size)

## Crops, tufts and bushes stand on the first empty metre above the ground, so harvesting is a
## single dig.
##
## One roll per metre, split into back-to-back ranges `[crop | tuft | bush | nothing]` sized by
## the cover's `GROWTH` entry, so a metre carries at most one of them and the cover only moves
## the range borders: a field is mostly crop, a meadow mostly tuft, and either may hold the
## other.
func _place_ground_cover(out_buffer: VoxelBuffer, origin: Vector3i, size: Vector3i) -> void:
	var samples := ground.samples
	for z in size.z:
		var mz := origin.z + z
		for x in size.x:
			var mx := origin.x + x
			if not ground.inside(float(mx) + 0.5, float(mz) + 0.5):
				continue
			var water := samples.water_column_at(float(mx) + 0.5, float(mz) + 0.5)
			if water.x < 0.0:
				continue
			var y := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(samples, mx, mz, water)) + 1
			if y < origin.y or y >= origin.y + size.y:
				continue
			var block := ground_cover_at(mx, mz, y, water)
			if block == VoxelBlockCatalog.AIR or steep(samples, mx, mz):
				continue
			_write_if_empty(out_buffer, Vector3i(mx, y, mz), block, origin, size)

## The plant one metre grows at its first empty metre `y`, or `AIR`.
func ground_cover_at(mx: int, mz: int, y: int, water: Vector3) -> int:
	var samples := ground.samples
	var cover := samples.class_at(float(mx), float(mz))
	var roll := VoxelBlockCatalog.roll(Vector3i(mx, y, mz))
	# Pavement grows no crops or tufts; the odd shrub pushes up through a crack.
	if samples.road_at(float(mx) + 0.5, float(mz) + 0.5) >= 0:
		return VoxelBlockCatalog.BUSH if roll < 0.03 else VoxelBlockCatalog.AIR
	var share := VoxelBlockCatalog.growth_of(cover)
	var crop := float(share.crop)
	var tuft := crop + float(share.tuft)
	var bush := tuft + float(share.bush)
	if roll < crop:
		# Rice within 12 m of open water, wheat on drier ground. Proximity to water is a better
		# paddy proxy than elevation, and the signed distance is already sampled.
		return VoxelBlockCatalog.CROP_RICE if water.x < 12.0 else VoxelBlockCatalog.CROP_WHEAT
	if roll < tuft:
		return VoxelBlockCatalog.GRASS_TUFT
	if roll < bush:
		return VoxelBlockCatalog.BUSH
	return VoxelBlockCatalog.AIR

func _write(out_buffer: VoxelBuffer, at: Vector3i, block: int, origin: Vector3i, size: Vector3i) -> void:
	var local := at - origin
	if local.x < 0 or local.y < 0 or local.z < 0 or local.x >= size.x or local.y >= size.y or local.z >= size.z:
		return
	out_buffer.set_voxel(block, local.x, local.y, local.z, CHANNEL)

func _write_if_empty(out_buffer: VoxelBuffer, at: Vector3i, block: int, origin: Vector3i, size: Vector3i) -> void:
	var local := at - origin
	if local.x < 0 or local.y < 0 or local.z < 0 or local.x >= size.x or local.y >= size.y or local.z >= size.z:
		return
	if out_buffer.get_voxel(local.x, local.y, local.z, CHANNEL) == VoxelBlockCatalog.AIR:
		out_buffer.set_voxel(block, local.x, local.y, local.z, CHANNEL)
