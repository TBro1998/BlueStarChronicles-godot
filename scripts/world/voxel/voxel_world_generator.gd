class_name VoxelWorldGenerator
extends VoxelGeneratorScript
## Turns one OSM block into 1 m voxels: a dirt-over-stone column per horizontal metre, the
## ruin body of every former building pushed UNDER the ground as excavatable building scrap,
## and vegetation as real blocks that can be mined. The terrain is nothing else: bedrock,
## dirt, stone and scrap (`VoxelBlockCatalog.TERRAIN`). Land cover only weights the plants.
##
## One voxel is one cubic metre, so voxel (x, y, z) occupies the metre cube whose lower
## corner is at (x, y, z). Voxel Y is therefore a height in metres, which keeps every
## conversion back to WorldSamples coordinates trivial.
##
## Called on godot_voxel worker threads. After `configure()` every field is read-only, so
## blocks can generate concurrently; nothing here mutates shared state during generation.

## Mirrors VoxelStreamChannel.ID used by the terrain. Channel 0 carries the block id.
const CHANNEL := 0

## Identity string written into inspection reports. Bumped when the mapping from OSM data to
## blocks changes, because a report that names a different generator describes a different
## world even when the OSM revisions match.
##
## v2: the surface metre is now `floori` everywhere instead of `roundi` in the terrain path
## and `floori` in the vegetation path. Roughly half the columns of the Shanghai block moved
## their top metre by one, crops started appearing where they were silently swallowed, and
## tree trunks stopped losing their base metre. Ore veins and tree jitter also switched from
## `hash()` to a project-owned hash, so every vein and tree is in a new place.
##
## Existing archives stay readable: a saved block stores *absolute* block values for the
## metres a player changed, not deltas against the generator. A changed baseline turns some
## stored entries into no-ops and leaves the rest correct, which is why this bump does not
## need a migration.
##
## v3: a crop is no longer drawn as a solid cube but as a modelled bundle of stems, so the
## cropland fraction dropped from 0.55 to 0.42 to leave air between the bundles, and a grass
## plain may now carry a cuttable `GRASS_TUFT`. Both change what the generator writes, which is
## the save baseline: an archive written under v2 still loads (absolute values per changed
## metre, as with v2), but its untouched stretches describe a different, older field.
##
## v4: cropland fraction cut to a tenth (0.42 to 0.042); wheat and rice read as a crowded
## carpet rather than plants standing in a field. Same baseline caveat as v3.
##
## v5: terrain is only bedrock, dirt, stone and building scrap. Every surface is `DIRT` (grass,
## compacted street, clay, snow and the sand of water beds are gone), the gravel band and the
## ore veins are stone, and a ruin body no longer ends in an ore seam. Land cover stopped
## allowing or forbidding plants and only weights them (`VoxelBlockCatalog.GROWTH`), so every
## tree, crop, tuft and bush roll is evaluated against new limits. Same baseline caveat as v3.
##
## v6: a bank along every shore (`BANK_REACH`). The solved water surface stands above the
## OSM ground beside it almost everywhere in this block — measured 5.36 m water against 3.66 m
## of dry land at the first shore found — which only held while water was a drawn plane. Water
## that flows would pour over every such shore the first time anything near it changed, so the
## dry metres next to water are raised to the water's top metre. Same baseline caveat as v3.
const VERSION := "voxel-osm-1m-v6"

## Depth of the deepest diggable metre and the highest metre anything is written to. Defined
## in `voxel_block_catalog.gd` so the reducer can bound coordinates without loading this file
## (this one extends `VoxelGeneratorScript`, so it needs the godot_voxel extension).
const MIN_Y := VoxelBlockCatalog.MIN_Y
const SCAN_CEILING := VoxelBlockCatalog.SCAN_CEILING
## One pass of `samples` is used for every voxel; coarse levels therefore read the same
## height field instead of a separate simplified one.
const TREE_CELL := 8
## Dry metres closer to water than this (by the solution's signed distance, so diagonals count)
## stand at least as high as the water's top metre: a one-metre bank that holds the water in
## place when something next to it changes. 1.5 m reaches the diagonal neighbour of a wet metre,
## which a shoreline staircase would otherwise leak through.
const BANK_REACH := 1.5
## Plant chances per land cover live in `VoxelBlockCatalog.GROWTH`. Cropland's crop chance
## there is 0.1: it was 0.55 when a crop drew as a solid cube and the field had to read as a
## filled area, then 0.42 for a modelled bundle of stems, which still read as too dense in play.

