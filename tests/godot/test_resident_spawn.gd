extends GutTest
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const Residents = preload("res://scripts/simulation/resident_rules.gd")
const Presentation = preload("res://scripts/network/online_residents.gd")

class SpawnSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

class OpenAuthority extends FieldAuthority:
	func _can_move(_from: Vector2, _to: Vector2) -> bool: return true

func state() -> Dictionary:
	return {"inventory": {"scrap": 0}, "resources": {"scrap": 50},
		"residents": {"old": {"hunger": 0, "fatigue": 0, "work": "gather_scrap", "progress": 0, "status": "idle", "owner": "bob"}},
		"campaign": {"block": "here", "assets": {
			"alice": {"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": [10, 10], "inventory": {"scrap": 12, "food": 100}},
			"bob": {"kind": "outpost", "building": "core", "status": "active", "health": 200, "shield": 100, "cell": [20, 20], "inventory": {"scrap": 12, "food": 100}}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000, "revision": 2, "residents": ["old"],
			"snapshot": {"schema": 1, "stock": 0, "delivered": 0, "dropped": 0, "delivered_by": {}, "units": {
				"old": {"position": [3, 8], "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0}}}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {
			"alice": {"life": "alive", "health": 100}, "bob": {"life": "alive", "health": 100}}}}

func spawn(s: Dictionary, actor := "alice", resident := "rnew", sex := "female", at := [11, 10]) -> Dictionary:
	return Reducer.apply(s, {"type": "field_industry_spawn_resident", "actor": actor, "resident": resident, "sex": sex, "cell": at,
		"now": 20, "generation": "g", "writer": "w", "industry_revision": s.industry.revision})

func test_ship_turns_stock_into_an_idle_resident_on_the_live_field():
	var s: Dictionary = spawn(state()).state
	assert_eq(s.residents.rnew, {"hunger": 0, "fatigue": 0, "work": null, "progress": 0, "status": "idle", "owner": "alice", "sex": "female"})
	assert_eq(s.field.residents, ["old", "rnew"], "Joins the running field roster")
	assert_eq(s.field.snapshot.units.rnew, {"position": [11, 10], "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0})
	assert_eq(s.campaign.assets.alice.inventory, {"scrap": 10, "food": 80})
	assert_eq(s.industry.resident_spawn_spent, {"food": 20, "scrap": 2})
	assert_eq(s.industry.revision, 1)
	assert_eq(s.campaign.assets.bob, state().campaign.assets.bob)
	assert_eq(s.resources, state().resources)
	s = spawn(s, "alice", "rtwo", "male", [9, 10]).state
	assert_eq(s.residents.rtwo.sex, "male")
	assert_eq(s.industry.resident_spawn_spent, {"food": 40, "scrap": 4})
	assert_eq(spawn(s, "alice", "rthree").error, "resident_capacity", "Three field residents per block")

func test_rejections_leave_state_unchanged():
	var poor := state()
	poor.campaign.assets.alice.inventory.food = 19
	var downed := state()
	downed.industry.players.alice.life = "downed"
	downed.industry.players.alice.health = 0
	var lost := state()
	lost.campaign.assets.alice.status = "destroyed"
	var cases := [
		[poor, "alice", "rnew", "female", [11, 10], "resident_materials_required"],
		[state(), "bob", "rnew", "female", [11, 10], "resident_ship_required"],
		[state(), "carol", "rnew", "female", [11, 10], "asset_required"],
		[downed, "alice", "rnew", "female", [11, 10], "player_incapacitated"],
		[lost, "alice", "rnew", "female", [11, 10], "asset_required"],
		[state(), "alice", "old", "female", [11, 10], "resident_exists"],
		[state(), "alice", "bad id", "female", [11, 10], "invalid_identifier"],
		[state(), "alice", "rnew", "neutral", [11, 10], "invalid_sex"],
		[state(), "alice", "rnew", "male", [11, 33], "invalid_field_integer"],
		[state(), "alice", "rnew", "male", [1.5, 3], "invalid_field_integer"],
	]
	for case in cases:
		var s: Dictionary = case[0]
		var before := s.duplicate(true)
		assert_eq(spawn(s, case[1], case[2], case[3], case[4]).get("error"), case[5], str(case.slice(1)))
		assert_eq(s, before)

func test_rules_text():
	assert_eq(Residents.sex_label("male"), "雄性 ♂")
	assert_eq(Residents.sex_label("female"), "雌性 ♀")
	assert_eq(Residents.sex_label(null), "")
	assert_eq(Residents.shortfall({"food": 100, "scrap": 2}), "")
	assert_eq(Residents.shortfall({"food": 5}), "还缺 食物 15、废料 2")

func executor() -> RefCounted:
	var session := SpawnSession.new()
	add_child_autofree(session)
	var authority := OpenAuthority.new()
	add_child_autofree(authority)
	authority.session = session
	authority.committed = state()
	var nav := FieldTerrainNavigation.new()
	nav.grid.region = Rect2i(0, 0, FieldTerrainNavigation.WIDTH, FieldTerrainNavigation.WIDTH)
	nav.grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	nav.grid.update()
	nav.source = Vector2i(3, 8)
	nav.depot = Vector2i(28, 8)
	authority.nav = nav
	authority.simulation = FieldSimulation.new()
	authority.simulation.terrain_navigation = nav
	authority.add_child(authority.simulation)
	var result = load("res://scripts/simulation/industry_executor.gd").new()
	result.authority = authority
	return result

func test_executor_lands_residents_beside_the_ship_on_free_reachable_cells():
	var e = executor()
	var nav: FieldTerrainNavigation = e.authority.nav
	var first: Vector2i = e.resident_spawn_cell("alice")
	assert_eq(maxi(absi(first.x - 10), absi(first.y - 10)), 1, "Adjacent to the ship marker")
	e.authority.simulation.spawn(first, 0, "taken")
	var second: Vector2i = e.resident_spawn_cell("alice")
	assert_ne(second, first, "Never on another resident")
	# Wall the gathering source in: no landing cell can reach work.
	for y in range(6, 11):
		for x in range(1, 6):
			if maxi(absi(x - 3), absi(y - 8)) == 2: nav.grid.set_point_solid(Vector2i(x, y), true)
	assert_eq(e.resident_spawn_cell("alice"), Vector2i(-1, -1))

func test_committed_resident_enters_simulation_idle():
	var e = executor()
	e.authority.committed = spawn(state()).state
	e.place_resident({"resident": "rnew", "cell": [11, 10]})
	var unit: FieldUnit = e.authority.simulation.units.get("rnew")
	assert_not_null(unit)
	assert_eq(unit.cell_position, Vector2(11, 10))
	assert_eq(e.authority.simulation.work_orders.rnew, null, "Idle until assigned, not gathering by default")
	e.place_resident({"resident": "rnew", "cell": [11, 10]})
	assert_eq(e.authority.simulation.units.size(), 1, "A replayed receipt does not duplicate the unit")

func view() -> Dictionary:
	return {"sequence": 1, "checkpoint": 8, "task_revision": 2, "can_assign": true, "actor": "alice",
		"campaign": state().campaign, "inventory": {"scrap": 12, "food": 100}, "delivered": 0, "resources": {"scrap": 20}, "batch_stock": 0,
		"source": Vector3.ZERO, "depot": Vector3(10, 0, 0), "units": {
			"old": {"position": Vector3(2, 0, 0), "cargo": 0, "activity": "idle", "work": null, "sex": "male"}}}

func test_panel_sends_chosen_sex_only_when_the_ship_can_afford_it():
	var panel = Presentation.new()
	add_child_autofree(panel)
	panel.set_process(false)
	panel.update_view(view())
	watch_signals(panel)
	assert_false(panel.spawn_button.disabled)
	assert_string_contains(panel.spawn_stock.text, "食物 100 · 废料 12 · 现场居民 1/3")
	assert_string_contains(panel.visuals.old.caption.text, "♂")
	assert_string_contains(panel.detail.text, "雄性 ♂")
	panel.sex_choice.select(1)
	panel.spawn_button.pressed.emit()
	assert_signal_emitted_with_parameters(panel, "spawn_requested", ["female"])
	var poor := view()
	poor.inventory.food = 10
	panel.update_view(poor)
	assert_true(panel.spawn_button.disabled)
	assert_string_contains(panel.spawn_hint.text, "还缺 食物 10")
	var outpost := view()
	outpost.actor = "bob"
	panel.update_view(outpost)
	assert_true(panel.spawn_button.disabled, "Outposts cannot make residents")
	var full := view()
	full.units.a = full.units.old.duplicate()
	full.units.b = full.units.old.duplicate()
	panel.update_view(full)
	assert_true(panel.spawn_button.disabled)
	assert_string_contains(panel.spawn_hint.text, "已满")
	panel.update_view(view())
	panel.received_at -= 3001
	panel._spawn()
	assert_signal_emit_count(panel, "spawn_requested", 1, "Stale views never send")
