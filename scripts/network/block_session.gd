extends Node3D
class_name BlockSession
## Explicit deployment of one immutable real-world block. No viewer bypass or offline identity fallback.
##
## The terrain is the 1 m voxel world. Both sides build the same `VoxelWorldNode` from the
## same bundled OSM block and the same archive root, so block ids, collisions and edits are
## shared rather than synchronised: the server generates and collides what the client
## predicts. `GeographicTerrain` is still around for the water solution, the block extent and
## the immutable OSM sampler, but nothing stands on it any more.
##
## Preloaded by path rather than by `class_name`: a const that shadows a global class
## name (`VoxelGenerator`) fails to parse, and the voxel classes are named to read well
## beside the Terrain3D ones.
const VoxelWorldGeneratorScript = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const VoxelWorldStreamScript = preload("res://scripts/world/voxel/voxel_world_stream.gd")
## Grass blades over the voxel surface. Preloaded by path like the voxel scripts, because the
## rules process has no editor class cache.
const GrassFieldScript = preload("res://scripts/world/voxel/grass_field.gd")
## Only the pointer authority writes `mouse_mode`; this script claims and drops it like any
## other scene instead of locking the OS cursor on the first click it happens to see.
const Pointer = preload("res://scripts/player/pointer_authority.gd")

var config: Dictionary
var role := ""
var peer: ENetMultiplayerPeer
var worker := Thread.new()
var loaded: Dictionary
var world: Dictionary
var generation := ""
var origin := Vector3.ZERO
## Actor capsule half height, read from the class that builds the collider so a spawn point
## cannot drift from the shape it places.
const CAPSULE_HALF := preload("res://scripts/network/arena_actor.gd").CAPSULE_HALF
var terrain_ready := false
var state_ready := true
var running := false
var finished := false
var ticket := ""
var roster: Array[int] = []
var players: Dictionary = {}
var pending: Dictionary = {}
var configured_peers: Dictionary = {}
var clock_peers: Dictionary = {}
var actors: Array[BlockActor] = []
var metrics: Array[Dictionary] = []
var reports: Dictionary = {}
var start_tick := 0
var elapsed := 0.0
var heartbeat_busy := false
# Request-start monotonic deadlines prevent HTTP latency from extending authority.
const LEASE_BUDGET_MS := 19000 # Authority grants 20s; keep a 1s safety margin.
var lease_deadline := 0
var heartbeat_due := 0
var heartbeat_backoff := 1000
var admission_degraded := false
var injected := false
var submitted := false
var camera: Camera3D
var camera_yaw := 0.0
var camera_pitch := 0.0
const CAMERA_SENSITIVITY := 0.0025
var solid: VoxelWorldNode
var voxel_generator: VoxelWorldGeneratorScript
var voxel_stream: VoxelWorldStreamScript
## The drawn grass blades over grassland `DIRT` metres. Client only: the authority never renders, and a
## headless run must not build multi-meshes for a camera that does not exist.
var grass: GrassFieldScript = null
## Terrain past the voxel draw radius and around the block, drawn only. Loaded by path in
## `_build_view` (client only) so the dedicated server never needs the script.
var far_terrain: Node3D = null
## How far the camera draws, for the far terrain: a player at the block edge looks 2 km out over
## the ring, one inside looks kilometres across the block. Fog closes before it.
const FAR_VIEW_M := 4000.0
## Metre reads of the live voxel world, shared by the field navigation and every guard that
## needs a ground height. Bound in `_attach_world`, before anything can stand on the world.
var surface: VoxelSurface
## Harvest reads and felling over the same surface. Both ends build it from `surface`, so a
## client and the dedicated server fell the same trees from the same committed counters
## without exchanging a single coordinate. See `voxel_harvest.gd`.
var harvest_layer: VoxelHarvest
var label: Label
var captured := false

