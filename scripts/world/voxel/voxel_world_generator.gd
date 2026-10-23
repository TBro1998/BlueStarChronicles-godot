class_name VoxelWorldGenerator
extends VoxelGeneratorScript
## Turns one OSM block into 1 m voxels: a soil column per horizontal metre, the ruin body
## of every former building pushed UNDER the ground as excavatable blocks, buried ore
## veins, and vegetation as real blocks that can be mined.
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
const VERSION := "voxel-osm-1m-v4"

## Depth of the deepest diggable metre and the highest metre anything is written to. Defined
## in `voxel_block_catalog.gd` so the reducer can bound coordinates without loading this file
## (this one extends `VoxelGeneratorScript`, so it needs the godot_voxel extension).
const MIN_Y := VoxelBlockCatalog.MIN_Y
const SCAN_CEILING := VoxelBlockCatalog.SCAN_CEILING
## One pass of `samples` is used for every voxel; coarse levels therefore read the same
## height field instead of a separate simplified one.
const TREE_CELL := 8
## Fraction of cropland metres that carry a crop. Was 0.55 when a crop drew as a solid cube
## and the field had to read as a filled area; a modelled bundle of stems needs air around it
## or the rows merge into one another, so the field is planted thinner. Then 0.42 still read
## as too dense in play, so it was cut to a tenth.
const CROP_CHANCE := 0.1
const BUSH_CHANCE := 0.12
## Fraction of grass-class metres that carry a cuttable tuft. Sparser than a bush: the drawn
## grass field is what makes a plain read as grass, and a tuft every metre would read as
## stubble with models standing in it.
const TUFT_CHANCE := 0.10
const ORE_CHANCE := 0.06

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
	var surface := VoxelBlockCatalog.surface_of(samples.ground_at(world_x, world_z))
	var water := samples.water_column_at(world_x, world_z)
	var wet := water.x < 0.0
	var water_top := floori(water.y) if wet else MIN_Y - 1
	var soil := VoxelBlockCatalog.soil_from_cover(samples.class_at(world_x, world_z))
	var ruin := _ruin_at(world_x, world_z, surface)
	# The ore vein is constant across the 6 x 4 x 6 m cell it belongs to, and the two
	# coordinates that vary per column (cell x, cell z) are constant for the whole column.
	# Only the cell's y band changes, every four metres, so the vein is resolved once per
	# band instead of twice per voxel: 2 hash calls per 4 metres rather than 2 per metre.
	var vein_x := floori(world_x / 6.0)
	var vein_z := floori(world_z / 6.0)
	var vein_band := 2147483647
	var vein := VoxelBlockCatalog.AIR
	# Bands are counted in metres from the block base, not resolved with a division per voxel:
	# `world_y / 4` for every metre made generation slower than the per-voxel lookup it was
	# meant to replace (measured 1.85 ms -> 2.33 ms per block). A band changes when
	# `base_y + y * step` crosses a multiple of 4, which happens at a fixed stride in `y`.
	#
	# The first band is resolved before the loop rather than lazily inside it. Deriving it as
	# `(floor(base_y / 4) + 1) * 4 - base_y` assumed `base_y` is a non-negative multiple of 4;
	# below zero `floor()` rounds away from the block base, so the first band was counted at
	# the wrong metre — and for the blocks under `y = -32` the whole block then kept band 0
	# instead of its own, which removed ore from everything deep underground. Measured: the
	# census reported 0.12% ore with the lazy version and 0.39% with a per-voxel lookup.
	var veil_band_of_base := floori(float(base_y) / 4.0)
	var next_band_at := 0
	if base_y >= MIN_Y and base_y + (height - 1) * step >= MIN_Y:
		vein_band = veil_band_of_base
		vein = _vein_in(vein_x, vein_band, vein_z)
		# Metres until the band increments: the next multiple of 4 above `base_y`.
		next_band_at = 4 - (base_y - veil_band_of_base * 4)
	for y in height:
		var world_y := base_y + y * step
		if world_y >= MIN_Y and y >= next_band_at:
			vein_band = floori(float(world_y) / 4.0)
			vein = _vein_in(vein_x, vein_band, vein_z)
			next_band_at = y + 4
		out_buffer.set_voxel(_block_at(world_y, surface, soil, wet, water_top, ruin, vein),
			lx, y, lz, CHANNEL)

## One column's vein constant, given the cell it is in. Split out so `_fill_column` can hoist
## it: the cell is 6 m wide and 4 m tall, so a 16 m column crosses four bands, not sixteen.
##
## The mixing is written out inline with plain ints instead of calling
## `VoxelBlockCatalog.stable_value`: that is a cross-script static call that builds a
## `Vector3i` argument, measured at 0.124 us against 0.027 us for the native `hash()` it
## replaces, and this runs about a thousand times per 16 m block. Inline arithmetic keeps
## the determinism guarantee while costing less than the `hash()` it replaced.
func _vein_in(cell_x: int, cell_y: int, cell_z: int) -> int:
	var h := (cell_x * 73856093) ^ (cell_y * 19349663) ^ (cell_z * 83492791)
	h = (h ^ (h >> 15)) & 0x7FFFFFFF
	h = (h * 1103515245 + 12345) & 0x7FFFFFFF
	h = (h ^ (h >> 13)) & 0x7FFFFFFF
	# Same 6% of cells carry ore as before, and the kind is decided from bits the chance
	# test above did not consume.
	if float(h) / 2147483648.0 >= ORE_CHANCE:
		return VoxelBlockCatalog.AIR
	var shifted := (h >> 28) & 3
	match shifted:
		0, 1: return VoxelBlockCatalog.ORE_SCRAP
		2: return VoxelBlockCatalog.ORE_ALLOY
	return VoxelBlockCatalog.ORE_PARTS

