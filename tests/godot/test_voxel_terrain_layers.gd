extends GutTest
## What the generator writes underground: smooth ground whose zero crossing is the OSM height, a
## skin metre of meadow, soil or sand on top, dirt, stone, bedrock, and buried building scrap.
## Land cover picks the skin and nothing else. Plants and water are not here: they are blocks on
## the object layer, checked at the end.
##
## These run the real `VoxelWorldGenerator` into a `VoxelBuffer` over stub samples, so the
## assertion is about the ground a player would dig, not about a helper that might disagree
## with the generator.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")

const GROUND := 4
## The top solid metre of a column whose ground stands at 4.0 m: its centre, 3.5, is under the
## surface, and the centre of the metre above it, 4.5, is not.
const SURFACE := 3
## Buffer origin and height in metres: from below the bedrock floor to above the surface.
const BASE_Y := -32
const HEIGHT := 48

class FlatSamples extends WorldSamples:
	var cover := 30
	var wet := false
	## Signed distance to the shore: negative under water. Eight metres in digs two metres down.
	var shore := -8.0
	## Distance a dry column reports, so a test can stand it right beside the water.
	var dry := 100.0
	## Metres a road covers, `{Vector2i: rank}`; the real samples work this out from OSM lines.
	var road_metres := {}
	func _init() -> void:
		block_id = "terrain-layer-test"
		extent_m = Vector2(64, 64)
	func class_at(_x: float, _z: float) -> int: return cover
	func road_at(x: float, z: float) -> int: return int(road_metres.get(Vector2i(floori(x), floori(z)), -1))
	func ground_at(_x: float, _z: float) -> float: return float(GROUND)
	# x < 0 means the column is under water; y is the water surface.
	func water_column_at(_x: float, _z: float) -> Vector3:
		return Vector3(shore if wet else dry, float(GROUND), 0.0)

## One 16 x 48 x 16 m block at the origin, generated at full resolution.
func _generate(samples: FlatSamples) -> VoxelBuffer:
	var generator: VoxelGeneratorScript = Generator.new()
	assert_eq(generator.configure(samples), OK)
	var buffer := VoxelBuffer.new()
	buffer.create(16, HEIGHT, 16)
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_INDICES, VoxelBuffer.DEPTH_8_BIT)
	generator._generate_block(buffer, Vector3i(0, BASE_Y, 0), 0)
	return buffer

## The blocky layer over the same ground, generated into its own buffer.
func _generate_objects(samples: FlatSamples) -> VoxelBuffer:
	var generator: VoxelGeneratorScript = Generator.new()
	assert_eq(generator.configure(samples), OK)
	var buffer := VoxelBuffer.new()
	buffer.create(16, HEIGHT, 16)
	generator.objects()._generate_block(buffer, Vector3i(0, BASE_Y, 0), 0)
	return buffer

func _sdf(buffer: VoxelBuffer, x: int, y: int, z: int) -> float:
	return buffer.get_voxel_f(x, y - BASE_Y, z, Generator.SDF_CHANNEL)

func _solid(buffer: VoxelBuffer, x: int, y: int, z: int) -> bool:
	return _sdf(buffer, x, y, z) < 0.0

func _material(buffer: VoxelBuffer, x: int, y: int, z: int) -> int:
	return buffer.get_voxel(x, y - BASE_Y, z, Generator.MATERIAL_CHANNEL)

func _object(buffer: VoxelBuffer, x: int, y: int, z: int) -> int:
	return buffer.get_voxel(x, y - BASE_Y, z, Generator.CHANNEL)

func test_a_column_is_skin_over_dirt_over_stone_over_bedrock() -> void:
	var buffer := _generate(FlatSamples.new())
	assert_true(_solid(buffer, 8, SURFACE, 8), "the top metre is ground")
	assert_false(_solid(buffer, 8, SURFACE + 1, 8), "the metre above it is open")
	assert_eq(_material(buffer, 8, SURFACE, 8), VoxelBlockCatalog.GRASS, "meadow skin on grassland")
	for y in range(SURFACE - 3, SURFACE):
		assert_eq(_material(buffer, 8, y, 8), VoxelBlockCatalog.DIRT, "dirt at y=%d" % y)
	for y in range(Generator.MIN_Y, SURFACE - 3):
		assert_eq(_material(buffer, 8, y, 8), VoxelBlockCatalog.STONE, "stone at y=%d" % y)
	assert_eq(_material(buffer, 8, Generator.MIN_Y - 1, 8), VoxelBlockCatalog.BEDROCK)
	assert_true(_solid(buffer, 8, Generator.MIN_Y - 1, 8), "bedrock is solid")