func _ready() -> void:
	NetworkEvents.enabled = false
	var args := OS.get_cmdline_user_args()
	if args.size() != 1 and WorldTravel.client_config.is_empty():
		_fail("Expected one private JSON configuration path")
		return
	var parsed: Variant
	if OS.has_feature("dedicated_server") and not OS.get_environment("BSC_BLOCK_ID").is_empty():
		parsed = {"deployment": "docker-private", "role": "server", "host": "0.0.0.0", "port": 17937,
			"admission_url": "http://admission:8767", "server_secret": OS.get_environment("BSC_SERVER_SECRET"), "auto": false}
	elif not WorldTravel.client_config.is_empty():
		parsed = WorldTravel.client_config.duplicate(true)
	else:
		parsed = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	if not parsed is Dictionary:
		_fail("Invalid configuration")
		return
	config = parsed
	# Local, opt-in diagnostics only; never accepted from a network request.
	if OS.get_environment("BSC_PERFORMANCE_PROBE") == "1":
		config.performance_probe = true
		config.network_trace = true
		# A harness opts one client in by creating this file in that client's own
		# user directory; the project and its arguments stay those of a played game.
		if config.get("role", "") == "client" and FileAccess.file_exists("user://probe/enabled"):
			config.probe_commands = true
			config.resident_probe_command = ProjectSettings.globalize_path("user://probe/command.json")
			config.probe_status = ProjectSettings.globalize_path("user://probe/status.json")
	role = config.get("role", "")
	if role not in ["server", "client"] or (role == "server" and not config.has("server_secret")):
		_fail("Invalid role or missing server credentials")
		return
	var docker_private: bool = config.get("deployment", "") == "docker-private" and role == "server" and OS.has_feature("dedicated_server")
	if docker_private:
		if config.get("host") != "0.0.0.0" or config.get("admission_url") != "http://admission:8767":
			_fail("Invalid private Docker deployment")
			return
		set_meta("docker_private_admission", true)
		if not OS.get_environment("BSC_BLOCK_ID").is_empty():
			config.block_id = OS.get_environment("BSC_BLOCK_ID")
			config.world_payload = OS.get_environment("BSC_WORLD_PAYLOAD")
			config.server_secret = OS.get_environment("BSC_SERVER_SECRET")
			config.admission_url += "/b/" + str(config.block_id)
			if OS.get_environment("BSC_ONLINE_RESIDENTS") == "1":
				config.field_simulation = true
				config.online_residents = true
	elif config.get("host", "127.0.0.1") != "127.0.0.1":
		_fail("Loopback deployment required")
		return
	var prepare: Callable = BlockTerrain.prepare
	if config.has("world_payload"):
		var payload: Variant = JSON.parse_string(FileAccess.get_file_as_string(config.world_payload))
		if not payload is Dictionary or not payload.get("terrain") is Dictionary:
			_fail("Invalid prepared block payload")
			return
		var bounds: Array = payload.terrain.snapshot.bbox
		var selection := {"block_id": config.block_id, "longitude": (bounds[0] + bounds[2]) * 0.5, "latitude": (bounds[1] + bounds[3]) * 0.5}
		prepare = BlockTerrain.prepare.bind(selection, payload)
	var error := worker.start(prepare)
	if error != OK: _fail("Terrain worker failed")