var samples: WorldSamples
var error := ""

## Ruin bodies bucketed by 32 m chunk: {Vector2i: [site]}. Built once in configure().
var _ruins_by_chunk: Dictionary = {}
var _configured := false

func _get_used_channels_mask() -> int:
	return 1 << CHANNEL

func configure(source: WorldSamples) -> Error:
	if _configured:
		return ERR_ALREADY_IN_USE
	if source == null or source.extent_m.x <= 0.0 or source.extent_m.y <= 0.0:
		return ERR_UNCONFIGURED
	error = ""
	samples = source
	_index_ruins()
	_configured = true
	return OK

## Every ruin becomes a buried body sized from its OSM footprint. Bucketing by the same
## 32 m stride the terrain meshes at keeps the per-voxel lookup to one dictionary hit.
func _index_ruins() -> void:
	for id: String in samples.ruins:
		var ruin: Dictionary = samples.ruins[id]
		var center := Vector2(ruin.position[0], ruin.position[1])
		var half := Vector2(2.5, 2.0)
		var axis := Vector2.RIGHT
		var tone := "residential"
		var height := 6.0
		if ruin.get("footprint") is Dictionary:
			var footprint: Dictionary = ruin.footprint
			center = Vector2(footprint.center[0], footprint.center[1])
			half = Vector2(footprint.size[0], footprint.size[1]) * 0.5
			axis = Vector2.from_angle(float(footprint.angle))
		if ruin.has("height") and ruin.height != null:
			height = float(ruin.height)
		else:
			# OSM height tags are almost always absent in this block, so derive the former
			# storey count from the footprint area instead of using one flat default.
			# sqrt(area) / 12 approximates a typical block depth and reads as storeys.
			height = clampf(sqrt(maxf(half.x * half.y, 1.0)) * 2.0, 4.0, 30.0)
		if ruin.has("building"):
			tone = _tone(str(ruin.building))
		half = half.clamp(Vector2.ONE * 1.5, Vector2.ONE * 80.0)
		# A taller building leaves a deeper wreck, but the body stays diggable: capping at
		# 12 m keeps every footprint a salvageable pocket instead of a bottomless shaft.
		var depth := clampi(int(round(2.0 + height * 0.4)), 2, 12)
		var site := {"id": id, "center": center, "half": half, "axis": axis,
			"depth": depth, "tone": tone, "height": height}
		var reach := half.length() + 1.0
		for cz in range(floori((center.y - reach) / 32.0), floori((center.y + reach) / 32.0) + 1):
			for cx in range(floori((center.x - reach) / 32.0), floori((center.x + reach) / 32.0) + 1):
				var key := Vector2i(cx, cz)
				if not _ruins_by_chunk.has(key):
					_ruins_by_chunk[key] = []
				_ruins_by_chunk[key].append(site)

static func _tone(building: String) -> String:
	const BLOCKS := ["apartments", "commercial", "office", "retail", "school", "hospital",
		"university", "public", "civic", "hotel", "government", "college", "train_station",
		"transportation", "dormitory"]
	const INDUSTRIAL := ["industrial", "warehouse", "factory", "manufacture", "hangar", "barn",
		"farm_auxiliary", "garage", "garages", "greenhouse", "service", "storage_tank", "silo"]
	const MINOR := ["hut", "cabin", "kiosk", "roof", "shelter", "toilets", "bunker", "shed",
		"ruins", "collapsed", "construction"]
	if building in BLOCKS: return "block"
	if building in INDUSTRIAL: return "industrial"
	if building in MINOR: return "minor"
	return "residential"

