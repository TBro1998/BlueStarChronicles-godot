extends BlockSession
class_name LifecycleSession
## Voxel edits are carried by a preloaded script rather than a global `class_name`, matching
## every other preload in this project: a `class_name` only resolves after the editor has
## rescanned its class cache, and a headless verify script would otherwise see an unknown
## identifier on a fresh checkout.
const VoxelSyncScript = preload("res://scripts/network/voxel_sync.gd")
const VoxelWaterScript = preload("res://scripts/world/voxel/voxel_water.gd")
## Membership changes use a bounded stop/snapshot/rebuild barrier, not seamless hot-join.
var members: Dictionary = {} # peer -> {player_id, epoch}
var saved: Dictionary = {} # Runtime snapshots of players currently owned by this block.
var player_saves: Dictionary = {} # player -> {revision, writer_epoch}; server-only global fences.
var player_save_sequence := 0
var leave_pending := false
var leave_confirmed := false
var barrier: int = 0
var phase := "idle"
var acks: Dictionary = {}
var revision := 0
var phase_started := 0
var actor_ids: Array[String] = []
var own_id := ""
var own_epoch := 0
var active_seconds := 0.0
var proof_sent := false
var requests: Array[Dictionary] = []
var membership_busy := false
var resumed_once := false
var checkpoint_enabled := false
var checkpoint_busy := false
var checkpoint_revision := 0
var checkpoint_due := 0
var checkpoint_confirmed := 0
var checkpoint_dirty := false
var idle_sleep_seconds := 0
var idle_since := 0
var field_authority: Node # Optional simulation module.
var runtime_metrics: Node
var industry_pending := ""
var vehicle_blueprint_cache: Dictionary = {} # blueprint hash -> content, pushed once per epoch by the server
var industry_feedback := ""
var resident_presentation: Node3D
var resident_view: Dictionary = {}
var vehicle_sync: Dictionary = {} # client VehicleSync memory behind resident_view.vehicles
var resident_rpc_due: Dictionary = {}
var resident_probe_sent := false
var resident_probe_logged := -1
var probe_status_due := 0
var probe_answers := 0 # requests the server has answered
var probe_error := "" # error of the latest answer; empty when accepted
## Metre this client reports in its probe status. Set from `config.voxel_watch` at startup and
## overwritable by a `watch` probe command, because a harness cannot know where a player will
## spawn until the server has moved them there: the cell to watch is chosen from a reported
## position, not baked into a config file written before the process started.
var probe_watch := Vector3i.ZERO
var probe_watch_set := false
var trace_due := 0
var top_down: Node3D
var construction_site: ConstructionSite
var construction_pending := ""
var construction_feedback := ""
var travel_target: Dictionary = {}
## Confirmed voxel edits, server-side only. The log is what a peer needs that its own archive
## cannot know: everybody's digs, not just its own. See `voxel_sync.gd`.
var voxel_sync: VoxelSyncScript
## Catch-up owed to peers whose baseline was just installed. The full edit log is sent after
## the world is running, because the client only has a `VoxelWorldNode` once it is streaming.
var voxel_catch_up: Array[int] = []
## Last sequence this client applied. Only used to notice a gap; the edits themselves are
## idempotent, so a stale value here costs a redundant catch-up and nothing worse.
var voxel_sync_seq := 0
## Earliest time the server will rebuild the log for this client again.
var voxel_catch_up_due := 0
## Client: terrain discs (a confirmed pad, or the reseed of a cancelled one) that were not wholly
## streamed here when their revision arrived, in the order they were shaped. `flatten()` skips
## unloaded columns, and a revision is applied once, so a pad laid while this player was across
## the block never appeared when they came back. `_retry_terrain_discs` shapes them again once
## their ground streams in. Each entry is `{centre: Vector2, radius, height, kind, reseed}`.
var _terrain_waiting: Array[Dictionary] = []
var _terrain_retry_due := 0
const TERRAIN_RETRY_MSEC := 500
## Flowing water, server-side only. It hears every edit through `VoxelWorldNode.on_edit` and
## its own moves travel to the clients as ordinary edits, so a client never simulates water: it
## draws what the log says. See `voxel_water.gd`.
var water: VoxelWaterScript
## The terrain tool the water reads through during one `_advance_water`. A tool must not be kept
## across frames, and asking the terrain for one per read would allocate thousands per step.
var _water_tool: VoxelTool
## Server: the world changed since it was last written to disk (an edit, or water still moving).
var _world_dirty := false
var _world_persist_due := 0
## How often a running server writes its world down, in milliseconds. A crash loses at most this
## much; a sleep or a clean stop writes immediately (`_persist_world`).
const WORLD_PERSIST_MSEC := 10000
var travel_settings: Dictionary = {}
var travel_selection: Dictionary = {}
var travel_overlay: Control
## Leave and travel buttons. They are unreachable while the pointer is captured, so they hide with the menu.
var menu_layer: CanvasLayer

func _ready() -> void:
	super._ready()
	if config.get("performance_probe", false):
		runtime_metrics = load("res://scripts/network/runtime_metrics.gd").new()
		runtime_metrics.owner_session = self
		add_child(runtime_metrics)

func ensure_construction_site() -> ConstructionSite:
	if construction_site == null:
		construction_site = ConstructionSite.new()
		add_child(construction_site)
	return construction_site

func _trace(event: String, details: Dictionary = {}) -> void:
	var context := {"phase": phase, "barrier": barrier, "members": members.keys(),
		"acks": acks.keys(), "membership_busy": membership_busy, "queued_changes": requests.size()}
	context.merge(details, true)
	super._trace(event, context)

func _trace_transport() -> void:
	if peer == null or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED: return
	var transports: Array[Dictionary] = []
	var transport_ids := multiplayer.get_peers()
	if role == "client": transport_ids = PackedInt32Array([1])
	for id in transport_ids:
		# Relayed client IDs are SceneMultiplayer peers, not physical ENet connections.
		var transport := peer.get_peer(id)
		if transport == null: continue
		# Resolve the engine's named statistics, rather than relying on enum ordinals.
		var sample := {"peer": id, "state": transport.get_state()}
		for statistic in ["PEER_ROUND_TRIP_TIME", "PEER_ROUND_TRIP_TIME_VARIANCE", "PEER_PACKET_LOSS"]:
			if ClassDB.class_has_integer_constant("ENetPacketPeer", statistic):
				sample[statistic] = transport.get_statistic(ClassDB.class_get_integer_constant("ENetPacketPeer", statistic))
		transports.append(sample)
	_trace("transport_sample", {"transports": transports})

func _poll_probe_command() -> void:
	# Local integration harness only; never accepts commands from network peers.
	if role != "client" or not (config.get("resident_probe", false) or config.get("probe_commands", false)): return
	_write_probe_status()
	var path := str(config.get("resident_probe_command", ""))
	if path.is_empty() or not FileAccess.file_exists(path): return
	var command := FileAccess.get_file_as_string(path).strip_edges()
	if command.is_empty(): return
	DirAccess.remove_absolute(path)
	_trace("probe_command", {"command": command})
	if command.begins_with("{"):
		var parsed: Variant = JSON.parse_string(command)
		if parsed is Dictionary: _run_probe_command(parsed)
	elif command == "leave":
		_return_to_colony.call_deferred()
	elif command in ["idle", "gather_scrap"] and not resident_view.is_empty():
		_request_resident_task("resident-0", command)

## JSON probe commands call the functions the build cursor and the vehicle panel
## call, so a scripted client sends exactly what a played one does.
func _run_probe_command(command: Dictionary) -> void:
	var data: Dictionary = {}
	match str(command.get("kind", "")):
		"construction":
			var cell: Variant = command.get("cell")
			if not cell is Array or cell.size() != 2: return
			request_construction(str(command.get("action", "plan")), Vector2i(int(cell[0]), int(cell[1])), int(command.get("rotation", 0)),
				str(command.get("building", "")), str(command.get("building_type", "scrap_store")))
		"vehicle":
			if command.has("template"): data.blueprint = preload("res://scripts/vehicle/vehicle_templates.gd").blueprint(str(command.template))
			if command.has("vehicle"): data.vehicle = str(command.vehicle)
			var goal: Variant = command.get("goal")
			if goal is Array and goal.size() == 2: data.goal = [clampi(int(goal[0]), 0, 32), clampi(int(goal[1]), 0, 32)]
			request_vehicle(str(command.get("action", "")), str(command.get("building", "")), int(command.get("slot", -1)), data)
		"voxel":
			# Voxel edits go through the actions the pointer uses, so a scripted client sends
			# exactly what a played one sends. Mining is the reliable half: `place` charges the
			# placer a scrap from the campaign backpack, which a fixture colony does not have,
			# while a pickaxe swing is paid out of the block's own pool.
			var metre: Variant = command.get("metre")
			if not metre is Array or metre.size() != 3: return
			var target := Vector3i(int(metre[0]), int(metre[1]), int(metre[2]))
			if str(command.get("action", "mine")) == "place":
				request_place(target, int(command.get("block", VoxelBlockCatalog.BLOCK_FLOOR)))
			else:
				# Aim at the centre of the metre: `resolve_melee` asks the world which metres are
				# inside the swing, and a ray through the cell centre is what a crosshair does.
				request_industry("melee", "", "", true, Vector3(target) + Vector3.ONE * 0.5)
		"watch":
			# Read-only: names the metre this client reports, so the harness can start observing
			# after it has learned where the actor actually is.
			var spot: Variant = command.get("metre")
			if not spot is Array or spot.size() != 3: return
			probe_watch = Vector3i(int(spot[0]), int(spot[1]), int(spot[2]))
			probe_watch_set = true
		"equipment":
			# Selecting a tool is what makes a swing a mining swing: `resolve_melee` only
			# collects metres when the equipped item is a pickaxe.
			request_industry("assign", "", "", true, Vector3.ZERO, str(command.get("item", "pickaxe")), int(command.get("slot", 0)))

## What the harness waits on instead of sleeping: the confirmed view as this
## client holds it, and the outcome of the last probe request.
func _write_probe_status() -> void:
	var path := str(config.get("probe_status", ""))
	if path.is_empty() or Time.get_ticks_msec() < probe_status_due: return
	probe_status_due = Time.get_ticks_msec() + 500
	var status := {"unix_ms": int(Time.get_unix_time_from_system() * 1000.0), "own_id": own_id, "running": running,
		"ready": not resident_view.is_empty(), "pending": not construction_pending.is_empty() or not industry_pending.is_empty(),
		"answers": probe_answers, "error": probe_error, "buildings": {}, "vehicles": {}}
	var index := actor_ids.find(own_id)
	if index >= 0 and index < actors.size():
		var origin: Array = resident_view.get("construction_origin", [0, 0])
		var at: Vector3 = actors[index].position
		status.cell = [roundi((at.x - float(origin[0])) / 2.0), roundi((at.z - float(origin[1])) / 2.0)]
		# The metre a swing would reach, so a scripted client can aim at ground it is actually
		# standing next to instead of guessing a coordinate and being refused for range.
		status.position = [at.x, at.y, at.z]
	var buildings: Dictionary = resident_view.get("construction", {}).get("buildings", {})
	for id in buildings:
		var b: Dictionary = buildings[id]
		status.buildings[id] = {"type": b.get("type", ""), "owner": b.get("owner", ""), "status": b.get("status", ""), "cell": b.get("cell", [])}
	var vehicles: Dictionary = resident_view.get("vehicles", {})
	for id in vehicles:
		var v: Dictionary = vehicles[id]
		var pos: Vector3 = v.get("pos", Vector3.ZERO)
		status.vehicles[id] = {"owner": v.get("owner", ""), "status": v.get("status", ""), "moving": v.get("moving", false),
			"mobile": v.get("mobile", true), "pos": [pos.x, pos.y, pos.z], "result": v.get("result", "")}
	# What this process actually holds at a watched metre. A client cannot otherwise prove that
	# an edit made elsewhere arrived: `resident_view` carries counters, not blocks, and the
	# whole point of `voxel_sync.gd` is that the block value itself crosses the wire.
	var watch: Variant = config.get("voxel_watch")
	if watch is Array and watch.size() == 3: probe_watch = Vector3i(int(watch[0]), int(watch[1]), int(watch[2]))
	if probe_watch_set and surface != null:
		status.voxel = surface.block_at(probe_watch)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null: file.store_string(JSON.stringify(status))

