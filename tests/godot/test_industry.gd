extends GutTest
const Executor = preload("res://scripts/simulation/industry_executor.gd")
const Presentation = preload("res://scripts/network/industry_presentation.gd")

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

func test_health_hud_does_not_query_closed_transport():
	var session := LocalSession.new()
	add_child_autofree(session)
	session.own_id = "owner"
	session.finished = true
	session.running = false
	session.resident_view = {"inventory": {"alloy": 0}, "industry": {
		"players": {"owner": {"health": 70}}, "defense": {"status": "ready"}, "order": {}}}
	var residents = load("res://scripts/network/online_residents.gd").new()
	session.add_child(residents)
	# The real UI child reads life even after transport closure; no peer is installed.
	var industry = residents.get_children().filter(func(child): return child.get_script() == Presentation)[0]
	industry._process(0.016)
	assert_true(industry.hud.text.begins_with("生命 70/100"))
	assert_true(industry.configure.disabled)
	assert_true(industry.defense.disabled)

func test_melee_stops_before_entering_player_grid_cell():
	var executor = Executor.new()
	assert_false(executor.should_approach(2.0))
	assert_false(executor.should_approach(2.5))
	assert_true(executor.should_approach(2.6))
	for player_cell in [Vector2(1.3, 0), Vector2(1.1, 0.6), Vector2(1.4, -0.3)]:
		var next: Vector2 = executor.approach_cell(Vector2.ZERO, Vector2.RIGHT, player_cell)
		assert_gte(next.distance_to(player_cell), 1.0, "An off-grid player retains at least a 2m gap")
		assert_lte(next.length(), 1.0)
	assert_eq(executor.approach_cell(Vector2.ZERO, Vector2.RIGHT, Vector2(4, 0)), Vector2.RIGHT)

func test_shooting_checks_actual_wall_range_and_aim():
	var session := LocalSession.new()
	add_child_autofree(session)
	var authority := FieldAuthority.new()
	authority.session = session
	add_child_autofree(authority)
	authority.set_physics_process(false)
	var executor = Executor.new()
	executor.authority = authority
	var target := Vector3(10, 1, 0)
	assert_eq(executor.shot_error(Vector3(0, 1, 0), target, target), "")
	assert_eq(executor.shot_error(Vector3(0, 1, 0), Vector3(0, 1, 10), target), "aim_missed")
	assert_eq(executor.shot_error(Vector3(-20, 1, 0), target, target), "out_of_range")
	var wall := StaticBody3D.new()
	wall.position = Vector3(5, 1, 0)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1, 4, 4)
	shape.shape = box
	wall.add_child(shape)
	session.add_child(wall)
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(executor.shot_error(Vector3(0, 1, 0), target, target), "shot_blocked")
	assert_eq(executor.shot_error(Vector3(7, 1, 0), target, target), "")

func test_processing_station_reports_blocked_route_without_charging():
	var authority := FieldAuthority.new()
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.grid.region = Rect2i(0, 0, 33, 33)
	authority.nav.grid.update()
	authority.committed = {"inventory": {"scrap": 8}, "construction": {"buildings": {"one": {"cell": [16, 16]}}}}
	var executor = Executor.new()
	executor.authority = authority
	assert_ne(executor.station("one", Vector2i(2, 2)), Vector2i(-1, -1))
	for cell in [Vector2i(16, 19), Vector2i(19, 16), Vector2i(16, 13), Vector2i(13, 16)]:
		authority.nav.grid.set_point_solid(cell, true)
	assert_eq(executor.station("one", Vector2i(2, 2)), Vector2i(-1, -1))
	assert_eq(authority.committed.inventory.scrap, 8)
	authority.free()

func test_industry_state_defaults_and_worker_pause():
	var authority := FieldAuthority.new()
	var executor = Executor.new()
	executor.authority = authority
	assert_eq(executor.health("owner"), 100)
	assert_false(executor.dangerous())
	assert_eq(executor.worker(), "")
	authority.committed = {"industry": {"revision": 1, "players": {"owner": {"health": 0}}, "defense": {"status": "active"}, "order": {"resident": "r", "enabled": false, "phase": "input"}}}
	assert_eq(executor.health("owner"), 0)
	assert_true(executor.dangerous())
	assert_eq(executor.worker(), "r", "Stopped in-flight worker still delivers escrow")
	authority.committed.industry.order.phase = "idle"
	assert_eq(executor.worker(), "")
	var tests := ["idle", "input", "output"]
	for phase in tests:
		authority.committed.industry.order.phase = phase
		authority.committed.industry.order.enabled = true
		assert_eq(executor.worker(), "r")
	authority.free()

func test_assigned_industry_worker_finishes_gather_cargo_then_stops_claiming():
	var simulation := FieldSimulation.new()
	add_child_autofree(simulation)
	var unit := simulation.spawn(simulation.DEPOT, 0, "worker")
	simulation.externally_working = "worker"
	unit.cargo = 1
	var initial := simulation.stock
	simulation._work(unit, 0.1)
	assert_eq(simulation.delivered, 1)
	assert_eq(unit.cargo, 0)
	for i in 20: simulation._work(unit, 0.1)
	assert_eq(simulation.stock, initial)
	assert_false(unit.reserved)

func test_dead_actor_rejects_movement_and_jump():
	var actor := ArenaActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	actor.combat_dead = true
	actor.controls.direction = Vector2.RIGHT
	actor.controls.jump = true
	actor.controls.command_tick = 10
	actor._rollback_tick(0.016, 10, true)
	assert_eq(actor.velocity.x, 0.0)
	assert_false(actor.jump_held)
