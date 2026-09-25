class_name AssetPersistence
extends RefCounted
## Dedicated-server-only transport for the opt-in asset protocol.
## The caller stops gameplay before mutation. Ambiguous IO leaves active() false.
## Never enable alongside the legacy journal for the same gameplay assets.
var block_id := ""
var generation := ""
var world: Dictionary = {}
var state: Dictionary = {}
var pending: Dictionary = {}
var pending_action := ""
var asset_id := ""
var deadline_ms := 0
var busy := false
var send: Callable

func configure(id: String, block: String, writer_generation: String, world_revision: Dictionary, transport: Callable) -> void:
	asset_id = id
	block_id = block
	generation = writer_generation
	world = world_revision.duplicate(true)
	send = transport
	state.clear()
	pending.clear()
	pending_action = ""
	deadline_ms = 0

func suspend() -> void:
	# Call before another aggregate atomically consumes this unit (merge).
	deadline_ms = 0

func active() -> bool:
	return not busy and pending.is_empty() and Time.get_ticks_msec() < deadline_ms and state.get("status") == "active" and state.get("owner") == block_id and state.get("generation") == generation

func read_current() -> Dictionary:
	# Resolve an ambiguous operation by retrying its exact request first. A read
	# cannot prove whether a failed request was committed or is still in flight.
	if not pending.is_empty(): return {"error": "asset_request_pending"}
	return await _call("read", {"asset_id": asset_id, "generation": generation, "world": world})

func mutate(action: String, payload: Dictionary) -> Dictionary:
	if busy: return {"error": "asset_busy"}
	if not pending.is_empty(): return {"error": "asset_request_pending"}
	if action not in ["create", "recover", "save", "prepare", "accept", "cancel", "split", "merge"]:
		return {"error": "asset_action_unknown"}
	if action in ["save", "prepare", "split", "merge"] and not active(): return {"error": "asset_not_active"}
	pending = payload.duplicate(true)
	# Authority envelope is always supplied by the dedicated server, never payload.
	pending.merge({"asset_id": asset_id, "generation": generation, "world": world,
		"request_id": Crypto.new().generate_random_bytes(16).hex_encode(),
		"revision": int(state.get("revision", 0)), "writer_epoch": int(state.get("writer_epoch", 0))}, true)
	pending_action = action
	return await retry_pending()

func retry_pending() -> Dictionary:
	if busy: return {"error": "asset_busy"}
	if pending.is_empty(): return {"error": "asset_no_pending_request"}
	return await _call(pending_action, pending)

func _call(action: String, request: Dictionary) -> Dictionary:
	if busy: return {"error": "asset_busy"}
	busy = true
	deadline_ms = 0
	var started := Time.get_ticks_msec()
	var response: Dictionary = await send.call(action, request.duplicate(true))
	busy = false
	if response.has("error"):
		# Both ambiguous and definitive errors stop activation. The caller must
		# reconcile the pending operation or discard this executor and recover.
		return response
	if not response.get("state") is Dictionary:
		return {"error": "asset_invalid_response"}
	state = response.state.duplicate(true)
	pending.clear()
	pending_action = ""
	deadline_ms = started + int(maxf(0.0, float(response.get("lease_remaining_seconds", 0.0)) - 1.0) * 1000.0)
	return response
