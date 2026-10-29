extends GutTest
## Plants stand on the smooth ground: where `PlantField` draws them, and what a dig does to the
## plants standing over the ground it opened.
##
## Placement runs on hand-made buffers, the same two copies a tile reads, so the rule is checked
## without streaming a world. Uprooting needs the real terrain, because it reads the ground back
## after the carve wrote it.

const Field = preload("res://scripts/world/voxel/plant_field.gd")
const C = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

const SIZE := 8
const BASE_Y := 0

var ground: VoxelBuffer
var objects: VoxelBuffer

## Flat ground standing at `height` over the whole copy.
func _ground(height: float) -> void:
	ground = VoxelBuffer.new()
	ground.create(SIZE, 16, SIZE)
	ground.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	objects = VoxelBuffer.new()
	objects.create(SIZE, 16, SIZE)
	for z in SIZE:
		for x in SIZE:
			for y in 16:
				ground.set_voxel_f(clampf(float(BASE_Y + y) + 0.5 - height, -4.0, 4.0), x, y, z, VoxelBuffer.CHANNEL_SDF)

func _place() -> Dictionary:
	return Field.place(ground, BASE_Y, objects, Vector3i(0, BASE_Y, 0), 0, SIZE)

func _y_of(placed: Dictionary, id: int, x: int, z: int) -> float:
	for transform: Transform3D in placed.get(id, []):
		if floori(transform.origin.x) == x and floori(transform.origin.z) == z:
			return transform.origin.y
	return NAN

func test_a_crop_stands_on_the_surface_not_on_its_metre() -> void:
	# Ground at 4.3: the crop's block is the first open metre, 4, whose floor is 0.3 under it.
	_ground(4.3)
	objects.set_voxel(C.CROP_WHEAT, 3, 4, 3, VoxelWorldGenerator.CHANNEL)
	assert_almost_eq(_y_of(_place(), C.CROP_WHEAT, 3, 3), 4.3, 0.02, "drawn on the ground")

func test_a_crop_on_low_ground_sinks_into_its_metre() -> void:
	# Ground at 4.7: the crop's block is metre 5, whose floor hangs 0.3 over the ground.
	_ground(4.7)
	objects.set_voxel(C.CROP_RICE, 3, 5, 3, VoxelWorldGenerator.CHANNEL)
	assert_almost_eq(_y_of(_place(), C.CROP_RICE, 3, 3), 4.7, 0.02, "not hanging in the air")

func test_a_tree_moves_as_one_piece() -> void:
	_ground(4.3)
	for y in range(4, 9):
		objects.set_voxel(C.TRUNK, 3, y, 3, VoxelWorldGenerator.CHANNEL)
	# A leaf two columns off, with nothing under it: it takes the trunk's lift, not its own.
	objects.set_voxel(C.LEAVES, 5, 8, 3, VoxelWorldGenerator.CHANNEL)
	var placed := _place()
	assert_almost_eq(_y_of(placed, C.TRUNK, 3, 3), 4.3, 0.02, "the trunk's foot is on the ground")
	assert_almost_eq(_y_of(placed, C.LEAVES, 5, 3), 8.3, 0.02, "the crown keeps its place on the trunk")
	assert_eq((placed[C.TRUNK] as Array).size(), 5, "every trunk metre is drawn")

func test_leaves_without_a_trunk_stay_where_their_block_is() -> void:
	_ground(4.3)
	objects.set_voxel(C.LEAVES, 3, 8, 3, VoxelWorldGenerator.CHANNEL)
	assert_almost_eq(_y_of(_place(), C.LEAVES, 3, 3), 8.0, 0.001)

func test_the_lift_is_bounded() -> void:
	# The plant's ground is far below: a stale tile, before the dig's uproot reached it.
	_ground(1.2)
	objects.set_voxel(C.BUSH, 3, 6, 3, VoxelWorldGenerator.CHANNEL)
	assert_almost_eq(_y_of(_place(), C.BUSH, 3, 3), 6.0 - Field.MAX_LIFT, 0.001)

func test_non_plants_are_left_to_the_blocks() -> void:
	_ground(4.3)
	objects.set_voxel(C.BLOCK_WALL, 3, 4, 3, VoxelWorldGenerator.CHANNEL)
	objects.set_voxel(C.WATER, 4, 4, 3, VoxelWorldGenerator.CHANNEL)
	assert_true(_place().is_empty())