func _generate_block(out_buffer: VoxelBuffer, origin_in_voxels: Vector3i, lod: int) -> void:
	if not _configured:
		out_buffer.clear()
		return
	var size := out_buffer.get_size()
	var step := 1 << lod
	# Voxel size doubles per LOD level, so the block origin is expressed in those coarser
	# voxels; world metres are (origin + local) * step.
	var origin_x := origin_in_voxels.x * step
	var origin_y := origin_in_voxels.y * step
	var origin_z := origin_in_voxels.z * step
	for z in size.z:
		var world_z := float(origin_z + z * step)
		for x in size.x:
			_fill_column(out_buffer, x, z, float(origin_x + x * step), world_z,
				origin_y, size.y, step)
	# Vegetation is placed at full resolution only. At coarser LOD levels the world
	# coordinate of a tree computed from (origin + local) * step lands in a different
	# local cell, so _write would either skip every tree voxel or place it offset.
	# The soil column above is still written correctly, so a coarse block is treeless
	# rather than misplaced.
	if lod == 0:
		_place_vegetation(out_buffer, origin_x, origin_y, origin_z, size, step)

## Writes one metre column top-down. `base_y` is the first voxel of the buffer in metres.
func _fill_column(out_buffer: VoxelBuffer, lx: int, lz: int, world_x: float, world_z: float,
		base_y: int, height: int, step: int) -> void:
	if not _inside(world_x, world_z):
		# Outside the block there is no world: bedrock walls stop a player walking out.
		for y in height:
			out_buffer.set_voxel(VoxelBlockCatalog.BEDROCK, lx, y, lz, CHANNEL)
		return
	var water := samples.water_column_at(world_x, world_z)
	var wet := water.x < 0.0
	var surface := bank_surface(world_x, world_z, water)
	var water_top := floori(water.y) if wet else MIN_Y - 1
	var ruin := _find_ruin_site(world_x, world_z)
	for y in height:
		out_buffer.set_voxel(_block_at(base_y + y * step, surface, wet, water_top, ruin),
			lx, y, lz, CHANNEL)

## The single source of truth for what sits at one metre coordinate. Everything else in
## this file decides *where* to ask; this decides the answer.
##
## Four metres of dirt over stone, everywhere, under a lake as much as under a field: the land
## cover only weights what grows on top (`_place_vegetation`). The one exception to that
## layering is the buried building scrap of a ruin.
func _block_at(world_y: int, surface: int, wet: bool, water_top: int, ruin: Dictionary) -> int:
	if world_y < MIN_Y:
		return VoxelBlockCatalog.BEDROCK
	# Water sits above the carved bed; never overwrite the soil column with it.
	if wet and world_y > surface and world_y <= water_top:
		return VoxelBlockCatalog.WATER
	if world_y > surface:
		return VoxelBlockCatalog.AIR
	var depth_below := surface - world_y
	# Buried ruin body: the wreck occupies the volume under the old footprint, starting two
	# metres down. The soil skin above it is what keeps a walkable street surface while the
	# salvage volume stays underground until the player digs into it.
	if not ruin.is_empty() and depth_below >= 2:
		var body_depth := depth_below - 1
		if body_depth <= int(ruin.depth):
			return VoxelBlockCatalog.ruin_block(str(ruin.tone), body_depth)
	if depth_below <= 3:
		return VoxelBlockCatalog.DIRT
	return VoxelBlockCatalog.STONE

## The top metre of one column: the OSM surface, raised to the water's top metre where the
## column is dry and borders water (`BANK_REACH`). Public because anything that predicts the
## generated surface (the drawn grass, a test) must agree with the bank.
func bank_surface(world_x: float, world_z: float, water := Vector3.INF) -> int:
	var surface := VoxelBlockCatalog.surface_of(samples.ground_at(world_x, world_z))
	if water == Vector3.INF:
		water = samples.water_column_at(world_x, world_z)
	if water.x >= 0.0 and water.x < BANK_REACH:
		surface = maxi(surface, floori(water.y))
	return surface

