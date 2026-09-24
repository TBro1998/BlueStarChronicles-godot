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
	assert_true(lobby.register.disabled)
	assert_false(lobby.enter.disabled)
	lobby.current.can_deploy_ship = false
	lobby._update_buttons()
	assert_true(lobby.claim.disabled)
	assert_true(lobby.register.disabled)
	lobby.current.can_manage = true
	lobby._update_buttons()
	assert_false(lobby.register.disabled)
	lobby.current.executor = "field"
	lobby._update_buttons()
	assert_true(lobby.register.disabled)
	lobby.pending = {"command_id": "unconfirmed"}
	lobby._update_buttons()
	assert_true(lobby.enter.disabled)
	lobby.free()
