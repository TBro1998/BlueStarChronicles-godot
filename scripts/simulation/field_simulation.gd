class_name FieldSimulation
extends Node
## Isolated single-authority laboratory; does not call the production economy.
signal transferred(unit_id: String, from_block: int, to_block: int)

const SIZE := Vector2i(32, 16)
const SOURCE := Vector2i(3, 8)
const DEPOT := Vector2i(28, 8)
var world: World
var units: Dictionary = {}
var brains: Dictionary = {}
var faction_units: Dictionary = {}
var unit_order: Dictionary = {}
var navigation := AStarGrid2D.new()
var members := [{}, {}]
var block_ready := [true, true]
var stock := 12
var delivered := 0
var delivered_by: Dictionary = {}
var dropped := 0
var transfers := 0
var kills := 0
var _serial := 0
var authoritative := true
# Empty in the laboratory/legacy executor; online authority supplies explicit tasks.
var externally_working := ""
var work_orders: Dictionary = {}
var source := SOURCE
var depot := DEPOT
var movement_speed := 4.0 # Grid cells per second; terrain adapter sets metres/cell.
var block_width := 16.0 # Zero disables synthetic laboratory block boundaries.
var movement_guard: Callable
## (unit, from, to) -> bool: false when the step would walk into a vehicle. A
## held unit replans after VEHICLE_REPLAN seconds (parked vehicles weigh down
## the cells under them) and walks through after VEHICLE_PASS, so a resident and
## a vehicle can never wedge each other.
var vehicle_guard: Callable
var vehicle_holds: Dictionary = {} # unit id -> seconds held by vehicle_guard
const VEHICLE_REPLAN := 1.0
const VEHICLE_PASS := 4.0
var terrain_navigation: FieldTerrainNavigation

func _ready() -> void:
	if terrain_navigation != null:
		navigation = terrain_navigation.grid
		source = terrain_navigation.source
		depot = terrain_navigation.depot
		movement_speed = 4.0 / FieldTerrainNavigation.CELL
		block_width = 0.0
	else:
		navigation.region = Rect2i(Vector2i.ZERO, SIZE)
		navigation.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
		navigation.update()
		for y in range(3, 13):
			navigation.set_point_solid(Vector2i(12, y))
	world = World.new()
	add_child(world)
	var rules := FieldSystem.new()
	rules.simulation = self
	world.add_system(rules)
	world.finalize_system_setup()

func spawn(at: Vector2i, faction: int = 0, stable_id: String = "") -> FieldUnit:
	if not stable_id.is_empty() and units.has(stable_id):
		return null
	if not authoritative or not navigation.is_in_boundsv(at) or navigation.is_point_solid(at):
		return null
	if movement_guard.is_valid() and not movement_guard.call(Vector2(at), Vector2(at)):
		return null
	var unit := FieldUnit.new()
	_serial += 1
	if stable_id.is_empty():
		while units.has("unit-%d" % _serial):
			_serial += 1
	unit.unit_id = "unit-%d" % _serial if stable_id.is_empty() else stable_id
	unit.cell_position = Vector2(at)
	unit.block = block_at(unit.cell_position)
	unit.faction = faction
	var entity := Entity.new()
	entity.add_component(unit)
	# Passing [unit] to add_entity would clone it in GECS _initialize.
	# Keep the same instance for rules, queries and behavior callbacks.
	world.add_entity(entity)
	units[unit.unit_id] = unit
	members[unit.block][unit.unit_id] = true
	var brain := LimboHSM.new()
	entity.add_child(brain)
	brain.update_mode = LimboHSM.MANUAL
	var work := LimboState.new().named("Work")
	var fight := LimboState.new().named("Fight")
	var dead := LimboState.new().named("Dead")
	work.call_on_update(func(delta: float): _work(unit, delta))
	fight.call_on_update(func(delta: float): _fight(unit, delta))
	brain.add_child(work)
	brain.add_child(fight)
	brain.add_child(dead)
	brain.add_transition(work, fight, &"threat")
	brain.add_transition(fight, work, &"clear")
	brain.add_transition(work, dead, &"dead")
	brain.add_transition(fight, dead, &"dead")
	brain.initial_state = work
	brain.initialize(entity)
	brain.set_active(true)
	brains[unit.unit_id] = brain
	return unit

func step(delta: float) -> void:
	if authoritative and delta > 0.0 and delta <= 0.25:
		_rebuild_faction_index()
		world.process(delta)

func _rebuild_faction_index() -> void:
	# Once per step, preserving insertion order for exact nearest-target ties.
	# Health is checked at query time because another unit can die this step.
	faction_units.clear()
	unit_order.clear()
	for unit: FieldUnit in units.values():
		unit_order[unit.unit_id] = unit_order.size()
		if not faction_units.has(unit.faction): faction_units[unit.faction] = []
		faction_units[unit.faction].append(unit)

func tick_unit(unit: FieldUnit, delta: float) -> void:
	var brain: LimboHSM = brains[unit.unit_id]
	if unit.health <= 0:
		brain.dispatch(&"dead")
		return
	unit.cooldown = maxf(0.0, unit.cooldown - delta)
	var enemy := _nearest_enemy(unit)
	unit.target_id = enemy.unit_id if enemy != null else ""
	if enemy != null:
		_release_reservation(unit)
		brain.dispatch(&"threat")
	else:
		brain.dispatch(&"clear")
	brain.update(delta)