func _process(delta: float) -> void:
	if finished: return
	elapsed += delta
	if elapsed > 150.0 and (config.get("auto", false) or not running):
		_fail("Block startup/verification timeout")
		return
	if worker.is_started() and not worker.is_alive():
		loaded = worker.wait_to_finish()
		if loaded.has("error"):
			_fail(str(loaded.error))
			return
		_attach_world()
	if role == "server" and not generation.is_empty():
		_poll_lease()
		if finished: return
	# Voxel data only exists within one viewer radius, so the terrain follows the thing that is
	# looking at it: the local actor when there is one. A server has no camera and no admitted
	# player, so nothing here moves its viewer; `FieldAuthority` places it on the field centre
	# instead, and a second opinion from this loop would drag the streamed area off the field
	# and leave the residents planning on unloaded columns.
	if solid != null and role == "client":
		solid.follow(view_focus())
	if not running: return
	var seconds := float(NetworkTime.tick - start_tick) / NetworkTime.tickrate
	for i in range(actors.size()):
		var actor := actors[i]
		if seconds >= 0.0 and seconds < 5.8:
			metrics[i].max_distance = maxf(metrics[i].max_distance, absf(actor.position.x - origin.x))
			metrics[i].max_height = maxf(metrics[i].max_height, actor.position.y - origin.y)
			if not actor.position.is_finite() or actor.position.y < origin.y - 0.5:
				_fail("Invalid state or fell through real terrain")
				return
			if actor.visual != null and actor.visual.position.distance_to(actor.position) > 0.005:
				metrics[i].interpolated_frames += 1
	if label != null:
		label.text = "SHANGHAI BLOCK / AUTHENTICATED\n%s  |  world + collision verified\nWASD move / SPACE jump / F8 correction\nTick %d  |  %d admitted players" % [world.block_id, NetworkTime.tick, roster.size()]
	if role == "client":
		var local := actors[roster.find(multiplayer.get_unique_id())]
		if camera != null:
			camera.position = local.position + Vector3(0, 1.65, 0)
			camera.rotation = Vector3(camera_pitch, camera_yaw, 0.0)
		if config.get("auto", false):
			if seconds > 2.5 and not captured and camera != null:
				captured = true
				_capture()
			if seconds >= 9.0 and not injected:
				local.position.x += 20.0
				injected = true
				print("BLOCK_INJECTED +20m")
			if seconds >= 12.0 and not submitted:
				submitted = true
				var states: Array[Dictionary] = []
				for i in range(actors.size()):
					var record := metrics[i].duplicate()
					record.position = [actors[i].position.x, actors[i].position.y, actors[i].position.z]
					record.last_state = actors[i].latest_state_tick()
					states.append(record)
				submit.rpc_id(1, {"actors": states, "injected": injected, "world": world})
		else:
			if Input.is_physical_key_pressed(KEY_F8) and not injected:
				local.position.x += 20.0
				injected = true
			elif not Input.is_physical_key_pressed(KEY_F8): injected = false
	elif config.get("auto", false) and reports.size() == 2 and not submitted:
		submitted = true
		_verify()

func _attach_world() -> void:
	# The terrain worker only finishes once, but a session that reloads (`loaded` replaced
	# by a later attach) must not build a second voxel node over the first.
	if surface != null: return
	world = loaded.world
	origin = loaded.origin
	if not await _build_voxel_world():
		return
	if DisplayServer.get_name() != "headless":
		_build_view()
	if finished: return
	# Meshing, collision generation and archive loading all happen on streaming threads, so
	# the spawn is only ready once three separate probes actually hit blocks. A frame count
	# cannot stand in for this: at 1 m resolution an unloaded neighbourhood looks exactly
	# like a hole.
	if not await _await_spawn_ready():
		_fail("Spawn collision not ready")
		return
	terrain_ready = true
	print("BLOCK_TERRAIN_READY ", role, " revision=", world.heightfield, " voxel_bbox=", solid.get_voxel_bounds())
	if role == "server": await _start_server()
	else: await _authenticate()

## Build the voxel terrain both sides run. The client renders it and predicts against it;
## the server collides it and answers edits from it. `GeographicTerrain`'s own heightmap
## collision is deliberately *not* added: two colliders for one surface means the actor
## falls through the one that was not updated.
func _build_voxel_world() -> bool:
	voxel_generator = VoxelWorldGeneratorScript.new()
	if voxel_generator.configure(loaded.samples) != OK:
		_fail("Voxel generator rejected the block")
		return false
	voxel_stream = VoxelWorldStreamScript.new()
	# One archive per block, shared by both sides on disk. The archive only holds diffs
	# from the generator, so an untouched world costs no files at all.
	if voxel_stream.configure(VoxelWorldStreamScript.directory_for(str(world.block_id)),
			str(world.block_id), voxel_generator) != OK:
		_fail("Voxel archive unavailable")
		return false
	solid = VoxelWorldNode.new()
	solid.name = "VoxelWorld"
	# Distinguishes standable terrain for the build preflight and the actor guard.
	solid.add_to_group("planning_ground")
	var configured := solid.configure(voxel_stream, VoxelWorldNode.bounds_for(loaded.samples),
		voxel_generator)
	if configured != OK:
		_fail("Voxel terrain configuration failed: " + error_string(configured))
		return false
	add_child(solid)
	solid.follow(origin)
	surface = VoxelSurface.new()
	surface.bind(solid, loaded.samples)
	harvest_layer = VoxelHarvest.new(surface)
	print("BLOCK_VOXEL_WORLD ready=", role, " bounds=", solid.get_voxel_bounds(), " mesh=",
		solid.get_mesh_block_size())
	return true

