extends GutTest

func test_lobby_permissions_and_pending_lock() -> void:
	var lobby = load("res://scripts/world/colony_lobby.gd").new()
	# Build only; no network or identity fixture is needed for UI policy tests.
	lobby.selection = {}
	lobby._build_ui()
	lobby.prepared = true
	lobby.current = {"can_claim": true, "can_manage": false, "executor": "master", "state": {"residents": {}}}
	lobby._update_buttons()
	assert_false(lobby.claim.disabled)
	assert_true(lobby.register.disabled)
	assert_false(lobby.enter.disabled)
	lobby.current.can_claim = false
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
