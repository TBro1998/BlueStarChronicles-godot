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
	var places: Array = Navigation.destinations({"profile": {"ship_block": "grid-v1/6029/2424", "ship_status": "escaping", "current_block": "grid-v1/6024/2426"}, "assets": [{"block": "grid-v1/6029/2424", "kind": "ship", "status": "destroyed"}, {"block": "grid-v1/6024/2426", "kind": "outpost", "status": "active"}, {"block": "grid-v1/6030/2424", "kind": "outpost", "status": "destroyed"}]})
	assert_eq(places.size(), 4)
	assert_string_contains(places[0].label, "逃亡")
	assert_eq(places[1].label, "角色当前位置")
	assert_string_contains(places[2].label, "活动")
	assert_string_contains(places[3].label, "失守")
	assert_eq(Navigation.block_selection(places[2].block).block_id, "grid-v1/6024/2426")
	assert_eq(Navigation.block_selection("invalid"), {})

func test_cargo_buttons_require_current_block_life_stock_and_room() -> void:
	var lobby = load("res://scripts/world/colony_lobby.gd").new()
	lobby.selection = {"block_id": "grid-v1/6029/2424"}
	lobby._build_ui()
	lobby.current = {"can_manage": true, "profile": {"life": "alive", "current_block": "grid-v1/6029/2424", "items": {"scrap": 4}}, "asset": {"inventory": {"scrap": 8}}}
	lobby._update_buttons()
	assert_false(lobby.load_scrap.disabled)
	assert_false(lobby.unload_scrap.disabled)
	lobby.current.profile.current_block = "grid-v1/6024/2426"
	lobby._update_buttons()
	assert_true(lobby.load_scrap.disabled)
	assert_true(lobby.unload_scrap.disabled)
	lobby.current.profile.current_block = lobby.selection.block_id
	lobby.current.profile.life = "downed"
	lobby._update_buttons()
	assert_true(lobby.load_scrap.disabled)
	lobby.free()
