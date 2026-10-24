extends GutTest
## What the generator writes underground: the terrain is bedrock, dirt, stone and buried
## building scrap, and nothing else. Land cover changes what grows on top, never the ground.
##
## These run the real `VoxelWorldGenerator` into a `VoxelBuffer` over stub samples, so the
## assertion is about the blocks a player would dig, not about a helper that might disagree
## with the generator.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")

const GROUND := 4
## Buffer origin and height in metres: from below the bedrock floor to above the surface.
const BASE_Y := -32
const HEIGHT := 48

class FlatSamples extends WorldSamples:
	var cover := 80
	var wet := false
	func _init() -> void:
		block_id = "terrain-layer-test"
		extent_m = Vector2(64, 64)
	func class_at(_x: float, _z: float) -> int: return cover
	func ground_at(_x: float, _z: float) -> float: return float(GROUND)
	# x < 0 means the column is under water; y is the water surface.
	func water_column_at(_x: float, _z: float) -> Vector3:
		return Vector3(-1.0 if wet else 100.0, float(GROUND + 2), 0.0)

## One 16 x 48 x 16 m block at the origin, generated at full resolution.
func _generate(samples: FlatSamples) -> VoxelBuffer:
	var generator: VoxelGeneratorScript = Generator.new()
	assert_eq(generator.configure(samples), OK)
	var buffer := VoxelBuffer.new()
	buffer.create(16, HEIGHT, 16)
	generator._generate_block(buffer, Vector3i(0, BASE_Y, 0), 0)
	return buffer

func _at(buffer: VoxelBuffer, x: int, y: int, z: int) -> int:
	return buffer.get_voxel(x, y - BASE_Y, z, Generator.CHANNEL)

func test_a_column_is_dirt_over_stone_over_bedrock() -> void:
	# Open water cover grows nothing, so the column is the bare terrain rule.
	var buffer := _generate(FlatSamples.new())
	for y in range(GROUND - 3, GROUND + 1):
		assert_eq(_at(buffer, 8, y, 8), VoxelBlockCatalog.DIRT, "dirt at y=%d" % y)
	for y in range(Generator.MIN_Y, GROUND - 3):
		assert_eq(_at(buffer, 8, y, 8), VoxelBlockCatalog.STONE, "stone at y=%d" % y)
	assert_eq(_at(buffer, 8, Generator.MIN_Y - 1, 8), VoxelBlockCatalog.BEDROCK)
	assert_eq(_at(buffer, 8, GROUND + 1, 8), VoxelBlockCatalog.AIR)

func test_a_water_bed_is_dirt_not_sand() -> void:
	var samples := FlatSamples.new()
	samples.wet = true
	var buffer := _generate(samples)
	assert_eq(_at(buffer, 8, GROUND, 8), VoxelBlockCatalog.DIRT, "the bed under the water")
	assert_eq(_at(buffer, 8, GROUND + 1, 8), VoxelBlockCatalog.WATER)

func test_no_cover_writes_a_ground_block_outside_the_terrain_set() -> void:
	# Every cover class, including the ones that used to mean grass, street, clay or snow: the
	# ground under them is the same, and no ore vein exists at any depth.
	for cover in [10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100, 0]:
		var samples := FlatSamples.new()
		samples.cover = cover
		var buffer := _generate(samples)
		for z in 16:
			for x in 16:
				for y in range(BASE_Y, GROUND + 1):
					var block := _at(buffer, x, y, z)
					# A trunk replaces the surface metre it stands on; it is a plant, not ground.
					if y == GROUND and block == VoxelBlockCatalog.TRUNK:
						continue
					assert_true(block in VoxelBlockCatalog.TERRAIN,
						"cover %d wrote %d at %s" % [cover, block, str(Vector3i(x, y, z))])

func test_a_ruin_is_buried_building_scrap_without_an_ore_seam() -> void:
	var samples := FlatSamples.new()
	samples.ruins = {"r1": {"position": [8.0, 8.0], "building": "industrial",
		"footprint": {"center": [8.0, 8.0], "size": [8.0, 8.0], "angle": 0.0}}}
	var buffer := _generate(samples)
	# Two metres of dirt skin, then the body down to its depth (5 m for this footprint).
	assert_eq(_at(buffer, 8, GROUND, 8), VoxelBlockCatalog.DIRT)
	assert_eq(_at(buffer, 8, GROUND - 1, 8), VoxelBlockCatalog.DIRT)
	var body := 0
	for y in range(Generator.MIN_Y, GROUND - 1):
		var block := _at(buffer, 8, y, 8)
		assert_false(block in [VoxelBlockCatalog.ORE_SCRAP, VoxelBlockCatalog.ORE_ALLOY,
			VoxelBlockCatalog.ORE_PARTS], "ore at y=%d" % y)
		if VoxelBlockCatalog.is_ruin_body(block):
			body += 1
	assert_eq(body, 5, "the whole body is scrap, its deepest metre included")
