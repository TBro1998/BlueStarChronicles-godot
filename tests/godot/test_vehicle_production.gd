extends GutTest
## V1 production loop: blueprint slots, factory queue, refunds, orders, the
## internal completion/arrival writes, server driving and the client panels.
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const Templates = preload("res://scripts/vehicle/vehicle_templates.gd")
const Drive = preload("res://scripts/vehicle/vehicle_drive.gd")
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")
const Designer = preload("res://scripts/vehicle/vehicle_designer.gd")
const VehiclePanel = preload("res://scripts/player/vehicle_panel.gd")

class LocalSession extends LifecycleSession:
	var requests_sent: Array = []
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass
	func request_vehicle(action: String, building: String = "", slot: int = -1, data: Dictionary = {}) -> void:
		requests_sent.append([action, building, slot, data])

func state() -> Dictionary:
	return {"inventory": {"scrap": 0}, "resources": {"scrap": 0},
		"campaign": {"block": "home", "assets": {"alice": {"status": "active", "kind": "ship", "inventory": {"scrap": 500, "alloy": 200}},
			"bob": {"status": "active", "kind": "ship", "inventory": {"scrap": 500, "alloy": 200}}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 10000, "world": {}, "layout": {"source": [3, 3], "depot": [6, 6]}},
		"construction": {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {
			"factory": {"type": "vehicle_factory", "owner": "alice", "status": "completed", "cell": [10, 10], "height": 0, "rotation": 0},
			"factory2": {"type": "vehicle_factory", "owner": "alice", "status": "completed", "cell": [14, 10], "height": 0, "rotation": 0}}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {
			"alice": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"},
			"bob": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"}}}}

func command(s: Dictionary, action: String, extra: Dictionary = {}) -> Dictionary:
	var cmd := {"type": "field_industry_" + action, "actor": "alice", "building": "factory", "now": 20,
		"generation": "g", "writer": "w", "industry_revision": s.industry.revision}
	cmd.merge(extra, true)
	return Reducer.apply(s, cmd)

func queued(s: Dictionary, template := "transport", extra: Dictionary = {}) -> Dictionary:
	var result := command(s, "queue_vehicle", {"blueprint": Templates.blueprint(template)}.merged(extra, true))
	assert_eq(result.get("error", ""), "", "排产应成功")
	return result.get("state", s)

func completed(s: Dictionary, id := "v1") -> Dictionary:
	var v: Dictionary = s.industry.vehicles[id]
	var result := command(s, "vehicle_complete", {"actor": "", "vehicle": id, "cell": [12, 10], "yaw": 0.0, "now": int(v.started_at) + int(v.duration)})
	assert_eq(result.get("error", ""), "")
	return result.get("state", s)

func test_blueprint_slots_save_canonically_and_delete():
	var s := state()
	var design := Templates.blueprint("transport")
	design.name = "  我的运输车  "
	design.parts[0].extra = "ignored"
	s = command(s, "save_blueprint", {"slot": 3, "blueprint": design}).state
	var saved: Dictionary = s.industry.players.alice.blueprints["3"]
	assert_eq(saved.name, "我的运输车", "名称去首尾空白")
	assert_false(saved.parts[0].has("extra"), "只保存规范字段")
	assert_eq(Rules.blueprint_hash(saved), Rules.blueprint_hash(Templates.blueprint("transport")))
	# Work in progress may be saved even when it would not pass production.
	var partial := {"schema": Rules.SCHEMA, "name": "半成品", "parts": [Rules.part(0, "frame", Vector3i(2, 2, 2))]}
	assert_eq(command(s, "save_blueprint", {"slot": 0, "blueprint": partial}).get("error", ""), "")
	assert_eq(command(s, "save_blueprint", {"slot": 8, "blueprint": partial}).error, "invalid_blueprint_slot")
	assert_eq(command(s, "save_blueprint", {"slot": 0, "blueprint": {"schema": Rules.SCHEMA, "parts": "x"}}).has("error"), true)
	assert_eq(command(s, "delete_blueprint", {"slot": 5}).error, "blueprint_missing")
	s = command(s, "delete_blueprint", {"slot": 3}).state
	assert_false(s.industry.players.alice.blueprints.has("3"))

func test_queue_charges_materials_and_records_the_vehicle():
	var s := state()
	var design := Templates.blueprint("transport")
	var cost: Dictionary = Rules.validate(design).stats.cost
	s = queued(s)
	var inv: Dictionary = s.campaign.assets.alice.inventory
	assert_eq(int(inv.scrap), 500 - int(cost.get("scrap", 0)))
	assert_eq(int(inv.alloy), 200 - int(cost.get("alloy", 0)))
	assert_eq(int(s.industry.vehicle_scrap_spent), int(cost.get("scrap", 0)))
	var v: Dictionary = s.industry.vehicles.v1
	assert_eq(v.owner, "alice")
	assert_eq(v.factory, "factory")
	assert_eq(v.status, "building")
	assert_eq(int(v.duration), 5 + 2 * design.parts.size())
	assert_eq(v.hash, Rules.blueprint_hash(design))
	assert_eq(int(s.industry.revision), 1)

func test_queue_rejections_are_atomic():
	var s := state()
	var before := s.duplicate(true)
	assert_eq(command(s, "queue_vehicle", {"blueprint": Templates.blueprint("walker")}).error, "leg_production_v2")
	assert_eq(command(s, "queue_vehicle", {"blueprint": Templates.blueprint("transport"), "building": "missing"}).error, "vehicle_factory_required")
	assert_eq(command(s, "queue_vehicle", {"blueprint": Templates.blueprint("transport"), "actor": "bob"}).error, "vehicle_factory_required", "只能用自己的工厂")
	var unfinished := s.duplicate(true)
	unfinished.construction.buildings.factory.status = "constructing"
	assert_eq(command(unfinished, "queue_vehicle", {"blueprint": Templates.blueprint("transport")}).error, "vehicle_factory_required")
	var broken := Templates.blueprint("transport")
	broken.parts = broken.parts.filter(func(p): return p.def != "core")
	assert_eq(command(s, "queue_vehicle", {"blueprint": broken}).error, "vehicle_design_invalid")
	var poor := s.duplicate(true)
	poor.campaign.assets.alice.inventory = {"scrap": 1, "alloy": 0}
	assert_eq(command(poor, "queue_vehicle", {"blueprint": Templates.blueprint("transport")}).error, "vehicle_materials_required")
	assert_eq(s, before, "被拒绝的命令不得修改状态")
	var busy := queued(s)
	assert_eq(command(busy, "queue_vehicle", {"blueprint": Templates.blueprint("transport")}).error, "vehicle_factory_busy")
	assert_eq(command(busy, "queue_vehicle", {"blueprint": Templates.blueprint("transport"), "building": "factory2"}).get("error", ""), "", "另一座工厂可以并行")

func test_player_and_block_vehicle_limits():
	var s := state()
	s.campaign.assets.alice.inventory = {"scrap": 5000, "alloy": 5000}
	s.industry.vehicles = {}
	for i in 4: s.industry.vehicles["x%d" % i] = {"owner": "alice", "factory": "elsewhere", "status": "ready"}
	assert_eq(command(s, "queue_vehicle", {"blueprint": Templates.blueprint("transport")}).error, "vehicle_limit")
	for i in range(4, 12): s.industry.vehicles["x%d" % i] = {"owner": "carol", "factory": "elsewhere", "status": "ready"}
	for i in 4: s.industry.vehicles.erase("x%d" % i)
	assert_eq(s.industry.vehicles.size(), 8)
	for i in range(12, 16): s.industry.vehicles["x%d" % i] = {"owner": "carol", "factory": "elsewhere", "status": "ready"}
	assert_eq(command(s, "queue_vehicle", {"blueprint": Templates.blueprint("transport")}).error, "block_vehicle_limit")

func test_cancel_refunds_all_and_dismantle_refunds_half():
	var s := state()
	var cost: Dictionary = Rules.validate(Templates.blueprint("transport")).stats.cost
	var building := queued(s)
	assert_eq(command(building, "cancel_vehicle", {"vehicle": "v1", "actor": "bob"}).error, "vehicle_owner_required")
	assert_eq(command(building, "dismantle_vehicle", {"vehicle": "v1"}).error, "vehicle_not_ready")
	var cancelled: Dictionary = command(building, "cancel_vehicle", {"vehicle": "v1"}).state
	assert_eq(cancelled.campaign.assets.alice.inventory, s.campaign.assets.alice.inventory, "取消全额退料")
	assert_false(cancelled.industry.vehicles.has("v1"))
	assert_eq(int(cancelled.industry.vehicle_scrap_spent), 0)
	var ready := completed(building)
	assert_eq(command(ready, "cancel_vehicle", {"vehicle": "v1"}).error, "vehicle_not_building")
	var dismantled: Dictionary = command(ready, "dismantle_vehicle", {"vehicle": "v1"}).state
	assert_eq(int(dismantled.campaign.assets.alice.inventory.scrap), 500 - int(cost.scrap) + floori(int(cost.scrap) * 0.5))
	assert_false(dismantled.industry.vehicles.has("v1"))

func test_completion_and_arrival_are_timed_and_goal_checked():
	var s := queued(state())
	var v: Dictionary = s.industry.vehicles.v1
	var early := command(s, "vehicle_complete", {"actor": "", "vehicle": "v1", "cell": [12, 10], "yaw": 0.0, "now": int(v.started_at) + int(v.duration) - 1})
	assert_eq(early.error, "vehicle_not_ready")
	assert_eq(command(s, "vehicle_order", {"vehicle": "v1", "goal": [4, 4]}).error, "vehicle_not_ready", "生产中不能下令")
	s = completed(s)
	assert_eq(s.industry.vehicles.v1.status, "ready")
	assert_eq(s.industry.vehicles.v1.cell, [12, 10])
	assert_false(s.industry.players.has(""), "内部写入不得创建玩家档案")
	assert_eq(command(s, "vehicle_order", {"vehicle": "v1", "goal": [4, 4], "actor": "bob"}).error, "vehicle_owner_required")
	assert_eq(command(s, "vehicle_order", {"vehicle": "v1", "goal": [40, 4]}).error, "invalid_vehicle_cell")
	s = command(s, "vehicle_order", {"vehicle": "v1", "goal": [4, 4]}).state
	assert_eq(s.industry.vehicles.v1.goal, [4, 4])
	var arrive := {"actor": "", "vehicle": "v1", "cell": [4, 4], "yaw": 7.0, "goal": [5, 5]}
	assert_eq(command(s, "vehicle_arrive", arrive).error, "vehicle_order_changed", "旧命令的到达不得覆盖新命令")
	arrive.goal = [4, 4]
	var arrived: Dictionary = command(s, "vehicle_arrive", arrive).state
	assert_eq(arrived.industry.vehicles.v1.result, "arrived")
	assert_false(arrived.industry.vehicles.v1.has("goal"))
	assert_almost_eq(float(arrived.industry.vehicles.v1.yaw), wrapf(7.0, -PI, PI), 0.001)
	arrive.cell = [6, 6]
	assert_eq(command(s, "vehicle_arrive", arrive).state.industry.vehicles.v1.result, "blocked")
	assert_eq(command(arrived, "vehicle_arrive", arrive).error, "vehicle_not_moving")

func test_state_with_blueprints_survives_json():
	var s := queued(state())
	s = command(s, "save_blueprint", {"slot": 1, "blueprint": Templates.blueprint("harvester")}).state
	var parsed: Dictionary = JSON.parse_string(JSON.stringify(s))
	assert_eq(Rules.blueprint_hash(parsed.industry.vehicles.v1.blueprint), s.industry.vehicles.v1.hash, "JSON 往返后哈希不变")
	var again := command(parsed, "queue_vehicle", {"blueprint": parsed.industry.players.alice.blueprints["1"], "building": "factory2"})
	assert_eq(again.get("error", ""), "", "JSON 读回的蓝图仍可排产")
	assert_eq(again.state.industry.vehicles.v2.hash, Rules.blueprint_hash(Templates.blueprint("harvester")))

func test_largest_blueprint_fits_the_rpc_payload_limit():
	var parts := []
	for i in Parts.MAX_PARTS: parts.append(Rules.part(i, "frame", Vector3i(i % 16, 1 + i / 128, (i / 16) % 16), 23))
	var data := {"blueprint": {"schema": Rules.SCHEMA, "name": "一二三四五六七八九十一二三四五六七八九十一二三四", "parts": parts}}
	assert_lt(var_to_bytes(data).size(), 8192, "满配蓝图必须能通过 vehicle_command 的 8192 字节上限")

func terrain(width := 12) -> Dictionary:
	var heights := PackedFloat32Array()
	heights.resize(width * width)
	return {"width": width, "cell": 2.0, "solid": {}, "height": heights}

func test_route_avoids_solids_slopes_and_respects_clearance():
	var t := terrain()
	for y in range(0, 10): t.solid[Vector2i(5, y)] = true
	var path := Drive.route(t, Vector2i(2, 2), Vector2i(8, 2), 30.0, 0)
	assert_false(path.is_empty())
	assert_eq(path[0], Vector2i(2, 2))
	assert_eq(path[-1], Vector2i(8, 2))
	for c in path: assert_false(t.solid.has(c), "路线不得穿过障碍")
	assert_true(path.any(func(c): return c.y >= 10), "应绕过墙的末端")
	# A 1-cell gap passes a small vehicle but not a medium one.
	assert_true(Drive.route(t, Vector2i(2, 2), Vector2i(8, 2), 30.0, 1).is_empty(), "墙边只剩 1 格，中型车无法通过")
	# A 1m step: 26.6° straight across, 19.5° on the diagonal, so the diagonal
	# is the gentlest way up and a 15° vehicle cannot climb it at all.
	var hill := terrain()
	for y in hill.width:
		for x in range(6, hill.width): hill.height[y * hill.width + x] = 1.0
	assert_false(Drive.step_ok(hill, Vector2i(5, 2), Vector2i(6, 2), 25.0))
	assert_true(Drive.step_ok(hill, Vector2i(5, 2), Vector2i(6, 3), 25.0))
	assert_true(Drive.route(hill, Vector2i(2, 2), Vector2i(9, 2), 15.0, 0).is_empty())
	assert_false(Drive.route(hill, Vector2i(2, 2), Vector2i(9, 2), 25.0, 0).is_empty())
	assert_false(Drive.reachable(hill, Vector2i(2, 2), 15.0, 0).has(Vector2i(9, 2)))

func test_tracks_pivot_while_wheels_roll_through_corners():
	var points := PackedVector2Array([Vector2.ZERO, Vector2(20, 0)]) # heading +X, vehicle faces -Z
	var track := Drive.motion(points, 0.0)
	var wheel := Drive.motion(points, 0.0)
	var stats := {"speed": 4.0, "accel": 2.0, "turn": 60.0}
	for i in 5:
		Drive.advance(track, stats.merged({"locomotion_kinds": ["track"]}), 0.1)
		Drive.advance(wheel, stats.merged({"locomotion_kinds": ["wheel"]}), 0.1)
	assert_eq(float(track.speed), 0.0, "履带在大偏角时原地转向")
	assert_gt(float(wheel.speed), 0.0, "轮式边走边转")
	assert_ne(float(track.yaw), 0.0)
	var done := false
	for i in 400:
		done = Drive.advance(track, stats.merged({"locomotion_kinds": ["track"]}), 0.1)
		if done: break
	assert_true(done, "最终停在终点")
	assert_almost_eq(Drive.position(track).x, 20.0, 0.05)

func test_designer_mirrors_axle_parts_and_recentres_designs():
	var twin := Designer.mirrored("wheel", Vector3i(2, 1, 4), 0)
	assert_eq(twin.size(), 2)
	assert_eq(int(twin[1]), Parts.yaw(2), "轮子镜像为半圈偏航")
	var want := {}
	for c in Parts.cells("wheel", Vector3i(2, 1, 4), 0): want[Vector3i(15 - c.x, c.y, c.z)] = true
	var got := Parts.cells("wheel", twin[0], twin[1])
	assert_eq(got.size(), want.size())
	for c in got: assert_true(want.has(c), "镜像格应对称")
	var list := Designer.recentre(Templates.blueprint("transport").parts)
	var low := 99
	var high := -1
	for p in list:
		for c in Parts.cells(p.def, Vector3i(p.pos[0], p.pos[1], p.pos[2]), p.rot):
			low = mini(low, c.x)
			high = maxi(high, c.x)
	assert_eq(low + high, Parts.BOUNDS.x - 1, "居中后左右留白相等")
	assert_eq(Rules.validate({"schema": Rules.SCHEMA, "name": "x", "parts": list}).errors, [], "平移不影响校验")

func test_builder_uses_blender_art_on_the_ground():
	var blueprint := Templates.blueprint("transport")
	var root := Builder.build(blueprint)
	var lowest := INF
	for part: Node3D in root.get_children():
		var art := part.get_node_or_null("Art") as Node3D
		assert_not_null(art, "%s 应加载 Blender 模型" % part.get_meta("vehicle_def"))
		if art == null: continue
		for mesh: MeshInstance3D in art.get_children():
			var box: AABB = (part.transform * art.transform * mesh.transform) * mesh.mesh.get_aabb()
			lowest = minf(lowest, box.position.y)
	assert_almost_eq(lowest, 0.0, 0.03, "模型最低点落在地面")
	root.free()

func panel_view() -> Dictionary:
	var s := state()
	return {"campaign": s.campaign, "industry": s.industry, "construction": s.construction, "construction_origin": [0, 0],
		"inventory": {"scrap": 500, "alloy": 200}, "vehicles": {}, "my_blueprints": {}}

func test_panel_dispatches_queue_and_explains_blockers():
	var session := LocalSession.new()
	add_child_autofree(session)
	session.own_id = "alice"
	session.actor_ids = ["alice"]
	var actor := BlockActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	session.actors.append(actor)
	actor.position = Vector3(20, 1, 24)
	var panel := VehiclePanel.new()
	panel.session = session
	add_child_autofree(panel)
	var view := panel_view()
	panel.refresh(view, true)
	assert_false(panel.queue_button.disabled, panel.queue_button.tooltip_text)
	panel.queue_button.pressed.emit()
	assert_eq(session.requests_sent.size(), 1)
	assert_eq(session.requests_sent[0][0], "queue_vehicle")
	assert_eq(session.requests_sent[0][1], panel.selected_factory())
	assert_eq(session.requests_sent[0][3].blueprint, Templates.blueprint("transport"))
	panel.design_picker.select(Templates.ORDER.find("walker"))
	panel.refresh(view, true)
	assert_true(panel.queue_button.disabled, "足式蓝图不能排产")
	panel.design_picker.select(0)
	actor.position = Vector3(40, 1, 40)
	panel.refresh(view, true)
	assert_true(panel.queue_button.disabled, "离工厂太远")
	actor.position = Vector3(20, 1, 24)
	view.vehicles = {"v1": {"owner": "alice", "factory": "factory", "status": "ready", "hash": "h", "name": "车"}}
	panel.refresh(view, true)
	panel.rows.v1.drop.pressed.emit()
	panel.rows.v1.home.pressed.emit()
	assert_eq(session.requests_sent[1], ["dismantle_vehicle", "", -1, {"vehicle": "v1"}])
	assert_eq(session.requests_sent[2][3], {"vehicle": "v1", "goal": [10, 10]})
