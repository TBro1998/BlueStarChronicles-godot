extends GutTest
const Navigation = preload("res://scripts/map/expedition_navigation.gd")

func test_crash_restored_delivery_counters_keep_integer_wire_format() -> void:
	var saved: Dictionary = JSON.parse_string('{"idle-worker":17,"gathering-worker":3}')
	assert_eq(typeof(saved["idle-worker"]), TYPE_FLOAT)
	var restored: Dictionary = preload("res://scripts/simulation/field_authority.gd").restored_delivery_counters(saved)
	assert_eq(typeof(restored["idle-worker"]), TYPE_INT)
	assert_eq(restored["idle-worker"], 17)
	assert_eq(restored["gathering-worker"], 3)
	assert_false(JSON.stringify(restored).contains("17.0"))

func test_strategic_destinations_keep_lost_assets_and_current_location() -> void:
	var places: Array = Navigation.destinations({"profile": {"ship_block": "grid-v1/3014/1212", "ship_status": "escaping", "current_block": "grid-v1/3009/1214"}, "assets": [{"block": "grid-v1/3014/1212", "kind": "ship", "status": "destroyed"}, {"block": "grid-v1/3009/1214", "kind": "outpost", "status": "active"}, {"block": "grid-v1/3015/1212", "kind": "outpost", "status": "destroyed"}]})
	assert_eq(places.size(), 4)
	assert_string_contains(places[0].label, "逃亡")
	assert_eq(places[1].label, "角色当前位置")
	assert_string_contains(places[2].label, "活动")
	assert_string_contains(places[3].label, "失守")
	assert_eq(Navigation.block_selection(places[2].block).block_id, "grid-v1/3009/1214")
	assert_eq(Navigation.current_location({"profile": {"current_block": "grid-v1/3009/1214"}}).block_id, "grid-v1/3009/1214")
	assert_eq(Navigation.current_location({"profile": {"current_block": "invalid"}}), {})
	assert_eq(Navigation.block_selection("invalid"), {})

func test_formal_lobby_has_no_preview_outpost_or_cargo_actions() -> void:
	var lobby = load("res://scripts/world/colony_lobby.gd").new()
	lobby.selection = {"block_id": "grid-v1/3014/1212"}
	lobby._build_ui()
	var pending: Array[Node] = [lobby]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		pending.append_array(node.get_children())
		if node is Button:
			for forbidden in ["只读地形预览", "在此建立据点", "装载", "卸下"]:
				assert_false(node.text.contains(forbidden))
	for kind in ["establish_outpost", "load_scrap", "unload_scrap"]:
		assert_false(lobby._menu_command_allowed({"type": kind}))
	assert_true(lobby._menu_command_allowed({"type": "deploy_ship"}))
	assert_false(lobby._menu_command_allowed({"type": "register"}))
	assert_false(ResourceLoader.exists("res://scenes/world/block_world.tscn"))
	lobby.free()