## Where one actor's body goes for a spawn slot. `origin` holds the *surface top* of the
## chosen patch, so the capsule centre is one half height above it. Both the peer's initial
## state and the barrier baseline call this, which is what keeps two players from spawning
## half a metre apart in height on an uneven patch.
func spawn_point(index: int, slots: int) -> Vector3:
	return origin + Vector3(0.0, CAPSULE_HALF, float(slots) * 2.0 * (float(index) - (float(slots) - 1.0) * 0.5))

## Wait until a physics collider actually exists under the spawn points. Voxel data arriving
## is not the same thing: meshing and collision shape generation run on streaming threads and
## finish later, so `covers()` and `height_at()` both answer "yes" while the space is still
## empty. An actor created into that gap falls freely — one session reached y = -54541,
## seven hundred metres below the world floor, without ever touching ground.
##
## Bounded: a world that never collides is a failure, not something to wait out.
func _await_spawn_ready() -> bool:
	var probes := spawn_probes()
	var space := get_world_3d().direct_space_state
	for attempt in 240:
		await get_tree().physics_frame
		var ready := true
		for point in probes:
			# Streaming: the column has a block top and a collider under it.
			if not solid.covers(point) or not is_finite(surface.height_at(point.x, point.z)):
				ready = false
				break
			# Physics: a real ray must land on the block top, not pass through the air where
			# a collider is still being built. Only the downward face counts, so a probe
			# beside a cliff does not accept the wall.
			var from := Vector3(point.x, point.y + 4.0, point.z)
			var query := PhysicsRayQueryParameters3D.create(from, Vector3(point.x, point.y - 2.0, point.z))
			query.collision_mask = 1
			var hit := space.intersect_ray(query)
			if hit.is_empty() or (hit.normal as Vector3).y < 0.7:
				ready = false
				break
		if ready:
			for _frame in range(3): await get_tree().physics_frame
			return true
		# A physics-frame loop starves on a headless server with no rendering; yield a
		# process frame as well so the streaming threads can be scheduled.
		if attempt % 8 == 7: await get_tree().process_frame
	return false

## Columns every spawn slot stands on. Read by the readiness wait and reported on failure, so
## a spawn that never arrives names the ground it never found instead of only the timeout.
func spawn_probes() -> Array[Vector3]:
	var points: Array[Vector3] = []
	for i in range(2):
		var at := spawn_point(i, 2)
		points.append(Vector3(at.x, origin.y, at.z))
	points.append(Vector3(origin.x + 12.0, origin.y, origin.z))
	return points

func _register_deployment() -> Dictionary:
	var body := {"world": world, "ready": terrain_ready and state_ready}
	var allocation := OS.get_environment("BSC_ALLOCATION")
	if not allocation.is_empty():
		body["allocation"] = allocation
		body["boot_id"] = Crypto.new().generate_random_bytes(16).hex_encode()
	for attempt in range(30):
		var started := Time.get_ticks_msec()
		var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/register", config.server_secret, body, 2.0)
		if not result.has("error"):
			_confirm_lease(started)
			return result
		if allocation.is_empty() or (result.get("error") != "world_not_ready" and not BlockHTTP.retryable(result)): return result
		await get_tree().create_timer(1.0).timeout
	return {"error": "registration_timeout"}

func _start_server() -> void:
	peer = ENetMultiplayerPeer.new()
	peer.set_bind_ip(config.get("host", "127.0.0.1"))
	if peer.create_server(int(config.port), 8) != OK:
		_fail("ENet bind failed")
		return
	peer.host.compress(ENetConnection.COMPRESS_RANGE_CODER)
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_connected.connect(func(id: int):
		pending[id] = "waiting"
		_admission_deadline(id))
	multiplayer.peer_disconnected.connect(_disconnected)
	var result := await _register_deployment()
	if result.has("error"):
		_fail("Registration rejected: " + str(result.error))
		return
	generation = result.generation
	print("BLOCK_SERVER_REGISTERED ", JSON.stringify(world))