## Raw site record for the OSM footprint that contains (world_x, world_z), or {}.
## Shared by the column fill and `ruin_id_at`, so both answer from one OBB walk.
func _find_ruin_site(world_x: float, world_z: float) -> Dictionary:
	var key := Vector2i(floori(world_x / 32.0), floori(world_z / 32.0))
	var at := Vector2(world_x, world_z)
	for site: Dictionary in _ruins_by_chunk.get(key, []):
		var d: Vector2 = at - (site.center as Vector2)
		var axis: Vector2 = site.axis
		var q := Vector2(absf(d.dot(axis)), absf(d.dot(Vector2(-axis.y, axis.x)))) - (site.half as Vector2)
		if q.x > 0.0 or q.y > 0.0:
			continue
		return site
	return {}

## Which OSM building's body owns one metre, or `""` outside every footprint.
##
## The generator knows this while it writes; the reducer needs the same answer later, when a
## mined block has to be charged against the wreck it came out of. Rather than storing a
## per-metre map (there are millions of metres) this asks the same bucketed footprints the
## generator used, so the answer cannot drift from the blocks: both read `_ruins_by_chunk`,
## which is built once in `configure()` from the immutable `WorldSamples`.
##
## Cheap enough for one call per accepted swing, and never called per voxel.
func ruin_id_at(world_x: float, world_z: float, surface: int) -> String:
	if not _configured:
		return ""
	var site := _find_ruin_site(world_x, world_z)
	return str(site.id) if not site.is_empty() else ""

## Trunks, crowns, crops and bushes as real blocks. Trees are decided on a global 8 m grid
## and written only where they fall inside this buffer, so a trunk that straddles a chunk
## border is produced identically by both neighbours and never seams.
func _place_vegetation(out_buffer: VoxelBuffer, origin_x: int, origin_y: int, origin_z: int,
		size: Vector3i, step: int) -> void:
	var first := Vector2i(floori(float(origin_x) / TREE_CELL), floori(float(origin_z) / TREE_CELL))
	var last := Vector2i(floori(float(origin_x + size.x * step) / TREE_CELL),
		floori(float(origin_z + size.z * step) / TREE_CELL))
	for cz in range(first.y, last.y + 1):
		for cx in range(first.x, last.x + 1):
			_place_tree(out_buffer, Vector2i(cx, cz), origin_x, origin_y, origin_z, size, step)
	_place_ground_cover(out_buffer, origin_x, origin_z, origin_y, size, step)

func _place_tree(out_buffer: VoxelBuffer, cell: Vector2i, origin_x: int, origin_y: int,
		origin_z: int, size: Vector3i, step: int) -> void:
	# Any land may carry a tree; the cover only sets how likely (`GROWTH`). The decision is made
	# on the 8 m cell centre only, so every column inside the cell makes the same call and a
	# tree cannot half-exist at a cell edge.
	var base := Vector2(cell) * TREE_CELL + Vector2.ONE * (TREE_CELL * 0.5)
	var cover := samples.class_at(base.x, base.y)
	var roll := VoxelBlockCatalog.roll(Vector3i(cell.x * 7 + 31, cell.y * 7 + 17, 0))
	if roll >= float(VoxelBlockCatalog.growth_of(cover).tree):
		return
	# Jitter stays inside the cell: a trunk that crossed into the neighbour's cell would
	# collide with that cell's own tree and break the "same tree from every chunk" guarantee.
	var at := base + Vector2(
		float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 11)) % 5) - 2.0,
		float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 23)) % 5) - 2.0)
	if not _inside(at.x, at.y):
		return
	var surface := VoxelBlockCatalog.surface_of(samples.ground_at(at.x, at.y))
	# No trunk through a wreck, or standing in water.
	if samples.water_column_at(at.x, at.y).x < 0.0:
		return
	if not _find_ruin_site(at.x, at.y).is_empty():
		return
	var trunk := VoxelBlockCatalog.trunk_height(Vector2i(floori(at.x), floori(at.y)))
	# Trunk first, crown second, and the crown only fills empty metres: `_write` for the
	# trunk makes it solid, so the canopy can never eat the top of the trunk.
	for dy in range(0, trunk):
		_write(out_buffer, Vector3i(floori(at.x), surface + dy, floori(at.y)),
			VoxelBlockCatalog.TRUNK, origin_x, origin_y, origin_z, size, step)
	# A squashed crown reads as a canopy at one voxel per metre without a full sphere of leaves.
	for dy in range(maxi(0, trunk - 2), trunk + 3):
		var radius := 2 if dy < trunk else 1
		for dz in range(-radius, radius + 1):
			for dx in range(-radius, radius + 1):
				if absi(dx) == radius and absi(dz) == radius: continue
				if dy >= trunk and absi(dx) + absi(dz) > radius + 1: continue
				_write_if_empty(out_buffer, Vector3i(floori(at.x) + dx, surface + dy, floori(at.y) + dz),
					VoxelBlockCatalog.LEAVES, origin_x, origin_y, origin_z, size, step)

