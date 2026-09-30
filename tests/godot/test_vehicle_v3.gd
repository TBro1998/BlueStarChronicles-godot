extends GutTest
## V3: hover and rotor locomotion, and the LimboAI chore machine that drives
## parked vehicles through harvest and escort tasks.
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const Templates = preload("res://scripts/vehicle/vehicle_templates.gd")
const Drive = preload("res://scripts/vehicle/vehicle_drive.gd")
const Executor = preload("res://scripts/simulation/industry_executor.gd")
const Brain = preload("res://scripts/vehicle/vehicle_brain.gd")
const Sync = preload("res://scripts/network/vehicle_sync.gd")

class RiverSamples extends WorldSamples:
	func _init() -> void:
		extent_m = Vector2(128, 128)
	func ground_at(x: float, _z: float) -> float:
		return -1.0 if absf(x - 64.0) < 6.0 else 0.0
	func height_at(_x: float, _z: float) -> float:
		return 0.0
	func water_column_at(x: float, z: float) -> Vector3:
		return Vector3(-2.0 if absf(x - 64.0) < 6.0 else 100.0, 0.2, ground_at(x, z))
	func class_at(_x: float, _z: float) -> int:
		return 30

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

class QuietActor extends BlockActor:
	func _ready() -> void: pass

## Deterministic world facts so the machine alone decides the chore.
class StubExecutor extends "res://scripts/simulation/industry_executor.gd":
	var bites: Array = []
	var reachable := true
	func vehicle_bite(_id: String, _v: Dictionary, room: int) -> Dictionary:
		return bites[0] if room > 0 and not bites.is_empty() else {}
	func vehicle_goal(_id: String, _v: Dictionary, requested: Vector2i) -> Vector2i:
		return requested if reachable else Vector2i(-1, -1)
	func vehicle_exit(_id: String, _v: Dictionary) -> Vector2i:
		return Vector2i(12, 10)

func river_executor() -> Executor:
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	authority.set_physics_process(false)
	var samples := RiverSamples.new()
	var ground := GeographicTerrain.new()
	assert_eq(ground.configure(samples), OK)
	authority.nav = FieldTerrainNavigation.new()
	assert_true(authority.nav.configure(samples, ground, Vector2(64, 64)), authority.nav.error)
	for y in authority.nav.WIDTH:
		for x in authority.nav.WIDTH:
			if authority.nav.grid.is_point_solid(Vector2i(x, y)): authority.terrain_solids.append(Vector2i(x, y))
	authority.committed = {"construction": {"buildings": {}}, "industry": {"vehicles": {}}}
	var executor := Executor.new()
	executor.authority = authority
	return executor

func stats(template: String) -> Dictionary:
	return Rules.validate(Templates.blueprint(template)).stats

func test_new_templates_are_valid_hover_and_rotor_designs() -> void:
	assert_eq(Rules.validate(Templates.blueprint("hovercraft")).errors, [])
	assert_eq(Rules.validate(Templates.blueprint("rotorcraft")).errors, [])
	assert_eq(stats("hovercraft").locomotion_kinds, ["hover"])
	var rotor := stats("rotorcraft")
	assert_eq(rotor.locomotion_kinds, ["rotor"])
	assert_gt(float(rotor.lift), float(rotor.mass) * Rules.GRAVITY * Rules.LIFT_MARGIN, "升力须留 20% 余量")
	assert_eq(float(rotor.slope), 90.0, "旋翼机不受坡度限制")

## 2x1m deck with a rotor at each corner and the core, engine and battery
## between them.
func rotor_design(extra: Array = []) -> Dictionary:
	var list := []
	var add := func(def: String, pos: Vector3i): list.append(Rules.part(list.size(), def, pos, 0))
	add.call("deck", Vector3i(0, 0, 0))
	add.call("deck", Vector3i(2, 0, 0))
	add.call("core", Vector3i(1, 1, 0))
	add.call("battery", Vector3i(1, 1, 1))
	add.call("engine", Vector3i(2, 1, 0))
	for x in [0, 3]:
		for z in [0, 1]: add.call("rotor", Vector3i(x, 1, z))
	for entry in extra: add.call(entry[0], entry[1])
	return {"schema": Rules.SCHEMA, "name": "r", "parts": list}

func test_rotor_rules_need_open_sky_lift_and_balance() -> void:
	assert_eq(Rules.validate(rotor_design()).errors, [])
	var roofed := Rules.validate(rotor_design([["frame", Vector3i(0, 3, 0)]]))
	assert_has(roofed.errors, "rotor_blocked", "旋翼上方任何高度的部件都会挡住气流")
	var heavy := Rules.validate(rotor_design([["cargo", Vector3i(1, 2, 0)], ["deck", Vector3i(1, 4, 0)], ["deck", Vector3i(1, 5, 0)], ["deck", Vector3i(1, 6, 0)]]))
	assert_has(heavy.errors, "lift_insufficient")
	assert_does_not_have(heavy.errors, "underpowered", "升力不足时不再重复报动力不足")
	var lopsided := Rules.validate(rotor_design([["beam", Vector3i(1, 0, 2)], ["beam", Vector3i(2, 0, 2)], ["cargo", Vector3i(1, 1, 3)]]))
	assert_has(lopsided.errors, "rotor_unbalanced", "重心偏离旋翼覆盖范围")
	var mixed := Rules.validate(rotor_design([["wheel_steer", Vector3i(4, 0, 0)]]))
	assert_has(mixed.errors, "mixed_locomotion")