func _authenticate() -> void:
	var client = Nakama.create_client(config.get("nakama_key", "defaultkey"), "127.0.0.1", int(config.get("nakama_port", 7350)), "http", 8, NakamaLogger.LOG_LEVEL.WARNING)
	var session = await client.authenticate_device_async(str(config.device_id), null, true)
	if session == null or not session.valid:
		_fail("Nakama authentication failed; no offline fallback")
		return
	var result: Dictionary
	for _attempt in range(90):
		result = await BlockHTTP.post(self, config.admission_url + "/v1/admissions", session.token, {"block_id": world.block_id, "world": world})
		if result.get("error", "") != "world_not_ready": break
		await get_tree().create_timer(1.0).timeout
	if result.has("error"):
		_fail("Admission issuance rejected: " + str(result.error))
		return
	ticket = result.ticket
	generation = result.generation
	peer = ENetMultiplayerPeer.new()
	multiplayer.connected_to_server.connect(_claim)
	multiplayer.connection_failed.connect(func(): _fail("ENet connection failed"))
	multiplayer.server_disconnected.connect(func():
		_trace("transport_server_disconnected", {"cause": "unknown_enet_signal"})
		if not finished: _fail("Server disconnected"))
	if result.host != "127.0.0.1" or peer.create_client(result.host, int(result.port)) != OK:
		_fail("Invalid route")
		return
	peer.host.compress(ENetConnection.COMPRESS_RANGE_CODER)
	multiplayer.multiplayer_peer = peer

func _trace(event: String, details: Dictionary = {}) -> void:
	# Never include tickets, credentials, or HTTP bodies in diagnostic records.
	var record := {"event": event, "unix_ms": int(Time.get_unix_time_from_system() * 1000),
		"mono_ms": Time.get_ticks_msec(), "role": role, "generation": generation,
		"running": running, "lease_remaining_ms": lease_deadline - Time.get_ticks_msec() if role == "server" else null}
	record.merge(details)
	print("NETWORK_TRACE ", JSON.stringify(record))

func _input(event: InputEvent) -> void:
	# Standalone block deployment only: the resident session builds its own controller on top
	# of this scene, where two scripts fighting over one OS pointer is the bug to avoid.
	if role != "client":
		return
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			# Clicking a panel is not a request to lock the cursor. The authority also refuses
			# while the window is unfocused, so a click that lands on another application ends
			# here instead of capturing from behind it.
			if get_viewport().gui_get_hovered_control() != null: return
			Pointer.resolve(get_tree()).acquire(self)
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		Pointer.resolve(get_tree()).release(self)
	elif event is InputEventMouseMotion and Pointer.resolve(get_tree()).held_by(self) \
			and Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size).has_point(event.position):
		camera_yaw -= event.relative.x * CAMERA_SENSITIVITY
		camera_pitch = clampf(camera_pitch - event.relative.y * CAMERA_SENSITIVITY, deg_to_rad(-80), deg_to_rad(80))
		if camera != null:
			camera.rotation = Vector3(camera_pitch, camera_yaw, 0.0)

func _claim() -> void:
	_trace("transport_connected")
	var declared_world := world.duplicate(true)
	var ready := terrain_ready
	if config.get("fault", "") == "version": declared_world.collision = "0".repeat(64)
	if config.get("fault", "") == "not_ready": ready = false
	if config.get("fault", "") == "ticket": ticket = "x".repeat(43)
	admit.rpc_id(1, ticket, generation, declared_world, ready)
	ticket = ""

func _admission_deadline(id: int) -> void:
	await get_tree().create_timer(12.0).timeout
	if not finished and pending.has(id): _reject(id, "admission_timeout")

