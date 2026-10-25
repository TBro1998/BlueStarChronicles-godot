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