func test_the_surface_distance_is_the_osm_height_itself() -> void:
	# The metre centres sit at y + 0.5, so the distance there is (y + 0.5) - 4.0: the zero
	# crossing is the OSM height, not the top face of its metre.
	var buffer := _generate(FlatSamples.new())
	assert_almost_eq(_sdf(buffer, 8, SURFACE, 8), float(SURFACE) + 0.5 - float(GROUND), 0.05)
	assert_almost_eq(_sdf(buffer, 8, SURFACE + 1, 8), float(SURFACE + 1) + 0.5 - float(GROUND), 0.05)
	assert_almost_eq(_sdf(buffer, 8, SURFACE + 3, 8), float(SURFACE + 3) + 0.5 - float(GROUND), 0.05)

func test_a_water_bed_is_sand_dug_into_the_terrain() -> void:
	# Eight metres from the shore digs 8 * 0.25 = 2 m: the bed stands at 2.0, so its top solid
	# metre is 1 and the two metres the terrain used to fill are open for water.
	var samples := FlatSamples.new()
	samples.wet = true
	var buffer := _generate(samples)
	assert_eq(_material(buffer, 8, 1, 8), VoxelBlockCatalog.SAND, "the bed under the water")
	assert_true(_solid(buffer, 8, 1, 8), "the bed is ground")
	assert_false(_solid(buffer, 8, 2, 8), "the dug metre is open")
	assert_false(_solid(buffer, 8, SURFACE, 8), "the terrain's own top metre is open under water")

func test_depth_grows_with_distance_from_the_shore() -> void:
	var samples := FlatSamples.new()
	var depth := func(distance: float) -> float:
		return float(GROUND) - Generator.column_height(samples, 8, 8, Vector3(distance, 6.0, 0.0))
	assert_almost_eq(depth.call(-2.0), Generator.MIN_WATER_DEPTH, 0.001, "a narrow edge still holds a metre")
	assert_almost_eq(depth.call(-20.0), 5.0, 0.001, "twenty metres from shore is five deep")
	assert_almost_eq(depth.call(-40.0), 10.0, 0.001, "twice as far is twice as deep")
	assert_almost_eq(depth.call(-400.0), Generator.MAX_WATER_DEPTH, 0.001, "never deeper than the cap")

func test_dry_land_beside_water_is_not_raised() -> void:
	# Half a metre from the water, where the old generator stacked a bank above the water's top.
	var samples := FlatSamples.new()
	samples.dry = 0.5
	assert_eq(Generator.column_height(samples, 8, 8), float(GROUND), "no bank, no dike")

func test_the_skin_ignores_the_cover() -> void:
	# Cover only decides what grows on top. There is no farmland, bare-soil or snow ground: every
	# dry top metre is meadow, so flat land is never patched grass and dirt.
	for cover in [10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100, 0]:
		var samples := FlatSamples.new()
		samples.cover = cover
		assert_eq(_material(_generate(samples), 8, SURFACE, 8), VoxelBlockCatalog.GRASS, "skin for cover %d" % cover)

func test_no_cover_writes_a_material_outside_the_terrain_set() -> void:
	# Every cover class: the ground under them is the same, and no ore vein exists at any depth.
	for cover in [10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100, 0]:
		var samples := FlatSamples.new()
		samples.cover = cover
		var buffer := _generate(samples)
		for z in 16:
			for x in 16:
				for y in range(BASE_Y, GROUND + 1):
					if not _solid(buffer, x, y, z):
						continue
					var material := _material(buffer, x, y, z)
					assert_true(material in VoxelBlockCatalog.TERRAIN,
						"cover %d wrote %d at %s" % [cover, material, str(Vector3i(x, y, z))])

