class_name VoxelWorldGenerator
extends VoxelGeneratorScript
## Turns one OSM block into smooth ground: a signed distance field whose zero crossing is the OSM
## surface, and a material per metre that says what that metre is made of — a skin of meadow,
## soil or sand on top, dirt, stone, and the ruin body of every former building pushed UNDER the
## ground as excavatable building scrap. The terrain is nothing else (`VoxelBlockCatalog.TERRAIN`).
##
## ## Where a voxel sits
##
## The ground terrain is offset by half a metre (`VoxelWorldNode`), so voxel (x, y, z) is the
## *centre* of the metre whose cube is [x, x + 1) x [y, y + 1) x [z, z + 1). Its distance is
## therefore sampled at (x + 0.5, y + 0.5, z + 0.5), and "is this metre solid" is exactly "is
## this voxel's distance negative". That one convention is what lets every per-metre rule of the
## blocky world — the mining ledger, the block yields, the swing that names `x:y:z` — survive the
## switch to a smooth surface unchanged.
##
## ## What is not here
##
## Plants and water are blocks on the second, blocky layer (`VoxelObjectGenerator`), because a
## tree a player fells, a crop row and water that flows are things, not ground. `objects()` hands
## out that layer's generator, built on this one so both read the same heights.
##
## Called on godot_voxel worker threads. After `configure()` every field is read-only, so
## blocks can generate concurrently; nothing here mutates shared state during generation.

## Channel the blocky layer keeps its block ids in. Named here because every reader of the
## object layer already asks this file for it.
const CHANNEL := 0
## Channels of the smooth ground: the distance and the per-metre material.
const SDF_CHANNEL := VoxelBuffer.CHANNEL_SDF
const MATERIAL_CHANNEL := VoxelBuffer.CHANNEL_INDICES

## Identity string written into inspection reports. Bumped when the mapping from OSM data to
## the world changes, because a report that names a different generator describes a different
## world even when the OSM revisions match.
##
## v6 and earlier were the 1 m blocky world (`voxel-osm-1m-vN`; the history of those versions
## is in docs/reference/world/VOXEL_WORLD.md).
##
## sdf-v1: the ground is a signed distance field meshed by Transvoxel. The surface is the OSM
## height itself instead of the top face of its metre, plants stand on the first empty metre
## above it (`VoxelBlockCatalog.surface_of`), the top metre is a cover-dependent skin
## (`VoxelBlockCatalog.skin_of`) instead of plain dirt, and water beds are sand. Archives live
## under a new root (`VoxelWorldStream.directory_for`), so a blocky archive is never laid over
## this ground.
##
## sdf-v2: water is dug into the terrain instead of banked over it. Dry land is the source
## terrain with no bank and no shore shelf, the water's surface follows that terrain, and each bed
## is dug `DEPTH_PER_SHORE_METRE` per metre from the shore, so depth follows
## the body's width.
##
## sdf-v3: the top metre no longer depends on land cover. Every dry column is meadow and every wet
## one is sand; farmland, bare ground and snow no longer have a soil or snow skin, so flat ground
## is not patched grass and dirt along the cover raster's cells.
##
## sdf-v4: a building leaves its outer metre standing above the ground as a broken ring of wall with
## rebar corners (`remnant_at`, written by the object layer), and the ground's colour is mixed by
## noise in the shader. Built-up land and fallow cropland grow scrub and saplings (`GROWTH`).
##
## sdf-v5: an OSM road (`WorldSamples.roads`) is packed pavement on dry land instead of meadow, and
## the object layer keeps it nearly bare of plants.
const VERSION := "voxel-osm-sdf-v5"

## Depth of the deepest diggable metre and the highest metre anything is written to. Defined
## in `voxel_block_catalog.gd` so the reducer can bound coordinates without loading this file
## (this one extends `VoxelGeneratorScript`, so it needs the godot_voxel extension).
const MIN_Y := VoxelBlockCatalog.MIN_Y
const SCAN_CEILING := VoxelBlockCatalog.SCAN_CEILING
## One pass of `samples` is used for every voxel; coarse levels therefore read the same
## height field instead of a separate simplified one.
const TREE_CELL := 8
## Water is dug into the terrain, never banked up over it. Its surface follows the measured terrain
## (`WorldSamples.water_level_at`), so a river falls with the land it crosses, and the bed below it
## is as deep as the column is far from the nearest shore, times this ratio: the centre of a body is
## half its width from either shore, so a body twice as wide is twice as deep there.
const DEPTH_PER_SHORE_METRE := 0.25
## Every wet column holds at least this much water, so a ditch narrower than the water grid can
## resolve is still a metre of water rather than a wet patch of ground.
const MIN_WATER_DEPTH := 1.0
## Deepest any bed is dug. Well above the bedrock floor (`MIN_Y`) for the Shanghai block, and
## deep enough that a wide river reads as a river.
const MAX_WATER_DEPTH := 12.0
## Plant chances per land cover live in `VoxelBlockCatalog.GROWTH`.