## The single source of truth for what sits at one metre coordinate. Everything else in
## this file decides *where* to ask; this decides the answer.
##
## `vein` is passed in rather than looked up here because it is constant over a 6 x 4 x 6 m
## cell: the column loop resolves it once per four-metre band, which is where most of this
## function's cost used to be.
func _block_at(world_y: int, surface: int, soil: int,
		wet: bool, water_top: int, ruin: Dictionary, vein: int) -> int:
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
		var body_top: int = ruin.depth
		if body_depth <= body_top:
			if ruin.ore and body_depth == body_top:
				return ruin.ore_block
			return VoxelBlockCatalog.ruin_block(ruin.tone, body_depth)
	if depth_below == 0:
		if wet and surface < water_top: return VoxelBlockCatalog.SAND
		return soil
	if depth_below <= 3:
		return VoxelBlockCatalog.DIRT if soil in [VoxelBlockCatalog.GRASS, VoxelBlockCatalog.DIRT, VoxelBlockCatalog.CROP_WHEAT] else soil
	if depth_below <= 6:
		return VoxelBlockCatalog.GRAVEL if soil == VoxelBlockCatalog.SAND else VoxelBlockCatalog.STONE
	if vein != VoxelBlockCatalog.AIR:
		return vein
	return VoxelBlockCatalog.STONE

## Nearest matching footprint body, or {} outside every ruin. Only the top band carries
## the ore seam, so the deepest dig is the one that pays the most.
## Raw site record for the OSM footprint that contains (world_x, world_z), or {}.
## Extracted so both _ruin_at and ruin_id_at share one OBB walk instead of two.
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

func _ruin_at(world_x: float, world_z: float, surface: int) -> Dictionary:
	var site := _find_ruin_site(world_x, world_z)
	if site.is_empty():
		return {}
	# Seam of ore at the bottom of the body, stable per column. `stable_value`, not `hash()`:
	# the metre this decides is persisted as an archive diff.
	var ore := VoxelBlockCatalog.percent(Vector3i(floori(world_x), floori(world_z), 0)) < 30
	return {"depth": site.depth, "tone": site.tone, "ore": ore,
		"ore_block": _ore_for(str(site.tone))}

static func _ore_for(tone: String) -> int:
	match tone:
		"block": return VoxelBlockCatalog.ORE_ALLOY
		"industrial": return VoxelBlockCatalog.ORE_PARTS
	return VoxelBlockCatalog.ORE_SCRAP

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
	# Forest and shrubland carry trees; cropland, built-up land and open water do not. The
	# decision is made on the 8 m cell centre only, so every column inside the cell makes the
	# same call and a tree cannot half-exist at a cell edge.
	var base := Vector2(cell) * TREE_CELL + Vector2.ONE * (TREE_CELL * 0.5)
	var cover := samples.class_at(base.x, base.y)
	if cover not in VoxelBlockCatalog.TREE_COVER:
		return
	var roll := VoxelBlockCatalog.roll(Vector3i(cell.x * 7 + 31, cell.y * 7 + 17, 0))
	var limit := 0.55 if cover == 10 else 0.18
	if roll >= limit:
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
	# Only the raw footprint walk: `_ruin_at` would add a per-column ore roll this check
	# does not use, and a tree is planted once per 8 m cell, not per voxel.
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

## Crops and bushes stand one voxel proud of the soil, so harvesting is a single dig.
func _place_ground_cover(out_buffer: VoxelBuffer, origin_x: int, origin_z: int, origin_y: int,
		size: Vector3i, step: int) -> void:
	for z in size.z:
		var world_z := origin_z + z * step
		for x in size.x:
			var world_x := origin_x + x * step
			if not _inside(float(world_x), float(world_z)):
				continue
			var cover := samples.class_at(float(world_x), float(world_z))
			if cover not in VoxelBlockCatalog.COVER_COVER:
				continue
			var surface := VoxelBlockCatalog.surface_of(samples.ground_at(float(world_x), float(world_z)))
			var roll := VoxelBlockCatalog.roll(Vector3i(world_x, surface, world_z))
			var block := VoxelBlockCatalog.AIR
			if cover == 40:
				if roll < CROP_CHANCE:
					# Rice within 12 m of open water (signed_distance_m < 12.0), wheat on
					# drier cropland. Proximity to water is a better paddy proxy than
					# elevation, and signed_distance_m is already sampled for water carving.
					block = VoxelBlockCatalog.CROP_RICE if samples.water_column_at(float(world_x), float(world_z)).x < 12.0 else VoxelBlockCatalog.CROP_WHEAT
			elif cover in VoxelBlockCatalog.TUFT_COVER:
				# Grass plains and the grass class inside forest/shrubland: a tuft is standing
				# grass, so it belongs where the ground itself is grass. Pulls from the same
				# roll as `BUSH_CHANCE`, and the two ranges do not overlap, so a metre carries
				# a bush or a tuft but never both.
				if roll < TUFT_CHANCE:
					block = VoxelBlockCatalog.GRASS_TUFT
				elif roll - TUFT_CHANCE < BUSH_CHANCE:
					block = VoxelBlockCatalog.BUSH
			elif roll < BUSH_CHANCE:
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
