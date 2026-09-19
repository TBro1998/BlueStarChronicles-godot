extends Node3D
class_name NetworkArena
## Local-only two-client lab, deliberately separate from formal block admission.
var peer: ENetMultiplayerPeer
var role := ""
var automated := false
var actors: Array[ArenaActor] = []
var roster: Array[int] = []
var ready_peers: Dictionary = {}
var reports: Dictionary = {}
var running := false
var finished := false
var start_tick := 0
var elapsed := 0.0
var injected := false
var submitted := false
var metrics: Array[Dictionary] = []
var hud: Label
var captured := false
var invalid_origins: Array[Vector3] = []
var invalid_motion := 0.0

func _ready() -> void:
	NetworkEvents.enabled = false
	var args := OS.get_cmdline_user_args()
	if args.size() < 1 or args[0] not in ["server", "client"]:
		_fail("Usage: -- server|client [port] [--auto]; loopback only")
		return
	role = args[0]
	automated = "--auto" in args
	var port := int(args[1]) if args.size() > 1 else 17936
	if port < 1024 or port > 65535:
		_fail("Invalid port")
		return
	_make_world()
	multiplayer.peer_connected.connect(_peer_connected)
	multiplayer.peer_disconnected.connect(func(_id: int):
		if not finished: _fail("Peer disconnected; restart all three lab processes"))
	multiplayer.connection_failed.connect(func(): _fail("Connection failed"))
	multiplayer.server_disconnected.connect(func():
		if not finished: _fail("Server disconnected"))
	peer = ENetMultiplayerPeer.new()
	var error: Error
	if role == "server":
		peer.set_bind_ip("127.0.0.1")
		error = peer.create_server(port, 2)
	else:
		error = peer.create_client("127.0.0.1", port)
	if error != OK:
		_fail(error_string(error))
		return
	multiplayer.multiplayer_peer = peer
	print("ARENA_READY ", role)
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_title("BlueStar | Network Lab | " + role)

func _peer_connected(_id: int) -> void:
	if role == "server" and multiplayer.get_peers().size() == 2:
		var ids: Array[int] = []
		for id in multiplayer.get_peers(): ids.append(id)
		ids.sort()
		configure.rpc(ids)

@rpc("authority", "call_local", "reliable")
func configure(ids: Array[int]) -> void:
	if not actors.is_empty() or ids.size() != 2: return
	roster = ids
	for i in range(2):
		var actor := ArenaActor.new()
		actor.setup(ids[i], i, automated)
		add_child(actor)
		actors.append(actor)
		metrics.append({"max_x": -4.0, "max_y": 0.92, "min_y": 0.92, "interpolated_frames": 0})
	if role == "client": configured.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func configured() -> void:
	var sender := multiplayer.get_remote_sender_id()
	if role != "server" or sender not in roster: return
	ready_peers[sender] = true
	if ready_peers.size() == 2:
		start_clocks.rpc()

@rpc("authority", "call_local", "reliable")
func start_clocks() -> void:
	await NetworkTime.start()
	if role == "client": clock_ready.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func clock_ready() -> void:
	var sender := multiplayer.get_remote_sender_id()
	if role != "server" or sender not in roster: return
	ready_peers[sender] = "clock"
	if ready_peers.values().all(func(v): return v is String):
		begin.rpc(NetworkTime.tick + 60)

@rpc("authority", "call_local", "reliable")
func begin(tick: int) -> void:
	if running: return
	start_tick = tick
	for actor in actors: actor.activate(tick)
	running = true
	print("ARENA_STARTED ", role, " tick=", tick)

func _process(delta: float) -> void:
	if finished: return
	elapsed += delta
	if elapsed > (40.0 if automated else 180.0) and (automated or not running):
		_fail("Timeout waiting for lab clients/verification")
		return
	if not running: return
	var seconds := float(NetworkTime.tick - start_tick) / NetworkTime.tickrate
	for i in range(actors.size()):
		var actor := actors[i]
		if seconds >= 0.0 and seconds < 5.8:
			metrics[i].max_x = maxf(metrics[i].max_x, actor.position.x)
			metrics[i].max_y = maxf(metrics[i].max_y, actor.position.y)
			metrics[i].min_y = minf(metrics[i].min_y, actor.position.y)
			if actor.visual != null and actor.visual.position.distance_to(actor.position) > 0.005:
				metrics[i].interpolated_frames += 1
	if automated and seconds >= 5.8 and seconds < 8.5:
		if invalid_origins.is_empty():
			for actor in actors: invalid_origins.append(actor.position)
		for i in range(actors.size()):
			if not actors[i].position.is_finite():
				_fail("Non-finite body state after malformed input")
				return
			invalid_motion = maxf(invalid_motion, actors[i].position.distance_to(invalid_origins[i]))
	if automated and seconds >= 2.5 and not captured and DisplayServer.get_name() != "headless":
		captured = true
		_capture()
	if hud != null:
		hud.text = "NETWORK LAB  /  %s\nWASD move  |  SPACE jump  |  F8 local error +20m\nServer-owned bodies / client-owned input / static collision only\nTick %d  |  %s" % [role.to_upper(), NetworkTime.tick, "AUTOMATED VERIFICATION" if automated else "MANUAL PLAY"]
	if role == "client":
		var local := actors[roster.find(multiplayer.get_unique_id())]
		if (automated and seconds >= 9.0 and not injected) or (not automated and Input.is_physical_key_pressed(KEY_F8) and not injected):
			local.position.x += 20.0
			injected = true
			print("ARENA_INJECTED +20m")
		if not automated and not Input.is_physical_key_pressed(KEY_F8): injected = false
		if automated and seconds >= 12.0 and not submitted:
			submitted = true
			var result := _report()
			print("ARENA_CLIENT_REPORT ", JSON.stringify(result))
			submit.rpc_id(1, result)
	if automated and role == "server" and reports.size() == 2 and not submitted:
		submitted = true
		_verify_and_finish()