func _nearest_enemy(unit: FieldUnit) -> FieldUnit:
	var best: FieldUnit
	var distance := 6.0
	for faction in faction_units:
		if faction == unit.faction: continue
		for other: FieldUnit in faction_units[faction]:
			if other.health <= 0: continue
			var candidate := unit.cell_position.distance_to(other.cell_position)
			if candidate < distance or (best != null and candidate == distance and unit_order[other.unit_id] < unit_order[best.unit_id]):
				distance = candidate
				best = other
	return best

func _work(unit: FieldUnit, delta: float) -> void:
	if unit.unit_id == externally_working and unit.cargo == 0 and not unit.reserved:
		return
	if unit.faction != 0:
		return
	if unit.cargo > 0:
		if _move(unit, depot, delta):
			delivered += unit.cargo
			delivered_by[unit.unit_id] = int(delivered_by.get(unit.unit_id, 0)) + unit.cargo
			unit.cargo = 0
		return
	if work_orders.has(unit.unit_id) and work_orders[unit.unit_id] != "gather_scrap":
		_release_reservation(unit)
		unit.path.clear()
		return
	if not unit.reserved:
		if stock <= 0:
			return
		stock -= 1
		unit.reserved = true
	if _move(unit, source, delta):
		unit.reserved = false
		unit.cargo = 1

func _path(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	return terrain_navigation.find_path(from, to) if terrain_navigation != null else navigation.get_id_path(from, to)

func _fight(unit: FieldUnit, delta: float) -> void:
	var enemy: FieldUnit = units.get(unit.target_id)
	if enemy == null or enemy.health <= 0:
		return
	if unit.cell_position.distance_to(enemy.cell_position) > 1.1:
		_move(unit, Vector2i(enemy.cell_position.round()), delta)
		return
	# Check adjacency against the navigation grid: never hit through a wall.
	var route := _path(Vector2i(unit.cell_position.round()), Vector2i(enemy.cell_position.round()))
	if route.is_empty() or route.size() > 2:
		return
	if unit.cooldown <= 0.0:
		unit.cooldown = 0.65
		enemy.health = maxi(0, enemy.health - 25)
		if enemy.health == 0:
			_release_reservation(enemy)
			dropped += enemy.cargo
			enemy.cargo = 0
			enemy.path.clear()
			kills += 1
			var brain: LimboHSM = brains[enemy.unit_id]
			brain.dispatch(&"dead")

func _release_reservation(unit: FieldUnit) -> void:
	if unit.reserved:
		stock += 1
		unit.reserved = false

func _move(unit: FieldUnit, goal: Vector2i, delta: float) -> bool:
	if movement_guard.is_valid() and not movement_guard.call(unit.cell_position, unit.cell_position):
		return false
	if unit.cell_position.distance_to(Vector2(goal)) < 0.01:
		return true
	if unit.destination != goal or unit.path.is_empty():
		unit.destination = goal
		unit.path = Array(_path(Vector2i(unit.cell_position.round()), goal), TYPE_VECTOR2I, "", null)
		# Include the rounded start so replanning cannot cut an obstacle corner.
	if unit.path.is_empty():
		return false
	var next := unit.cell_position.move_toward(Vector2(unit.path[0]), delta * movement_speed)
	if movement_guard.is_valid() and not movement_guard.call(unit.cell_position, next):
		return false
	if vehicle_guard.is_valid() and not vehicle_guard.call(unit, unit.cell_position, next):
		# Clamped so the counter saturates at VEHICLE_PASS instead of growing
		# without bound. A waved-through unit keeps its entry until a step is
		# actually allowed, otherwise the next refusal would clear it and the
		# unit would stall against the vehicle instead of walking through.
		var held: float = minf(vehicle_holds.get(unit.unit_id, 0.0) + delta, VEHICLE_PASS)
		vehicle_holds[unit.unit_id] = held
		if held < VEHICLE_PASS:
			if held >= VEHICLE_REPLAN and held - delta < VEHICLE_REPLAN: unit.path.clear()
			return false
	else:
		vehicle_holds.erase(unit.unit_id)
	var destination_block := block_at(next)
	if destination_block != unit.block:
		if not block_ready[destination_block]:
			return false
		var old := unit.block
		# Atomic single-thread handoff: same component, brain, path and world position.
		members[old].erase(unit.unit_id)
		members[destination_block][unit.unit_id] = true
		unit.block = destination_block
		unit.cell_position = next
		transfers += 1
		transferred.emit(unit.unit_id, old, destination_block)
	unit.cell_position = next
	if next.distance_to(Vector2(unit.path[0])) < 0.01:
		unit.path.pop_front()
	return unit.cell_position.distance_to(Vector2(goal)) < 0.01

func block_at(at: Vector2) -> int:
	return 0 if block_width <= 0.0 or at.x < block_width else 1

func accounted_stock() -> int:
	var total := stock + delivered + dropped
	for unit: FieldUnit in units.values():
		total += unit.cargo + int(unit.reserved)
	return total