var samples: WorldSamples
var error := ""

## Ruin bodies bucketed by 32 m chunk: {Vector2i: [site]}. Built once in configure().
var _ruins_by_chunk: Dictionary = {}
var _configured := false
var _objects: VoxelGeneratorScript

func _get_used_channels_mask() -> int:
	return (1 << SDF_CHANNEL) | (1 << MATERIAL_CHANNEL)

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

func is_configured() -> bool:
	return _configured

## The blocky layer's generator over the same block: trees, crops, tufts, bushes and the water
## of every sea, river and lake. One per ground generator, so both layers of one world read the
## same ruins and heights. Loaded by path for the reason `VoxelBlockCatalog` gives.
func objects() -> VoxelGeneratorScript:
	if _objects == null:
		_objects = load("res://scripts/world/voxel/voxel_object_generator.gd").new()
		_objects.ground = self
	return _objects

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

## Height of the ground under the centre of one metre column, in metres. Static, and on
## `WorldSamples` alone, because the harvest layer and the drawn grass must find a plant on the
## same metre the generator put it and neither of them holds a generator.
##
## Dry land is the source terrain as it was measured, with nothing raised: no bank along the
## water and none of the water service's shore shelf (`ground_offset_m`), both of which stood
## over the water as a dike. Under water it is the bed: the water level less `water_depth()`, and
## always low enough to leave at least the top water metre open.
static func column_height(source: WorldSamples, x: int, z: int, water := Vector3.INF) -> float:
	var world_x := float(x) + 0.5
	var world_z := float(z) + 0.5
	var ground := terrain_height(source, world_x, world_z)
	if water == Vector3.INF:
		water = source.water_column_at(world_x, world_z)
	if water.x < 0.0:
		var level := source.water_level_at(world_x, world_z)
		# The top water metre's centre must stay above the bed, or a shallow column would hold no
		# water at all.
		ground = minf(level - water_depth(water.x), float(water_top(source, x, z)) + 0.4)
	return ground

## The source terrain at one point, before any water is dug into it: `height_at()`, or the
## ground a block without a source grid reports (a hand-made test block).
static func terrain_height(source: WorldSamples, world_x: float, world_z: float) -> float:
	var height := source.height_at(world_x, world_z)
	return height if is_finite(height) else source.ground_at(world_x, world_z)

## How deep the bed is dug under a wet column whose signed distance to the shore is `distance`
## (negative inside the water).
static func water_depth(distance: float) -> float:
	return clampf(-distance * DEPTH_PER_SHORE_METRE, MIN_WATER_DEPTH, MAX_WATER_DEPTH)

## The highest metre of water in one wet column. The water stands at the measured terrain
## (`WorldSamples.water_level_at`): every metre under that height is full, and the metre the height
## falls inside holds the rest at `surface_level()` eighths, or nothing when the rest rounds to
## zero. Shared by the object layer's water, the water footprint mesh and the preview's readiness
## probe, so none of them can disagree about where the water ends.
static func water_top(source: WorldSamples, x: int, z: int) -> int:
	var level := source.water_level_at(float(x) + 0.5, float(z) + 0.5)
	return floori(level) if surface_level(level) > 0 else floori(level) - 1

## The block in that top metre: a still surface at the level's own eighth, or a full source.
static func water_top_block(source: WorldSamples, x: int, z: int) -> int:
	var level := source.water_level_at(float(x) + 0.5, float(z) + 0.5)
	var eighths := surface_level(level)
	return VoxelBlockCatalog.surface_block(eighths) if eighths > 0 else VoxelBlockCatalog.WATER

## How full the metre a water level falls inside is, in eighths (0..8).
static func surface_level(level: float) -> int:
	return clampi(roundi((level - floorf(level)) * float(VoxelBlockCatalog.WATER_SOURCE_LEVEL)),
		0, VoxelBlockCatalog.WATER_SOURCE_LEVEL)

