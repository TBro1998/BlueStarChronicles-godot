extends BlockSession
class_name LifecycleSession
## Membership changes use a bounded stop/snapshot/rebuild barrier, not seamless hot-join.
var members: Dictionary = {} # peer -> {player_id, epoch}
var saved: Dictionary = {} # stable player UUID -> authoritative snapshot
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

func _process(delta: float) -> void:
	if finished: return
	elapsed += delta
	if elapsed > 180.0 and config.get("auto", false):
		_fail("Lifecycle timeout")
		return
	if worker.is_started() and not worker.is_alive():
		loaded = worker.wait_to_finish()
		if loaded.has("error"): _fail(str(loaded.error))
		else: _attach_world()
	if role == "server" and not generation.is_empty():
		heartbeat_elapsed += delta
		if heartbeat_elapsed >= 5.0 and not heartbeat_busy:
			heartbeat_elapsed = 0.0
			_heartbeat()
		if phase not in ["idle", "running"] and Time.get_ticks_msec() - phase_started > 15000:
			_fail("Baseline barrier timed out; fail closed")
			return
		if not membership_busy and phase in ["idle", "running"] and not requests.is_empty():
			_change_membership()
	if not running: return
	active_seconds += delta
	if camera != null and own_id in actor_ids:
		var actor := actors[actor_ids.find(own_id)]
		camera.position = actor.position + Vector3(-9, 9, 13)
		camera.look_at(actor.position)
	if label != null:
		label.text = "SHANGHAI / LIFECYCLE\nPlayers %d  |  baseline %d  |  session %d\nWASD / SPACE  |  membership changes briefly pause simulation" % [members.size(), barrier, own_epoch]
	if role == "client" and config.get("auto", false) and active_seconds > 6.5 and not proof_sent:
		proof_sent = true
		var local := actors[actor_ids.find(own_id)]
		var point := local.position
		proof.rpc_id(1, barrier, own_epoch, own_id, point, local.latest_state_tick(), actors.size())

func _start_server() -> void:
	peer = ENetMultiplayerPeer.new()
	peer.set_bind_ip("127.0.0.1")
	if peer.create_server(int(config.port), 8) != OK:
		_fail("ENet bind failed")
		return
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_connected.connect(func(id: int):
		pending[id] = "waiting"
		_admission_deadline(id))
	multiplayer.peer_disconnected.connect(_disconnected)
	var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/register", config.server_secret, {"world": world, "ready": terrain_ready})
	if result.has("error"):
		_fail("Registration rejected")
		return
	generation = result.generation
	print("LIFE_REGISTERED")

@rpc("any_peer", "call_remote", "reliable")
func admit(credential: String, session_generation: String, declared_world: Dictionary, ready: bool) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or pending.get(id) != "waiting": return
	if not terrain_ready or not ready or declared_world != world or session_generation != generation:
		_reject(id, "world_or_generation_mismatch")
		return
	pending[id] = "queued"
	requests.append({"kind": "join", "peer": id, "ticket": credential})

func _disconnected(id: int) -> void:
	pending.erase(id)
	# Revoke authority immediately, before any asynchronous release or barrier work.
	if members.has(id):
		for actor in actors:
			if actor.controls.get_multiplayer_authority() == id:
				actor.controls.set_multiplayer_authority(1)
				actor.controls.direction = Vector2.ZERO
				actor.controls.jump = false
				actor.velocity = Vector3.ZERO
				actor.sync.process_settings()
		requests.append({"kind": "leave", "peer": id})
		if phase not in ["idle", "running"]:
			# Cannot finish a barrier whose participant disappeared; rebuild from server state.
			phase = "running"
			membership_busy = false

func _remember() -> void:
	for i in range(actors.size()):
		var actor := actors[i]
		saved[actor_ids[i]] = {"position": actor.position, "velocity": actor.velocity, "jump_held": actor.jump_held, "last_command_tick": actor.last_command_tick}
		print("LIFE_SAVED ", JSON.stringify({"player": actor_ids[i], "position": [actor.position.x, actor.position.y, actor.position.z], "barrier": barrier}))

func _change_membership() -> void:
	membership_busy = true
	var change: Dictionary = requests.pop_front()
	var id: int = change.peer
	if change.kind == "join":
		if id not in multiplayer.get_peers():
			membership_busy = false
			return
		var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/redeem", config.server_secret, {"ticket": change.ticket, "generation": generation, "world": world, "ready": true, "peer": id})
		if result.has("error"):
			_reject(id, str(result.error))
			membership_busy = false
			return
		members[id] = {"player_id": result.player_id, "epoch": int(result.epoch)}
		pending.erase(id)
		if id not in multiplayer.get_peers(): requests.append({"kind": "leave", "peer": id})
		print("LIFE_ADMITTED ", JSON.stringify({"peer": id, "player": result.player_id, "epoch": result.epoch}))
	else:
		if not members.has(id):
			membership_busy = false
			return
		var member: Dictionary = members[id]
		var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/release", config.server_secret, {"generation": generation, "player_id": member.player_id, "peer": id, "epoch": member.epoch})
		if result.has("error"):
			_fail("Session release failed")
			return
		members.erase(id)
		print("LIFE_RELEASED ", JSON.stringify({"player": member.player_id, "epoch": member.epoch}))
	_remember()
	barrier += 1
	phase = "freezing"
	phase_started = Time.get_ticks_msec()
	acks.clear()
	running = false
	NetworkTime.stop()
	for target in members:
		if target in multiplayer.get_peers(): freeze.rpc_id(target, barrier, generation, world)
	if members.is_empty():
		_clear_actors()
		phase = "idle"
		membership_busy = false
		print("LIFE_EMPTY_READY")