func test_hover_pads_are_grounded_like_wheels() -> void:
	var design := Templates.blueprint("hovercraft")
	design.parts[1].pos = [0, 0, 0] # the deck sinks into its pad
	var report := Rules.validate(design)
	assert_true(report.errors.has("overlap") or report.errors.has("ground_clearance"))

func test_each_locomotion_sees_its_own_terrain() -> void:
	var executor := river_executor()
	var nav := executor.authority.nav
	var west := Vector2i(4, 16)
	var east := Vector2i(28, 16)
	var wheel: Dictionary = executor.vehicle_terrain("wheel")
	assert_true(Drive.route(wheel, west, east, 25.0, 0).is_empty(), "轮式不能过河")
	var hover: Dictionary = executor.vehicle_terrain("hover")
	var crossing := Drive.route(hover, west, east, 20.0, 0)
	assert_false(crossing.is_empty(), "悬浮可以越过水面")
	var mid := crossing[crossing.size() / 2]
	assert_almost_eq(Drive.height(hover, mid), 0.2, 0.001, "悬浮在水面高度")
	var rotor: Dictionary = executor.vehicle_terrain("rotor")
	assert_eq(Drive.route(rotor, west, east, 90.0, 0).size(), east.x - west.x + 1, "旋翼直线飞越")
	# A building stops every mode, including the air.
	for y in nav.WIDTH: nav.grid.set_point_solid(Vector2i(8, y), true)
	executor.authority.nav_revision += 1
	assert_true(Drive.route(executor.vehicle_terrain("rotor"), west, east, 90.0, 0).is_empty(), "建筑挡住旋翼")
	assert_true(Drive.route(executor.vehicle_terrain("hover"), west, east, 20.0, 0).is_empty())

func test_rotorcraft_climb_to_cruise_and_hovercraft_ride_the_water() -> void:
	var executor := river_executor()
	var nav := executor.authority.nav
	var rotor := {"owner": "alice", "status": "ready", "blueprint": Templates.blueprint("rotorcraft"), "hash": "r", "cell": [4, 16]}
	assert_almost_eq(executor.vehicle_position("r", rotor).y, 0.0, 0.001, "停在地面")
	var points := PackedVector2Array([nav.world_xz(Vector2(4, 16)), nav.world_xz(Vector2(28, 16))])
	executor.vehicle_motion["r"] = {"motion": Drive.motion(points, 0.0)}
	assert_almost_eq(executor.vehicle_position("r", rotor).y, 0.0, 0.001, "起飞前贴地")
	executor.vehicle_motion.r.motion.s = 1.0
	assert_almost_eq(executor.vehicle_position("r", rotor).y, 1.0, 0.001, "45° 爬升")
	executor.vehicle_motion.r.motion.s = 10.0
	assert_almost_eq(executor.vehicle_position("r", rotor).y, Executor.ROTOR_CRUISE, 0.001, "巡航高度")
	executor.vehicle_motion.r.motion.s = 20.0
	assert_almost_eq(executor.vehicle_position("r", rotor).y, 0.2 + Executor.ROTOR_CRUISE, 0.001, "河面上保持离水巡航")
	executor.vehicle_motion.clear()
	rotor.cell = [16, 16]
	assert_almost_eq(executor.vehicle_position("r", rotor).y, 0.2 + Executor.ROTOR_CRUISE, 0.001, "水面上空悬停")
	var hover := {"owner": "alice", "status": "ready", "blueprint": Templates.blueprint("hovercraft"), "hash": "h", "cell": [16, 16]}
	assert_almost_eq(executor.vehicle_position("h", hover).y, 0.2, 0.001, "悬浮在水面")
	var wheels := {"owner": "alice", "status": "ready", "blueprint": Templates.blueprint("transport"), "hash": "t", "cell": [16, 16]}
	assert_almost_eq(executor.vehicle_position("t", wheels).y, -1.0, 0.001)

func test_rotors_fly_through_corners_without_pivoting() -> void:
	var points := PackedVector2Array([Vector2.ZERO, Vector2(0, -10), Vector2(10, -10)])
	var m := Drive.motion(points, 0.0)
	var s := stats("rotorcraft")
	for i in 40: Drive.advance(m, s, 0.1)
	assert_gt(float(m.s), 11.0, "拐角不减速到零")

# --- LimboAI chores ---------------------------------------------------------

