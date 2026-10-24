extends GutTest
## Swimming and buoyancy: the rules in `swimming.gd`, and a real actor body in a pool.
##
## The body test runs the actor's own rollback tick against real physics (a floor collider) with
## the water surface stubbed, because the point is what the tick does with water — float, kick,
## leap, wade — and a streamed voxel world would only add tens of seconds of meshing to that.

const Swimming = preload("res://scripts/player/swimming.gd")
const C = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const Equipment = preload("res://scripts/player/equipment.gd")

## Water up to `top` over a flat floor at y = 0, everywhere.
class PoolActor extends ArenaActor:
	var top := 3.0
	func _water_surface(feet: Vector3) -> float:
		return top if feet.y < top else -INF

var actor: PoolActor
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
	actor = PoolActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	tick = 100
	await wait_physics_frames(2)

## One rollback tick with this input, the way netfox would run it on the server.
func _tick(direction := Vector2.ZERO, jump := false) -> void:
	tick += 1
	actor.controls.direction = direction
	actor.controls.jump = jump
	actor.controls.command_tick = tick
	actor._rollback_tick(1.0 / 30.0, tick, true)

func _feet() -> float:
	return actor.position.y - ArenaActor.CAPSULE_HALF

func test_surface_is_read_from_the_water_column() -> void:
	var world := {
		Vector3i(0, 1, 0): C.WATER, Vector3i(0, 2, 0): C.WATER, Vector3i(0, 3, 0): C.WATER_FLOW_4,
	}
	var read := func(at: Vector3i) -> int: return int(world.get(at, C.AIR))
	assert_almost_eq(Swimming.surface_over(read, Vector3(0.5, 1.2, 0.5)), 3.0 + 0.5 * 0.9375, 0.001,
		"the top water metre decides the surface, at its level's height")
	assert_eq(Swimming.surface_over(read, Vector3(0.5, 4.2, 0.5)), -INF, "dry feet see no surface")
	assert_eq(Swimming.surface_over(read, Vector3(1.5, 1.2, 0.5)), -INF)

func test_modes_follow_the_depth_over_the_feet() -> void:
	assert_eq(Swimming.mode(-INF, 0.0), "dry")
	assert_eq(Swimming.mode(0.3, 0.0), "wading")
	assert_eq(Swimming.mode(1.0, 0.0), "swimming")
	assert_lt(Swimming.speed_scale("swimming"), Swimming.speed_scale("wading"))
	assert_lt(Swimming.speed_scale("wading"), Swimming.speed_scale("dry"))

func test_a_body_that_falls_in_comes_up_and_floats() -> void:
	actor.position = Vector3(0, 6.0, 0)
	var deepest := INF
	for _i in 150:
		_tick()
		deepest = minf(deepest, _feet())
	var floating := actor.top - Swimming.FLOAT_DEPTH
	assert_lt(deepest, floating, "a body dropped in plunges below its floating depth first")
	assert_almost_eq(_feet(), floating, 0.15, "then settles with its head out of the water")
	assert_almost_eq(actor.velocity.y, 0.0, 0.3, "and stays there")

func test_holding_jump_swims_up_and_a_press_at_the_surface_leaps_out() -> void:
	actor.position = Vector3(0, actor.top - Swimming.FLOAT_DEPTH + ArenaActor.CAPSULE_HALF, 0)
	for _i in 60:
		_tick()
	_tick(Vector2.ZERO, true)
	assert_eq(actor.velocity.y, Swimming.LEAP_SPEED, "a fresh press at the surface is a leap")
	var highest := _feet()
	for _i in 30:
		_tick(Vector2.ZERO, true)
		highest = maxf(highest, _feet())
	# A bank stands at the water's metre top: 1 - 0.9375 above the surface of a source.
	assert_gt(highest, actor.top + 0.2, "the leap carries the feet clear of a bank")

func test_holding_jump_under_water_kicks_upwards() -> void:
	actor.top = 6.0
	actor.position = Vector3(0, 1.0, 0)
	for _i in 10:
		_tick(Vector2.ZERO, true)
	assert_gt(actor.velocity.y, 0.0)
	assert_lte(actor.velocity.y, Swimming.RISE_SPEED + 0.001)

func test_shallow_water_is_waded_at_reduced_speed() -> void:
	actor.top = 0.3
	actor.position = Vector3(0, ArenaActor.CAPSULE_HALF, 0)
	for _i in 5:
		_tick(Vector2.RIGHT)
	assert_almost_eq(actor.velocity.x, Equipment.BASE_MOVE_SPEED * Swimming.WADE_SPEED_SCALE, 0.001)
	assert_almost_eq(_feet(), 0.0, 0.05, "a wading body stays on the floor")

func test_swimming_is_slower_than_walking() -> void:
	actor.position = Vector3(0, 2.0, 0)
	_tick(Vector2.RIGHT)
	assert_almost_eq(actor.velocity.x, Equipment.BASE_MOVE_SPEED * Swimming.SWIM_SPEED_SCALE, 0.001)
