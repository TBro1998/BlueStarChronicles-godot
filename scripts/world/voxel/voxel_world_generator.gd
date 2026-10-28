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
const VERSION := "voxel-osm-sdf-v1"

## Depth of the deepest diggable metre and the highest metre anything is written to. Defined
## in `voxel_block_catalog.gd` so the reducer can bound coordinates without loading this file
## (this one extends `VoxelGeneratorScript`, so it needs the godot_voxel extension).
const MIN_Y := VoxelBlockCatalog.MIN_Y
const SCAN_CEILING := VoxelBlockCatalog.SCAN_CEILING
## One pass of `samples` is used for every voxel; coarse levels therefore read the same
## height field instead of a separate simplified one.
const TREE_CELL := 8
## Dry metres closer to water than this (by the solution's signed distance, so diagonals count)
## stand at least as high as the water's top metre: a bank that holds the water in place when
## something next to it changes. 1.5 m reaches the diagonal neighbour of a wet metre, which a
## shoreline staircase would otherwise leak through.
const BANK_REACH := 1.5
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

## Height of the natural ground under the centre of one metre column, in metres: the OSM surface,
## raised to stand above the water's top metre where the column is dry and borders water
## (`BANK_REACH`). Static, and on `WorldSamples` alone, because the harvest layer and the drawn
## grass must find a plant on the same metre the generator put it and neither of them holds a
## generator.
static func column_height(source: WorldSamples, x: int, z: int, water := Vector3.INF) -> float:
	var world_x := float(x) + 0.5
	var world_z := float(z) + 0.5
	var ground := source.ground_at(world_x, world_z)
	if water == Vector3.INF:
		water = source.water_column_at(world_x, world_z)
	if water.x >= 0.0 and water.x < BANK_REACH:
		# The bank is at least as high as the water's surface, so the top metre of water always
		# has solid ground beside it and cannot spill. It is never raised past that: the water
		# service already shaped the shore (`ground_offset_m`, a shelf 0.1 m above the water),
		# and a bank raised a metre higher stood over the water as a rim, which read as water
		# laid on top of the terrain instead of sunk into it.
		ground = maxf(ground, float(water_top_metre(water.y)) + 1.0)
	return ground

## The highest metre of water in a column whose solved surface stands at `surface_y`.
##
## A water block draws almost to the top of its metre, so the drawn surface is this metre's top,
## `floori(surface_y)`, and never above the solved level. The old rule took `floori(surface_y)`
## itself as the top metre, which drew the surface up to a metre above the level and above the
## shore shelf the service builds, so the water sat on the terrain. Shared by the object layer's
## water and the bank above, so the two cannot disagree about where the water ends.
static func water_top_metre(surface_y: float) -> int:
	return floori(surface_y) - 1

## The top solid metre of one column on the generated ground. Public because anything that
## predicts the generated surface (the drawn grass, a test) must agree with the generator.
func bank_surface(x: int, z: int) -> int:
	return VoxelBlockCatalog.surface_of(column_height(samples, x, z))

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
	var skin := VoxelBlockCatalog.skin_of(samples.class_at(float(metre_x) + 0.5, float(metre_z) + 0.5), wet)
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
	var skin := VoxelBlockCatalog.skin_of(samples.class_at(float(metre.x) + 0.5, float(metre.z) + 0.5), water.x < 0.0)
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