func _process(delta: float) -> void:
	if finished: return
	_poll_probe_command()
	elapsed += delta
	if delta >= 0.25:
		_trace("process_gap", {"delta_ms": int(delta * 1000)})
	if config.get("network_trace", false) and Time.get_ticks_msec() >= trace_due:
		trace_due = Time.get_ticks_msec() + 1000
		_trace_transport()
	if elapsed > 180.0 and config.get("auto", false):
		_fail("Lifecycle timeout")
		return
	if worker.is_started() and not worker.is_alive():
		loaded = worker.wait_to_finish()
		if loaded.has("error"): _fail(str(loaded.error))
		else: _attach_world()
	if role == "server" and not generation.is_empty():
		if phase == "sleeping": return
		_poll_lease()
		if finished: return
		if phase not in ["idle", "running"] and Time.get_ticks_msec() - phase_started > 15000:
			_fail("Baseline barrier timed out; fail closed")
			return
		if checkpoint_enabled and state_ready:
			var now := Time.get_ticks_msec()
			var empty := members.is_empty() and actors.is_empty() and pending.is_empty() and requests.is_empty() and not membership_busy and phase == "idle"
			if not empty: idle_since = now
			if checkpoint_dirty and now - checkpoint_confirmed >= 15000:
				_fail("Checkpoint durability deadline exceeded")
				return
			if not checkpoint_busy and not membership_busy and now >= checkpoint_due and phase in ["idle", "running"]:
				_save_checkpoint(empty and idle_sleep_seconds > 0 and now - idle_since >= idle_sleep_seconds * 1000)
		if state_ready and not membership_busy and not checkpoint_busy and phase in ["idle", "running"] and not requests.is_empty() and (field_authority == null or not field_authority.busy):
			_change_membership()
	if resident_presentation != null: resident_presentation.connected = running and not finished
	if running and not voxel_catch_up.is_empty(): _flush_voxel_catch_up()
	if running and role == "server": _advance_water(delta)
	# This override replaces `BlockSession._process`, which is where the client's viewer used
	# to follow the local actor; without it the world stays streamed around the spawn and a
	# player who walks ~150 m out falls off its edge.
	if solid != null and role == "client":
		solid.follow(view_focus())
		_land_deferred_edits()
		_retry_terrain_discs()
	if top_down != null:
		var local_actor: ArenaActor = actors[actor_ids.find(own_id)] if own_id in actor_ids else null
		top_down.bind_player(local_actor, running and not finished)
		if menu_layer != null: menu_layer.visible = not top_down.captured
	if not running: return
	active_seconds += delta
	if top_down == null and camera != null and own_id in actor_ids:
		var actor := actors[actor_ids.find(own_id)]
		var target: Vector3 = actor.position
		if resident_presentation != null:
			var focus: Variant = resident_presentation.focus_point()
			if focus != null: target = focus
		camera.position = target + Vector3(0, 1.65, 0)
		camera.rotation = Vector3(camera_pitch, camera_yaw, 0.0)
	if label != null:
		var instructions := "准星瞄准 · 左键攻击 · 右键放置 · V／F5 切换视角 · C 蹲伏 · 滚轮切换快捷栏（第三人称按住 Ctrl 调距离）\nF1/F2/F3 模式 · B／E 背包 · 0–9 装备 · Esc 释放鼠标 · 方向键平移镜头 · Home 回到角色" if top_down != null else "点击捕获鼠标 · 鼠标视角 · WASD 按镜头方向移动 · SPACE 跳跃 · ESC 释放鼠标"
		label.text = "%s / LIFECYCLE · Players %d · baseline %d · session %d\n%s" % [world.block_id, members.size(), barrier, own_epoch, instructions]
		if role == "client" and resident_view.is_empty() and config.get("normal_entry", false):
			# Keep the empty-state notice inside the same three-line HUD budget.
			label.text = str(config.get("entry_notice", "正在等待居民状态…")) + "\n" + instructions
	if role == "client" and config.get("auto", false) and active_seconds > 6.5 and not proof_sent:
		proof_sent = true
		var local := actors[actor_ids.find(own_id)]
		var point := local.position
		proof.rpc_id(1, barrier, own_epoch, own_id, point, local.latest_state_tick(), actors.size())

func _start_server() -> void:
	checkpoint_enabled = config.get("persistent_state", get_meta("docker_private_admission", false))
	state_ready = not checkpoint_enabled and not config.get("field_simulation", false)
	peer = ENetMultiplayerPeer.new()
	peer.set_bind_ip(config.get("host", "127.0.0.1"))
	if peer.create_server(int(config.port), 8) != OK:
		_fail("ENet bind failed")
		return
	# Both endpoints must use the same transport codec; no tick/visibility changes.
	peer.host.compress(ENetConnection.COMPRESS_RANGE_CODER)
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_connected.connect(func(id: int):
		# Detect silent transport loss before the 15s membership barrier expires.
		peer.get_peer(id).set_timeout(5, 1000, 5000)
		_trace("transport_peer_connected", {"peer": id, "timeout_limit": 5, "timeout_min_ms": 1000, "timeout_max_ms": 5000})
		pending[id] = "waiting"
		_admission_deadline(id))
	multiplayer.peer_disconnected.connect(_disconnected)
	var result := await _register_deployment()
	if result.has("error"):
		_fail("Registration rejected")
		return
	generation = result.generation
	idle_sleep_seconds = int(result.get("idle_sleep_seconds", 0))
	idle_since = Time.get_ticks_msec()
	if checkpoint_enabled:
		if not await _load_checkpoint(): return
		state_ready = not config.get("field_simulation", false)
		await _heartbeat()
		if finished: return
	if config.get("field_simulation", false):
		var field_script_path := "res://scripts/simulation/field_authority.gd"
		if not ResourceLoader.exists(field_script_path):
			_fail("This server build does not include field simulation")
			return
		field_authority = load(field_script_path).new()
		add_child(field_authority)
		if not await field_authority.start(self):
			_fail("Field authority startup failed: " + (field_authority.startup_error if not field_authority.startup_error.is_empty() else "no reason reported"))
			return
		# Only online residents support the durable sleep handoff.
		if not config.get("online_residents", false): idle_sleep_seconds = 0
		state_ready = true
		await _heartbeat()
		if finished: return
	print("LIFE_REGISTERED")

@rpc("any_peer", "call_remote", "reliable")
func admit(credential: String, session_generation: String, declared_world: Dictionary, ready: bool) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or pending.get(id) != "waiting": return
	if not state_ready or not terrain_ready or not ready or declared_world != world or session_generation != generation:
		_reject(id, "world_or_generation_mismatch")
		return
	pending[id] = "queued"
	requests.append({"kind": "join", "peer": id, "ticket": credential})

func _disconnected(id: int) -> void:
	_trace("transport_peer_disconnected", {"peer": id, "cause": "unknown_enet_signal"})
	resident_rpc_due.erase(id)
	pending.erase(id)
	_queue_departure(id)

func _queue_departure(id: int) -> void:
	# Transport loss and an authenticated leave share release semantics, not a cause.
	# Revoke authority immediately, before any asynchronous release or barrier work.
	if members.has(id):
		for actor in actors:
			if actor.controls.get_multiplayer_authority() == id:
				actor.controls.set_multiplayer_authority(1)
				actor.controls.direction = Vector2.ZERO
				actor.controls.jump = false
				actor.velocity = Vector3.ZERO
				if actor.sync != null and not actor.has_meta("retired"):
					actor.sync.process_settings()
		requests.append({"kind": "leave", "peer": id})
		if phase not in ["idle", "running"]:
			# Cannot finish a barrier whose participant disappeared; rebuild from server state.
			phase = "running"
			membership_busy = false

func _remember(log_state: bool = true) -> void:
	for i in range(actors.size()):
		if not player_saves.has(actor_ids[i]): continue # Never resurrect a departed player's cache.
		var actor := actors[i]
		saved[actor_ids[i]] = {"position": actor.position, "velocity": actor.velocity, "jump_held": actor.jump_held, "last_command_tick": actor.last_command_tick}
		if log_state: print("LIFE_SAVED ", JSON.stringify({"player": actor_ids[i], "position": [actor.position.x, actor.position.y, actor.position.z], "barrier": barrier}))

func _redeem_player(body: Dictionary) -> Dictionary:
	# Exact same ticket + peer retries recover an ambiguous global reservation.
	var deadline := Time.get_ticks_msec() + LEASE_BUDGET_MS
	while not finished and Time.get_ticks_msec() < mini(lease_deadline, deadline):
		var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/redeem", config.server_secret, body, 2.0)
		if not result.has("error") or not BlockHTTP.retryable(result): return result
		await get_tree().create_timer(1.0).timeout
	# Do not keep heartbeating a potentially acquired but untracked player forever.
	_fail("Player admission durability deadline exceeded")
	return {"error": "admission_unconfirmed"}

func _transfer_request(action: String, body: Dictionary) -> Dictionary:
	# An ambiguous write retries the exact body. It must never revert to ordinary
	# release or reactivate the source because a response was lost.
	var deadline := Time.get_ticks_msec() + LEASE_BUDGET_MS
	while not finished and Time.get_ticks_msec() < mini(lease_deadline, deadline):
		var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/player-transfer/" + action, config.server_secret, body, 2.0)
		if not result.has("error") or not BlockHTTP.retryable(result): return result
		await get_tree().create_timer(0.5).timeout
	_fail("Player transfer durability deadline exceeded")
	return {"error": "player_transfer_unconfirmed"}

func _prepare_player_transfer(member: Dictionary, release_payload: Dictionary, target: Dictionary) -> Dictionary:
	for attempt in range(8):
		var envelope := {"generation": generation, "world": world, "player_id": member.player_id, "peer": release_payload.peer, "epoch": member.epoch}
		var inputs := await _transfer_request("inputs", envelope)
		if inputs.has("error"): return inputs
		var split := PlayerTransfer.split(inputs.state, member.player_id, inputs.profile, release_payload.state, world)
		if split.has("error"): return split
		var body := release_payload.duplicate(true)
		body.merge(split)
		body.merge({"world": world, "command_id": Crypto.new().generate_random_bytes(16).hex_encode(),
			"target": target.block_id, "target_generation": target.generation,
			"expected_sequence": int(inputs.sequence), "profile_version": inputs.profile_version})
		var result := await _transfer_request("prepare", body)
		if result.get("error", "") in ["sequence_conflict", "profile_version_conflict"]: continue
		if not result.has("error") and field_authority != null:
			var fresh: Dictionary = await field_authority._request("load", {})
			if fresh.has("error"): return fresh
			field_authority.committed = fresh.state
		return result
	return {"error": "player_transfer_conflict"}