@rpc("any_peer", "call_remote", "reliable")
func admit(credential: String, session_generation: String, declared_world: Dictionary, ready: bool) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or pending.get(id) != "waiting": return
	pending[id] = "redeeming"
	if running or not terrain_ready or not ready:
		_reject(id, "collision_not_ready")
		return
	if declared_world != world or session_generation != generation:
		_reject(id, "world_or_generation_mismatch")
		return
	var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/redeem", config.server_secret, {"ticket": credential, "generation": generation, "world": declared_world, "ready": ready, "peer": id})
	if finished or id not in multiplayer.get_peers(): return
	if result.has("error"):
		_reject(id, str(result.error))
		return
	pending.erase(id)
	players[id] = result.player_id
	print("BLOCK_ADMITTED peer=", id)
	if players.size() == 2:
		var ids: Array[int] = []
		for key in players: ids.append(key)
		ids.sort()
		# No broadcast to unauthenticated transport peers.
		for target in ids: configure.rpc_id(target, ids, generation, world)
		configure(ids, generation, world)

func _reject(id: int, reason: String) -> void:
	_trace("active_reject", {"peer": id, "reason": reason})
	pending.erase(id)
	denied.rpc_id(id, reason)
	print("BLOCK_REJECTED ", reason, " actors=", actors.size(), " running=", running)
	await get_tree().create_timer(0.25).timeout
	if id in multiplayer.get_peers(): peer.disconnect_peer(id)

@rpc("authority", "call_remote", "reliable")
func denied(reason: String) -> void:
	var expected := {"version": "world_or_generation_mismatch", "not_ready": "collision_not_ready", "ticket": "ticket_invalid_or_expired"}
	if expected.get(config.get("fault", ""), "") == reason and actors.is_empty() and not running:
		finished = true
		print("BLOCK_DENIAL_PASS ", reason)
		get_tree().quit(0)
	else: _fail("Admission denied: " + reason)

func _disconnected(id: int) -> void:
	pending.erase(id)
	if players.has(id) and not finished:
		_fail("Admitted player disconnected; restart deployment (rejoin not implemented)")

@rpc("authority", "call_remote", "reliable")
func configure(ids: Array[int], expected_generation: String, expected_world: Dictionary) -> void:
	if running or not actors.is_empty(): return
	if not terrain_ready or world != expected_world or generation != expected_generation or ids.size() != 2:
		_fail("Pre-simulation version gate failed")
		return
	roster = ids
	for i in range(2):
		var actor := BlockActor.new()
		actor.setup(ids[i], i, config.get("auto", false))
		actor.ground = loaded.ground
		actor.surface = surface
		actor.position = spawn_point(i, 2)
		add_child(actor)
		if role == "server" and solid != null: solid.attach_viewer(actor)
		actors.append(actor)
		metrics.append({"max_distance": 0.0, "max_height": 0.0, "interpolated_frames": 0})
	if role == "client": configured.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func configured() -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or id not in roster or configured_peers.has(id): return
	configured_peers[id] = true
	if configured_peers.size() == 2:
		for target in roster: start_clock.rpc_id(target)
		start_clock()

@rpc("authority", "call_remote", "reliable")
func start_clock() -> void:
	await NetworkTime.start()
	if role == "client": clock_ready.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func clock_ready() -> void:
	var id := multiplayer.get_remote_sender_id()
	if role != "server" or id not in roster or clock_peers.has(id): return
	clock_peers[id] = true
	if clock_peers.size() == 2:
		var tick := NetworkTime.tick + 60
		for target in roster: begin.rpc_id(target, tick)
		begin(tick)

@rpc("authority", "call_remote", "reliable")
func begin(tick: int) -> void:
	if running or not terrain_ready or actors.size() != 2: return
	start_tick = tick
	for actor in actors:
		actor.activate(tick)
		# Both synchronizers additionally restrict visibility to admitted roster peers.
		actor.sync.visibility_filter.add_visibility_filter(func(id: int): return id in roster or id == 1)
		actor.sync.visibility_filter.update_visibility()
		var remote := actor.get_node("RemoteState") as StateSynchronizer
		remote.visibility_filter.add_visibility_filter(func(id: int): return id in roster or id == 1)
		remote.visibility_filter.update_visibility()
	running = true
	print("BLOCK_STARTED ", role)