func chore_executor() -> StubExecutor:
	var session := LocalSession.new()
	add_child_autofree(session)
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	authority.set_physics_process(false)
	authority.session = session
	authority.nav = FieldTerrainNavigation.new() # origin 0: cell = metres / 2
	authority.committed = {"construction": {"buildings": {"factory": {"type": "vehicle_factory", "owner": "alice", "status": "completed", "cell": [10, 10]}}},
		"industry": {"vehicles": {}, "players": {"alice": {"health": 100}}}}
	var executor := StubExecutor.new()
	executor.authority = authority
	return executor

func harvester() -> Dictionary:
	return {"owner": "alice", "factory": "factory", "status": "ready", "blueprint": Templates.blueprint("harvester"), "hash": "h",
		"cell": [12, 10], "task": "harvest", "anchor": [25, 25]}

func think(executor: StubExecutor, v: Dictionary, now := 0) -> Dictionary:
	return executor.vehicle_brain().think("v1", v, executor.vehicle_state(v), now)

func test_harvest_cycle_runs_through_the_state_machine() -> void:
	var executor := chore_executor()
	executor.bites = [{"kind": "tree", "id": "tree:1:2:3"}]
	var v := harvester()
	var chore := think(executor, v)
	assert_eq(chore.action, "vehicle_route")
	assert_eq(chore.payload.goal, [25, 25], "先开往采集点")
	assert_eq(executor.vehicle_brain().mode("v1"), "Return")
	v.cell = [25, 25]
	chore = think(executor, v)
	assert_eq(chore.action, "vehicle_harvest")
	assert_eq(chore.payload.target, "tree:1:2:3")
	assert_eq(executor.vehicle_brain().mode("v1"), "Gather")
	v.cargo = {"wood": int(executor.vehicle_stats(v).cargo)}
	chore = think(executor, v)
	assert_eq([chore.action, chore.payload.goal], ["vehicle_route", [12, 10]], "装满后运回工厂")
	assert_eq(executor.vehicle_brain().mode("v1"), "Haul")
	v.cell = [12, 10]
	chore = think(executor, v)
	assert_eq(chore.action, "vehicle_unload")
	assert_eq(executor.vehicle_brain().mode("v1"), "Unload")
	v.erase("cargo")
	chore = think(executor, v)
	assert_eq([chore.action, chore.payload.goal], ["vehicle_route", [25, 25]], "卸货后返回")

func test_manual_order_interrupts_and_a_new_task_restarts_the_chore() -> void:
	var executor := chore_executor()
	executor.bites = [{"kind": "tree", "id": "tree:1:2:3"}]
	var v := harvester()
	v.cell = [25, 25]
	assert_eq(think(executor, v).action, "vehicle_harvest")
	# vehicle_order clears the task; the vehicle is then parked somewhere else.
	v.erase("task")
	v.erase("anchor")
	v.cell = [20, 20]
	var chore := think(executor, v)
	assert_false(chore.has("action"), "人工指令后不再自动采集")
	assert_eq(executor.vehicle_brain().mode("v1"), "Idle")
	v.task = "harvest"
	v.anchor = [20, 21]
	assert_eq(think(executor, v).action, "vehicle_harvest", "新任务从采集开始")
	v.anchor = [30, 30]
	assert_eq(think(executor, v).payload.goal, [30, 30], "改锚点立即重新规划")

func test_exhausted_and_unreachable_targets_wait_and_recover() -> void:
	var executor := chore_executor()
	var v := harvester()
	v.cell = [25, 25]
	var chore := think(executor, v)
	assert_false(chore.has("action"), "资源耗尽不写入")
	assert_eq(chore.wait, Brain.EXHAUSTED_MS)
	assert_eq(executor.vehicle_brain().mode("v1"), "Exhausted")
	executor.bites = [{"kind": "crop", "id": "crop:1:1:1"}]
	assert_eq(think(executor, v).action, "vehicle_harvest", "资源恢复后继续")
	executor.reachable = false
	v.cell = [12, 10]
	chore = think(executor, v, 1000)
	assert_false(chore.has("action"))
	assert_eq(executor.vehicle_brain().mode("v1"), "Stalled")
	assert_eq(chore.wait, Brain.STALL_MS)
	assert_eq(think(executor, v, 3000).wait, Brain.STALL_MS - 2000, "受阻期间不反复寻路")
	executor.reachable = true
	assert_eq(think(executor, v, 6500).payload.goal, [25, 25], "到期后重试")

func test_machines_rebuild_from_committed_state_after_restart() -> void:
	var executor := chore_executor()
	var v := harvester()
	v.cell = [20, 20]
	v.cargo = {"wood": int(executor.vehicle_stats(v).cargo)}
	var before := think(executor, v)
	assert_eq(executor.vehicle_brain().mode("v1"), "Haul")
	var restarted := chore_executor()
	restarted.authority.committed = executor.authority.committed
	assert_eq(think(restarted, v), before, "重启后由已提交状态推出同一步")
	assert_eq(restarted.vehicle_brain().mode("v1"), "Haul")
	executor.vehicle_brain().prune({})
	assert_eq(executor.vehicle_brain().mode("v1"), "", "车辆消失时释放状态机")

