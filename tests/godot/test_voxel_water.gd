extends GutTest
## Flowing water: the rule `VoxelWater` applies, and the ids and models that draw it.
##
## The simulation is run against a dictionary world rather than a streamed terrain: what this
## file owns is *which* metre holds which water after each step, and a dictionary answers that
## exactly. The server's own wiring (edit hook, apply, broadcast) reuses paths the sync tests
## already cover.

const Water = preload("res://scripts/world/voxel/voxel_water.gd")
const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")
const C = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

## Vector3i -> block id over a default of air, with a stone floor at y = 0 everywhere.
class WaterWorld:
	var blocks := {}

	func read(at: Vector3i) -> int:
		if blocks.has(at):
			return int(blocks[at])
		return C.STONE if at.y <= 0 else C.AIR

	func apply(edits: Array[Dictionary]) -> void:
		for edit: Dictionary in edits:
			blocks[edit.position] = int(edit.block)

var world: WaterWorld
var water: Water

func before_each() -> void:
	world = WaterWorld.new()
	water = Water.new(world.read)

## Run steps until nothing is queued, applying each step's edits before the next one the way the
## server does. Bounded, so a rule that never settles fails instead of hanging.
func _run(limit := 200) -> int:
	for count in limit:
		if water.pending() == 0:
			return count
		world.apply(water.step())
	fail_test("water did not settle in %d steps" % limit)
	return limit

## A source sea: every metre of the box at y = 1.
func _sea(from: Vector2i, to: Vector2i) -> void:
	for z in range(from.y, to.y + 1):
		for x in range(from.x, to.x + 1):
			world.blocks[Vector3i(x, 1, z)] = C.WATER

func test_level_helpers_round_trip() -> void:
	assert_eq(C.water_level(C.WATER), 8)
	assert_eq(C.water_level(C.WATER_FALLING), 8)
	for level in range(1, 8):
		assert_eq(C.water_level(C.flow_block(level)), level, "level %d" % level)
	assert_eq(C.flow_block(0), C.AIR)
	assert_eq(C.water_level(C.STONE), 0)
	assert_true(C.is_water(C.WATER) and C.is_water(C.WATER_FLOW_1) and C.is_water(C.WATER_FALLING))
	assert_false(C.is_flowing_water(C.WATER), "a source is not flowing water")
	assert_gte(C.MAX_ID, C.WATER_SURFACE_7)
	for level in range(1, 8):
		assert_eq(C.water_level(C.surface_block(level)), level, "surface level %d" % level)
		assert_false(C.is_flowing_water(C.surface_block(level)), "a still surface does not flow")
	assert_eq(C.surface_block(8), C.WATER)
	assert_eq(C.surface_block(0), C.AIR)

func test_water_is_never_ground_and_never_a_wall() -> void:
	for id: int in C.WATERS:
		assert_true(C.is_passable(id), "%d must be passable" % id)
		assert_true(C.is_see_through(id), "%d must not cull its neighbours" % id)
		assert_false(VoxelSurface.stands_on(id), "%d must not be ground" % id)
		assert_false(C.is_placeable(id) or C.is_diggable(id), "%d is not a player block" % id)
		assert_true(VoxelWorldNode.open_for_placing(id), "a block may be placed into %d" % id)
	assert_false(VoxelWorldNode.open_for_placing(C.STONE))

func test_a_still_surface_stays_when_disturbed() -> void:
	# A river's partial top metre beside open ground: poking it must not drain or move it.
	world.blocks[Vector3i(0, 1, 0)] = C.WATER_SURFACE_4
	world.blocks[Vector3i(1, 1, 0)] = C.STONE
	water.disturb(Vector3i(0, 1, 0))
	_run()
	assert_eq(world.read(Vector3i(0, 1, 0)), C.WATER_SURFACE_4)

func test_still_water_stays_still_when_disturbed() -> void:
	# A sea at rest inside a stone rim: nothing next to it is open, so poking it changes nothing.
	_sea(Vector2i(0, 0), Vector2i(5, 5))
	for z in range(-1, 7):
		for x in range(-1, 7):
			if x < 0 or z < 0 or x > 5 or z > 5:
				world.blocks[Vector3i(x, 1, z)] = C.STONE
	water.disturb(Vector3i(2, 1, 2))
	_run()
	assert_eq(water.moved, 0, "a sea at rest must not produce edits")