## Crops, tufts and bushes stand one voxel proud of the soil, so harvesting is a single dig.
##
## One roll per metre, split into back-to-back ranges `[crop | tuft | bush | nothing]` sized by
## the cover's `GROWTH` entry, so a metre carries at most one of them and the cover only moves
## the range borders: a field is mostly crop, a meadow mostly tuft, and either may hold the
## other.
func _place_ground_cover(out_buffer: VoxelBuffer, origin_x: int, origin_z: int, origin_y: int,
		size: Vector3i, step: int) -> void:
	for z in size.z:
		var world_z := origin_z + z * step
		for x in size.x:
			var world_x := origin_x + x * step
			if not _inside(float(world_x), float(world_z)):
				continue
			var cover := samples.class_at(float(world_x), float(world_z))
			var surface := VoxelBlockCatalog.surface_of(samples.ground_at(float(world_x), float(world_z)))
			var roll := VoxelBlockCatalog.roll(Vector3i(world_x, surface, world_z))
			var share := VoxelBlockCatalog.growth_of(cover)
			var crop := float(share.crop)
			var tuft := crop + float(share.tuft)
			var bush := tuft + float(share.bush)
			var block := VoxelBlockCatalog.AIR
			if roll < crop:
				# Rice within 12 m of open water (signed_distance_m < 12.0), wheat on drier
				# ground. Proximity to water is a better paddy proxy than elevation, and
				# signed_distance_m is already sampled for water carving.
				block = VoxelBlockCatalog.CROP_RICE if samples.water_column_at(float(world_x), float(world_z)).x < 12.0 else VoxelBlockCatalog.CROP_WHEAT
			elif roll < tuft:
				block = VoxelBlockCatalog.GRASS_TUFT
			elif roll < bush:
				block = VoxelBlockCatalog.BUSH
			if block == VoxelBlockCatalog.AIR:
				continue
			_write_if_empty(out_buffer, Vector3i(world_x, surface + 1, world_z), block,
				origin_x, origin_y, origin_z, size, step)

func _write(out_buffer: VoxelBuffer, at: Vector3i, block: int, origin_x: int, origin_y: int,
		origin_z: int, size: Vector3i, step: int) -> void:
	var x := (at.x - origin_x) / step
	var y := (at.y - origin_y) / step
	var z := (at.z - origin_z) / step
	if x < 0 or y < 0 or z < 0 or x >= size.x or y >= size.y or z >= size.z:
		return
	out_buffer.set_voxel(block, x, y, z, CHANNEL)

func _write_if_empty(out_buffer: VoxelBuffer, at: Vector3i, block: int, origin_x: int,
		origin_y: int, origin_z: int, size: Vector3i, step: int) -> void:
	var x := (at.x - origin_x) / step
	var y := (at.y - origin_y) / step
	var z := (at.z - origin_z) / step
	if x < 0 or y < 0 or z < 0 or x >= size.x or y >= size.y or z >= size.z:
		return
	if out_buffer.get_voxel(x, y, z, CHANNEL) == VoxelBlockCatalog.AIR:
		out_buffer.set_voxel(block, x, y, z, CHANNEL)

func _inside(x: float, z: float) -> bool:
	return x >= 0.0 and z >= 0.0 and x < samples.extent_m.x and z < samples.extent_m.y