func _generate_block(out_buffer: VoxelBuffer, origin_in_voxels: Vector3i, lod: int) -> void:
	var limit := VoxelBlockCatalog.SDF_LIMIT
	out_buffer.fill_f(limit, SDF_CHANNEL)
	out_buffer.fill(VoxelBlockCatalog.STONE, MATERIAL_CHANNEL)
	if not _configured:
		return
	var size := out_buffer.get_size()
	var step := 1 << lod
	for z in size.z:
		var metre_z := origin_in_voxels.z + z * step
		for x in size.x:
			_fill_column(out_buffer, x, z, origin_in_voxels.x + x * step, metre_z,
				origin_in_voxels.y, size.y, step)

## Writes one column. `base_y` is the metre of the buffer's first voxel; voxel `y` of the buffer
## is the metre `base_y + y * step`, sampled at its centre.
##
## The buffer arrives filled with open sky and stone, so a column only writes what differs: the
## band within `SDF_LIMIT` of the surface, one fill for the solid part under it, and the metres
## whose material is not stone. That is a handful of writes per column instead of one per voxel
## and channel, which is most of the generation cost in GDScript.
func _fill_column(out_buffer: VoxelBuffer, lx: int, lz: int, metre_x: int, metre_z: int,
		base_y: int, height: int, step: int) -> void:
	var limit := VoxelBlockCatalog.SDF_LIMIT
	if not _inside(float(metre_x) + 0.5, float(metre_z) + 0.5):
		# Outside the block there is no world: a bedrock wall stops a player walking out.
		out_buffer.fill_area_f(-limit, Vector3i(lx, 0, lz), Vector3i(lx + 1, height, lz + 1), SDF_CHANNEL)
		out_buffer.fill_area(VoxelBlockCatalog.BEDROCK, Vector3i(lx, 0, lz), Vector3i(lx + 1, height, lz + 1), MATERIAL_CHANNEL)
		return
	var water := samples.water_column_at(float(metre_x) + 0.5, float(metre_z) + 0.5)
	var wet := water.x < 0.0
	var ground := column_height(samples, metre_x, metre_z, water)
	var skin := skin_at(metre_x, metre_z, wet, step)
	var ruin := _find_ruin_site(float(metre_x) + 0.5, float(metre_z) + 0.5)
	var surface := VoxelBlockCatalog.surface_of(ground)
	for y in height:
		var metre_y := base_y + y * step
		# A coarse voxel is still a lattice point at the centre of its first metre: the terrain's
		# half-metre offset applies to every level alike.
		var distance := float(metre_y) + 0.5 - ground
		if distance >= limit:
			# Everything above is sky, which the buffer already holds.
			break
		if distance > -limit:
			out_buffer.set_voxel_f(distance, lx, y, lz, SDF_CHANNEL)
		else:
			out_buffer.set_voxel_f(-limit, lx, y, lz, SDF_CHANNEL)
		var material := _material_at(metre_y, surface, skin, ruin)
		if material != VoxelBlockCatalog.STONE:
			out_buffer.set_voxel(material, lx, y, lz, MATERIAL_CHANNEL)

## Material of the top metre of one column: sand under water, packed pavement where an OSM road
## runs over dry land (`WorldSamples.road_at`), meadow everywhere else. Pavement is `COMPACTED`, so
## the drawn grass, which grows only on `GRASS`, leaves a road bare.
##
## A coarse level (`step` over 2 m) skips the roads: a far block spans dozens of road chunks, and a
## pavement strip a few metres wide does not survive a 4 m sample anyway.
func skin_at(metre_x: int, metre_z: int, wet: bool, step := 1) -> int:
	if not wet and step <= 2 and samples != null and samples.road_at(float(metre_x) + 0.5, float(metre_z) + 0.5) >= 0:
		return VoxelBlockCatalog.COMPACTED
	return VoxelBlockCatalog.skin_of(wet)

## The single source of truth for what one solid metre is made of. Everything else in this file
## decides *where* to ask; this decides the answer.
##
## A skin metre over three of dirt over stone, everywhere, under a lake as much as under a field:
## the land cover only picks the skin and weights what grows on top (`VoxelObjectGenerator`). The
## one exception to that layering is the buried building scrap of a ruin.
func _material_at(metre_y: int, surface: int, skin: int, ruin: Dictionary) -> int:
	if metre_y < MIN_Y:
		return VoxelBlockCatalog.BEDROCK
	var depth_below := surface - metre_y
	if depth_below <= 0:
		return skin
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