func test_a_ruin_is_buried_building_scrap_without_an_ore_seam() -> void:
	var samples := FlatSamples.new()
	samples.ruins = {"r1": {"position": [8.0, 8.0], "building": "industrial",
		"footprint": {"center": [8.0, 8.0], "size": [8.0, 8.0], "angle": 0.0}}}
	var buffer := _generate(samples)
	# The skin metre and one of dirt, then the body down to its depth (5 m for this footprint).
	assert_eq(_material(buffer, 8, SURFACE, 8), VoxelBlockCatalog.GRASS)
	assert_eq(_material(buffer, 8, SURFACE - 1, 8), VoxelBlockCatalog.DIRT)
	var body := 0
	for y in range(Generator.MIN_Y, SURFACE - 1):
		var block := _material(buffer, 8, y, 8)
		assert_false(block in [VoxelBlockCatalog.ORE_SCRAP, VoxelBlockCatalog.ORE_ALLOY,
			VoxelBlockCatalog.ORE_PARTS], "ore at y=%d" % y)
		if VoxelBlockCatalog.is_ruin_body(block):
			body += 1
	assert_eq(body, 5, "the whole body is scrap, its deepest metre included")

func test_water_fills_the_dug_hole_flush_with_the_terrain() -> void:
	# Bed at 2.0, terrain at 4.0: water in metres 2 and 3, so its top face is the terrain height and
	# nothing stands above the land around it.
	var samples := FlatSamples.new()
	samples.wet = true
	var objects := _generate_objects(samples)
	for y in range(2, SURFACE + 1):
		assert_eq(_object(objects, 8, y, 8), VoxelBlockCatalog.WATER, "water at y=%d" % y)
	assert_eq(_object(objects, 8, SURFACE + 1, 8), VoxelBlockCatalog.AIR, "nothing above the terrain")
	# The bed's own top metre holds water too, buried in the ground, so the water's underside is
	# drawn inside the bed instead of through the surface. Nothing goes deeper than that.
	assert_eq(_object(objects, 8, 1, 8), VoxelBlockCatalog.WATER, "one metre of water reaches into the bed")
	assert_eq(_object(objects, 8, 0, 8), VoxelBlockCatalog.AIR, "and no further")

func test_the_object_layer_holds_no_ground_and_open_water_grows_nothing() -> void:
	# Cover 80 grows nothing and this column is dry, so the whole layer is empty: ground
	# materials never appear on it.
	var samples := FlatSamples.new()
	samples.cover = 80
	var objects := _generate_objects(samples)
	var filled := 0
	for z in 16:
		for x in 16:
			for y in range(BASE_Y, BASE_Y + HEIGHT):
				if _object(objects, x, y, z) != VoxelBlockCatalog.AIR:
					filled += 1
	assert_eq(filled, 0)

func test_a_building_leaves_a_broken_ring_of_wall_with_rebar_corners() -> void:
	# A 24 m footprint centred at (32, 32) spans metres 20..43 on both axes.
	var samples := FlatSamples.new()
	samples.ruins = {"r1": {"position": [32.0, 32.0], "building": "block",
		"footprint": {"center": [32.0, 32.0], "size": [24.0, 24.0], "angle": 0.0}}}
	var generator: VoxelGeneratorScript = Generator.new()
	assert_eq(generator.configure(samples), OK)
	var corner: Vector2i = generator.remnant_at(20, 20)
	assert_eq(corner.x, VoxelBlockCatalog.RUIN_FRAME, "a corner is a rebar frame")
	assert_gt(corner.y, 0, "and it stands above the ground")
	assert_eq(generator.remnant_at(32, 32), Vector2i.ZERO, "inside the ring is open")
	assert_eq(generator.remnant_at(4, 4), Vector2i.ZERO, "nothing stands off the footprint")
	var walls := 0
	var edge := 0
	for x in range(21, 43):
		edge += 1
		var remnant: Vector2i = generator.remnant_at(x, 20)
		if remnant.x == VoxelBlockCatalog.RUIN_WALL:
			walls += 1
			assert_gt(remnant.y, 0, "a wall has height")
	assert_gt(walls, 0, "some of the wall still stands")
	assert_lt(walls, edge, "and some of it has fallen")