func _confirm_lease(request_started: int) -> void:
	lease_deadline = request_started + LEASE_BUDGET_MS
	heartbeat_due = request_started + 5000
	heartbeat_backoff = 1000
	_trace("lease_confirmed", {"request_ms": request_started, "latency_ms": Time.get_ticks_msec() - request_started})
	if admission_degraded: print("ADMISSION_RECOVERED")
	admission_degraded = false
	if get_meta("docker_private_admission", false) and state_ready:
		var health := FileAccess.open("/tmp/block-health", FileAccess.WRITE)
		if health != null: health.store_string(str(int(Time.get_unix_time_from_system())))

func _poll_lease() -> void:
	var now := Time.get_ticks_msec()
	if now >= lease_deadline:
		_fail("Admission lease lost: confirmation deadline exceeded")
		return
	if not heartbeat_busy and now >= heartbeat_due: _heartbeat()

func _heartbeat() -> void:
	heartbeat_busy = true
	var started := Time.get_ticks_msec()
	var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/heartbeat", config.server_secret, {"generation": generation, "ready": terrain_ready and state_ready}, 2.0)
	heartbeat_busy = false
	if finished: return
	if Time.get_ticks_msec() >= lease_deadline:
		_fail("Admission lease lost: late heartbeat")
		return
	if result.has("error"):
		if not BlockHTTP.retryable(result):
			_fail("Admission lease lost: " + str(result.error))
			return
		if not admission_degraded: print("ADMISSION_DEGRADED")
		admission_degraded = true
		_trace("lease_retry", {"reason": str(result.error), "backoff_ms": heartbeat_backoff})
		heartbeat_due = Time.get_ticks_msec() + heartbeat_backoff
		heartbeat_backoff = mini(heartbeat_backoff * 2, 4000)
		return
	if result.get("ok") != true:
		_fail("Admission lease lost: invalid heartbeat response")
		return
	_confirm_lease(started)

# Retry an identical final-state release after an ambiguous HTTP response.
# LifecycleSession separately retries redemption bound to the exact ticket + peer.
func _release_session(body: Dictionary) -> Dictionary:
	var backoff := 1.0
	var release_deadline := Time.get_ticks_msec() + LEASE_BUDGET_MS
	while not finished and Time.get_ticks_msec() < mini(lease_deadline, release_deadline):
		var result := await BlockHTTP.post(self, config.admission_url + "/v1/internal/release", config.server_secret, body, 2.0)
		if not result.has("error") or not BlockHTTP.retryable(result): return result
		await get_tree().create_timer(backoff).timeout
		backoff = minf(backoff * 2.0, 4.0)
	return {"error": "lease_expired"}

@rpc("any_peer", "call_remote", "reliable")
func submit(report: Dictionary) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role == "server" and id in roster and not reports.has(id): reports[id] = report

func _verify() -> void:
	var failures: Array[String] = []
	for id in reports:
		var report: Dictionary = reports[id]
		if report.get("world") != world or not report.get("injected", false): failures.append("identity/version/injection")
		var states: Array = report.get("actors", [])
		if states.size() != 2:
			failures.append("missing actors")
			continue
		for i in range(2):
			var state: Dictionary = states[i]
			var p: Array = state.position
			if Vector3(p[0], p[1], p[2]).distance_to(actors[i].position) > 0.2: failures.append("position correction")
			if state.max_distance < 5.0 or state.max_height < 0.6: failures.append("movement/jump")
			if state.interpolated_frames < 10 or state.last_state < start_tick + 300: failures.append("sync/interpolation")
	for i in range(2):
		if metrics[i].max_distance < 5.0 or metrics[i].max_height < 0.6: failures.append("server movement/jump")
	print("BLOCK_REPORT ", JSON.stringify({"world": world, "server_metrics": metrics, "clients": reports, "failures": failures}))
	if not failures.is_empty():
		_fail("; ".join(failures))
		return
	for id in roster: complete.rpc_id(id)
	complete()

@rpc("authority", "call_remote", "reliable")
func complete() -> void:
	finished = true
	NetworkTime.stop()
	await get_tree().create_timer(0.4 if role == "server" else 0.9).timeout
	print("BLOCK_PASS ", role)
	peer.close()
	get_tree().quit(0)