func test_a_channel_fills_one_level_less_per_metre() -> void:
	# A source at x = 0 and an open flat channel east of it, walled on both sides.
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	for x in range(-1, 12):
		world.blocks[Vector3i(x, 1, 1)] = C.STONE
		world.blocks[Vector3i(x, 1, -1)] = C.STONE
	world.blocks[Vector3i(-1, 1, 0)] = C.STONE
	water.disturb(Vector3i(1, 1, 0))
	_run()
	for x in range(1, 8):
		assert_eq(world.read(Vector3i(x, 1, 0)), C.flow_block(8 - x), "metre %d" % x)
	assert_eq(world.read(Vector3i(8, 1, 0)), C.AIR, "water reaches seven metres and stops")
	assert_eq(world.read(Vector3i(0, 1, 0)), C.WATER, "the source itself never moves")

func test_water_falls_before_it_spreads() -> void:
	# A source on a ledge at y = 3 with a drop beside it to the floor.
	world.blocks[Vector3i(0, 2, 0)] = C.STONE
	world.blocks[Vector3i(0, 3, 0)] = C.WATER
	water.disturb(Vector3i(1, 3, 0))
	_run()
	assert_eq(world.read(Vector3i(1, 3, 0)), C.WATER_FLOW_7, "spills off the source")
	assert_eq(world.read(Vector3i(1, 2, 0)), C.WATER_FALLING, "then falls")
	assert_eq(world.read(Vector3i(1, 1, 0)), C.WATER_FALLING, "all the way down")
	# Over the drop the spilled metre does not also spread sideways at its own level.
	assert_eq(world.read(Vector3i(2, 3, 0)), C.AIR, "no sideways spread over a drop")
	# Where it lands it spreads again at full strength.
	assert_eq(world.read(Vector3i(2, 1, 0)), C.WATER_FLOW_7)
	assert_eq(world.read(Vector3i(1, 1, 1)), C.WATER_FLOW_7)

func test_cutting_the_source_drains_the_channel() -> void:
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	water.disturb(Vector3i(1, 1, 0))
	_run()
	assert_gt(water.moved, 0)
	world.blocks[Vector3i(0, 1, 0)] = C.STONE
	water.disturb(Vector3i(0, 1, 0))
	_run()
	for x in range(-8, 9):
		for z in range(-8, 9):
			assert_false(C.is_water(world.read(Vector3i(x, 1, z))), "water left at %d,%d" % [x, z])

func test_water_never_overwrites_a_block() -> void:
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	world.blocks[Vector3i(1, 1, 0)] = C.CROP_WHEAT
	world.blocks[Vector3i(-1, 1, 0)] = C.BLOCK_WALL
	water.disturb(Vector3i(0, 1, 0))
	_run()
	assert_eq(world.read(Vector3i(1, 1, 0)), C.CROP_WHEAT)
	assert_eq(world.read(Vector3i(-1, 1, 0)), C.BLOCK_WALL)

func test_a_metre_that_may_not_be_written_stays_dry() -> void:
	# Outside the streamed world water must not land on ground that does not exist yet.
	water = Water.new(world.read, func(at: Vector3i) -> bool: return at.x < 3)
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	water.disturb(Vector3i(1, 1, 0))
	_run()
	assert_eq(world.read(Vector3i(2, 1, 0)), C.WATER_FLOW_6)
	assert_eq(world.read(Vector3i(3, 1, 0)), C.AIR)

func test_one_step_is_bounded() -> void:
	# A wide flood queues far more than one step may take; the rest waits instead of costing the
	# server one long frame.
	for x in range(0, 40):
		for z in range(0, 40):
			water.disturb(Vector3i(x, 1, z))
	assert_gt(water.pending(), Water.MAX_UPDATES)
	water.step()
	assert_gt(water.pending(), 0)