@rpc("authority", "call_remote", "reliable")
func freeze(number: int, deployment: String, expected_world: Dictionary) -> void:
	if number <= barrier or deployment != generation or expected_world != world or not terrain_ready: return
	barrier = number
	running = false
	NetworkTime.stop()
	phase = "freezing"
	# Drain packets for the previous node paths while clocks are stopped.
	await get_tree().create_timer(0.3).timeout
	if number != barrier: return
	frozen.rpc_id(1, number)

@rpc("any_peer", "call_remote", "reliable")
func frozen(number: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or phase != "freezing" or number != barrier or not members.has(id): return
	acks[id] = true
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
			saved[player] = {"position": origin + Vector3(0, 0, saved.size() * 4 - 2), "velocity": Vector3.ZERO, "jump_held": false, "last_command_tick": -1}
		baseline.append({"player_id": player, "peer": target, "epoch": member.epoch, "state": saved[player]})
	for target in members: install_baseline.rpc_id(target, barrier, baseline)
	_install(baseline)

func _clear_actors() -> void:
	for actor in actors:
		remove_child(actor)
		actor.queue_free()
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
		# Node path epoch rejects late old-session RPCs; stable UUID identifies domain entity.
		actor.name = "Entity_" + str(entry.player_id).replace("-", "") + "_b%d" % barrier
		actor.ground = loaded.ground
		actor.position = entry.state.position
		actor.velocity = entry.state.velocity
		actor.jump_held = entry.state.jump_held
		# New network clock starts at zero; never reuse old input history/tick sequence.
		actor.last_command_tick = -1
		add_child(actor)
		actors.append(actor)
		actor_ids.append(entry.player_id)
		if owner == multiplayer.get_unique_id():
			own_id = entry.player_id
			own_epoch = int(entry.epoch)
		print("LIFE_BASELINE ", JSON.stringify({"player": entry.player_id, "epoch": entry.epoch, "position": [actor.position.x, actor.position.y, actor.position.z], "barrier": barrier}))

@rpc("authority", "call_remote", "reliable")
func install_baseline(number: int, baseline: Array[Dictionary]) -> void:
	if phase != "freezing" or number != barrier or baseline.is_empty(): return
	phase = "installing"
	_install(baseline)
	baseline_ready.rpc_id(1, barrier, own_epoch)

@rpc("any_peer", "call_remote", "reliable")
func baseline_ready(number: int, epoch: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server": return
	if phase != "installing" or number != barrier or not members.has(id) or members[id].epoch != epoch:
		print("LIFE_STALE_ACK_REJECTED")
		return
	acks[id] = true
	if acks.size() != members.size(): return
	phase = "clocks"
	acks.clear()
	NetworkTime.start()
	for target in members: sync_clock.rpc_id(target, barrier)

@rpc("authority", "call_remote", "reliable")
func sync_clock(number: int) -> void:
	if number != barrier or phase != "installing": return
	phase = "clocks"
	await NetworkTime.start()
	clock_ack.rpc_id(1, barrier, own_epoch)

@rpc("any_peer", "call_remote", "reliable")
func clock_ack(number: int, epoch: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or phase != "clocks" or number != barrier or not members.has(id) or members[id].epoch != epoch: return
	acks[id] = true
	if acks.size() != members.size(): return
	var tick := NetworkTime.tick + 30
	for target in members: resume_simulation.rpc_id(target, barrier, tick)
	resume_simulation(barrier, tick)

@rpc("authority", "call_remote", "reliable")
func resume_simulation(number: int, tick: int) -> void:
	if number != barrier or phase != "clocks": return
	start_tick = tick
	for actor in actors:
		actor.activate(tick)
		actor.sync.visibility_filter.add_visibility_filter(func(id: int): return id in roster or id == 1)
		actor.sync.visibility_filter.update_visibility()
		var remote := actor.get_node("RemoteState") as StateSynchronizer
		remote.visibility_filter.add_visibility_filter(func(id: int): return id in roster or id == 1)
		remote.visibility_filter.update_visibility()
	phase = "running"
	running = true
	membership_busy = false
	active_seconds = 0.0
	proof_sent = false
	resumed_once = true
	print("LIFE_RUNNING ", JSON.stringify({"role": role, "players": actors.size(), "barrier": barrier, "epoch": own_epoch}))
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