## A real streamed world: flat cropland at 5 m.
func _world() -> VoxelWorldNode:
	var samples := WorldSamples.new()
	var envelope := {"revision": "c".repeat(64), "snapshot": {"schema_version": 1, "block_id": "plants",
		"bbox": [0, 0, 0.002, 0.002], "terrain": {"layout": "north_to_south_row_major_nodes",
		"width": 2, "height": 2, "values_m": [5, 5, 5, 5]}, "landcover": {
		"layout": "north_to_south_row_major_cells", "width": 1, "height": 1, "classes": [40]}}}
	assert_eq(samples.configure(envelope), OK)
	var generator: VoxelGeneratorScript = VoxelWorldGenerator.new()
	assert_eq(generator.configure(samples), OK)
	var stream: VoxelStreamScript = VoxelWorldStream.new()
	assert_eq(stream.configure(VoxelWorldStream.directory_for("test-plant-field"), "test-plant-field", generator), OK)
	var terrain := VoxelWorldNode.new()
	assert_eq(terrain.configure(stream, VoxelWorldNode.bounds_for(samples), generator), OK)
	add_child_autofree(terrain)
	terrain.follow(Vector3(60, 5, 60))
	for _attempt in 600:
		await wait_process_frames(1)
		if terrain.loaded(Vector3(60, 5, 60)) and terrain.editable(Vector3i(60, 4, 60)):
			break
	return terrain

func test_digging_out_the_ground_uproots_the_plant_on_it() -> void:
	var terrain: VoxelWorldNode = await _world()
	var crop := Vector3i(60, 5, 60)
	# Clear whatever the generator grew around, then plant one crop on the first open metre.
	for dz in range(-3, 4):
		for dx in range(-3, 4):
			for y in range(5, 8):
				terrain.write_object(Vector3i(60 + dx, y, 60 + dz), C.AIR)
	terrain.write_object(crop, C.CROP_WHEAT)
	var dug := terrain.dig(Vector3i(60, 4, 60))
	assert_false(dug.is_empty(), "the ground metre under the crop was dug")
	assert_eq(terrain.object_block(crop), C.AIR, "the crop went with its ground")
	var removed := false
	for edit: Dictionary in dug.edits:
		if edit.position == crop and int(edit.block) == C.AIR:
			removed = true
	assert_true(removed, "and the removal is an edit, so peers and the archive see it")

func test_a_shallow_dig_beside_a_plant_leaves_it_standing() -> void:
	var terrain: VoxelWorldNode = await _world()
	var crop := Vector3i(60, 5, 60)
	for dz in range(-4, 5):
		for dx in range(-4, 5):
			for y in range(5, 8):
				terrain.write_object(Vector3i(60 + dx, y, 60 + dz), C.AIR)
	terrain.write_object(crop, C.CROP_WHEAT)
	terrain.dig(Vector3i(63, 4, 60))
	assert_eq(terrain.object_block(crop), C.CROP_WHEAT, "three metres off, its ground is untouched")

func test_an_uprooted_tree_takes_its_crown() -> void:
	var terrain: VoxelWorldNode = await _world()
	for dz in range(-3, 4):
		for dx in range(-3, 4):
			for y in range(5, 13):
				terrain.write_object(Vector3i(60 + dx, y, 60 + dz), C.AIR)
	for y in range(5, 10):
		terrain.write_object(Vector3i(60, y, 60), C.TRUNK)
	terrain.write_object(Vector3i(62, 9, 60), C.LEAVES)
	terrain.write_object(Vector3i(60, 11, 60), C.LEAVES)
	var edits := terrain.uproot([Vector2i(60, 60)])
	assert_eq(edits.size(), 0, "a tree on undug ground stays")
	terrain.carve([Vector3i(60, 4, 60), Vector3i(60, 3, 60)] as Array[Vector3i])
	assert_eq(terrain.object_block(Vector3i(60, 5, 60)), C.AIR, "the trunk went")
	assert_eq(terrain.object_block(Vector3i(60, 9, 60)), C.AIR, "all of it")
	assert_eq(terrain.object_block(Vector3i(62, 9, 60)), C.AIR, "and its crown")
	assert_eq(terrain.object_block(Vector3i(60, 11, 60)), C.AIR)