func _change_membership() -> void:
	membership_busy = true
	var change: Dictionary = requests.pop_front()
	var id: int = change.peer
	_trace("membership_change", {"peer": id, "kind": change.kind})
	if change.kind == "join":
		if id not in multiplayer.get_peers():
			membership_busy = false
			return
		var result := await _redeem_player({"ticket": change.ticket, "generation": generation, "world": world, "ready": true, "peer": id})
		for transfer_attempt in range(8):
			if result.has("error") or not result.has("player_handoff") or finished: break
			var h: Dictionary = result.player_handoff
			var merged := PlayerTransfer.merge(h.state, h.asset.snapshot)
			if merged.has("error"):
				result = merged
				break
			merged.merge({"ticket": change.ticket, "generation": generation, "world": world,
				"command_id": Crypto.new().generate_random_bytes(16).hex_encode(), "asset_id": h.handoff.asset_id,
				"transfer_id": h.handoff.transfer_id, "asset_revision": int(h.asset.revision), "expected_sequence": int(h.sequence), "cancel": h.cancel})
			var accepted := await _transfer_request("arrive", merged)
			if accepted.has("error") and accepted.error != "sequence_conflict":
				result = accepted
				break
			result = await _redeem_player({"ticket": change.ticket, "generation": generation, "world": world, "ready": true, "peer": id})
		if finished: return
		if result.has("player_handoff"): result = {"error": "player_transfer_conflict"}
		if result.has("error"):
			_reject(id, str(result.error))
			membership_busy = false
			return
		var restored := PlayerSave.decode(result.get("player_save", {}), str(world.block_id))
		if restored.has("error"):
			_fail("Invalid global player save: " + str(restored.error))
			return
		var player_id := str(result.player_id)
		player_saves[player_id] = {"revision": restored.revision, "writer_epoch": restored.writer_epoch}
		# Crossing blocks (or rebuilding terrain) requires a target-local spawn.
		# No historical per-block player snapshot is consulted.
		saved[player_id] = _initial_player_state()
		if restore_position(restored.state):
			saved[player_id] = restored.state
		if field_authority != null and field_authority.committed.has("campaign"):
			var fresh: Dictionary = await field_authority._request("load", {})
			if fresh.has("error"):
				_fail("Campaign arrival synchronization failed")
				return
			field_authority.committed = fresh.state
			var profile: Dictionary = result.get("campaign_profile", {})
			var persisted_respawns := int(result.get("player_save", {}).get("character", {}).get("respawns", 0))
			if int(profile.get("respawns", 0)) > persisted_respawns and profile.get("ship_block") == world.block_id and field_authority.industry != null:
				saved[player_id].position = field_authority.construction_safe_position(field_authority.industry.base_position(player_id) + Vector3.UP)
				saved[player_id].velocity = Vector3.ZERO
		members[id] = {"player_id": result.player_id, "epoch": int(result.epoch)}
		pending.erase(id)
		if id not in multiplayer.get_peers(): requests.append({"kind": "leave", "peer": id})
		print("LIFE_ADMITTED ", JSON.stringify({"peer": id, "player": result.player_id, "epoch": result.epoch}))
	elif change.kind == "leave":
		if not members.has(id):
			membership_busy = false
			return
		var member: Dictionary = members[id]
		_remember()
		var final_state: Dictionary = BlockCheckpoint.encode({member.player_id: saved[member.player_id]})[member.player_id]
		var fence: Dictionary = player_saves[member.player_id]
		var release_payload := {"generation": generation, "player_id": member.player_id, "peer": id, "epoch": member.epoch,
			"revision": fence.revision, "writer_epoch": fence.writer_epoch, "state": final_state}
		if field_authority != null and field_authority.committed.has("campaign"):
			release_payload["respawns"] = int(field_authority.committed.industry.players.get(member.player_id, {}).get("respawns", 0))
		var result: Dictionary
		if change.has("target"):
			result = await _prepare_player_transfer(member, release_payload, change.target)
		else:
			result = await _release_session(release_payload)
		if finished: return
		if change.has("target") and result.get("error", "") in ["asset_target_unavailable", "asset_same_block", "block_not_supported", "player_transfer_wrong_block"]:
			# These definitive prepare rejections committed nothing. Release only
			# this player to the source menu; a bad destination cannot stop peers.
			if id in multiplayer.get_peers(): departure_target_rejected.rpc_id(id)
			result = await _release_session(release_payload)
			if finished: return
		if result.has("error"):
			_fail("Session release failed: " + str(result.error))
			return
		members.erase(id)
		player_saves.erase(member.player_id)
		saved.erase(member.player_id)
		if id in multiplayer.get_peers(): departure_committed.rpc_id(id)
		_trace("session_released", {"peer": id, "epoch": member.epoch})
		print("LIFE_RELEASED ", JSON.stringify({"player": member.player_id, "epoch": member.epoch}))
	elif change.kind == "respawn":
		if field_authority == null or not members.has(id) or int(members[id].epoch) != int(change.epoch):
			membership_busy = false
			return
		NetworkTime.stop()
		running = false
		var result: Dictionary = await field_authority.industry.settle("respawn", change.payload)
		if finished: return
		if id in multiplayer.get_peers(): industry_result.rpc_id(id, generation, change.request_id, str(result.get("error", "")))
		if not result.has("error"):
			var index: int = actor_ids.find(change.actor)
			if index >= 0:
				actors[index].position = field_authority.construction_safe_position(field_authority.industry.base_position(change.actor) + Vector3.UP)
				actors[index].velocity = Vector3.ZERO
	elif change.kind == "construction" or change.kind == "terrain":
		if field_authority == null or not members.has(id) or int(members[id].epoch) != int(change.epoch):
			membership_busy = false
			return
		var validation: String = field_authority.preflight_terrain(change) if change.kind == "terrain" else field_authority.preflight_construction(change)
		if not validation.is_empty():
			if id in multiplayer.get_peers(): construction_result.rpc_id(id, generation, change.request_id, validation)
			membership_busy = false
			return
		NetworkTime.stop()
		running = false
		var error: String = await (field_authority.terrain(change) if change.kind == "terrain" else field_authority.construct(change))
		if finished: return
		if id in multiplayer.get_peers(): construction_result.rpc_id(id, generation, change.request_id, error)
	# A second disconnect can arrive while the first HTTP release is awaited.
	# Drain those leaves before creating a barrier that would wait for dead peers.
	if _queue_disconnected_members():
		membership_busy = false
		phase = "running" if running else "idle"
		return
	_remember()
	barrier += 1
	if barrier > 32:
		_fail("Baseline generation cap reached; restart deployment")
		return
	_retire_actors()
	if field_authority != null: field_authority.install_construction()
	phase = "freezing"
	phase_started = Time.get_ticks_msec()
	print("LIFE_BARRIER_BEGIN ", JSON.stringify({"barrier": barrier, "participants": members.size()}))
	acks.clear()
	_trace("barrier_begin")
	running = false
	NetworkTime.stop()
	for target in members:
		if target in multiplayer.get_peers(): freeze.rpc_id(target, barrier, generation, world)
	if members.is_empty():
		_clear_actors()
		phase = "idle"
		membership_busy = false
		print("LIFE_EMPTY_READY")

func _load_checkpoint() -> bool:
	var result: Dictionary = {}
	for attempt in range(6):
		result = await BlockHTTP.post(self, config.admission_url + "/v1/internal/checkpoint/load", config.server_secret, {"generation": generation, "world": world}, 2.0)
		if finished: return false
		if not result.has("error") or not BlockHTTP.retryable(result): break
		await get_tree().create_timer(1.0).timeout
	if result.has("error"):
		_fail("Checkpoint load failed: " + str(result.error))
		return false
	var decoded := BlockCheckpoint.decode(result)
	if decoded.has("error"):
		_fail(str(decoded.error))
		return false
	if not decoded.players.is_empty():
		_fail("Legacy block player storage is not supported; upgrade admission first")
		return false
	checkpoint_revision = decoded.revision
	checkpoint_confirmed = Time.get_ticks_msec()
	checkpoint_due = checkpoint_confirmed + 2600 + int(hash(str(world.block_id) + ":players") % 401)
	print("CHECKPOINT_LOADED ", JSON.stringify({"revision": checkpoint_revision, "players": saved.size()}))
	return true

func _save_checkpoint(sleep: bool = false) -> void:
	var checkpoint_started := Time.get_ticks_usec()
	checkpoint_busy = true
	# The block is about to be handed off, and the next process starts from this disk: the world —
	# blocks, water still moving, the edit log — has to be written before the handoff, not after.
	if sleep: await _persist_world(true)
	_remember(false)
	if not sleep and player_saves.is_empty():
		checkpoint_busy = false
		checkpoint_confirmed = Time.get_ticks_msec()
		checkpoint_due = checkpoint_confirmed + 2000
		return
	var body := {"generation": generation, "world": world, "revision": checkpoint_revision, "players": {}}
	if not sleep:
		player_save_sequence += 1
		body = {"generation": generation, "world": world, "request_id": "players-%d" % player_save_sequence,
			"players": PlayerSave.encode(saved, player_saves)}
		if field_authority != null and field_authority.committed.has("campaign"):
			for player in body.players:
				body.players[player]["respawns"] = int(field_authority.committed.industry.players.get(player, {}).get("respawns", 0))
	if sleep and field_authority != null:
		var field: Dictionary = field_authority.prepare_sleep()
		if field.is_empty():
			checkpoint_busy = false
			return
		if not field.get("inactive", false): body["field"] = field
	checkpoint_dirty = true
	# Retry the exact payload after an ambiguous response, never a newer state at the same revision.
	while not finished and Time.get_ticks_msec() - checkpoint_confirmed < 15000:
		var endpoint := "/v1/internal/checkpoint/sleep" if sleep else "/v1/internal/players/save"
		var result := await BlockHTTP.post(self, config.admission_url + endpoint, config.server_secret, body, 2.0)
		if finished: return
		if not result.has("error"):
			if result.get("saved") != true:
				_fail("Invalid save confirmation")
				return
			if sleep:
				if result.get("revision") != checkpoint_revision + 1:
					_fail("Invalid block sleep confirmation")
					return
				checkpoint_revision = int(result.revision)
			else:
				if not PlayerSave.confirm(result, body.players, player_saves):
					_fail("Invalid global player save confirmation")
					return
			checkpoint_confirmed = Time.get_ticks_msec()
			checkpoint_due = checkpoint_confirmed + 2000
			checkpoint_dirty = false
			checkpoint_busy = false
			if runtime_metrics != null:
				runtime_metrics.record("player_sleep_commit_ms" if sleep else "player_checkpoint_commit_ms", (Time.get_ticks_usec() - checkpoint_started) / 1000.0)
			print("BLOCK_SLEEP_COMMITTED " if sleep else "PLAYER_SAVE_COMMITTED ", checkpoint_revision if sleep else player_save_sequence)
			if sleep:
				state_ready = false
				running = false
				phase = "sleeping"
				NetworkTime.stop()
			return
		if sleep and result.get("error") in ["sleep_blocked", "sleep_not_enabled"]:
			if field_authority != null: field_authority.cancel_sleep()
			checkpoint_dirty = false
			idle_since = Time.get_ticks_msec()
			checkpoint_due = idle_since
			checkpoint_busy = false
			return
		if not BlockHTTP.retryable(result):
			_fail("Checkpoint save failed: " + str(result.error))
			return
		await get_tree().create_timer(1.0).timeout
	checkpoint_busy = false
	if not finished: _fail("Checkpoint durability deadline exceeded")

func _queue_disconnected_members() -> bool:
	var found := false
	for id in members:
		if id in multiplayer.get_peers(): continue
		found = true
		var queued := false
		for change in requests:
			if change.kind == "leave" and change.peer == id:
				queued = true
				break
		if not queued: requests.append({"kind": "leave", "peer": id})
	return found

@rpc("authority", "call_remote", "reliable")
func freeze(number: int, deployment: String, expected_world: Dictionary) -> void:
	if number <= barrier or deployment != generation or expected_world != world or not terrain_ready: return
	barrier = number
	phase_started = Time.get_ticks_msec()
	running = false
	NetworkTime.stop()
	phase = "freezing"
	_trace("freeze_received")
	# Safety comes from generation-isolated retained nodes, not a timed packet drain.
	_retire_actors()
	if _hold_phase("freeze"): return
	frozen.rpc_id(1, number)

