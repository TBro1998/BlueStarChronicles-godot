extends GutTest
## A body walking into the edge of its block. Reaching the edge is not leaving the world: the
## body is held inside on the axis it crossed, keeps sliding along the edge, and is never
## re-seated — the server reads the OSM grid there, which can sit inside the voxel ground.

## 40 m x 40 m block whose OSM grid reads 3 m below the floor the body actually stands on, the
## way the server sees a block edge its voxel `covers()` does not reach.
const CELLS := 11
const LIMIT := (CELLS - 1) * GeographicTerrain.SPACING

var actor: BlockActor
var tick := 0

func before_each() -> void:
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	shape.shape = box
	shape.position = Vector3(0, -0.5, 0)
	floor_body.add_child(shape)
	add_child_autofree(floor_body)
	var ground := GeographicTerrain.new()
	ground.size = Vector2i(CELLS, CELLS)
	ground.heights.resize(CELLS * CELLS)
	ground.heights.fill(-3.0)
	actor = BlockActor.new()
	actor.setup(1, 0, false)
	actor.ground = ground
	add_child_autofree(actor)
	tick = 100
	await wait_physics_frames(2)

func _tick(direction: Vector2) -> void:
	tick += 1
	actor.controls.direction = direction
	actor.controls.command_tick = tick
	actor._rollback_tick(1.0 / 30.0, tick, true)

func test_diagonal_push_into_the_edge_slides_along_it() -> void:
	actor.position = Vector3(LIMIT - 0.5, ArenaActor.CAPSULE_HALF, 20.0)
	for _i in 30:
		_tick(Vector2(1, 1).normalized())
	assert_true(actor.ground.contains(actor.position), "the body stays inside the block")
	assert_gt(actor.position.z, 22.0, "the step along the edge is kept")
	assert_almost_eq(actor.position.y, ArenaActor.CAPSULE_HALF, 0.05, "and it is not re-seated")

func test_body_at_the_edge_walks_back_in() -> void:
	actor.position = Vector3(LIMIT - 0.1, ArenaActor.CAPSULE_HALF, 20.0)
	for _i in 15:
		_tick(Vector2.RIGHT)
	var held := actor.position.x
	for _i in 15:
		_tick(Vector2.LEFT)
	assert_lt(actor.position.x, held - 1.0)
	assert_almost_eq(actor.position.y, ArenaActor.CAPSULE_HALF, 0.05)

func test_body_outside_the_block_may_walk_inwards() -> void:
	actor.position = Vector3(-1.0, ArenaActor.CAPSULE_HALF, 20.0)
	for _i in 15:
		_tick(Vector2.RIGHT)
	assert_true(actor.ground.contains(actor.position))

## The voxel surface answers wherever it is loaded; what it says is the ground here.
class LoadedSurface extends VoxelSurface:
	func seat_height(_x: float, _z: float) -> float:
		return 0.0

func test_a_fallen_body_is_seated_on_the_loaded_voxel_ground() -> void:
	actor.surface = LoadedSurface.new()
	actor.position = Vector3(20.0, GeographicTerrain.BODY_FLOOR - 0.5, 20.0)
	_tick(Vector2.ZERO)
	assert_almost_eq(actor.position.y, ArenaActor.CAPSULE_HALF, 0.001,
		"the voxel top, not the OSM grid 3 m below it")
	assert_true(actor.recovered)

func test_recovered_is_restored_by_a_rollback() -> void:
	assert_has(actor._rollback_state(), ":recovered")
	assert_does_not_have(autofree(ArenaActor.new())._rollback_state(), ":recovered")

## A body far from the field centre stands on ground only its own viewer streams. Both reads must
## see it: `seat_height()` to put the body back, `height_at()` because it is what the server's dig
## and harvest checks ask about the ground next to that body.
func test_seat_height_reads_ground_streamed_by_another_viewer() -> void:
	var samples := WorldSamples.new()
	var envelope := {"revision": "b".repeat(64), "snapshot": {"schema_version": 1, "block_id": "edge",
		"bbox": [0, 0, 0.004, 0.004], "terrain": {"layout": "north_to_south_row_major_nodes",
		"width": 2, "height": 2, "values_m": [5, 5, 5, 5]}, "landcover": {
		"layout": "north_to_south_row_major_cells", "width": 1, "height": 1, "classes": [10]}}}
	assert_eq(samples.configure(envelope), OK)
	var generator: VoxelGeneratorScript = VoxelWorldGenerator.new()
	assert_eq(generator.configure(samples), OK)
	var stream: VoxelStreamScript = VoxelWorldStream.new()
	assert_eq(stream.configure(VoxelWorldStream.directory_for("test-block-edge"), "test-block-edge", generator), OK)
	var terrain := VoxelWorldNode.new()
	assert_eq(terrain.configure(stream, VoxelWorldNode.bounds_for(samples), generator), OK)
	add_child_autofree(terrain)
	terrain.follow(Vector3(8, 0, 8))
	var body := Node3D.new()
	add_child_autofree(body)
	body.position = Vector3(400, 6, 400)
	terrain.attach_viewer(body)
	var reads := VoxelSurface.new()
	reads.bind(terrain, samples)
	var level := -INF
	for _attempt in 600:
		await wait_process_frames(1)
		level = reads.seat_height(400.5, 400.5)
		if is_finite(level): break
	# The ground is smooth: the seat is the OSM height itself, within the refined ray's error.
	var expected := VoxelWorldGenerator.column_height(samples, 400, 400)
	assert_almost_eq(level, expected, 0.1, "the body's own viewer streamed the column, so the seat reads it")
	assert_almost_eq(reads.height_at(400.5, 400.5), expected, 0.1, "and so does every other read beside the body")