func _capture() -> void:
	await RenderingServer.frame_post_draw
	var folder := "res://.cache/network-arena-visual"
	DirAccess.make_dir_recursive_absolute(folder)
	var error := get_viewport().get_texture().get_image().save_png(folder + "/peer-%d.png" % multiplayer.get_unique_id())
	if error != OK: _fail("Screenshot capture failed")

func _report() -> Dictionary:
	var states: Array[Dictionary] = []
	for i in range(actors.size()):
		var actor := actors[i]
		var record := metrics[i].duplicate()
		record.position = [actor.position.x, actor.position.y, actor.position.z]
		record.last_state = actor.latest_state_tick()
		record.rollback_calls = actor.rollback_calls
		record.input_owner = actor.controls.get_multiplayer_authority()
		record.state_owner = actor.get_multiplayer_authority()
		states.append(record)
	return {"actors": states, "injected": injected, "synced": NetworkTime.is_initial_sync_done(), "invalid_motion": invalid_motion}

@rpc("any_peer", "call_remote", "reliable")
func submit(report: Dictionary) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if role == "server" and sender in roster and not reports.has(sender): reports[sender] = report

func _verify_and_finish() -> void:
	var failures: Array[String] = []
	if invalid_motion > 0.02: failures.append("invalid input moved server body")
	var server_states: Array[Dictionary] = []
	for i in range(2):
		var actor := actors[i]
		var reasons: Array = actor.rejected.values()
		for reason in ["magnitude", "non_finite", "future", "stale"]:
			if reason not in reasons: failures.append("server missing rejection " + reason)
		if actor.wall_contacts == 0: failures.append("server missing wall collision")
		if metrics[i].max_x < 2.0 or metrics[i].max_x > 2.41: failures.append("server wall bounds")
		if metrics[i].max_y < 1.8 or metrics[i].min_y < 0.85: failures.append("server jump/ground")
		server_states.append({"position": [actor.position.x, actor.position.y, actor.position.z], "wall_contacts": actor.wall_contacts, "rejections": actor.rejected.size(), "reasons": ["magnitude" in reasons, "non_finite" in reasons, "future" in reasons, "stale" in reasons], "metrics": metrics[i]})
	for id in reports:
		var report: Dictionary = reports[id]
		if report.get("invalid_motion", 999.0) > 0.02: failures.append("invalid input moved client body")
		if not report.get("injected", false) or not report.get("synced", false): failures.append("client injection/sync")
		var states: Array = report.get("actors", [])
		if states.size() != 2:
			failures.append("missing actor states")
			continue
		for i in range(2):
			var state: Dictionary = states[i]
			var p: Array = state.position
			if Vector3(p[0], p[1], p[2]).distance_to(actors[i].position) > 0.15: failures.append("client state not corrected")
			if state.max_x < 2.0 or state.max_x > 2.41 or state.max_y < 1.8 or state.min_y < 0.85: failures.append("client movement/jump/collision")
			if state.state_owner != 1 or state.input_owner != roster[i]: failures.append("authority split")
			if state.last_state < start_tick + 300: failures.append("state updates stopped")
			if state.interpolated_frames < 10: failures.append("visual interpolation inactive")
			if roster[i] == id and state.rollback_calls < 100: failures.append("local prediction inactive")
	print("ARENA_SERVER_REPORT ", JSON.stringify({"actors": server_states, "clients": reports, "failures": failures}))
	if not failures.is_empty():
		_fail("; ".join(failures))
		return
	complete.rpc()

@rpc("authority", "call_local", "reliable")
func complete() -> void:
	finished = true
	# Keep peers alive until all processes have received the reliable completion.
	NetworkTime.stop()
	await get_tree().create_timer(0.4 if role == "server" else 0.9).timeout
	print("ARENA_PASS ", role)
	peer.close()
	get_tree().quit(0)

func _fail(message: String) -> void:
	finished = true
	push_error("ARENA_FAIL " + message)
	get_tree().quit(1)

func _make_world() -> void:
	_box("Floor", Vector3(0, -0.25, 0), Vector3(24, 0.5, 18), Color("263849"))
	_box("Wall", Vector3(3, 1.5, 0), Vector3(0.5, 3, 12), Color("617587"))
	if DisplayServer.get_name() == "headless": return
	var camera := Camera3D.new()
	camera.position = Vector3(-10, 12, 16)
	add_child(camera)
	camera.look_at(Vector3(-0.5, 0.5, 0))
	camera.current = true
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-55, -30, 0)
	light.light_energy = 1.5
	add_child(light)
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("101d2b")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color("abc9e8")
	settings.ambient_light_energy = 0.65
	environment.environment = settings
	add_child(environment)
	var canvas := CanvasLayer.new()
	add_child(canvas)
	hud = Label.new()
	hud.position = Vector2(24, 24)
	hud.add_theme_font_size_override("font_size", 20)
	hud.text = "NETWORK LAB\nWaiting for one server and two clients..."
	canvas.add_child(hud)

func _box(label: String, center: Vector3, size: Vector3, color: Color) -> void:
	var body := StaticBody3D.new()
	body.name = label
	body.position = center
	body.collision_layer = 1
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	if DisplayServer.get_name() != "headless":
		var mesh := MeshInstance3D.new()
		var cube := BoxMesh.new()
		cube.size = size
		mesh.mesh = cube
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		mesh.material_override = material
		body.add_child(mesh)
	add_child(body)
