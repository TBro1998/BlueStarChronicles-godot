extends SceneTree
const HTTP = preload("res://scripts/network/block_http.gd")
const Transfer = preload("res://scripts/network/player_transfer.gd")
var config: Dictionary
var failures := 0
func _initialize() -> void:
	config = JSON.parse_string(FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]))
	_run.call_deferred()
func check(ok: bool, text: String) -> void:
	if not ok:
		push_error(text)
		failures += 1
func post(base: String, action: String, body: Dictionary) -> Dictionary:
	return await HTTP.post(root, base + "/v1/internal/" + action, config.secret, body)
func _run() -> void:
	var body: Dictionary = config.release.duplicate(true)
	for key in ["peer", "epoch", "revision", "writer_epoch"]: body[key] = int(body[key])
	var inputs := await post(config.source, "player-transfer/inputs", body)
	check(not inputs.has("error"), "source inputs: " + str(inputs))
	if inputs.has("error"): quit(1); return
	var split := Transfer.split(inputs.state, "alice", inputs.profile, body.state, body.world)
	body.merge(split)
	body.merge({"command_id": "godot-http-transfer", "expected_sequence": int(inputs.sequence), "profile_version": inputs.profile_version,
		"target": config.target_world.block_id, "target_generation": config.target_generation})
	# Deliberately discard a committed response, then resolve the exact request.
	await post(config.source, "player-transfer/prepare", body)
	var prepared := await post(config.source, "player-transfer/prepare", body)
	check(prepared.get("replayed", false), "lost prepare response must replay")
	if prepared.has("error"): quit(1); return
	var redemption := {"ticket": config.ticket, "generation": config.target_generation, "world": config.target_world, "ready": true, "peer": 43}
	var response := await post(config.target, "redeem", redemption)
	check(response.has("player_handoff") and not response.has("player_save"), "target must merge before activating")
	if not response.has("player_handoff"): quit(1); return
	var h: Dictionary = response.player_handoff
	var merge := Transfer.merge(h.state, h.asset.snapshot)
	merge.merge({"ticket": config.ticket, "generation": config.target_generation, "world": config.target_world,
		"command_id": "godot-http-merge", "asset_id": h.handoff.asset_id, "transfer_id": h.handoff.transfer_id,
		"asset_revision": int(h.asset.revision), "expected_sequence": int(h.sequence), "cancel": h.cancel})
	await post(config.target, "player-transfer/arrive", merge)
	var accepted := await post(config.target, "player-transfer/arrive", merge)
	check(accepted.get("replayed", false), "lost merge response must replay")
	var joined := await post(config.target, "redeem", redemption)
	check(joined.get("player_id") == "alice", "formal target redemption")
	check(joined.get("campaign_profile", {}).get("backpack", {}).get("items", {}).get("scrap") == 4, "entity backpack preserved")
	check(joined.get("player_save", {}).get("state") == null, "target uses local spawn")
	var late := await post(config.source, "player-transfer/prepare", body)
	check(late.get("replayed", false), "old source retry after arrival")
	print("PLAYER_TRANSFER_HTTP failures=", failures)
	quit(0 if failures == 0 else 1)
