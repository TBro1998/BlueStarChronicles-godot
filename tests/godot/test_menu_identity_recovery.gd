extends GutTest

class Lobby extends "res://scripts/world/colony_lobby.gd":
	var responses: Array = []
	var auth_results: Array = [true]
	var calls: Array = []
	var auth_calls := 0
	var test_pending_path := ""
	func _ready() -> void: pass
	func _authenticate() -> bool:
		auth_calls += 1
		var ok: bool = auth_results.pop_front()
		token = "renewed" if ok else ""
		return ok
	func _post(url: String, body: Dictionary, timeout: float) -> Dictionary:
		calls.append({"url": url, "body": body.duplicate(true), "timeout": timeout, "token": token})
		return responses.pop_front()
	func _pending_path() -> String: return test_pending_path

func lobby() -> Lobby:
	var node := Lobby.new()
	node.selection = {"block_id": "test"}
	node.device = "same-device"
	node.token = "expired"
	node.prepared = true
	node._build_ui()
	node.test_pending_path = "user://test-menu-recovery-%s.json" % Crypto.new().generate_random_bytes(8).hex_encode()
	add_child_autofree(node)
	return node

func test_rejected_request_reauthenticates_once_and_reuses_exact_command() -> void:
	var node := lobby()
	var command := {"command_id": "stable-id", "command": {"type": "register", "resident": "stable-resident"}}
	node.responses = [{"error": "identity_rejected", "http_status": 401}, {"ok": true}]
	var result: Dictionary = await node._authenticated_post("command", command, 20)
	assert_true(result.ok)
	assert_eq(node.auth_calls, 1)
	assert_eq(node.calls.size(), 2)
	assert_eq(node.calls[0].body, node.calls[1].body)
	assert_eq(node.calls[1].body, command)
	assert_eq(node.calls[1].token, "renewed")
	assert_eq(node.calls[1].timeout, 20.0)
	assert_eq(node.device, "same-device")

func test_persistent_identity_rejection_keeps_pending_on_disk_without_loop() -> void:
	var node := lobby()
	node.pending = {"command_id": "unconfirmed", "command": {"type": "claim"}}
	var file := FileAccess.open(node.test_pending_path, FileAccess.WRITE)
	file.store_string(JSON.stringify(node.pending))
	file.close()
	node.responses = [{"error": "identity_rejected", "http_status": 401}, {"error": "identity_rejected", "http_status": 401}]
	await node._refresh()
	assert_eq(node.auth_calls, 1)
	assert_eq(node.calls.size(), 2)
	assert_eq(node.pending.command_id, "unconfirmed")
	assert_eq(JSON.parse_string(FileAccess.get_file_as_string(node.test_pending_path)), node.pending)
	assert_false(node.busy)
	assert_true(node.enter.disabled)
	assert_false(node.refresh.disabled)
	assert_eq(node.token, "")
	DirAccess.remove_absolute(node.test_pending_path)

func test_authentication_outage_keeps_command_and_next_refresh_can_retry() -> void:
	var node := lobby()
	node.pending = {"command_id": "unconfirmed", "command": {"type": "claim"}}
	node.responses = [{"error": "identity_rejected", "http_status": 401}]
	node.auth_results = [false, true]
	await node._refresh()
	assert_eq(node.pending.command_id, "unconfirmed")
	assert_eq(node.calls.size(), 1)
	node.responses = [{"ok": true}, {"error": "http_transport_failed"}]
	await node._refresh()
	assert_true(node.pending.is_empty(), "Only a confirmed command clears pending")
	assert_eq(node.calls[1].body.command_id, "unconfirmed")
	assert_eq(node.auth_calls, 2)
	assert_true(node.enter.disabled, "Failed read cannot expose stale entry/permissions")

func test_ambiguous_success_body_does_not_discard_pending_command() -> void:
	var node := lobby()
	node.pending = {"command_id": "unknown-receipt"}
	node.responses = [{"error": "invalid_http_response"}]
	await node._refresh()
	assert_eq(node.pending.command_id, "unknown-receipt")
	assert_false(node.busy)
	assert_false(node.refresh.disabled)

func test_domain_rejection_is_not_retried_or_treated_as_expired_identity() -> void:
	var node := lobby()
	node.responses = [{"error": "not_owner", "http_status": 403}]
	var result: Dictionary = await node._authenticated_post("command", {})
	assert_eq(result.error, "not_owner")
	assert_eq(node.auth_calls, 0)
	assert_eq(node.calls.size(), 1)

func test_busy_identity_switch_cannot_mix_device_and_pending_command() -> void:
	var node := lobby()
	node.busy = true
	node.pending = {"command_id": "old-identity"}
	var slot := WorldTravel.identity_slot
	node._identity_changed(1)
	assert_eq(WorldTravel.identity_slot, slot)
	assert_eq(node.device, "same-device")
	assert_eq(node.pending.command_id, "old-identity")