## What the generator writes at one metre, as the pair a ground edit carries: the distance at the
## metre's centre and its material. Used to put a column back exactly the way it was generated
## (`VoxelWorldNode.reseed_column`) without regenerating a whole block.
func ground_at(metre: Vector3i) -> Vector2:
	if not _configured:
		return Vector2(VoxelBlockCatalog.SDF_LIMIT, VoxelBlockCatalog.STONE)
	if not _inside(float(metre.x) + 0.5, float(metre.z) + 0.5):
		return Vector2(-VoxelBlockCatalog.SDF_LIMIT, VoxelBlockCatalog.BEDROCK)
	var water := samples.water_column_at(float(metre.x) + 0.5, float(metre.z) + 0.5)
	var ground := column_height(samples, metre.x, metre.z, water)
	var skin := skin_at(metre.x, metre.z, water.x < 0.0)
	var distance := clampf(float(metre.y) + 0.5 - ground, -VoxelBlockCatalog.SDF_LIMIT, VoxelBlockCatalog.SDF_LIMIT)
	var material := _material_at(metre.y, VoxelBlockCatalog.surface_of(ground), skin,
		_find_ruin_site(float(metre.x) + 0.5, float(metre.z) + 0.5))
	return Vector2(distance, material)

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

## Whether an OSM footprint covers this point. The object layer asks it so no trunk grows
## through a wreck.
func in_ruin(world_x: float, world_z: float) -> bool:
	return not _find_ruin_site(world_x, world_z).is_empty()

## What a century leaves standing of a building above the ground, for one metre column: the block
## in `x` (`RUIN_WALL`, or `RUIN_FRAME` at a corner) and its height in metres in `y`, or
## `Vector2i.ZERO` where nothing stands. Only the outer metre of a footprint carries anything, so a
## ruin reads as a broken ring of wall with its rebar corners still up, and the roll per column
## leaves the gaps where a wall fell. A pure function of the column and the footprint, so every chunk
## and every layer that asks gets the same answer.
const REMNANT_BAND := 1.2
const REMNANT_STANDING := 0.45
func remnant_at(metre_x: int, metre_z: int) -> Vector2i:
	if not _configured:
		return Vector2i.ZERO
	var at := Vector2(float(metre_x) + 0.5, float(metre_z) + 0.5)
	var site := _find_ruin_site(at.x, at.y)
	if site.is_empty():
		return Vector2i.ZERO
	var axis: Vector2 = site.axis
	var half: Vector2 = site.half
	var offset: Vector2 = at - (site.center as Vector2)
	var inset_x := half.x - absf(offset.dot(axis))
	var inset_y := half.y - absf(offset.dot(Vector2(-axis.y, axis.x)))
	if inset_x > REMNANT_BAND and inset_y > REMNANT_BAND:
		return Vector2i.ZERO
	var storeys := clampf(float(site.height) / 3.0, 1.0, 10.0)
	if inset_x <= REMNANT_BAND and inset_y <= REMNANT_BAND:
		return Vector2i(VoxelBlockCatalog.RUIN_FRAME, mini(2 + int(storeys * 0.4), 5))
	var roll := VoxelBlockCatalog.roll(Vector3i(metre_x, 97, metre_z))
	if roll < REMNANT_STANDING:
		return Vector2i.ZERO
	var most := clampf(storeys * 0.5, 1.0, 3.0)
	return Vector2i(VoxelBlockCatalog.RUIN_WALL, 1 + int((roll - REMNANT_STANDING) / (1.0 - REMNANT_STANDING) * most))

## Which OSM building's body owns one metre, or `""` outside every footprint.
##
## The generator knows this while it writes; the reducer needs the same answer later, when a
## mined block has to be charged against the wreck it came out of. Rather than storing a
## per-metre map (there are millions of metres) this asks the same bucketed footprints the
## generator used, so the answer cannot drift from the blocks: both read `_ruins_by_chunk`,
## which is built once in `configure()` from the immutable `WorldSamples`.
##
## Cheap enough for one call per accepted swing, and never called per voxel.
func ruin_id_at(world_x: float, world_z: float, _surface: int) -> String:
	if not _configured:
		return ""
	var site := _find_ruin_site(world_x, world_z)
	return str(site.id) if not site.is_empty() else ""

func _inside(x: float, z: float) -> bool:
	return x >= 0.0 and z >= 0.0 and x < samples.extent_m.x and z < samples.extent_m.y

func inside(x: float, z: float) -> bool:
	return _configured and _inside(x, z)
