extends GutTest

func test_preparation_message_shows_phase_progress_and_actual_elapsed() -> void:
	var lobby = load("res://scripts/world/colony_lobby.gd").new()
	var text: String = lobby._preparation_message({"state": "fetching", "phase": "osm", "completed": 25, "total": 36}, 123)
	assert_true(text.contains("25 / 36"))
	assert_true(text.contains("123s"))
	assert_false(text.contains("等待"))
	assert_true(lobby._preparation_message({"state": "queued"}, 0).contains("等待"))
	assert_true(lobby._preparation_message({"error": "world_data_unavailable"}, 12).contains("world_data_unavailable"))
	lobby.free()

func test_lobby_permissions_and_pending_lock() -> void:
	var lobby = load("res://scripts/world/colony_lobby.gd").new()
	# Build only; no network or identity fixture is needed for UI policy tests.
	lobby.selection = {}
	lobby._build_ui()
	lobby.prepared = true
	lobby.current = {"can_deploy_ship": true, "can_manage": false, "executor": "master", "state": {"residents": {}}}
	lobby._update_buttons()
	assert_false(lobby.claim.disabled)
	assert_false(lobby.enter.disabled)
	lobby.current.can_deploy_ship = false
	lobby._update_buttons()
	assert_true(lobby.claim.disabled)
	lobby.pending = {"command_id": "unconfirmed"}
	lobby._update_buttons()
	assert_true(lobby.enter.disabled)
	lobby.free()

func test_no_registration_gate_blocks_entry_to_another_block() -> void:
	# Arriving is what admits a player: a character standing in a different block
	# can still enter this one, and the menu offers no registration step at all.
	var lobby = load("res://scripts/world/colony_lobby.gd").new()
	lobby.selection = {"block_id": "grid-v1/3014/1212"}
	lobby._build_ui()
	lobby.prepared = true
	lobby.current = {"can_deploy_ship": true, "can_manage": false, "executor": "master",
		"profile": {"current_block": "grid-v1/3009/1214", "life": "alive"}, "state": {"residents": {}}}
	lobby._update_buttons()
	assert_false(lobby.enter.disabled, "A different current block must not lock entry")
	assert_eq(lobby.enter.text, "进入殖民地")
	assert_false(lobby._menu_command_allowed({"type": "register"}))
	assert_true(lobby._menu_command_allowed({"type": "deploy_ship"}))
	var pending: Array[Node] = [lobby]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		pending.append_array(node.get_children())
		if node is Button:
			assert_false(node.text.contains("登记"), "The menu must not offer resident registration")
	lobby.free()
