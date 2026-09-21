extends GutTest

var simulation: FieldSimulation

func before_each() -> void:
	simulation = FieldSimulation.new()
	add_child_autofree(simulation)

func advance(seconds: float) -> void:
	for tick in range(int(seconds * 20)):
		simulation.step(0.05)

func test_faction_index_matches_reference_scan_with_ties_and_deaths() -> void:
	for i in range(60):
		var unit := simulation.spawn(Vector2i(1 + i % 10, 1 + i / 10), i % 4)
		if i % 7 == 0: unit.health = 0
	simulation._rebuild_faction_index()
	for unit: FieldUnit in simulation.units.values():
		var expected: FieldUnit
		var distance := 6.0
		for other: FieldUnit in simulation.units.values():
			if other.health <= 0 or other.faction == unit.faction: continue
			var candidate := unit.cell_position.distance_to(other.cell_position)
			if candidate < distance:
				distance = candidate
				expected = other
		assert_same(simulation._nearest_enemy(unit), expected)

func test_haul_routes_around_wall_and_conserves_inventory() -> void:
	var unit := simulation.spawn(Vector2i(3, 8))
	for tick in range(1600):
		simulation.step(0.05)
		assert_false(simulation.navigation.is_point_solid(Vector2i(unit.cell_position.round())))
	assert_gt(simulation.delivered, 0)
	assert_gt(simulation.transfers, 0)
	assert_eq(simulation.accounted_stock(), 12)

func test_reservation_is_exclusive_with_many_workers() -> void:
	simulation.stock = 1
	for index in range(4):
		simulation.spawn(Vector2i(1, 5 + index))
	advance(40)
	assert_eq(simulation.delivered, 1)
	assert_eq(simulation.accounted_stock(), 1)

func test_handoff_waits_and_preserves_component_brain_and_cargo() -> void:
	var unit := simulation.spawn(Vector2i(15, 8))
	unit.cargo = 1
	var brain: LimboHSM = simulation.brains[unit.unit_id]
	simulation.block_ready[1] = false
	advance(3)
	assert_eq(unit.block, 0)
	assert_lt(unit.cell_position.x, 16.0)
	assert_true(simulation.members[0].has(unit.unit_id))
	simulation.block_ready[1] = true
	advance(1)
	assert_eq(unit.block, 1)
	assert_false(simulation.members[0].has(unit.unit_id))
	assert_true(simulation.members[1].has(unit.unit_id))
	assert_same(simulation.units[unit.unit_id], unit)
	assert_same(simulation.world.entities[0].get_component(FieldUnit), unit)
	assert_same(simulation.brains[unit.unit_id], brain)
	assert_eq(unit.cargo, 1)
	assert_eq(simulation.transfers, 1)

func test_fight_interrupts_releases_reservation_and_resumes() -> void:
	var unit := simulation.spawn(Vector2i(2, 8))
	simulation.step(0.05)
	assert_true(unit.reserved)
	var enemy := simulation.spawn(Vector2i(3, 8), 1)
	enemy.health = 25
	simulation.step(0.05)
	assert_false(unit.reserved)
	assert_eq(enemy.health, 0)
	assert_eq(simulation.kills, 1)
	advance(40)
	assert_gt(simulation.delivered, 0)
	assert_eq(simulation.accounted_stock(), 12)

func test_death_releases_stock_and_drops_carried_goods_once() -> void:
	var victim := simulation.spawn(Vector2i(4, 8))
	victim.health = 25
	victim.cargo = 1
	simulation.stock -= 1
	victim.cooldown = 10
	simulation.spawn(Vector2i(5, 8), 1)
	advance(2)
	assert_eq(victim.health, 0)
	assert_eq(simulation.dropped, 1)
	assert_eq(simulation.accounted_stock(), 12)
	assert_eq(simulation.brains[victim.unit_id].get_active_state().name, &"Dead")

func test_unreachable_goal_does_not_teleport_or_deliver() -> void:
	var unit := simulation.spawn(Vector2i(3, 8))
	for y in range(16):
		simulation.navigation.set_point_solid(Vector2i(16, y))
	advance(20)
	assert_eq(simulation.delivered, 0)
	assert_eq(unit.block, 0)
	assert_eq(simulation.accounted_stock(), 12)

func test_stable_resident_id_cannot_be_overwritten() -> void:
	var resident := simulation.spawn(Vector2i(3, 8), 0, "unit-2")
	assert_not_null(resident)
	assert_null(simulation.spawn(Vector2i(3, 8), 0, "unit-2"))
	var generated := simulation.spawn(Vector2i(4, 8))
	assert_ne(generated.unit_id, resident.unit_id)
	assert_same(simulation.units[resident.unit_id], resident)
	assert_eq(simulation.units.size(), 2)

func test_online_idle_waits_for_confirmed_task() -> void:
	var unit := simulation.spawn(Vector2i(3, 8), 0, "resident")
	simulation.work_orders[unit.unit_id] = null
	advance(5)
	assert_eq(simulation.stock, 12)
	assert_eq(unit.cargo, 0)
	simulation.work_orders[unit.unit_id] = "gather_scrap"
	advance(30)
	assert_gt(simulation.delivered, 0)
	assert_eq(simulation.accounted_stock(), 12)

func test_online_stop_delivers_cargo_without_claiming_again() -> void:
	var unit := simulation.spawn(Vector2i(3, 8), 0, "resident")
	simulation.work_orders[unit.unit_id] = "gather_scrap"
	simulation.step(0.05)
	assert_eq(unit.cargo, 1)
	simulation.work_orders[unit.unit_id] = null
	advance(40)
	assert_eq(simulation.delivered, 1)
	assert_eq(simulation.stock, 11)
	assert_eq(unit.cargo, 0)
	assert_eq(simulation.accounted_stock(), 12)

func test_online_stop_releases_uncollected_reservation() -> void:
	var unit := simulation.spawn(Vector2i(1, 8), 0, "resident")
	simulation.work_orders[unit.unit_id] = "gather_scrap"
	simulation.step(0.05)
	assert_true(unit.reserved)
	simulation.work_orders[unit.unit_id] = null
	advance(2)
	assert_false(unit.reserved)
	assert_eq(simulation.stock, 12)
	assert_eq(simulation.delivered, 0)

func test_non_authority_does_not_simulate() -> void:
	var unit := simulation.spawn(Vector2i(3, 8))
	simulation.authoritative = false
	advance(5)
	assert_eq(unit.cargo, 0)
	assert_eq(simulation.stock, 12)
	assert_null(simulation.spawn(Vector2i(5, 8)))