func test_advance_takes_at_most_one_step_per_call() -> void:
	# The caller writes a step's edits only after `advance` returns, so a second step in the same
	# call would read water that is not there yet.
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	water.disturb(Vector3i(1, 1, 0))
	var edits := water.advance(Water.TICK_SECONDS * 10.0)
	world.apply(edits)
	assert_eq(world.read(Vector3i(1, 1, 0)), C.WATER_FLOW_7)
	assert_eq(world.read(Vector3i(2, 1, 0)), C.AIR, "only one metre per step")

func test_every_water_id_is_one_shared_fluid_without_collision() -> void:
	var builder := Library.new()
	var library := builder.build(true)
	assert_eq(Library.validate(library), "")
	var models := library.get_models()
	var fluid: VoxelBlockyFluid = null
	for id: int in C.WATERS:
		var model: VoxelBlockyModel = models[id]
		assert_true(model is VoxelBlockyModelFluid, "%d must be a fluid model" % id)
		var water_model := model as VoxelBlockyModelFluid
		if fluid == null:
			fluid = water_model.fluid
		assert_eq(water_model.fluid, fluid, "every level must share one fluid, or the mesher will not blend them")
		assert_eq(water_model.level, C.water_level(id))
		assert_eq(water_model.get_collision_aabbs().size(), 0, "a body passes through water")
		assert_eq(water_model.get_collision_mask(), 0)
		assert_gt(water_model.transparency_index, 0, "a bank behind water must still be drawn")
	assert_not_null(fluid.material, "water needs its flow material")

func test_water_beside_unloaded_ground_waits_instead_of_drying_out() -> void:
	# A source with a channel beside it, but the channel's ground is not streamed yet: deciding it
	# then would read the source as air. It must wait, then flow once the ground arrives.
	var loaded := [false]
	water = Water.new(world.read, func(at: Vector3i) -> bool: return loaded[0] or at.x < 1)
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	water.disturb(Vector3i(1, 1, 0))
	world.apply(water.step())
	assert_eq(world.read(Vector3i(1, 1, 0)), C.AIR)
	assert_gt(water.parked(), 0, "the unstreamed metres are kept, not dropped")
	assert_false(water.idle())
	loaded[0] = true
	for _i in 200:
		world.apply(water.advance(Water.PARKED_RETRY_SECONDS))
		if water.idle(): break
	assert_eq(world.read(Vector3i(1, 1, 0)), C.WATER_FLOW_7, "flows once its ground is there")
	assert_true(water.idle())

func test_a_queue_saved_mid_flow_resumes_in_a_new_simulation() -> void:
	world.blocks[Vector3i(0, 1, 0)] = C.WATER
	water.disturb(Vector3i(1, 1, 0))
	for _i in 3:
		world.apply(water.step())
	assert_eq(world.read(Vector3i(4, 1, 0)), C.AIR, "stopped mid-flow")
	var saved := water.export_queue()
	assert_gt(saved.size(), 0)
	# A restarted server: same world on disk, a fresh simulation fed the saved queue.
	var restarted := Water.new(world.read)
	assert_eq(restarted.import_queue(saved), saved.size() / 3)
	water = restarted
	_run()
	assert_eq(world.read(Vector3i(7, 1, 0)), C.WATER_FLOW_1, "the stream carries on to its full reach")

func test_the_edit_log_survives_a_restart_as_a_catch_up_baseline() -> void:
	var log := VoxelSync.new()
	log.record(Vector3i(1, 2, 3), C.AIR)
	log.record(Vector3i(1, 2, 3), C.WATER_FLOW_5)
	log.record(Vector3i(4, 5, 6), C.BLOCK_WALL)
	var saved := log.export_state()
	var restarted := VoxelSync.new()
	assert_eq(restarted.import_state(saved), 2, "one final value per metre")
	assert_eq(restarted.seq, log.seq, "sequences carry on")
	var blocks := {}
	for entry: Dictionary in restarted.catch_up():
		blocks[entry.position] = int(entry.block)
	assert_eq(blocks, {Vector3i(1, 2, 3): C.WATER_FLOW_5, Vector3i(4, 5, 6): C.BLOCK_WALL})
	var next := restarted.record(Vector3i(0, 0, 0), C.AIR)
	assert_eq(int(next.seq), log.seq + 1)