func test_a_remnant_pays_nothing_and_is_never_a_ruin_body() -> void:
	for id in [VoxelBlockCatalog.RUIN_WALL, VoxelBlockCatalog.RUIN_FRAME]:
		assert_eq(VoxelBlockCatalog.yield_of(id), {}, "a remnant is not a second source of scrap")
		assert_false(VoxelBlockCatalog.is_ruin_body(id), "the buried body is the only salvage")
		assert_true(VoxelBlockCatalog.is_solid(id), "a body cannot walk through a wall")
		assert_true(VoxelSurface.stands_on(id), "a body can stand on one")
		assert_true(VoxelBlockCatalog.is_diggable(id), "a player can dig one out")

const RoadCatalog = preload("res://scripts/world/road_catalog.gd")

func test_a_road_is_packed_pavement_on_dry_land_and_sand_stays_under_water() -> void:
	var samples := FlatSamples.new()
	samples.road_metres = {Vector2i(8, 8): 4}
	var dry := _generate(samples)
	assert_eq(_material(dry, 8, SURFACE, 8), VoxelBlockCatalog.COMPACTED, "a road column is pavement")
	assert_eq(_material(dry, 9, SURFACE, 8), VoxelBlockCatalog.GRASS, "beside the road is still meadow")
	assert_true(_solid(dry, 8, SURFACE, 8), "the pavement is ground")
	samples.wet = true
	var wet := _generate(samples)
	assert_eq(_material(wet, 8, 1, 8), VoxelBlockCatalog.SAND, "a road under water is still a sand bed")

func test_a_road_line_becomes_a_strip_of_metres_and_footways_are_ignored() -> void:
	var snapshot := {"bbox": [139.3, 35.4, 139.4, 35.5], "osm": {"features": [
		{"properties": {"highway": "residential"}, "geometry": {"type": "LineString",
			"coordinates": [[139.3, 35.45], [139.4, 35.45]]}},
		{"properties": {"highway": "footway"}, "geometry": {"type": "LineString",
			"coordinates": [[139.35, 35.4], [139.35, 35.5]]}},
	]}}
	var roads := _road_metres(snapshot)
	assert_true(roads.has(Vector2i(500, 500)), "the line's own metre is road")
	assert_true(roads.has(Vector2i(0, 499)) and roads.has(Vector2i(999, 500)), "it runs the whole block")
	assert_false(roads.has(Vector2i(500, 520)), "a road is a strip, not a field")
	assert_false(roads.has(Vector2i(500, 100)), "a footway paints nothing")

func test_the_wider_road_keeps_a_crossing() -> void:
	var snapshot := {"bbox": [139.3, 35.4, 139.4, 35.5], "osm": {"features": [
		{"properties": {"highway": "primary"}, "geometry": {"type": "LineString",
			"coordinates": [[139.3, 35.45], [139.4, 35.45]]}},
		{"properties": {"highway": "service"}, "geometry": {"type": "LineString",
			"coordinates": [[139.35, 35.4], [139.35, 35.5]]}},
	]}}
	var roads := _road_metres(snapshot)
	assert_eq(roads[Vector2i(500, 500)], RoadCatalog.RANK.find("primary"), "the primary road wins the junction")
	assert_eq(roads[Vector2i(500, 400)], RoadCatalog.RANK.find("service"), "the service road keeps its own length")

## Every road metre of a 1 km test block, through the same index and tiles `WorldSamples` uses.
func _road_metres(snapshot: Dictionary) -> Dictionary:
	var metres := {}
	var index := RoadCatalog.index(snapshot, Vector2(1000.0, 1000.0))
	for key: Vector2i in index:
		var tile := RoadCatalog.tile(index[key], key)
		for i in tile.size():
			if tile[i] > 0:
				metres[key * RoadCatalog.CHUNK + Vector2i(i % RoadCatalog.CHUNK, i / RoadCatalog.CHUNK)] = int(tile[i]) - 1
	return metres
