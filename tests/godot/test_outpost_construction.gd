extends GutTest
const Rules = preload("res://scripts/simulation/construction_authority.gd")
const Equipment = preload("res://scripts/player/equipment.gd")

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

class FlatSamples extends WorldSamples:
	func ground_at(_x: float, _z: float) -> float: return 0.0

func _state() -> Dictionary:
	var pack := Equipment.starter()
	pack.items.scrap = 8
	return {"inventory": {}, "campaign": {"schema": 2, "block": "away", "assets": {}},
		"industry": {"players": {"alice": {"health": 100, "life": "alive", "ship_block": "home", "ship_status": "active", "current_block": "away", "backpack": pack, "items": {"scrap": 20}}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000, "world": {}, "layout": {"source": [3, 3], "depot": [8, 8]}}}

func _command(kind: String, revision: int = 0, at: int = 10) -> Dictionary:
	return {"type": "field_build_" + kind, "actor": "alice", "building": "core", "building_type": "outpost_core", "cell": [20, 20], "rotation": 0, "height": 0, "now": at, "generation": "g", "writer": "w", "build_revision": revision}

func test_core_costs_backpack_and_only_completion_activates_outpost() -> void:
	var original := _state()
	var result := Rules.apply(original, _command("plan"))
	assert_false(result.has("error"), str(result))
	if not result.has("state"): return
	var state: Dictionary = result.state
	assert_eq(original.industry.players.alice.backpack.items.scrap, 8)
	assert_eq(state.industry.players.alice.backpack.items.scrap, 4)
	assert_eq(state.industry.players.alice.items.scrap, 20, "never use retired menu cargo")
	assert_true(state.campaign.assets.is_empty(), "planning grants no management access")
	assert_eq(state.construction.buildings.core.type, "outpost_core")
	assert_eq(Rules.apply(state, _command("plan", 1)).get("error"), "outpost_under_construction")
	for step in range(1, 6):
		var cmd := _command("step", step, 10 + step * 2)
		cmd.erase("actor")
		cmd.erase("building_type")
		result = Rules.apply(state, cmd)
		assert_false(result.has("error"), str(result))
		if not result.has("state"): return
		state = result.state
		assert_eq(state.campaign.assets.has("alice"), step == 5)
	assert_eq(state.campaign.assets.alice.kind, "outpost")
	assert_eq(state.campaign.assets.alice.building, "core")
	assert_eq(state.campaign.assets.alice.cell, [20, 20])
	assert_eq(state.campaign.assets.alice.inventory.scrap, 0)
	assert_eq(state.campaign.assets.alice.inventory.food, 0)
	assert_eq(state.construction.buildings.core.status, "completed")
	assert_eq(Rules.apply(state, _command("cancel", 6)).get("error"), "building_not_constructing")
	assert_eq(Rules.apply(state, _command("plan", 6)).get("error"), "asset_exists")

func test_cancel_refunds_backpack_and_allows_replanning() -> void:
	var planned: Dictionary = Rules.apply(_state(), _command("plan")).state
	var cancel := _command("cancel", 1)
	cancel.erase("building_type")
	var result := Rules.apply(planned, cancel)
	assert_false(result.has("error"), str(result))
	var state: Dictionary = result.state
	assert_eq(state.industry.players.alice.backpack.items.scrap, 8)
	assert_true(state.campaign.assets.is_empty())
	assert_eq(state.construction.buildings.core.status, "cancelled")
	assert_eq(Rules.apply(state, _command("cancel", 2)).get("error"), "building_not_constructing")
	var again := _command("plan", 2)
	again.building = "new-core"
	assert_false(Rules.apply(state, again).has("error"))

func test_reject_remote_home_dead_missing_ship_and_menu_cargo() -> void:
	for case in [{"key": "current_block", "value": "elsewhere", "error": "outpost_current_block_required"}, {"key": "ship_block", "value": "away", "error": "outpost_other_block_required"}, {"key": "life", "value": "downed", "error": "player_incapacitated"}, {"key": "ship_status", "value": "escaping", "error": "ship_required"}]:
		var state := _state()
		state.industry.players.alice[case.key] = case.value
		assert_eq(Rules.apply(state, _command("plan")).get("error"), case.error)
	var state := _state()
	state.industry.players.alice.backpack.items.scrap = 0
	assert_eq(Rules.apply(state, _command("plan")).get("error"), "backpack_scrap_required")
	state = _state()
	state.field.lease_until = 5
	assert_eq(Rules.apply(state, _command("plan")).get("error"), "field_writer_fenced")
	state = Rules.apply(_state(), _command("plan")).state
	state.industry.players.bob = state.industry.players.alice.duplicate(true)
	var cmd := _command("cancel", 1)
	cmd.actor = "bob"
	assert_eq(Rules.apply(state, cmd).get("error"), "asset_owner_required")

func test_backpack_full_refund_is_atomic() -> void:
	var state: Dictionary = Rules.apply(_state(), _command("plan")).state
	state.industry.players.alice.backpack.items = {"wood": 10000}
	var result := Rules.apply(state, _command("cancel", 1))
	assert_eq(result.get("error"), "backpack_full")
	assert_eq(state.construction.buildings.core.status, "constructing")

func test_pending_cores_reserve_base_capacity() -> void:
	var state := _state()
	state.construction = {"buildings": {}}
	for i in 16:
		state.construction.buildings[str(i)] = {"owner": "other-%d" % i, "type": "outpost_core", "status": "constructing"}
	assert_eq(Rules.outpost_error(state, "alice"), "asset_capacity")
	state.construction.buildings["0"].status = "cancelled"
	assert_eq(Rules.outpost_error(state, "alice"), "")

func test_core_position_navigation_and_attack_bind_to_real_building() -> void:
	var session := LocalSession.new()
	add_child_autofree(session)
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.samples = FlatSamples.new()
	authority.nav.source = Vector2i(3, 3)
	authority.nav.depot = Vector2i(8, 8)
	authority.nav.grid.region = Rect2i(0, 0, 33, 33)
	authority.nav.grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	authority.nav.grid.update()
	var state: Dictionary = Rules.apply(_state(), _command("plan")).state
	state.construction.buildings.core.status = "completed"
	state.construction.buildings.core.progress = 5
	state.campaign.assets.alice = {"kind": "outpost", "status": "active", "cell": [20, 20], "building": "core"}
	authority.committed = state
	session.ensure_construction_site().install(state.construction, Vector2.ZERO)
	authority._apply_build_grid(state.construction.buildings)
	var executor = preload("res://scripts/simulation/industry_executor.gd").new()
	executor.authority = authority
	assert_true(authority.nav.grid.is_point_solid(Vector2i(20, 20)))
	assert_eq(executor.base_position("alice"), Vector3(40, 0.9, 40), "never relocate the core to the depot")
	var route: Array[Vector2i] = executor.base_route(Vector2i(10, 20), "alice")
	assert_false(route.is_empty())
	if not route.is_empty():
		assert_ne(route[-1], Vector2i(20, 20))
		assert_lte(executor.base_distance(executor.position(Vector2(route[-1])), "alice"), 2.5)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var from := Vector3(30, 0.9, 40)
	var target: Vector3 = executor.base_position("alice")
	assert_false(executor.clear_line(from, target), "core has real collision")
	assert_eq(executor.shot_error(from, target, target, "core"), "", "target's own collider must not make it invulnerable")
	var wall := StaticBody3D.new()
	wall.position = Vector3(35, 1, 40)
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(1, 3, 8)
	collision.shape = shape
	wall.add_child(collision)
	session.add_child(wall)
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(executor.shot_error(from, target, target, "core"), "shot_blocked", "unrelated walls still block attacks")

func test_core_has_collision_and_distinct_completed_beacon() -> void:
	var site := ConstructionSite.new()
	add_child_autofree(site)
	var state: Dictionary = Rules.apply(_state(), _command("plan")).state
	site.install(state.construction, Vector2.ZERO)
	assert_true(site.bodies.has("core"))
	assert_false(site.bodies.core.get_node("OutpostBeacon").visible)
	state.construction.buildings.core.status = "completed"
	state.construction.buildings.core.progress = 5
	site.refresh(state.construction)
	assert_true(site.bodies.core.get_node("OutpostBeacon").visible)
	assert_eq(site.bodies.core.get_node("Caption").text, "据点核心 · 已完成")
	assert_false(site.bodies.core.get_node("BuildingArt/ProcessingStation").visible)