@rpc("any_peer", "call_remote", "reliable")
func frozen(number: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or phase != "freezing" or number != barrier or not members.has(id): return
	acks[id] = true
	_trace("phase_ack", {"peer": id})
	if acks.size() != members.size(): return
	phase = "installing"
	acks.clear()
	var baseline: Array[Dictionary] = []
	var ids: Array = members.keys()
	ids.sort()
	for target in ids:
		var member: Dictionary = members[target]
		var player: String = member.player_id
		if not saved.has(player):
			_fail("Admitted player has no global baseline")
			return
		baseline.append({"player_id": player, "peer": target, "epoch": member.epoch, "state": saved[player], "combat_dead": field_authority != null and field_authority.industry != null and field_authority.industry.health(player) <= 0})
		if field_authority != null:
			saved[player].position = field_authority.construction_safe_position(saved[player].position)
	for target in members: install_baseline.rpc_id(target, barrier, baseline, ensure_construction_site().snapshot())
	_install(baseline)

func _hold_phase(stage: String) -> bool:
	if config.get("auto", false) and config.get("fault", "") == "hold_" + stage:
		print("LIFE_FAULT_HOLD_", stage.to_upper())
		return true
	return false

func _retire_actors() -> void:
	# Retain old RPC paths as inert tombstones until deployment ends. Old packets can
	# only touch old state/history, never the new baseline. Hard cap bounds memory.
	for actor in actors:
		if actor.has_meta("retired"): continue
		actor.set_meta("retired", true)
		actor.hide()
		actor.collision_layer = 0
		actor.collision_mask = 0
		actor.controls.set_process(false)
		if NetworkTime.before_tick.is_connected(actor.controls._gather):
			NetworkTime.before_tick.disconnect(actor.controls._gather)
		if actor.sync != null:
			actor.sync.enable_prediction = false
			actor.sync._disconnect_signals()
		var remote := actor.get_node_or_null("RemoteState") as StateSynchronizer
		if remote != null: remote._disconnect_signals()
		if NetworkTime.after_tick_loop.is_connected(actor._publish_pose): NetworkTime.after_tick_loop.disconnect(actor._publish_pose)
		if NetworkTime.after_tick_loop.is_connected(actor._publish_visual): NetworkTime.after_tick_loop.disconnect(actor._publish_visual)
		if actor.interpolator != null:
			actor.interpolator.enabled = false
			actor.interpolator._disconnect_signals()
		actor.process_mode = Node.PROCESS_MODE_DISABLED

func _restore_retired_wiring() -> void:
	# netfox 1.35.3 exit hooks unconditionally disconnect; restore while clock is
	# stopped before orderly shutdown so its own cleanup remains balanced.
	NetworkTime.stop()
	for child in get_children():
		if child is BlockActor and child.has_meta("retired"):
			child.remove_meta("retired")
			if child.sync != null: child.sync._connect_signals()
			var remote := child.get_node_or_null("RemoteState") as StateSynchronizer
			if remote != null: remote._connect_signals()
			if child.interpolator != null: child.interpolator._connect_signals()

func _fail(message: String) -> void:
	if finished: return
	if config.get("normal_entry", false): _trace("failure", {"reason": message})
	# A failing server still writes its world down. Best effort: the archive save runs on streaming
	# threads the quit does not wait for, which is why the planned stop — a sleep — persists and
	# waits before its handoff, and a running server persists every `WORLD_PERSIST_MSEC`.
	if role == "server": _persist_world()
	_restore_retired_wiring()
	if config.get("normal_entry", false):
		finished = true
		running = false
		if peer != null: peer.close()
		WorldTravel.notice = "连接中断：" + message + "。可以使用同一身份重新进入。"
		_return_to_colony.call_deferred()
		return
	super._fail(message)

## A restored position is only adopted if it is a place a body can stand *now*: inside the
## block, inside the world's vertical band, and on the current surface. The last check is what
## stops a saved position below the ground from becoming permanent — a session that fell
## through (collision not yet generated) used to reload at the bottom of that fall, because the
## old test asked only about the xz extent.
func restore_position(state: Dictionary) -> bool:
	if state == null or not state.get("position") is Vector3:
		return false
	var point: Vector3 = state.position
	if not (loaded.ground as GeographicTerrain).holds_body(point):
		return false
	# Ground may have been dug or built on since the save; a metre of slack keeps a legitimate
	# step, a wall top or a dug pit, while still rejecting a body far above or below it.
	var level := surface.stand_height(point.x, point.z) if surface != null else (loaded.ground as GeographicTerrain).height_at_nearest(point.x, point.z)
	return is_finite(level) and absf(point.y - level) <= 2.0

func _initial_player_state() -> Dictionary:
	# Feet on the spawn patch's surface top, then the capsule centre. `spawn_point` owns both
	# halves of that conversion so the barrier baseline and the first admission agree.
	return {"position": spawn_point(0, maxi(members.size(), 1)), "velocity": Vector3.ZERO,
		"jump_held": false, "last_command_tick": -1}

@rpc("any_peer", "call_remote", "reliable")
func request_departure(epoch: int, target: Dictionary = {}) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or not members.has(id) or int(members[id].epoch) != epoch: return
	for change in requests:
		if change.kind == "leave" and change.peer == id: return
	_trace("departure_requested", {"peer": id, "epoch": epoch})
	# Same revocation and durable release path as a transport disconnect.
	resident_rpc_due.erase(id)
	_queue_departure(id)
	if not target.is_empty():
		# The persistence service validates the target deployment. Never accept
		# an actor, source snapshot or profile supplied by this client RPC.
		for change in requests:
			if change.kind == "leave" and change.peer == id:
				change.target = {"block_id": str(target.get("block_id", "")), "generation": str(target.get("generation", ""))}

@rpc("authority", "call_remote", "reliable")
func departure_target_rejected() -> void:
	if role != "client" or not leave_pending: return
	travel_settings.clear()
	travel_target.clear()
	WorldTravel.notice = "目的地区块已不可用；角色与本区块状态未改变，可再按 M 重新选择目的地。"

@rpc("authority", "call_remote", "reliable")
func departure_committed() -> void:
	if role == "client" and leave_pending:
		leave_confirmed = true
		_trace("departure_committed")

func _return_to_colony() -> void:
	if leave_pending: return
	_trace("return_after_failure" if finished else "local_leave")
	if top_down != null: top_down.bind_player(null, false)
	if role == "client" and not finished and not own_id.is_empty():
		leave_pending = true
		running = false
		NetworkTime.stop()
		request_departure.rpc_id(1, own_epoch, travel_target)
		var deadline := Time.get_ticks_msec() + 12000
		while not leave_confirmed and not finished and Time.get_ticks_msec() < deadline:
			await get_tree().create_timer(0.1).timeout
		if not leave_confirmed:
			WorldTravel.notice = "离区确认超时；请等待旧会话释放或租约到期后重新进入。"
	finished = true
	running = false
	_restore_retired_wiring()
	if peer != null: peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	if leave_confirmed and not travel_settings.is_empty():
		WorldTravel.selection = travel_selection
		WorldTravel.client_config = travel_settings
		get_tree().change_scene_to_file("res://scenes/network/lifecycle_session.tscn")
	else:
		get_tree().change_scene_to_file("res://scenes/map/map_selection.tscn")

## M opens the strategic map over the live session. Choosing a block and then
## confirming it a second time is the only way a player changes blocks; the
## session stays authoritative and running until that confirmation arrives.
func _choose_destination() -> void:
	if leave_pending or finished or travel_overlay != null: return
	var layer := CanvasLayer.new()
	add_child(layer)
	travel_overlay = load("res://scripts/map/map_selection.gd").travel_overlay(str(config.get("block_id", "")))
	travel_overlay.travel_confirmed.connect(func(target: Dictionary, _selection: Dictionary):
		travel_overlay = null
		layer.queue_free()
		_prepare_destination(target))
	travel_overlay.travel_cancelled.connect(func():
		travel_overlay = null
		layer.queue_free())
	layer.add_child(travel_overlay)
	if top_down != null: top_down.bind_player(null, false)

## Prepare the destination before committing to departure, exactly as the retired
## coordinate dialog did. Failure leaves the player in the current block with all
## state intact — nothing is saved or surrendered until the handoff is confirmed.
func _prepare_destination(selection: Dictionary) -> void:
	var device := str(config.get("device_id", ""))
	if device.is_empty():
		WorldTravel.notice = "缺少本机身份，无法跨区出发。"
		return
	var transport := BlockEntry.Transport.new(self)
	transport.device = device
	if not await transport.authenticate():
		WorldTravel.notice = "身份服务不可用；你仍在当前区块，可再按 M 重试。"
		return
	var acquired := await transport.download(str(selection.block_id))
	if acquired.has("error"):
		WorldTravel.notice = "目的地区块数据准备失败：%s。你仍在当前区块。" % BlockHTTP.error_message(acquired)
		return
	var base := str(config.get("admission_url", "")).split("/b/")[0]
	if base.is_empty():
		WorldTravel.notice = "准入服务地址缺失，无法跨区出发。"
		return
	var endpoint := base + "/b/" + str(selection.block_id)
	var target: Dictionary = {}
	for attempt in range(120):
		if finished: return
		var result := await transport.post(endpoint + "/v1/transfers/target", {"block_id": selection.block_id})
		if not result.has("error"):
			target = result
			break
		if result.error != "world_not_ready" and not BlockHTTP.retryable(result):
			WorldTravel.notice = "目的地启动失败：%s。你仍在当前区块。" % str(result.error)
			return
		await get_tree().create_timer(1.0).timeout
	if target.is_empty():
		WorldTravel.notice = "目的地启动超时。你仍在当前区块，可再按 M 重试。"
		return
	travel_target = target
	travel_settings = config.duplicate(true)
	travel_settings.merge({"admission_url": endpoint, "block_id": selection.block_id,
		"world_payload": ProjectSettings.globalize_path(str(acquired.payload_path))}, true)
	travel_selection = selection
	_return_to_colony()

func _input(event: InputEvent) -> void:
	# M is the only key this session owns; everything else reaches the inherited
	# controller. Escape and the overlay's own close button cancel travel.
	if role == "client" and (config.get("normal_entry", false) or config.get("top_down", false)):
		if event is InputEventKey and event.pressed and not event.echo:
			var key: int = event.physical_keycode if event.physical_keycode != 0 else event.keycode
			if key == KEY_M:
				if travel_overlay == null and not leave_pending and not finished:
					_choose_destination()
				get_viewport().set_input_as_handled()
		return
	# Never let the inherited mouse-capture controller compete with normal play.
	if config.get("normal_entry", false) or config.get("top_down", false): return
	super._input(event)

func _build_view() -> void:
	super._build_view()
	if role == "client" and (config.get("normal_entry", false) or config.get("top_down", false)):
		# Dedicated-server staging intentionally excludes client camera/UI scripts.
		top_down = load("res://scripts/player/top_down_controller.gd").new()
		top_down.camera = camera
		top_down.session = self
		camera.fov = 70.0
		camera.near = 0.15
		# The far terrain needs the long draw distance; aim rays keep `CAMERA_FAR`.
		camera.far = maxf(preload("res://scripts/player/equipment.gd").CAMERA_FAR, FAR_VIEW_M)
		add_child(top_down)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.add_theme_font_size_override("font_size", 16)
		label.add_theme_constant_override("shadow_offset_x", 0)
		label.add_theme_constant_override("shadow_offset_y", 0)
		label.add_theme_color_override("font_color", Color("172c3d"))
		label.add_theme_color_override("font_outline_color", Color("edf3ef"))
		label.add_theme_constant_override("outline_size", 4)
	if not config.get("normal_entry", false): return
	var layer := CanvasLayer.new()
	add_child(layer)
	menu_layer = layer
	var leave := Button.new()
	leave.text = "离开现场 / 返回本区块菜单"
	leave.position = Vector2(20, 184)
	leave.custom_minimum_size = Vector2(250, 44)
	leave.pressed.connect(_return_to_colony)
	layer.add_child(leave)
	var travel := Button.new()
	travel.text = "跨区出发（M）· 在地图上选择目的地"
	travel.position = Vector2(20, 236)
	travel.custom_minimum_size = Vector2(250, 44)
	travel.pressed.connect(_choose_destination)
	layer.add_child(travel)

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_trace("window_close")
		_restore_retired_wiring()


func _clear_actors() -> void:
	_retire_actors()
	actors.clear()
	actor_ids.clear()

func _install(baseline: Array[Dictionary]) -> void:
	_clear_actors()
	roster.clear()
	members.clear()
	for i in range(baseline.size()):
		var entry: Dictionary = baseline[i]
		var owner: int = entry.peer
		roster.append(owner)
		members[owner] = {"player_id": entry.player_id, "epoch": int(entry.epoch)}
		var actor := BlockActor.new()
		actor.setup(owner, i, config.get("auto", false) and int(entry.epoch) == 1)
		actor.hide_local_visual = not (config.get("normal_entry", false) or config.get("top_down", false))
		# Node path epoch rejects late old-session RPCs; stable UUID identifies domain entity.
		actor.name = "Entity_" + str(entry.player_id).replace("-", "") + "_b%d" % barrier
		actor.ground = loaded.ground
		actor.surface = surface
		actor.position = entry.state.position
		actor.velocity = entry.state.velocity
		actor.combat_dead = entry.get("combat_dead", false)
		actor.jump_held = entry.state.jump_held
		# New network clock starts at zero; never reuse old input history/tick sequence.
		actor.last_command_tick = -1
		add_child(actor)
		# The server simulates every body, so ground must stream under each one, not only
		# around the field centre its own viewer holds.
		if role == "server" and solid != null: solid.attach_viewer(actor)
		actors.append(actor)
		actor_ids.append(entry.player_id)
		if owner == multiplayer.get_unique_id():
			own_id = entry.player_id
			own_epoch = int(entry.epoch)
		print("LIFE_BASELINE ", JSON.stringify({"player": entry.player_id, "epoch": entry.epoch, "position": [actor.position.x, actor.position.y, actor.position.z], "barrier": barrier}))

@rpc("authority", "call_remote", "reliable")
func install_baseline(number: int, baseline: Array[Dictionary], buildings: Dictionary = {}) -> void:
	if phase != "freezing" or number != barrier or baseline.is_empty(): return
	phase = "installing"
	_trace("baseline_received")
	ensure_construction_site().restore(buildings)
	_install(baseline)
	if config.get("fault", "") == "hold_baseline_ack":
		print("LIFE_FAULT_HOLD_BASELINE_ACK")
		return
	baseline_ready.rpc_id(1, barrier, own_epoch)

@rpc("any_peer", "call_remote", "reliable")
func baseline_ready(number: int, epoch: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server": return
	if phase != "installing" or number != barrier or not members.has(id) or members[id].epoch != epoch:
		print("LIFE_STALE_ACK_REJECTED")
		return
	acks[id] = true
	_trace("phase_ack", {"peer": id})
	if acks.size() != members.size(): return
	phase = "clocks"
	acks.clear()
	NetworkTime.start()
	for target in members: sync_clock.rpc_id(target, barrier)

@rpc("authority", "call_remote", "reliable")
func sync_clock(number: int) -> void:
	if number != barrier or phase != "installing": return
	phase = "clocks"
	if _hold_phase("clocks"): return
	await NetworkTime.start()
	clock_ack.rpc_id(1, barrier, own_epoch)

@rpc("any_peer", "call_remote", "reliable")
func clock_ack(number: int, epoch: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or phase != "clocks" or number != barrier or not members.has(id) or members[id].epoch != epoch: return
	acks[id] = true
	_trace("phase_ack", {"peer": id})
	if acks.size() != members.size(): return
	phase = "arming"
	acks.clear()
	for target in members: arm.rpc_id(target, barrier)
	_arm_nodes()

func _arm_nodes() -> void:
	for actor in actors:
		actor.activate(NetworkTime.tick + 1000000)
		actor.sync.visibility_filter.add_visibility_filter(func(_id: int): return running)
		actor.sync.visibility_filter.add_visibility_filter(func(id: int): return id in roster or id == 1)
		actor.sync.visibility_filter.update_visibility()
		var remote := actor.get_node("RemoteState") as StateSynchronizer
		remote.visibility_filter.add_visibility_filter(func(_id: int): return running)
		remote.visibility_filter.add_visibility_filter(func(id: int): return id in roster or id == 1)
		remote.visibility_filter.update_visibility()

@rpc("authority", "call_remote", "reliable")
func arm(number: int) -> void:
	if number != barrier or phase != "clocks": return
	phase = "arming"
	_arm_nodes()
	await get_tree().process_frame
	if _hold_phase("arming"): return
	armed.rpc_id(1, number, own_epoch)

@rpc("any_peer", "call_remote", "reliable")
func armed(number: int, epoch: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or phase != "arming" or number != barrier or not members.has(id) or members[id].epoch != epoch: return
	acks[id] = true
	_trace("phase_ack", {"peer": id})
	if acks.size() != members.size(): return
	var tick := NetworkTime.tick + 30
	for target in members: resume_simulation.rpc_id(target, barrier, tick)
	resume_simulation(barrier, tick)

@rpc("authority", "call_remote", "reliable")
func resume_simulation(number: int, tick: int) -> void:
	if number != barrier or phase != "arming": return
	start_tick = tick
	running = true
	for actor in actors:
		actor.controls.start_tick = tick
		actor.sync.visibility_filter.update_visibility()
		(actor.get_node("RemoteState") as StateSynchronizer).visibility_filter.update_visibility()
	phase = "running"
	running = true
	membership_busy = false
	active_seconds = 0.0
	proof_sent = false
	resumed_once = true
	# A peer that just entered has an unedited world: its own archive only holds its own
	# edits. The server's log is the only complete record of what changed, so the catch-up
	# rides right behind the resume, before the first frame anybody can dig in.
	if role == "server":
		for target in members: voxel_catch_up.append(target)
	else:
		request_voxel_catch_up.rpc_id(1)
	_trace("simulation_resumed")
	print("LIFE_RUNNING ", JSON.stringify({"role": role, "players": actors.size(), "barrier": barrier, "epoch": own_epoch, "pause_ms": Time.get_ticks_msec() - phase_started}))
	if role == "client" and config.get("auto", false):
		# Prove that baseline acknowledgement with an obsolete epoch is ignored.
		baseline_ready.rpc_id(1, barrier - 1, own_epoch - 1)

@rpc("any_peer", "call_remote", "reliable")
func proof(number: int, epoch: int, player: String, point: Vector3, state_tick: int, count: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or not running or number != barrier or not members.has(id) or members[id].epoch != epoch or members[id].player_id != player: return
	var actor := actors[actor_ids.find(player)]
	if point.distance_to(actor.position) > 0.25 or state_tick < 10 or count != actors.size():
		_fail("Restored baseline/state proof failed")
		return
	print("LIFE_PROOF ", JSON.stringify({"player": player, "epoch": epoch, "players": count, "barrier": barrier, "error": point.distance_to(actor.position)}))

@rpc("any_peer", "call_remote", "reliable")
func resident_task(deployment: String, epoch: int, request_id: String, resident: String, work: String, task_revision: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or field_authority == null or deployment != generation or not members.has(id) or int(members[id].epoch) != epoch:
		return
	if not running or request_id.length() != 32 or not request_id.is_valid_hex_number(false) or resident.length() > 80 or work not in ["idle", "gather_scrap"]:
		return
	if Time.get_ticks_msec() < int(resident_rpc_due.get(id, 0)):
		resident_task_result.rpc_id(id, generation, request_id, "rate_limited")
		return
	resident_rpc_due[id] = Time.get_ticks_msec() + 100
	field_authority.queue_task(id, request_id, resident, work, task_revision)

@rpc("authority", "call_remote", "unreliable_ordered", 1)
func resident_state(deployment: String, epoch: int, view: Dictionary) -> void:
	if role != "client" or deployment != generation or epoch != own_epoch or not running:
		return
	if int(view.get("sequence", 0)) <= int(resident_view.get("sequence", 0)):
		return
	if view.has("vehicles"): view.vehicles = preload("res://scripts/network/vehicle_sync.gd").decode(view.vehicles, vehicle_sync)
	resident_view = view
	# The counters are the whole instruction: whatever the snapshot says was harvested to its
	# limit is removed from this end too, at the same metre columns the server removed it from.
	# A peer that just joined catches up here as well, because the work is driven by the
	# committed counters and not by a per-edit RPC.
	if harvest_layer != null: harvest_layer.reconcile(view.get("harvested", {}))
	for index in actor_ids.size():
		var profile: Dictionary = view.get("industry", {}).get("players", {}).get(actor_ids[index], {})
		actors[index].combat_dead = int(profile.get("health", 100)) <= 0
		actors[index].set_equipment(preload("res://scripts/player/equipment.gd").equipped(preload("res://scripts/player/equipment.gd").backpack(profile)))
		actors[index].set_loadout(profile)
	if view.has("construction"):
		ensure_construction_site().refresh(view.construction)
		_apply_terrain(view.construction)
	ensure_construction_site().present_shots(view.get("turret_shots", {}))
	if resident_presentation == null:
		resident_presentation = load("res://scripts/network/online_residents.gd").new()
		add_child(resident_presentation)
		resident_presentation.task_requested.connect(_request_resident_task)
		resident_presentation.spawn_requested.connect(func(sex: String): request_industry("spawn_resident", "", "", true, Vector3.ZERO, sex))
		if top_down != null: top_down.attach_management(resident_presentation)
	resident_presentation.update_view(view)
	if config.get("resident_probe", false):
		if int(view.checkpoint) != resident_probe_logged:
			resident_probe_logged = int(view.checkpoint)
			print("RESIDENT_VIEW ", JSON.stringify(view))
		if not captured and camera != null and int(view.delivered) > 0:
			captured = true
			resident_presentation.observing = true
			_capture_residents()
		if not resident_probe_sent and config.has("resident_probe_work"):
			resident_probe_sent = true
			var ids: Array = view.units.keys()
			ids.sort()
			if camera != null and view.can_assign:
				# Exercise the same button signal/selection path as interactive players.
				if config.resident_probe_work == "idle": resident_presentation.stop.pressed.emit()
				else: resident_presentation.gather.pressed.emit()
			else:
				_request_resident_task(str(ids[0]), str(config.resident_probe_work))

func _capture_residents() -> void:
	await get_tree().create_timer(0.5).timeout
	await RenderingServer.frame_post_draw
	var path: String = str(config.get("resident_capture", ""))
	if not path.is_empty(): get_viewport().get_texture().get_image().save_png(path)

func _request_resident_task(resident: String, work: String) -> void:
	if role != "client" or not running or finished or resident_view.is_empty() or resident_presentation == null: return
	if not resident_presentation.pending_id.is_empty(): return
	if not config.get("resident_probe", false):
		if resident != resident_presentation.selected_id or not resident_presentation.can_request(work): return
	var request_id := Crypto.new().generate_random_bytes(16).hex_encode()
	resident_presentation.pending(request_id, int(resident_view.task_revision))
	resident_task.rpc_id(1, generation, own_epoch, request_id, resident, work, int(resident_view.task_revision))

@rpc("authority", "call_remote", "reliable")
func resident_task_result(deployment: String, request_id: String, error: String) -> void:
	if role != "client" or deployment != generation: return
	if resident_presentation != null: resident_presentation.result(request_id, error)
	print("RESIDENT_TASK_RESULT ", JSON.stringify({"request_id": request_id, "error": error}))

func request_construction(action: String, cell: Vector2i, rotation: int, building: String = "", building_type: String = "scrap_store") -> void:
	if role != "client" or not running or finished or not construction_pending.is_empty() or resident_view.is_empty(): return
	construction_pending = Crypto.new().generate_random_bytes(16).hex_encode()
	construction_feedback = "请求中；等待服务器确认…"
	var revision_number := int(resident_view.get("construction", {}).get("revision", 0))
	construction_command.rpc_id(1, generation, own_epoch, construction_pending, action, cell, rotation, building, revision_number, building_type)

@rpc("any_peer", "call_remote", "reliable")
func construction_command(deployment: String, epoch: int, request_id: String, action: String, cell: Vector2i, rotation: int, building: String, build_revision: int, building_type: String = "scrap_store") -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or field_authority == null or deployment != generation or not members.has(id) or int(members[id].epoch) != epoch: return
	if request_id.length() != 32 or not request_id.is_valid_hex_number(false) or action not in ["plan", "cancel"] or building.length() > 80: return
	if not running or requests.size() >= 16 or Time.get_ticks_msec() < int(resident_rpc_due.get(id, 0)) or barrier >= 31:
		construction_result.rpc_id(id, generation, request_id, "busy_or_unavailable")
		return
	resident_rpc_due[id] = Time.get_ticks_msec() + 250
	requests.append({"kind": "construction", "peer": id, "epoch": epoch, "actor": members[id].player_id,
		"request_id": request_id, "command_id": str(members[id].player_id) + "_" + request_id,
		"action": action, "cell": [cell.x, cell.y], "rotation": rotation,
		"building_type": building_type, "building": request_id if action == "plan" else building, "build_revision": build_revision})

## Terrain edits reuse the construction request slot and its revision, so a
## plan and an edit can never interleave on one client.
## Terrain patches arrive inside the construction view. The client never
## trusts its own preview: it replays the confirmed log onto a fresh copy of the
## shared heightfield, because patches compose and a cancel removes one.
var terrain_applied := -1
## Ids of the patches this client last applied, so a cancel can be spotted as a removal.
var terrain_applied_ids := {}

func _apply_terrain(construction: Dictionary) -> void:
	var terrain: Dictionary = construction.get("terrain", {})
	var revision_number := int(terrain.get("revision", 0))
	if revision_number == terrain_applied: return
	terrain_applied = revision_number
	if surface != null:
		terrain_applied_ids = terrain.get("edits", {}).duplicate(true)
		_apply_voxel_terrain(construction)
		return
	if loaded.get("ground") == null: return
	var ground: GeographicTerrain = loaded.ground
	ground.restore_base()
	ground.apply_patches(ConstructionAuthority.terrain_patches({"construction": construction}))
	# No Terrain3D repaint here: `solid` is the voxel terrain now, and the heightfield
	# branch only exists for callers that still hand over a `GeographicTerrain` (tests and
	# the local laboratory). Repainting a node that is not a Terrain3D was the one thing
	# this branch did for the old renderer.
	_rebuild_ground_collision()

## Record confirmed voxel edits and push them to every peer. Called by the server executor after
## a swing committed, and by the flatten path after a pad was reshaped.
##
## The edits are absolute (`{position, block}`), so a peer that already applied one ignores the
## duplicate and a peer that missed one is repaired by the next full catch-up instead of living
## with a phantom block. Nothing here predicts: the requester gets the same broadcast, so its
## world becomes the server's world by the only route there is.
func broadcast_voxel_edits(edits: Array) -> void:
	if role != "server" or edits.is_empty(): return
	if voxel_sync == null: voxel_sync = VoxelSyncScript.new()
	_world_dirty = true
	var fresh: Array[Dictionary] = []
	for edit: Dictionary in edits:
		var entry := voxel_sync.record(edit.position, int(edit.block))
		if not entry.is_empty(): fresh.append(entry)
	if fresh.is_empty(): return
	var pending: Array[Dictionary] = []
	for entry: Dictionary in fresh:
		pending.append(entry)
		if pending.size() == VoxelSyncScript.BATCH:
			_send_voxel_edits(pending, int(fresh.back().get("seq", 0)), false)
			pending.clear()
	if not pending.is_empty():
		_send_voxel_edits(pending, int(fresh.back().seq), false)

## Start the water on the server's terrain. Idempotent; called every frame until the terrain
## exists, so it needs no hook in the world build that both roles share.
##
## This is also where a restarted server picks up what the last process left: the water that was
## still moving and the edit log its joiners need (`_persist_world`). The terrain's own blocks come
## back through the archive; these two files are what the archive does not hold.
func _ensure_water() -> void:
	if role != "server" or solid == null or water != null: return
	water = VoxelWaterScript.new(_water_read, _water_editable)
	solid.on_edit = func(at: Vector3i, _block: int) -> void: water.disturb(at)
	var queue: Variant = _read_world_file(WATER_QUEUE_FILE)
	if queue is PackedInt32Array:
		print("VOXEL_WATER_RESUMED metres=", water.import_queue(queue))
	var log_state: Variant = _read_world_file(EDIT_LOG_FILE)
	if log_state is Dictionary:
		if voxel_sync == null: voxel_sync = VoxelSyncScript.new()
		print("VOXEL_LOG_RESUMED metres=", voxel_sync.import_state(log_state), " seq=", voxel_sync.seq)

const WATER_QUEUE_FILE := "water-queue.bin"
const EDIT_LOG_FILE := "edit-log.bin"

## Write the server's world down: the terrain's modified blocks into the archive, and beside it
## the water still to move and the edit log. Called on a timer while running and before a sleep
## hands the block off; `wait` holds until the archive writes have landed, which only the sleep
## needs, since the next process may start on this disk as soon as the handoff is confirmed.
func _persist_world(wait := false) -> void:
	if role != "server" or solid == null: return
	_world_dirty = false
	_world_persist_due = Time.get_ticks_msec() + WORLD_PERSIST_MSEC
	# Both layers: the smooth ground and the blocky objects each keep their own archive.
	var tracker = solid.save_world()
	if water != null: _write_world_file(WATER_QUEUE_FILE, water.export_queue())
	if voxel_sync != null: _write_world_file(EDIT_LOG_FILE, voxel_sync.export_state())
	if not wait or tracker == null: return
	var started := Time.get_ticks_msec()
	while not tracker.is_complete() and Time.get_ticks_msec() - started < 5000:
		await get_tree().process_frame
	if not tracker.is_complete(): push_warning("LifecycleSession: archive save still running after 5 s")

func _world_file(name: String) -> String:
	return VoxelWorldStreamScript.directory_for(str(world.get("block_id", ""))).path_join(name)

## Temp file and rename, as the archive does: a half-written queue is worse than none.
func _write_world_file(name: String, value: Variant) -> void:
	var path := _world_file(name)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		push_warning("LifecycleSession: cannot write %s" % path)
		return
	file.store_var(value)
	file.close()
	if FileAccess.file_exists(path): DirAccess.remove_absolute(path)
	DirAccess.rename_absolute(path + ".tmp", path)

func _read_world_file(name: String) -> Variant:
	var path := _world_file(name)
	if not FileAccess.file_exists(path): return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null: return null
	return file.get_var()

func _water_read(at: Vector3i) -> int:
	# `block_at` answers for both layers: the ground's material where it fills the metre, so a
	# bank or a hillside reads as solid and water never spills into it.
	return solid.block_at(at) if solid != null else VoxelBlockCatalog.AIR

func _water_editable(at: Vector3i) -> bool:
	# The metre and its neighbours: a step reads all six, and one that is not loaded reads as air.
	return solid != null and solid.editable(at - Vector3i.ONE) and solid.editable(at + Vector3i.ONE)

## One frame of water on the server: the steps that fell due, written through the same apply the
## edit log replays (so the archive journal records them) and broadcast like any other edit.
## Nothing is queued while the water is still, so a world nobody touches pays for nothing here.
func _advance_water(delta: float) -> void:
	_ensure_water()
	if _world_dirty and Time.get_ticks_msec() >= _world_persist_due: _persist_world()
	if water == null or water.idle(): return
	_world_dirty = true
	_water_tool = solid.tool()
	var edits := water.advance(delta)
	var applied: Array[Dictionary] = []
	for edit: Dictionary in edits:
		if VoxelSyncScript.apply(solid, edit): applied.append(edit)
	_water_tool = null
	if applied.is_empty(): return
	# Water never moves a height, but it does decide where a resident may walk: the columns it
	# reached are read again, and the field re-lays the cells around them.
	var moved: Array[Vector3i] = []
	for edit: Dictionary in applied:
		moved.append(edit.position)
		if surface != null: surface.refresh_area(Vector3(edit.position), 0.0)
	if field_authority != null and field_authority.has_method("water_moved"):
		field_authority.water_moved(moved)
	broadcast_voxel_edits(applied)

func _send_voxel_edits(entries: Array[Dictionary], last_seq: int, full: bool) -> void:
	var packed := VoxelSyncScript.encode(entries)
	for target: int in members:
		if target not in multiplayer.get_peers(): continue
		voxel_edits.rpc_id(target, generation, int(members[target].epoch), last_seq, packed, full)

## Server → client. `full` marks the whole-log catch-up, which replaces what the client has
## rather than adding to it; a live batch is applied on top.
##
## A gap in the sequence means a batch was lost. Reliable transport should make that impossible
## on one connection, but a rejoin builds a new peer id and a new connection, so the check is
## what turns "silently wrong world" into "ask again".
@rpc("authority", "call_remote", "reliable")
func voxel_edits(deployment: String, epoch: int, last_seq: int, packed: PackedInt32Array, full: bool) -> void:
	if role != "client" or deployment != generation or epoch != own_epoch: return
	if solid == null: return
	var entries := VoxelSyncScript.decode(packed)
	# Flowing water arrives as several batches a second. It is not ground, so a batch of nothing
	# but water must not throw away every cached column height the way a dig has to.
	var reshaped := false
	var editor := solid.tool()
	var touched: Array[Vector3i] = []
	for entry: Dictionary in entries:
		var at: Vector3i = entry.position
		touched.append(at)
		if not reshaped and editor != null and not (_water_only(solid.block_at(at)) and _water_only(int(entry.block))):
			reshaped = true
	var applied := 0
	# Edits outside this player's streamed ground are held and land when it streams in
	# (`_land_deferred_edits`), so the catch-up and a far-off player's digs survive the walk there.
	for entry: Dictionary in entries:
		if VoxelSyncScript.apply_or_defer(solid, entry): applied += 1
	if applied > 0:
		if reshaped and surface != null: surface.refresh()
		# Drawn grass reads the blocks, so a metre another player dug — or water now covers — has
		# to lose its blades here too. Only the tiles the batch touched are read again.
		if grass != null: grass.invalidate_at(touched)
	if full:
		voxel_sync_seq = last_seq
		print("VOXEL_SYNC_CAUGHT_UP metres=", applied, " seq=", last_seq)
		return
	if last_seq > voxel_sync_seq and last_seq - voxel_sync_seq > VoxelSyncScript.BATCH:
		# More missing than one batch can explain: ask for the log instead of guessing which
		# edits were in the gap.
		request_voxel_catch_up.rpc_id(1)
		return
	voxel_sync_seq = maxi(voxel_sync_seq, last_seq)

## Write the confirmed edits held for blocks that have streamed in since, and re-read what they
## change, the same way a live batch does. The cached column heights matter most here: a column
## read on an earlier visit is still cached, and would report the ground from before the dig.
func _land_deferred_edits() -> void:
	var landed := solid.flush_deferred()
	if landed.is_empty(): return
	if surface != null: surface.refresh()
	if grass != null: grass.invalidate_at(landed)

## A block whose arrival or departure leaves the ground as it was: air or water.
static func _water_only(id: int) -> bool:
	return id == VoxelBlockCatalog.AIR or VoxelBlockCatalog.is_water(id)

## Client → server: "my world is missing edits, send the log". Rate-limited per peer for the
## same reason every other request is: a client cannot make the server rebuild a 20000-entry
## list every frame.
@rpc("any_peer", "call_remote", "reliable")
func request_voxel_catch_up() -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or not members.has(id) or not running: return
	if Time.get_ticks_msec() < int(voxel_catch_up_due): return
	voxel_catch_up_due = Time.get_ticks_msec() + 2000
	if id not in voxel_catch_up: voxel_catch_up.append(id)

## Send the whole log to the peers that owe a catch-up. Runs from `_process` rather than from
## the phase transition so a client that has not finished streaming its own world when the
## resume lands still gets the edits once it can hold them.
func _flush_voxel_catch_up() -> void:
	if role != "server" or voxel_catch_up.is_empty(): return
	if voxel_sync == null: voxel_sync = VoxelSyncScript.new()
	var entries := voxel_sync.catch_up()
	var last_seq := voxel_sync.seq
	var index := 0
	while index < entries.size():
		var chunk: Array[Dictionary] = []
		while index < entries.size() and chunk.size() < VoxelSyncScript.BATCH:
			chunk.append(entries[index])
			index += 1
		for target in voxel_catch_up:
			if target not in multiplayer.get_peers(): continue
			voxel_edits.rpc_id(target, generation, int(members[target].epoch), 0 if index < entries.size() else last_seq,
				VoxelSyncScript.encode(chunk), index >= entries.size())
	if entries.is_empty():
		for target in voxel_catch_up:
			if target not in multiplayer.get_peers(): continue
			voxel_edits.rpc_id(target, generation, int(members[target].epoch), last_seq, PackedInt32Array(), true)
	voxel_catch_up.clear()

## Client side of a voxel terrain edit. The confirmed edit log is the shared record of what
## was reshaped, so the client reapplies it to its own blocks: the same call the server makes,
## on the same coordinates, in the same order. A cancel is handled the way the heightfield path
## handled it — restore the base first, then reapply what remains — except the base here is the
## OSM surface, because blocks have no separate copy to reset.
##
## There is no undo stack on purpose. The world plus the log is the record, so a lost `terrain`
## view message cannot leave the client holding a shape the server never had.
func _apply_voxel_terrain(construction: Dictionary) -> void:
	if solid == null: return
	var origin: Array = resident_view.get("construction_origin", [0, 0])
	var patches: Array = ConstructionAuthority.terrain_patches({"construction": construction})
	# A cancel removes its patch from the log, so the client rebuilds the shaped discs from
	# that log alone. The one case the log cannot describe is a disc whose patch has just been
	# cancelled: its blocks are already reshaped, and only the OSM surface says what they were.
	# Those are re-seeded from the sampler before the remaining log is applied.
	#
	# Reseeds still waiting from an earlier revision go first: they are not in this log any more,
	# while the pads still waiting are, so those come back with the rest of `patches`.
	var discs: Array[Dictionary] = []
	for waiting: Dictionary in _terrain_waiting:
		if waiting.reseed: discs.append(waiting)
	for cancelled: Dictionary in _cancelled_patches(construction):
		discs.append(_terrain_disc(origin, cancelled, true))
	for patch: Dictionary in patches:
		discs.append(_terrain_disc(origin, patch, false))
	_terrain_waiting.clear()
	_shape_terrain_discs(discs)

## One patch as a disc in world metres, the form `_shape_terrain_discs` and the waiting list use.
func _terrain_disc(origin: Array, patch: Dictionary, reseed: bool) -> Dictionary:
	var cell: Array = patch.get("cell", [0, 0])
	return {"centre": Vector2(float(origin[0]) + float(cell[0]) * FieldTerrainNavigation.CELL,
			float(origin[1]) + float(cell[1]) * FieldTerrainNavigation.CELL),
		"radius": float(int(patch.get("radius", 1))) * FieldTerrainNavigation.CELL,
		"height": float(patch.get("height", 0.0)), "kind": str(patch.get("kind", "flatten")), "reseed": reseed}

## Shape discs in order, and keep the ones not wholly streamed for `_retry_terrain_discs`. The
## streamed part of a disc is shaped now all the same: both edits are idempotent (a flatten skips
## a column already at its height, a restore one already at its top), so shaping it again once the
## rest arrives rewrites only the columns that were missing.
func _shape_terrain_discs(discs: Array[Dictionary]) -> void:
	for disc: Dictionary in discs:
		var centre: Vector2 = disc.centre
		if disc.reseed:
			_reseed_disc(centre, disc.radius)
		else:
			solid.flatten(Vector3(centre.x, 0.0, centre.y), disc.height, disc.radius, disc.kind == "fill")
		if not _disc_streamed(disc): _terrain_waiting.append(disc)
	surface.refresh()
	# A flattened pad is bare built ground: the grass over it must go with the blocks it stood on.
	if grass != null: grass.invalidate()

## Whether every column of a disc is streamed here, read at the height its edit writes: the pad
## height for a pad, the OSM ground for a reseed. The same question `flatten()` asks per column.
func _disc_streamed(disc: Dictionary) -> bool:
	var centre: Vector2 = disc.centre
	var span := ceili(disc.radius)
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			if Vector2(dx, dz).length() > disc.radius: continue
			var x := float(floori(centre.x) + dx) + 0.5
			var z := float(floori(centre.y) + dz) + 0.5
			var y: float = loaded.samples.ground_at(x, z) if disc.reseed else disc.height
			if not solid.covers(Vector3(x, y, z)): return false
	return true

## Shape the waiting discs again once one of them has streamed in. The whole list, in order, and
## not just the disc that arrived: two discs over the same ground land in the order the server
## shaped them, which shaping only the newly streamed one could reverse.
func _retry_terrain_discs() -> void:
	if _terrain_waiting.is_empty() or surface == null or Time.get_ticks_msec() < _terrain_retry_due: return
	_terrain_retry_due = Time.get_ticks_msec() + TERRAIN_RETRY_MSEC
	var arrived := false
	for disc: Dictionary in _terrain_waiting:
		if _disc_streamed(disc):
			arrived = true
			break
	if not arrived: return
	var discs := _terrain_waiting.duplicate()
	_terrain_waiting.clear()
	_shape_terrain_discs(discs)

## Patches the server has cancelled since the last view this client applied. Kept as a
## difference of ids rather than as a diff of state, because the view is the whole log.
func _cancelled_patches(construction: Dictionary) -> Array:
	var out: Array = []
	var now: Dictionary = construction.get("terrain", {}).get("edits", {})
	for id: String in terrain_applied_ids:
		if now.has(id): continue
		out.append(terrain_applied_ids[id])
	return out

## Put a disc of columns back on the OSM surface. The generator is deterministic, so the
## ground level the OSM sample gives is exactly where the column started: a cancelled pad
## cannot leave a raised disc behind, and nothing has to be remembered to undo it.
func _reseed_disc(centre: Vector2, radius: float) -> void:
	var span := ceili(radius)
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			if Vector2(dx, dz).length() > radius: continue
			var x := floori(centre.x) + dx
			var z := floori(centre.y) + dz
			var ground := floori(loaded.samples.ground_at(float(x) + 0.5, float(z) + 0.5))
			# An unloaded column reads as bedrock-high air, so restoring it would write a whole
			# column into a block that is not there. `_disc_streamed` keeps the disc waiting instead.
			if not solid.covers(Vector3(float(x) + 0.5, float(ground), float(z) + 0.5)): continue
			# The generator's own ground, distance and material alike, so a cancelled pad leaves
			# no trace of the fill it was made of.
			solid.reseed_column(float(x), float(z), float(ground))

## Client ground collision is only rebuilt after a confirmed patch, never from
## local input, so the prediction baseline always matches the server's shapes.
func _rebuild_ground_collision() -> void:
	# Voxel terrain owns its collision: the blocks were rewritten by the edits above and the
	# streaming system regenerates their shapes. Adding a heightmap body would reintroduce
	# the unedited floor the whole switch was meant to remove.
	if surface != null: return
	var old := get_node_or_null("AuthoritativeGround")
	if old != null:
		remove_child(old)
		old.queue_free()
	add_child((loaded.ground as GeographicTerrain).create_server_collision((loaded.ground as GeographicTerrain).heights))

func request_terrain(action: String, cell: Vector2i, radius: int, height: float, terrain_kind: String = "flatten", edit: String = "") -> void:
	if role != "client" or not running or finished or not construction_pending.is_empty() or resident_view.is_empty(): return
	construction_pending = Crypto.new().generate_random_bytes(16).hex_encode()
	construction_feedback = "请求中；等待服务器确认…"
	terrain_command.rpc_id(1, generation, own_epoch, construction_pending, action, cell, radius, height, terrain_kind, edit, int(resident_view.get("construction", {}).get("revision", 0)))

@rpc("any_peer", "call_remote", "reliable")
func terrain_command(deployment: String, epoch: int, request_id: String, action: String, cell: Vector2i, radius: int, height: float, terrain_kind: String, edit: String, build_revision: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or field_authority == null or deployment != generation or not members.has(id) or int(members[id].epoch) != epoch: return
	if request_id.length() != 32 or not request_id.is_valid_hex_number(false) or action not in ["edit", "cancel"] or terrain_kind not in ConstructionAuthority.TERRAIN_KINDS: return
	if edit.length() > 80 or not is_finite(height): return
	if not running or requests.size() >= 16 or Time.get_ticks_msec() < int(resident_rpc_due.get(id, 0)) or barrier >= 31:
		construction_result.rpc_id(id, generation, request_id, "busy_or_unavailable")
		return
	resident_rpc_due[id] = Time.get_ticks_msec() + 250
	requests.append({"kind": "terrain", "peer": id, "epoch": epoch, "actor": members[id].player_id,
		"request_id": request_id, "command_id": str(members[id].player_id) + "_" + request_id,
		"action": action, "cell": [cell.x, cell.y], "radius": radius, "height": height,
		"terrain_kind": terrain_kind, "edit": request_id if action == "edit" else edit, "build_revision": build_revision})

func request_industry(action: String, building: String = "", resident: String = "", enabled: bool = true, aim: Vector3 = Vector3.ZERO, target: String = "", slot: int = -1) -> void:
	if role != "client" or not running or finished or not industry_pending.is_empty() or resident_view.is_empty(): return
	industry_pending = Crypto.new().generate_random_bytes(16).hex_encode()
	industry_feedback = "请求中…"
	industry_command.rpc_id(1, generation, own_epoch, industry_pending, action, building, resident, enabled, aim, int(resident_view.get("industry", {}).get("revision", 0)), target, slot)

## Place one build block at a metre. The block id rides in the existing `slot` integer so the
## command needs no new field, and the executor moves it to `block` before the reducer runs.
func request_place(metre: Vector3i, block: int) -> void:
	request_industry("place", "", "", true, Vector3.ZERO, "%d:%d:%d" % [metre.x, metre.y, metre.z], block)

@rpc("any_peer", "call_remote", "reliable")
func industry_command(deployment: String, epoch: int, request_id: String, action: String, building: String, resident: String, enabled: bool, aim: Vector3, industry_revision: int, target: String, slot: int = -1) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or field_authority == null or field_authority.industry == null or deployment != generation or not members.has(id) or int(members[id].epoch) != epoch: return
	if request_id.length() != 32 or not request_id.is_valid_hex_number(false) or action not in ["configure", "start", "shoot", "melee", "equip", "assign", "craft_armor", "wear_armor", "charge_shield", "dig", "chop", "harvest", "heal", "revive", "take_medicine", "crop", "repair", "die", "respawn", "spawn_resident", "place"] or building.length() > 80 or resident.length() > 80 or target.length() > 80 or not aim.is_finite(): return
	if not running or field_authority.industry.queue.size() >= 16 or Time.get_ticks_msec() < int(resident_rpc_due.get(id, 0)):
		industry_result.rpc_id(id, generation, request_id, "busy_or_unavailable")
		return
	resident_rpc_due[id] = Time.get_ticks_msec() + 100
	field_authority.industry.queue.append({"peer": id, "epoch": epoch, "actor": members[id].player_id,
		"request_id": request_id, "command_id": str(members[id].player_id) + "_" + request_id,
		"action": action, "building": building, "resident": resident, "enabled": enabled,
		"aim": aim, "industry_revision": industry_revision, "target": target, "slot": slot})

## Backpack ↔ base transfers share the industry request slot and result
## channel; `items` maps material to amount and is re-validated server-side.
func request_stash(action: String, items: Dictionary) -> void:
	if role != "client" or not running or finished or not industry_pending.is_empty() or resident_view.is_empty(): return
	industry_pending = Crypto.new().generate_random_bytes(16).hex_encode()
	industry_feedback = "请求中…"
	stash_command.rpc_id(1, generation, own_epoch, industry_pending, action, items)

@rpc("any_peer", "call_remote", "reliable")
func stash_command(deployment: String, epoch: int, request_id: String, action: String, items: Dictionary) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or field_authority == null or field_authority.industry == null or deployment != generation or not members.has(id) or int(members[id].epoch) != epoch: return
	if request_id.length() != 32 or not request_id.is_valid_hex_number(false) or action not in ["deposit", "withdraw"] or var_to_bytes(items).size() > 512: return
	# Journal integers must stay integers; the reducer re-checks names and bounds.
	var amounts := {}
	for material in items:
		var value: Variant = items[material]
		if not material is String or not (value is int or value is float and is_finite(value) and value == floorf(value)):
			industry_result.rpc_id(id, generation, request_id, "invalid_stash")
			return
		amounts[material] = int(value)
	if not running or field_authority.industry.queue.size() >= 16 or Time.get_ticks_msec() < int(resident_rpc_due.get(id, 0)):
		industry_result.rpc_id(id, generation, request_id, "busy_or_unavailable")
		return
	resident_rpc_due[id] = Time.get_ticks_msec() + 100
	field_authority.industry.queue.append({"peer": id, "epoch": epoch, "actor": members[id].player_id,
		"request_id": request_id, "command_id": str(members[id].player_id) + "_" + request_id,
		"action": action, "items": amounts})

## Vehicle design, production and orders share the industry request slot and
## result channel; the blueprint travels as data and is re-validated server-side.
func request_vehicle(action: String, building: String = "", slot: int = -1, data: Dictionary = {}) -> void:
	if role != "client" or not running or finished or not industry_pending.is_empty() or resident_view.is_empty(): return
	industry_pending = Crypto.new().generate_random_bytes(16).hex_encode()
	industry_feedback = "请求中…"
	vehicle_command.rpc_id(1, generation, own_epoch, industry_pending, action, building, slot, data, int(resident_view.get("industry", {}).get("revision", 0)))

@rpc("any_peer", "call_remote", "reliable")
func vehicle_command(deployment: String, epoch: int, request_id: String, action: String, building: String, slot: int, data: Dictionary, industry_revision: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or field_authority == null or field_authority.industry == null or deployment != generation or not members.has(id) or int(members[id].epoch) != epoch: return
	if request_id.length() != 32 or not request_id.is_valid_hex_number(false) or action not in field_authority.industry.VEHICLE_CLIENT_ACTIONS or building.length() > 80: return
	if var_to_bytes(data).size() > 8192 or str(data.get("vehicle", "")).length() > 80: return
	if not running or field_authority.industry.queue.size() >= 16 or Time.get_ticks_msec() < int(resident_rpc_due.get(id, 0)):
		industry_result.rpc_id(id, generation, request_id, "busy_or_unavailable")
		return
	resident_rpc_due[id] = Time.get_ticks_msec() + 100
	var task := {"peer": id, "epoch": epoch, "actor": members[id].player_id,
		"request_id": request_id, "command_id": str(members[id].player_id) + "_" + request_id,
		"action": action, "building": building, "slot": slot, "industry_revision": industry_revision}
	for key in ["blueprint", "vehicle", "goal", "task", "anchor", "resident"]:
		if data.has(key): task[key] = data[key]
	field_authority.industry.queue.append(task)

@rpc("authority", "call_remote", "reliable")
func vehicle_blueprints(deployment: String, epoch: int, blueprints: Dictionary) -> void:
	if role != "client" or deployment != generation or epoch != own_epoch: return
	for digest in blueprints:
		if blueprints[digest] is Dictionary: vehicle_blueprint_cache[str(digest)] = blueprints[digest]

@rpc("authority", "call_remote", "reliable")
func industry_result(deployment: String, request_id: String, error: String) -> void:
	if role != "client" or deployment != generation: return
	if industry_pending != request_id: return
	industry_pending = ""
	probe_answers += 1
	probe_error = error
	var messages := {"medical_danger": "战斗中无法医疗，等待敌机击毁或撤退", "medical_requires_alive": "目标已死亡，请使用复苏", "medical_requires_dead": "目标仍存活，请使用治疗", "medical_full_health": "目标生命已满，无需治疗", "active_target_required": "目标已离线，请重新选择", "enemy_spawn_blocked": "没有距玩家足够远的可达出生点，请移开后重试", "industry_revision_conflict": "状态已变化，请重试", "insufficient_inventory": "需要 2 废料", "alloy_required": "先生产至少 1 加工材料", "building_not_completed": "请先完成仓台", "industry_in_transit": "先交付当前批次再换工人", "weapon_cooldown": "射击冷却中", "aim_missed": "未瞄准敌机", "shot_blocked": "射线被地形或建筑阻挡", "player_dead": "角色已死亡", "defense_inactive": "没有活动敌机", "defense_already_started": "本次防御已触发", "resident_unavailable": "工人不可用"}
	messages.merge({"torso_required": "请先安装中心躯体，再安装头部和四肢", "torso_has_attachments": "请先卸下头部及左右手脚，再卸下中心躯体", "equipment_workshop_required": "需要自己的完工装备工坊", "workshop_out_of_range": "请靠近工坊至 8m 内", "armor_materials_required": "据点库存废料不足，请先回收", "armor_already_owned": "已制作此装备，请在 B 背包中穿戴", "armor_not_owned": "请先在装备工坊制作", "invalid_armor": "无效装备部位", "armor_low_health": "生命过低，治疗后再卸下胸甲", "shield_full": "护盾能量已满"}, true)
	messages.merge({"asset_required": "请先在区块部署星舰或建立据点", "asset_owner_required": "只能管理自己的建筑与居民", "player_incapacitated": "倒地后需要他人治疗，或选择死亡后重生", "medicine_required": "需要 1 医药：医院消耗 2 药材生产", "medical_out_of_range": "治疗需要靠近目标至 4m 内", "target_dead": "目标已死亡，只能在自己的星舰所在地重生", "ship_required": "星舰未部署或正在逃亡，请返回地图选择新星舰区块", "respawn_at_ship": "请进入星舰所在区块后重生", "defense_cooldown": "防御结束后休整 10 秒可再次发起", "repair_required": "防线已破，先用 2 材料修复", "asset_full_health": "基地防线和生命完整", "workstation_busy": "加工工位已由其他玩家使用", "hospital_required": "需要完工医院", "farm_required": "需要自己的完工农田"}, true)
	messages.merge({"resident_materials_required": "星舰库存不足：每名居民消耗 " + preload("res://scripts/simulation/resident_rules.gd").cost_text(), "resident_capacity": "本区块现场居民已满（3 名）", "resident_spawn_blocked": "星舰周围没有可落脚且能通往采集点的空地", "invalid_sex": "请选择雄性或雌性", "resident_ship_required": "只有本区块的主星舰能生成居民，据点不能生成", "resident_exists": "居民编号冲突，请重试"}, true)
	messages.merge({"stash_out_of_range": "请靠近自己的星舰、据点核心或完工仓台至 8m 内", "stash_insufficient": "数量不足，请刷新后重试", "invalid_stash": "存取请求无效"}, true)
	messages["armor_materials_required"] = "据点库存废料不足：可在基地旁打开 B 背包存入废料"
	messages.merge({"resource_missing": "附近没有这种可采集资源", "resource_exhausted": "资源已采集完毕", "harvest_out_of_range": "靠近资源至 4m 内再采集", "harvest_cooldown": "采集中，请稍候再操作"})
	messages.merge({"ruin_exhausted": "废墟已挖掘完毕", "dig_out_of_range": "靠近废墟至 4m 内再挖掘", "dig_cooldown": "正在挖掘，请稍候", "ruin_underwater": "无法挖掘水下废墟", "dig_retired": "挖掘已改为直接对淮方块，请对准地面按左键"})
	messages.merge({"block_not_diggable": "这个方块不能挖", "block_already_mined": "这一格已经挖过了", "block_not_placeable": "这个方块不能放置", "block_occupied": "目标格已被占用", "block_out_of_range": "超出放置距离", "block_already_placed": "这一格已经放置过了"}, true)
	messages.merge({"gun_required": "需要先装备枪械", "melee_required": "枪械不能进行近战，请切换工具或空槽", "invalid_slot": "快捷栏仅支持 0–9", "item_not_owned": "只能放置背包中拥有的斧头、镐子、剑或枪械", "backpack_full": "背包已满：请先腾出格子", "weapon_cooldown": "攻击冷却中"}, true)
	messages.merge({"vehicle_factory_required": "需要自己的完工载具工厂", "vehicle_factory_busy": "该工厂正在生产，请等待或取消", "vehicle_limit": "每人最多 4 台载具（含生产中）", "block_vehicle_limit": "本区块载具已达 12 台上限", "vehicle_design_invalid": "蓝图未通过校验，请在设计器中修正", "vehicle_materials_required": "据点库存废料或加工材料不足", "vehicle_owner_required": "只能操作自己的载具", "vehicle_not_ready": "载具尚未出厂", "vehicle_not_building": "载具不在生产中", "vehicle_no_route": "载具无法到达该位置（坡度、水域或空间不足）", "invalid_blueprint_slot": "蓝图槽位无效", "blueprint_missing": "该槽位没有蓝图"}, true)
	messages.merge({"vehicle_immobile": "载具已瘫痪（动力或移动部件损毁），请就地回收或拖回维修", "vehicle_wrecked": "载具核心已毁，只能维修或回收", "vehicle_cargo_full": "货箱已满，先回工厂卸货", "vehicle_harvester_required": "需要存活的采集臂和货箱", "vehicle_not_at_factory": "载具需停在所属工厂旁（3 格内）", "vehicle_full_health": "载具完好，无需维修", "vehicle_out_of_range": "请靠近载具至 8m 内", "invalid_vehicle_task": "无效任务", "vehicle_target_invalid": "目标载具不可攻击", "vehicle_part_invalid": "该部件已损毁"}, true)
	messages.merge({"vehicle_no_seat": "载具没有可用驾驶舱", "vehicle_occupied": "驾驶舱已有居民", "vehicle_no_driver": "载具无人驾驶", "resident_driving": "该居民正在驾驶载具，请先下车", "resident_busy": "该居民正在加工工位，请先停工", "gather_cargo_pending": "居民正在采集或搬运，请稍后"}, true)
	for code in preload("res://scripts/vehicle/vehicle_rules.gd").ERRORS: messages[code] = preload("res://scripts/vehicle/vehicle_rules.gd").message(code)
	industry_feedback = "已确认" if error.is_empty() else str(messages.get(error, construction_error_text(error)))

func construction_error_text(error: String) -> String:
	var messages := {
		"backpack_scrap_required": "人物背包需要 4 废料；请先在现场挖掘废墟", "backpack_full": "背包已满，无法接收取消施工的退款",
		"outpost_current_block_required": "只能在人物当前区块放置据点核心", "outpost_other_block_required": "据点核心须放在主星舰以外的区块",
		"outpost_under_construction": "本区块已有你的据点核心正在施工", "asset_exists": "本区块已有你的活动基地",
		"ship_required": "请先部署主星舰", "player_incapacitated": "角色必须存活才能施工", "campaign_required": "据点核心仅用于正式游戏",
		"build_base_occupied": "需避开星舰与据点核心", "asset_owner_required": "只能管理自己的资产", "asset_required": "请先部署星舰或建立据点", "owner_required": "只能管理自己的资产", "insufficient_inventory": "材料不足，需要 4 废料",
		"build_wet_or_steep": "占地含水域、障碍或超过 20° 的坡地，请换位置",
		"build_occupied": "与现有建筑重叠，请留出间距", "build_work_site": "需避开采集点和交付点",
		"build_actor_occupied": "角色在占地内，请移开或换位置", "build_resident_occupied": "居民在占地内，请稍后重试",
		"build_blocks_route": "会阻断居民运输通路，请换位置", "outside_construction_grid": "据点核心与载具工厂须建在现场施工网格内",
		"build_outside_block": "超出本区块边界", "terrain_outside_block": "改造范围超出本区块边界",
		"out_of_range": "距离角色超过 24m", "build_revision_conflict": "建筑状态已变化，请查看最新状态再试",
		"building_not_constructing": "施工已完成或取消，不可重复退款", "busy_or_unavailable": "现场正在同步或操作频繁，请稍后重试",
		"active_session_required": "会话已失效，请重新进入", "building_capacity": "本区块规划记录已达首版上限"}
	return str(messages.get(error, error))

@rpc("authority", "call_remote", "reliable")
func construction_result(deployment: String, request_id: String, error: String) -> void:
	if role != "client" or deployment != generation: return
	if construction_pending == request_id:
		construction_pending = ""
		probe_answers += 1
		probe_error = error
		construction_feedback = "已确认；正在同步场地" if error.is_empty() else "未获批：" + construction_error_text(error)
	print("CONSTRUCTION_RESULT ", JSON.stringify({"request_id": request_id, "error": error}))