func _fail(message: String) -> void:
	if finished: return
	_trace("failure", {"reason": message})
	if get_meta("docker_private_admission", false): DirAccess.remove_absolute("/tmp/block-health")
	finished = true
	NetworkTime.stop()
	push_error("BLOCK_FAIL " + message)
	get_tree().quit(1)

func _exit_tree() -> void:
	if worker.is_started(): worker.wait_to_finish()
	# A scene that exits while holding the capture would hand the next one a locked cursor.
	Pointer.resolve(get_tree()).release(self)

func _capture() -> void:
	await RenderingServer.frame_post_draw
	DirAccess.make_dir_recursive_absolute("res://.cache/block-network")
	get_viewport().get_texture().get_image().save_png("res://.cache/block-network/peer-%d.png" % multiplayer.get_unique_id())

## Streaming centre for presentation layers: the local actor, not the offset top-down camera.
func view_focus() -> Vector3:
	var index := roster.find(multiplayer.get_unique_id())
	if index >= 0 and index < actors.size() and actors[index] != null: return actors[index].position
	return camera.global_position if camera != null else origin

func _build_view() -> void:
	# The terrain node itself is already attached and streaming; the view only adds the camera
	# that drives it. Trees, crops and wrecks are blocks, so there is no separate vegetation or
	# rubble layer to dress the ground with: the mesher draws them, and a felled tree disappears
	# because its voxels were cleared, not because a MultiMesh instance was scaled to zero.
	#
	# Grass is the one exception, and it is a surface rather than an object: `GRASS` is still the
	# block a player digs, and the blades standing on it are drawn. `GRASS_TUFT` is the modelled
	# clump a player actually cuts, which is why the two never disagree about what was harvested.
	# Water is drawn by its own blocks (`VoxelBlockyModelFluid`), because water that flows cannot be
	# a precomputed plane. `loaded.water` is still built: the generator's water columns come from
	# the same solution, and drawing the plane as well would put two surfaces at one depth.
	if surface != null:
		grass = GrassFieldScript.new()
		grass.surface = surface
		grass.focus = view_focus
		add_child(grass)
	if surface != null:
		far_terrain = load("res://scripts/world/far_terrain.gd").new()
		far_terrain.name = "FarTerrain"
		far_terrain.centre = func() -> Vector3: return solid.follow_point
		add_child(far_terrain)
		far_terrain.start(loaded.samples, loaded.get("surroundings", {}))
		if not far_terrain.ring_issue.is_empty():
			print("BLOCK_FAR_TERRAIN block only: ", far_terrain.ring_issue)
	camera = Camera3D.new()
	camera.position = origin + Vector3(0, 1.65, 0)
	camera.rotation = Vector3.ZERO
	camera.far = FAR_VIEW_M
	add_child(camera)
	camera.current = true
	solid.follow(camera.position)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -25, 0)
	sun.light_energy = 1.3
	add_child(sun)
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("aac9db")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color.WHITE
	settings.ambient_light_energy = 0.65
	# Depth fog into the sky colour, so the far terrain fades out instead of ending in a line.
	# It starts past the voxel draw radius: the near field a player works in stays clear.
	settings.fog_enabled = true
	settings.fog_mode = Environment.FOG_MODE_DEPTH
	settings.fog_light_color = settings.background_color
	settings.fog_density = 1.0
	settings.fog_depth_begin = 400.0
	settings.fog_depth_end = FAR_VIEW_M * 0.95
	settings.fog_depth_curve = 1.6
	environment.environment = settings
	add_child(environment)
	var canvas := CanvasLayer.new()
	add_child(canvas)
	label = Label.new()
	label.position = Vector2(20, 20)
	label.add_theme_font_size_override("font_size", 20)
	label.add_theme_color_override("font_shadow_color", Color.BLACK)
	label.add_theme_constant_override("shadow_offset_x", 2)
	label.add_theme_constant_override("shadow_offset_y", 2)
	label.text = "SHANGHAI BLOCK / Verifying collision and Nakama admission..."
	canvas.add_child(label)