func test_escort_waits_for_an_absent_owner_and_follows_when_back() -> void:
	var executor := chore_executor()
	var v := harvester()
	v.task = "escort"
	v.erase("anchor")
	var chore := think(executor, v)
	assert_false(chore.has("action"))
	assert_eq(executor.vehicle_brain().mode("v1"), "Waiting")
	var session := executor.authority.session
	var actor := QuietActor.new()
	actor.position = Vector3(24 * 2.0, 0, 10 * 2.0)
	session.add_child(actor)
	session.actor_ids.append("alice")
	session.actors.append(actor)
	chore = think(executor, v)
	assert_eq([chore.get("action"), chore.payload.goal], ["vehicle_route", [24, 10]], "主人回来后跟上")
	assert_eq(executor.vehicle_brain().mode("v1"), "Follow")
	v.cell = [22, 10]
	assert_false(think(executor, v).has("action"), "距离够近时不动")
	executor.authority.committed.industry.players.alice.health = 0
	think(executor, v)
	assert_eq(executor.vehicle_brain().mode("v1"), "Waiting", "主人倒下时原地等待")

# --- Resident driving -------------------------------------------------------

const Reducer = preload("res://scripts/simulation/industry_authority.gd")

func crew_state() -> Dictionary:
	return {"inventory": {"scrap": 0}, "resources": {"scrap": 4, "ruins": {}},
		"residents": {"r1": {"owner": "alice", "work": null}, "r2": {"owner": "alice", "work": null}, "r3": {"owner": "bob", "work": null}},
		"campaign": {"block": "home", "assets": {"alice": {"status": "active", "kind": "ship", "inventory": {"scrap": 500, "alloy": 200}, "shield": 100, "health": 200},
			"bob": {"status": "active", "kind": "ship", "inventory": {"scrap": 500, "alloy": 200}, "shield": 100, "health": 200}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 10000, "world": {}, "layout": {"source": [3, 3], "depot": [6, 6]},
			"snapshot": {"units": {"r1": {"health": 100}, "r2": {"health": 100}, "r3": {"health": 100}}}},
		"construction": {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {
			"factory": {"type": "vehicle_factory", "owner": "alice", "status": "completed", "cell": [10, 10], "height": 0, "rotation": 0},
			"store": {"type": "scrap_store", "owner": "alice", "status": "completed", "cell": [4, 4], "height": 0, "rotation": 0}}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {
			"alice": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"},
			"bob": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"}}}}

func reduce(s: Dictionary, action: String, extra: Dictionary = {}) -> Dictionary:
	var cmd := {"type": "field_industry_" + action, "actor": "alice", "building": "factory", "now": 20,
		"generation": "g", "writer": "w", "industry_revision": s.industry.revision}
	cmd.merge(extra, true)
	return Reducer.apply(s, cmd)

func reduced(s: Dictionary, action: String, extra: Dictionary = {}) -> Dictionary:
	var result := reduce(s, action, extra)
	assert_eq(result.get("error", ""), "", "%s 应成功" % action)
	return result.get("state", s)

func crewed_vehicle(template: String) -> Dictionary:
	var s := reduced(crew_state(), "queue_vehicle", {"blueprint": Templates.blueprint(template)})
	var v: Dictionary = s.industry.vehicles.v1
	return reduced(s, "vehicle_complete", {"actor": "", "vehicle": "v1", "cell": [12, 10], "yaw": 0.0, "now": int(v.started_at) + int(v.duration)})

func test_a_resident_boards_a_cockpit_and_the_seat_is_a_reservation() -> void:
	var s := crewed_vehicle("transport")
	assert_eq(reduce(s, "vehicle_board", {"vehicle": "v1", "resident": "r3"}).error, "asset_owner_required", "不能让别人的居民登车")
	assert_eq(reduce(s, "vehicle_board", {"vehicle": "v1", "resident": "r1", "actor": "bob"}).error, "vehicle_owner_required")
	s = reduced(s, "vehicle_board", {"vehicle": "v1", "resident": "r1"})
	assert_eq(s.industry.vehicles.v1.driver, "r1")
	assert_eq(reduce(s, "vehicle_board", {"vehicle": "v1", "resident": "r2"}).error, "vehicle_occupied", "一座驾驶舱只坐一人")
	var busy := reduce(s, "configure", {"enabled": true, "building": "store", "resident": "r1", "industry_revision": s.industry.revision})
	assert_eq(busy.get("error", ""), "resident_driving", "驾驶中的居民不能被加工工位占用")
	s = reduced(s, "vehicle_leave", {"vehicle": "v1"})
	assert_false(s.industry.vehicles.v1.has("driver"))
	assert_eq(reduce(s, "vehicle_leave", {"vehicle": "v1"}).error, "vehicle_no_driver")

func test_boarding_needs_a_seat_and_a_free_living_resident() -> void:
	var s := crewed_vehicle("harvester")
	assert_eq(reduce(s, "vehicle_board", {"vehicle": "v1", "resident": "r1"}).error, "vehicle_no_seat", "没有驾驶舱的载具无法登车")
	s = crewed_vehicle("transport")
	s.field.snapshot.units.r1.health = 0
	assert_eq(reduce(s, "vehicle_board", {"vehicle": "v1", "resident": "r1"}).error, "resident_unavailable")
	s = crewed_vehicle("transport")
	s.industry.order = {"building": "store", "resident": "r2", "enabled": true, "phase": "idle"}
	assert_eq(reduce(s, "vehicle_board", {"vehicle": "v1", "resident": "r2"}).error, "resident_busy", "加工中的居民不能登车")

func test_losing_the_cockpit_or_the_vehicle_ejects_the_driver() -> void:
	var s := reduced(crewed_vehicle("transport"), "vehicle_board", {"vehicle": "v1", "resident": "r1"})
	var cockpit := -1
	for part in s.industry.vehicles.v1.blueprint.parts:
		if part.def == "cockpit": cockpit = int(part.uid)
	var hit := {"actor": "", "type": "field_industry_vehicle_fire", "hits": [{"vehicle": "v1", "part": cockpit, "amount": 999}]}
	# Hits arrive through the reducer's hit helper; drive it directly.
	var reducer = Reducer.new()
	reducer.s = s.duplicate(true)
	reducer.cmd = {"now": 30}
	reducer.vehicle_hit("v1", cockpit, 999, "bob")
	assert_eq(reducer.error, "")
	assert_false(reducer.s.industry.vehicles.v1.has("driver"), "驾驶舱被毁，居民弃车")
	reducer = Reducer.new()
	reducer.s = s.duplicate(true)
	reducer.cmd = {"now": 30}
	var core := -1
	for part in s.industry.vehicles.v1.blueprint.parts:
		if part.def == "core": core = int(part.uid)
	reducer.vehicle_hit("v1", core, 9999, "bob")
	assert_eq(reducer.s.industry.vehicles.v1.status, "wrecked")
	assert_false(reducer.s.industry.vehicles.v1.has("driver"), "载具被毁，居民下车")
	assert_eq(hit.hits.size(), 1)

func test_a_driver_lifts_speed_and_turn() -> void:
	var base := stats("transport")
	var free := Executor.vehicle_driven({}, base)
	assert_eq(free, base)
	var driven := Executor.vehicle_driven({"driver": "r1"}, base)
	assert_almost_eq(float(driven.speed), float(base.speed) * Executor.DRIVER_BONUS, 0.001)
	assert_almost_eq(float(driven.turn), float(base.turn) * Executor.DRIVER_BONUS, 0.001)
	assert_almost_eq(float(base.speed), float(stats("transport").speed), 0.001, "原始属性不被修改")

# --- Cross-block carry ------------------------------------------------------

func carry_state(block: String) -> Dictionary:
	var s := crew_state()
	s.campaign.block = block
	return s

func material_total(s: Dictionary, portable: Dictionary, item: String) -> int:
	var sum := int(s.industry.get("vehicle_%s_spent" % item, 0))
	for id in s.campaign.assets: sum += int(s.campaign.assets[id].inventory.get(item, 0))
	return sum

func cargo_total(states: Array, item: String) -> int:
	var sum := 0
	for s in states:
		for id in s.industry.get("vehicles", {}): sum += int(s.industry.vehicles[id].get("cargo", {}).get(item, 0))
	return sum

func test_parked_vehicles_travel_with_their_owner_conserving_cargo_and_ledger() -> void:
	var home := crewed_vehicle("harvester")
	home.industry.vehicles.v1.cargo = {"wood": 3}
	home.industry.vehicles.v1.damage = {"2": 5}
	home.industry.vehicles.v1.task = "harvest"
	home = reduced(home, "queue_vehicle", {"blueprint": Templates.blueprint("transport")}) # v2 still building: stays
	home.industry.vehicles.v3 = {"owner": "bob", "status": "ready", "cost": {"scrap": 1}, "cell": [3, 3]}
	var spent_before := int(home.industry.vehicle_scrap_spent)
	var profile: Dictionary = home.industry.players.alice.duplicate(true)
	var split := PlayerTransfer.split(home, "alice", profile, {}, {})
	var source: Dictionary = split.source_state
	var portable: Dictionary = split.portable
	assert_eq(portable.vehicles.keys(), ["v1"], "只带走自己已出厂且停放的载具")
	assert_false(source.industry.vehicles.has("v1"))
	assert_true(source.industry.vehicles.has("v2") and source.industry.vehicles.has("v3"))
	for key in ["task", "cell", "factory"]: assert_false(portable.vehicles.v1.has(key), "%s 属于原区块" % key)
	var cost := int(home.industry.vehicles.v1.cost.scrap)
	assert_eq(int(source.industry.vehicle_scrap_spent), spent_before - cost, "账本随载具离开")

	var away := carry_state("away")
	away.industry.vehicle_seq = 7
	var target: Dictionary = PlayerTransfer.merge(away, portable).target_state
	var landed: Dictionary = target.industry.vehicles.v8
	assert_eq(landed.status, "arriving", "新区块重新编号并等待落地")
	assert_eq(landed.cargo, {"wood": 3})
	assert_eq(landed.damage, {"2": 5})
	assert_eq(int(target.industry.vehicle_scrap_spent), cost)
	assert_eq(int(source.industry.vehicle_scrap_spent) + int(target.industry.vehicle_scrap_spent), spent_before, "两区块账本守恒")
	assert_eq(cargo_total([source, target], "wood"), cargo_total([home], "wood"), "货物守恒")

	# The executor sets it down beside the owner's factory, which becomes home.
	target.construction.buildings.factory.owner = "alice"
	var placed := reduced(target, "vehicle_place", {"actor": "", "vehicle": "v8", "cell": [12, 11], "yaw": 0.0})
	assert_eq(placed.industry.vehicles.v8.status, "ready")
	assert_eq(placed.industry.vehicles.v8.factory, "factory")
	assert_eq(reduce(placed, "vehicle_place", {"actor": "", "vehicle": "v8", "cell": [12, 11], "yaw": 0.0}).error, "vehicle_not_arriving")
	assert_eq(reduce(target, "vehicle_order", {"vehicle": "v8", "goal": [5, 5]}).error, "vehicle_not_ready", "落地前不能下令")

func test_moving_or_crewed_vehicles_stay_and_a_cancelled_transfer_returns_them() -> void:
	var home := reduced(crewed_vehicle("transport"), "vehicle_board", {"vehicle": "v1", "resident": "r1"})
	var profile: Dictionary = home.industry.players.alice.duplicate(true)
	assert_false(PlayerTransfer.split(home, "alice", profile, {}, {}).portable.has("vehicles"), "有人驾驶的载具不随行")
	home.industry.vehicles.v1.erase("driver")
	home.industry.vehicles.v1.goal = [4, 4]
	assert_false(PlayerTransfer.split(home, "alice", profile, {}, {}).portable.has("vehicles"), "行驶中的载具不随行")
	home.industry.vehicles.v1.erase("goal")
	var split := PlayerTransfer.split(home, "alice", profile, {}, {})
	# Reconnecting at the source cancels through the same merge path.
	var back: Dictionary = PlayerTransfer.merge(split.source_state, split.portable).target_state
	assert_eq(back.industry.vehicles.size(), 1)
	var returned: Dictionary = back.industry.vehicles.values()[0]
	assert_eq(returned.status, "arriving")
	assert_eq(int(back.industry.vehicle_scrap_spent), int(home.industry.vehicle_scrap_spent), "取消后账本复原")
	assert_eq(int(back.industry.vehicle_seq), int(home.industry.vehicle_seq) + 1, "返回的载具使用新编号，旧编号不复用")
	assert_eq(PlayerTransfer.merge(back, {"player_id": "alice", "profile": profile, "vehicles": []}).error, "player_transfer_snapshot_conflict")

# ---------------------------------------------------------------- final Blender parts
const VehicleArt = preload("res://scripts/art/vehicle_art.gd")
const DIR_NAMES := {Vector3i.RIGHT: "px", Vector3i.LEFT: "nx", Vector3i.UP: "py", Vector3i.DOWN: "ny", Vector3i.BACK: "pz", Vector3i.FORWARD: "nz"}

## Outer connection faces of `def` at the origin (faces between its own cells never connect).
func outer_faces(def: String) -> Array:
	var own := Parts.local_cells(def)
	var result := []
	for f in Parts.faces(def, Vector3i.ZERO, 0):
		if not (f[0] + f[1] in own): result.append(f)
	return result

func test_every_part_ships_art_with_connection_markers_matching_the_rules() -> void:
	for def: String in Parts.PARTS:
		assert_false(VehicleArt.meshes(def).is_empty(), "%s 有 Blender 模型" % def)
		var markers := VehicleArt.markers(def)
		var conns: Array = markers.keys().filter(func(k: String) -> bool: return k.begins_with("CONN_"))
		var faces := outer_faces(def)
		assert_eq(conns.size(), faces.size(), "%s 连接面 Empty 数量" % def)
		for f in faces:
			var at: Vector3 = (Vector3(f[0]) + Vector3(f[1]) * 0.5) * Parts.CELL
			var hit := conns.filter(func(k: String) -> bool:
				return k.ends_with("_" + DIR_NAMES[f[1]]) and (markers[k] as Transform3D).origin.distance_to(at) < 0.002)
			assert_eq(hit.size(), 1, "%s 连接面 %s→%s 有对应 Empty" % [def, f[0], f[1]])

func test_collision_proxies_hug_the_cells_and_are_never_drawn() -> void:
	for def: String in Parts.PARTS:
		var box := VehicleArt.proxy(def)
		assert_true(box.has_volume(), "%s 有碰撞代理" % def)
		var lo := Vector3(INF, INF, INF)
		var hi := -lo
		for c in Parts.local_cells(def):
			lo = lo.min((Vector3(c) - Vector3.ONE * 0.5) * Parts.CELL)
			hi = hi.max((Vector3(c) + Vector3.ONE * 0.5) * Parts.CELL)
		var tol := 0.035
		assert_true(box.position.x >= lo.x - tol and box.position.y >= lo.y - tol and box.end.x <= hi.x + tol and box.end.y <= hi.y + tol and box.end.z <= hi.z + tol, "%s 代理不越出格子" % def)
		for mesh: Mesh in VehicleArt.meshes(def):
			assert_ne(mesh.get_aabb().size, Vector3.ZERO)
		assert_eq(VehicleArt.meshes(def).size(), 1, "%s 只绘制一个合并网格，代理不参与渲染" % def)
	assert_true(VehicleArt.markers("rotor").has("MOUNT_spin"), "旋翼有转轴挂点")
	assert_true(VehicleArt.markers("turret").has("MOUNT_muzzle"), "机枪塔有枪口挂点")
	assert_true(VehicleArt.markers("vehicle_factory").has("MOUNT_exit"), "工厂有出厂挂点")

func test_the_art_manifest_lists_hover_and_rotor() -> void:
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(VehicleArt.ROOT + "manifest.json"))
	for def: String in Parts.PARTS:
		assert_true(manifest.assets.has(def), def)
		assert_eq(manifest.assets[def].connections.size(), outer_faces(def).size(), def)
		assert_true(manifest.assets[def].has("collision_proxy"), def)


# --- Capacity and network budget ---------------------------------------------
# A full block (BLOCK_VEHICLE_LIMIT vehicles of every template, half of them
# moving, some damaged, loaded or crewed) against the budgets in CAPACITY.md.
const OWNERS := ["alice", "bob", "carol", "dave"]

func fleet_executor() -> Executor:
	var executor := river_executor()
	var session := LocalSession.new()
	add_child_autofree(session)
	var authority := executor.authority
	authority.session = session
	authority.committed.construction.buildings = {"factory": {"type": "vehicle_factory", "owner": "alice", "status": "completed", "cell": [6, 16], "height": 0, "rotation": 0}}
	authority.committed.resources = {"harvested": {}, "ruins": {}}
	var players := {}
	for owner in OWNERS: players[owner] = {"life": "alive", "health": 100}
	authority.committed.industry.players = players
	var vehicles: Dictionary = authority.committed.industry.vehicles
	for i in Reducer.BLOCK_VEHICLE_LIMIT:
		var template: String = Templates.ORDER[i % Templates.ORDER.size()]
		var blueprint := Templates.blueprint(template)
		var v := {"owner": OWNERS[i % OWNERS.size()], "factory": "factory", "status": "ready", "blueprint": blueprint,
			"hash": Rules.blueprint_hash(blueprint), "name": Templates.NAMES[template], "cell": [2 + (i % 3) * 3, 2 + i * 2], "yaw": 0.0}
		if i % 2 == 0:
			var across := template in ["hovercraft", "rotorcraft"]
			v.goal = [28 if across else 10, 30 - i * 2]
			v.ordered_at = i
		elif i % 3 == 1:
			v.task = "harvest"
			v.anchor = [v.cell[0] + 1, v.cell[1]]
		if i % 4 == 1: v.damage = {0: 40}
		if int(stats(template).cargo) > 0: v.cargo = {"wood": 3}
		if template == "transport": v.driver = "r%d" % i
		vehicles["v%d" % i] = v
	return executor

func test_vehicle_sync_sends_only_recent_changes_and_removals() -> void:
	var server := {}
	var client := {}
	var rows := {"v1": {"owner": "alice", "status": "ready", "hash": "h", "name": "车", "factory": "f", "pos": Vector3(1, 0, 2), "yaw": 0.5, "moving": false, "mobile": true},
		"v2": {"owner": "bob", "status": "building", "hash": "k", "name": "车", "factory": "f", "progress": 0.25}}
	var sequence := 1
	while sequence <= Sync.RESEND:
		Sync.decode(Sync.encode(rows, server, sequence).delta, client)
		sequence += 1
	assert_eq(Sync.encode(rows, server, sequence).delta, {}, "无变化不发送")
	sequence += 1
	rows.v1.pos = Vector3(3, 0, 2)
	rows.v1.moving = true
	rows.erase("v2")
	var moved: Dictionary = Sync.encode(rows, server, sequence).delta
	assert_eq(moved.keys(), ["pose", "gone"], "只发位姿与移除")
	assert_eq(moved.gone, ["v2"])
	var decoded := Sync.decode(moved, client)
	assert_eq(decoded.keys(), ["v1"])
	assert_eq(decoded.v1.pos, Vector3(3, 0, 2))
	assert_true(decoded.v1.moving)
	assert_eq(decoded.v1.owner, "alice", "静态字段沿用")
	for i in Sync.RESEND:
		sequence += 1
		Sync.encode(rows, server, sequence)
	assert_eq(Sync.encode(rows, server, sequence + 1).delta, {}, "重发窗口结束")
	assert_true(Sync.keyframe(Sync.KEYFRAME))

## V3 budget: a full block (BLOCK_VEHICLE_LIMIT vehicles, every template,
## half of them driving, a third on harvest) against the capacity budgets:
## vehicle step and chores within the 2ms resident step, one route within the
## 1ms pathing budget, and the vehicle share of the 5Hz field view per peer.
func test_a_full_block_of_vehicles_fits_the_step_and_send_budgets() -> void:
	var executor := fleet_executor()
	var vehicles: Dictionary = executor.data().vehicles
	assert_eq(vehicles.size(), Reducer.BLOCK_VEHICLE_LIMIT)
	executor.vehicle_commit_due = 1 << 62 # measure the simulation, not the commit
	executor.vehicles_step() # cold: terrain caches and first routes
	var started := Time.get_ticks_usec()
	executor.vehicle_chore(vehicles, Time.get_ticks_msec()) # cold: builds the LimboHSMs
	var cold_chore := (Time.get_ticks_usec() - started) / 1000.0
	var steps := []
	var chores := []
	var views := []
	var moving := []
	var sent := 0
	var burst := 0
	var server := {}
	var client := {}
	var lossy := {}
	var rows := {}
	const PUBLISHES := 2 * Sync.KEYFRAME # 10 s at 5Hz, ending on a keyframe
	for sequence in range(1, PUBLISHES + 1):
		for tick in 12: # ~200ms of 16ms steps between publishes
			executor.vehicle_clock = Time.get_ticks_msec() - 16
			started = Time.get_ticks_usec()
			executor.vehicles_step()
			steps.append((Time.get_ticks_usec() - started) / 1000.0)
		moving.append(executor.vehicle_motion.size())
		executor.vehicle_chore_due.clear() # worst case: every parked vehicle thinks
		started = Time.get_ticks_usec()
		executor.vehicle_chore(vehicles, Time.get_ticks_msec())
		chores.append((Time.get_ticks_usec() - started) / 1000.0)
		started = Time.get_ticks_usec()
		rows = executor.vehicle_view()
		var wire := Sync.encode(rows, server, sequence)
		views.append((Time.get_ticks_usec() - started) / 1000.0)
		var shared: Dictionary = wire.full if Sync.keyframe(sequence) else wire.delta
		# Every vehicle is new in the first RESEND publishes (a server start);
		# count that burst apart from the steady stream.
		if sequence > Sync.RESEND: sent += var_to_bytes(shared).size()
		else: burst += var_to_bytes(shared).size()
		Sync.decode(wire.full if sequence <= Sync.RESEND else shared, client)
		if sequence % 3 == 0 or Sync.keyframe(sequence): Sync.decode(shared, lossy) # loses two deltas in three
	var full_bytes := var_to_bytes(rows).size()
	var per_peer := sent / ((PUBLISHES - Sync.RESEND) * 0.2) / 1000.0
	var expected := {}
	for id in rows: expected[id] = Sync.join(Sync.split(rows[id]))
	assert_eq(Sync.decode({}, client), expected, "无丢包客户端重建出完整行")
	assert_eq(Sync.decode({}, lossy), expected, "丢包客户端在关键帧后收敛")
	var routes := []
	for id in vehicles:
		var v: Dictionary = vehicles[id]
		if not v.has("goal"): continue
		var s := executor.vehicle_stats(v)
		var terrain := executor.vehicle_terrain(Executor.vehicle_kind(s))
		started = Time.get_ticks_usec()
		Drive.route(terrain, Vector2i(v.cell[0], v.cell[1]), Vector2i(v.goal[0], v.goal[1]), float(s.slope), executor.vehicle_clearance(s))
		routes.append((Time.get_ticks_usec() - started) / 1000.0)
	gut.p("fleet %d vehicles, moving %d→%d; step max %.3fms, chore max %.3fms (cold %.3fms), view+encode max %.3fms, route max %.3fms; full view %d B, steady %.2f KB/s per peer, start burst %d B (full rows every publish would be %.2f KB/s)" % [
		vehicles.size(), moving[0], moving[-1], steps.max(), chores.max(), cold_chore, views.max(), routes.max(), full_bytes, per_peer, burst, full_bytes * 5 / 1000.0])
	assert_gt(moving[0], 3, "一半载具在行驶")
	assert_lt(steps.max(), 2.0, "载具推进 ≤2ms")
	assert_lt(chores.max(), 2.0, "LimboAI 杂务稳态 ≤2ms")
	assert_lt(routes.max(), 1.0, "单条寻路 ≤1ms")
	assert_lt(per_peer, 3.0, "整块载具每名玩家 ≤3KB/s")
