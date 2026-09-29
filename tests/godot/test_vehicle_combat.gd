extends GutTest
## V2: part damage and wrecks, repair, turrets, the harvester arm and cargo,
## leg production, and the panel/presentation that show them.
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Templates = preload("res://scripts/vehicle/vehicle_templates.gd")
const Damage = preload("res://scripts/vehicle/vehicle_damage.gd")
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")
const VehiclePanel = preload("res://scripts/player/vehicle_panel.gd")
const Presentation = preload("res://scripts/network/vehicle_presentation.gd")
# Template uids (see vehicle_templates.gd).
const TRANSPORT_CORE := 7
const HARVESTER_DECK := 2 # the front-left deck the left arm hangs from
const HARVESTER_ARM := 8
const WALKER_ENGINE := 9
const WALKER_BATTERY := 10

class LocalSession extends LifecycleSession:
	var requests_sent: Array = []
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass
	func request_vehicle(action: String, building: String = "", slot: int = -1, data: Dictionary = {}) -> void:
		requests_sent.append([action, building, slot, data])

func state() -> Dictionary:
	return {"inventory": {"scrap": 0}, "resources": {"scrap": 4, "ruins": {"r1": 2, "r2": 2}},
		"campaign": {"block": "home", "assets": {"alice": {"status": "active", "kind": "ship", "inventory": {"scrap": 500, "alloy": 200}, "shield": 100, "health": 200},
			"bob": {"status": "active", "kind": "ship", "inventory": {"scrap": 500, "alloy": 200}, "shield": 100, "health": 200}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 10000, "world": {}, "layout": {"source": [3, 3], "depot": [6, 6]}},
		"construction": {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {
			"factory": {"type": "vehicle_factory", "owner": "alice", "status": "completed", "cell": [10, 10], "height": 0, "rotation": 0}}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {
			"alice": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"},
			"bob": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"}}}}

func command(s: Dictionary, action: String, extra: Dictionary = {}) -> Dictionary:
	var cmd := {"type": "field_industry_" + action, "actor": "alice", "building": "factory", "now": 20,
		"generation": "g", "writer": "w", "industry_revision": s.industry.revision}
	cmd.merge(extra, true)
	return Reducer.apply(s, cmd)

func ok(s: Dictionary, action: String, extra: Dictionary = {}) -> Dictionary:
	var result := command(s, action, extra)
	assert_eq(result.get("error", ""), "", "%s 应成功" % action)
	return result.get("state", s)

## A built vehicle of `template` for alice, parked next to the factory.
func built(template: String) -> Dictionary:
	var s := ok(state(), "queue_vehicle", {"blueprint": Templates.blueprint(template)})
	var v: Dictionary = s.industry.vehicles.v1
	return ok(s, "vehicle_complete", {"actor": "", "vehicle": "v1", "cell": [12, 10], "yaw": 0.0, "now": int(v.started_at) + int(v.duration)})

func total(s: Dictionary, item: String) -> int:
	var sum := int(s.resources.get(item, 0)) if item == "scrap" else 0
	for id in s.campaign.assets: sum += int(s.campaign.assets[id].inventory.get(item, 0))
	for id in s.industry.get("vehicles", {}): sum += int(s.industry.vehicles[id].get("cargo", {}).get(item, 0))
	return sum

func test_condition_tracks_destroyed_detached_and_wrecked_parts():
	var harvester := Templates.blueprint("harvester")
	var whole := Damage.condition(harvester, {})
	assert_false(whole.wrecked)
	assert_true(whole.mobile)
	assert_eq(int(whole.stats.harvest), 2)
	assert_eq(whole.alive.size(), harvester.parts.size())
	var cut := Damage.condition(harvester, {str(HARVESTER_DECK): 999})
	assert_has(cut.destroyed, HARVESTER_DECK)
	assert_has(cut.detached, HARVESTER_ARM, "失去连接的采集臂脱落")
	assert_does_not_have(cut.alive, HARVESTER_ARM)
	assert_has(cut.intact, HARVESTER_ARM, "脱落部件仍完好，可就地回收")
	assert_eq(int(cut.stats.harvest), 1, "属性按剩余部件重算")
	var dead := Damage.condition(Templates.blueprint("transport"), {str(TRANSPORT_CORE): 120})
	assert_true(dead.wrecked, "核心被毁即成残骸")
	assert_false(dead.mobile)
	assert_true(dead.alive.is_empty())
	var dark := Damage.condition(Templates.blueprint("walker"), {str(WALKER_ENGINE): 999, str(WALKER_BATTERY): 999})
	assert_false(dark.wrecked)
	assert_false(dark.mobile, "失去全部电源后瘫痪")
	assert_eq(Damage.mitigated(10, 0), 10)
	assert_lt(Damage.mitigated(10, 4), 10, "装甲减伤")
	assert_eq(Damage.mitigated(1, 99), 1, "至少造成 1 点")

func test_hits_from_players_and_the_enemy_damage_parts_and_wreck_the_core():
	var s := built("transport")
	assert_eq(command(s, "melee", {"melee_targets": [{"kind": "vehicle", "id": "v1", "part": TRANSPORT_CORE}]}).error, "friendly_target", "不能打自己的载具")
	s = ok(s, "melee", {"actor": "bob", "melee_targets": [{"kind": "vehicle", "id": "v1", "part": TRANSPORT_CORE}]})
	assert_gt(int(s.industry.vehicles.v1.damage[str(TRANSPORT_CORE)]), 0)
	assert_eq(command(s, "melee", {"actor": "bob", "now": 21, "melee_targets": [{"kind": "vehicle", "id": "v1", "part": 99}]}).error, "vehicle_part_invalid")
	s.industry.vehicles.v1.task = "escort"
	s.industry.vehicles.v1.damage[str(TRANSPORT_CORE)] = 115
	s.industry.defense = {"status": "active", "health": 100, "cell": [4, 4], "steps": 0, "last_step": 10, "round": 1, "base": "alice"}
	s = ok(s, "tick", {"actor": "", "cell": [4, 4], "target": "", "vehicle": "v1", "part": TRANSPORT_CORE})
	var v: Dictionary = s.industry.vehicles.v1
	assert_eq(v.status, "wrecked", "敌人打掉核心")
	assert_eq(int(v.damage[str(TRANSPORT_CORE)]), 120, "伤害不超过部件耐久")
	assert_false(v.has("task"), "残骸不再执行任务")
	assert_eq(command(s, "vehicle_order", {"vehicle": "v1", "goal": [4, 4]}).error, "vehicle_wrecked")
	s.industry.defense.last_step = 10
	assert_eq(command(s, "tick", {"actor": "", "cell": [4, 4], "target": "", "vehicle": "v1", "part": 0}).error, "vehicle_target_invalid", "残骸不再是目标")

func test_turrets_join_the_defense_and_fire_at_hostile_players():
	var s := built("walker")
	assert_eq(int(Damage.condition(s.industry.vehicles.v1.blueprint, {}).stats.damage), 20)
	s.industry.defense = {"status": "active", "health": 100, "cell": [4, 4], "steps": 0, "last_step": 10, "round": 1, "base": "alice"}
	s = ok(s, "tick", {"actor": "", "cell": [4, 4], "target": "", "volleys": ["v1"]})
	assert_eq(int(s.industry.defense.health), 80, "每门炮塔每步打一次")
	s.industry.defense.last_step = 10
	assert_eq(command(s, "tick", {"actor": "", "cell": [4, 4], "target": "", "volleys": ["v1", "v1"]}).error, "vehicle_target_invalid")
	var fire := {"actor": "", "shots": [{"vehicle": "v1", "target": "bob"}]}
	var fired := ok(s, "vehicle_fire", fire)
	assert_eq(int(fired.industry.players.bob.health), 90)
	assert_eq(command(fired, "vehicle_fire", fire).error, "weapon_cooldown")
	assert_eq(int(ok(fired, "vehicle_fire", fire.merged({"now": 22})).industry.players.bob.health), 80)
	assert_eq(command(s, "vehicle_fire", {"actor": "", "shots": [{"vehicle": "v1", "target": "alice"}]}).error, "friendly_target")
	var unarmed := built("transport")
	assert_eq(command(unarmed, "vehicle_fire", fire).error, "vehicle_weapon_required")

func test_harvester_arm_fills_cargo_and_unloads_at_the_factory_conserving_items():
	var s := built("harvester")
	var scrap := total(s, "scrap")
	var bite := {"actor": "", "vehicle": "v1", "kind": "ruin", "target": "r1"}
	s = ok(s, "vehicle_harvest", bite)
	assert_eq(int(s.industry.vehicles.v1.cargo.scrap), 2, "两条采集臂一次取 2")
	assert_eq(int(s.resources.ruins.r1), 0)
	assert_eq(total(s, "scrap"), scrap, "废料只从废墟移入货箱")
	assert_eq(command(s, "vehicle_harvest", bite).error, "ruin_exhausted")
	var tree := {"actor": "", "vehicle": "v1", "kind": "tree", "target": "tree:1:1:0"}
	s = ok(s, "vehicle_harvest", tree)
	assert_false(s.industry.vehicles.v1.cargo.has("wood"), "最后一击前没有产出")
	s = ok(s, "vehicle_harvest", tree)
	assert_eq(int(s.industry.vehicles.v1.cargo.wood), 3)
	assert_eq(command(s, "vehicle_harvest", tree).error, "resource_exhausted")
	var full := s.duplicate(true)
	full.industry.vehicles.v1.cargo.wheat = 14
	assert_eq(command(full, "vehicle_harvest", tree.merged({"target": "tree:2:2:0"}, true)).error, "vehicle_cargo_full")
	var moving := s.duplicate(true)
	moving.industry.vehicles.v1.goal = [4, 4]
	assert_eq(command(moving, "vehicle_harvest", bite.merged({"target": "r2"}, true)).error, "vehicle_not_parked")
	var away := s.duplicate(true)
	away.industry.vehicles.v1.cell = [30, 30]
	assert_eq(command(away, "vehicle_unload", {"actor": "", "vehicle": "v1"}).error, "vehicle_not_at_factory")
	var inventory: Dictionary = s.campaign.assets.alice.inventory.duplicate()
	s = ok(s, "vehicle_unload", {"actor": "", "vehicle": "v1"})
	assert_false(s.industry.vehicles.v1.has("cargo"))
	assert_eq(int(s.campaign.assets.alice.inventory.scrap), int(inventory.scrap) + 2)
	assert_eq(int(s.campaign.assets.alice.inventory.wood), 3)
	assert_eq(total(s, "scrap"), scrap)
	assert_eq(command(s, "vehicle_unload", {"actor": "", "vehicle": "v1"}).error, "vehicle_cargo_empty")
	assert_eq(command(built("transport"), "vehicle_harvest", bite).error, "vehicle_harvester_required")

func test_tasks_need_the_right_parts_and_orders_clear_them():
	var s := built("harvester")
	assert_eq(command(s, "vehicle_task", {"vehicle": "v1", "task": "patrol"}).error, "invalid_vehicle_task")
	assert_eq(command(s, "vehicle_route", {"actor": "", "vehicle": "v1", "goal": [4, 4]}).error, "vehicle_task_required", "没有任务不能自主改道")
	s = ok(s, "vehicle_task", {"vehicle": "v1", "task": "harvest", "anchor": [5, 6]})
	assert_eq(s.industry.vehicles.v1.task, "harvest")
	assert_eq(s.industry.vehicles.v1.anchor, [5, 6])
	var routed := ok(s, "vehicle_route", {"actor": "", "vehicle": "v1", "goal": [5, 6]})
	assert_eq(routed.industry.vehicles.v1.goal, [5, 6])
	assert_eq(routed.industry.vehicles.v1.task, "harvest", "改道保留任务")
	var ordered := ok(s, "vehicle_order", {"vehicle": "v1", "goal": [4, 4]})
	assert_false(ordered.industry.vehicles.v1.has("task"), "手动命令取消任务")
	assert_false(ordered.industry.vehicles.v1.has("anchor"))
	assert_eq(command(built("transport"), "vehicle_task", {"vehicle": "v1", "task": "harvest", "anchor": [5, 6]}).error, "vehicle_harvester_required")
	var dark := built("walker")
	dark.industry.vehicles.v1.damage = {str(WALKER_ENGINE): 999, str(WALKER_BATTERY): 999}
	assert_eq(command(dark, "vehicle_task", {"vehicle": "v1", "task": "escort"}).error, "vehicle_immobile")
	assert_eq(command(dark, "vehicle_order", {"vehicle": "v1", "goal": [4, 4]}).error, "vehicle_immobile")
	assert_eq(command(dark, "vehicle_task", {"vehicle": "v1", "task": "idle"}).get("error", ""), "", "瘫痪载具可以改为待命")

func test_a_vehicle_hit_on_the_move_stops_where_it_is():
	var s := ok(built("transport"), "vehicle_order", {"vehicle": "v1", "goal": [4, 4]})
	s.industry.vehicles.v1.damage = {str(TRANSPORT_CORE): 120}
	s.industry.vehicles.v1.status = "wrecked"
	var stopped := ok(s, "vehicle_arrive", {"actor": "", "vehicle": "v1", "goal": [4, 4], "cell": [8, 9], "yaw": 0.0})
	assert_eq(stopped.industry.vehicles.v1.cell, [8, 9])
	assert_false(stopped.industry.vehicles.v1.has("goal"))
	assert_eq(stopped.industry.vehicles.v1.status, "wrecked")

func test_repair_at_the_factory_charges_the_lost_share():
	var s := built("transport")
	assert_eq(command(s, "repair_vehicle", {"vehicle": "v1"}).error, "vehicle_full_health")
	s.industry.vehicles.v1.damage = {str(TRANSPORT_CORE): 120}
	s.industry.vehicles.v1.status = "wrecked"
	var cost := Damage.repair_cost(s.industry.vehicles.v1.blueprint, s.industry.vehicles.v1.damage)
	assert_eq(cost, {"scrap": 4, "alloy": 2}, "整件损毁按全价")
	var half := Damage.repair_cost(s.industry.vehicles.v1.blueprint, {str(TRANSPORT_CORE): 60})
	assert_eq(half, {"scrap": 2, "alloy": 1}, "半损按一半")
	var away := s.duplicate(true)
	away.industry.vehicles.v1.cell = [30, 30]
	assert_eq(command(away, "repair_vehicle", {"vehicle": "v1"}).error, "vehicle_not_at_factory")
	var poor := s.duplicate(true)
	poor.campaign.assets.alice.inventory = {"scrap": 1, "alloy": 0}
	assert_eq(command(poor, "repair_vehicle", {"vehicle": "v1"}).error, "vehicle_materials_required")
	var before: Dictionary = s.campaign.assets.alice.inventory.duplicate()
	var spent := int(s.industry.vehicle_scrap_spent)
	s = ok(s, "repair_vehicle", {"vehicle": "v1"})
	assert_eq(s.industry.vehicles.v1.status, "ready", "残骸修复后恢复")
	assert_false(s.industry.vehicles.v1.has("damage"))
	assert_eq(int(s.campaign.assets.alice.inventory.scrap), int(before.scrap) - 4)
	assert_eq(int(s.campaign.assets.alice.inventory.alloy), int(before.alloy) - 2)
	assert_eq(int(s.industry.vehicle_scrap_spent), spent + 4)

func test_dismantling_a_wreck_refunds_half_of_intact_parts_and_its_cargo():
	var s := built("harvester")
	var blueprint: Dictionary = s.industry.vehicles.v1.blueprint
	var cost: Dictionary = Rules.validate(blueprint).stats.cost
	var fresh := ok(s, "dismantle_vehicle", {"vehicle": "v1"})
	assert_eq(int(fresh.campaign.assets.alice.inventory.scrap), int(s.campaign.assets.alice.inventory.scrap) + floori(int(cost.scrap) * 0.5), "未受损时与 V1 退料一致")
	s.industry.vehicles.v1.damage = {"10": 120}
	s.industry.vehicles.v1.status = "wrecked"
	s.industry.vehicles.v1.cargo = {"wood": 3}
	var salvage := Damage.salvage(blueprint, s.industry.vehicles.v1.damage)
	var after := ok(s, "dismantle_vehicle", {"vehicle": "v1"})
	assert_false(after.industry.vehicles.has("v1"))
	assert_eq(int(after.campaign.assets.alice.inventory.scrap), int(s.campaign.assets.alice.inventory.scrap) + int(salvage.scrap))
	assert_lt(int(salvage.scrap), floori(int(cost.scrap) * 0.5), "毁掉的核心不退料")
	assert_eq(int(after.campaign.assets.alice.inventory.wood), 3, "货物随拆解返还")

func test_leg_vehicles_can_be_produced():
	var s := built("walker")
	assert_eq(s.industry.vehicles.v1.status, "ready")
	var legs := Damage.condition(s.industry.vehicles.v1.blueprint, {})
	assert_eq(legs.stats.locomotion_kinds.size(), 1)
	assert_eq(str(legs.stats.locomotion_kinds[0]), "leg")
	assert_true(legs.mobile)

func test_presentation_hides_lost_parts():
	var root := Builder.build(Templates.blueprint("harvester"), false)
	Builder.apply_damage(root, Damage.condition(Templates.blueprint("harvester"), {str(HARVESTER_DECK): 999}).alive)
	assert_false(Builder.piece(root, HARVESTER_DECK).visible)
	assert_false(Builder.piece(root, HARVESTER_ARM).visible, "脱落部件不再显示在车上")
	assert_true(Builder.piece(root, 10).visible)
	Presentation.tint(root, true)
	var mesh: GeometryInstance3D = root.find_children("*", "GeometryInstance3D", true, false)[0]
	assert_not_null(mesh.material_override, "残骸变暗")
	Presentation.tint(root, false)
	assert_null(mesh.material_override, "修复后恢复原色")
	root.free()

func test_panel_shows_condition_and_dispatches_repair_and_tasks():
	var session := LocalSession.new()
	add_child_autofree(session)
	session.own_id = "alice"
	session.actor_ids = ["alice"]
	var actor := BlockActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	session.actors.append(actor)
	actor.position = Vector3(20, 1, 24)
	var blueprint := Templates.blueprint("harvester")
	var digest := Rules.blueprint_hash(blueprint)
	session.vehicle_blueprint_cache[digest] = blueprint
	var panel := VehiclePanel.new()
	panel.session = session
	add_child_autofree(panel)
	var s := state()
	var view := {"campaign": s.campaign, "industry": s.industry, "construction": s.construction, "construction_origin": [0, 0],
		"inventory": {"scrap": 500, "alloy": 200}, "my_blueprints": {}, "vehicles": {"v1": {"owner": "alice", "factory": "factory", "status": "ready",
			"hash": digest, "name": "采集车", "pos": Vector3(24, 0, 20), "yaw": 0.0, "mobile": true, "damage": {str(HARVESTER_DECK): 90},
			"cargo": 4, "capacity": 20, "task": "harvest"}}}
	panel.refresh(view, true)
	var row: Dictionary = panel.rows.v1
	assert_string_contains(row.label.text, "货 4/20")
	assert_string_contains(row.label.text, "采集")
	assert_false(row.repair.disabled, row.repair.tooltip_text)
	assert_string_contains(row.repair.text, "废料")
	row.repair.pressed.emit()
	row.escort.pressed.emit()
	row.harvest.pressed.emit()
	assert_eq(session.requests_sent[0], ["repair_vehicle", "", -1, {"vehicle": "v1"}])
	assert_eq(session.requests_sent[1][3], {"vehicle": "v1", "task": "escort"})
	assert_eq(session.requests_sent[2][3], {"vehicle": "v1", "task": "harvest", "anchor": [10, 12]})
	# A wreck far from its factory can still be salvaged by walking up to it.
	view.vehicles.v1.merge({"status": "wrecked", "mobile": false, "pos": Vector3(40, 0, 40)}, true)
	actor.position = Vector3(42, 1, 40)
	panel.refresh(view, true)
	assert_string_contains(row.label.text, "残骸")
	assert_false(row.drop.disabled, "走到残骸旁可就地回收")
	assert_string_contains(row.drop.text, "就地回收")
	assert_true(row.repair.disabled, "残骸须拖回工厂才能维修")
	assert_true(row.escort.disabled)
