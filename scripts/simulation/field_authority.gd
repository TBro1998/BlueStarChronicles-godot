class_name FieldAuthority
extends Node
## Opt-in dedicated-server executor. Stop-and-save; never advance during ambiguous IO.
var session: LifecycleSession
var simulation: FieldSimulation
var writer := ""
var revision := 0
var deadline := 0
var save_due := 0
var busy := true
var nav: FieldTerrainNavigation

func start(owner_session: LifecycleSession) -> bool:
	session = owner_session
	writer = Crypto.new().generate_random_bytes(16).hex_encode()
	var response := await _request("load", {})
	if response.has("error"):
		return false
	var field: Dictionary = response.state.get("field", {})
	var center := Vector2(session.origin.x, session.origin.z)
	if not field.is_empty():
		center = Vector2(field.layout.origin[0], field.layout.origin[1]) + Vector2.ONE * 32.0
	nav = FieldTerrainNavigation.new()
	if not nav.configure(session.loaded.samples, session.loaded.ground, center):
		return false
	var layout := {"origin": [nav.origin.x, nav.origin.y], "source": [nav.source.x, nav.source.y], "depot": [nav.depot.x, nav.depot.y], "terrain": session.world.heightfield}
	if not field.is_empty():
		var saved_layout: Dictionary = field.layout
		if Vector2(saved_layout.origin[0], saved_layout.origin[1]) != nav.origin or Vector2i(saved_layout.source[0], saved_layout.source[1]) != nav.source or Vector2i(saved_layout.depot[0], saved_layout.depot[1]) != nav.depot or saved_layout.terrain != session.world.heightfield:
			return false
	response = await _request("acquire", {"layout": layout})
	if response.has("error"):
		return false
	field = response.state.field
	revision = int(field.revision)
	simulation = FieldSimulation.new()
	simulation.terrain_navigation = nav
	simulation.movement_guard = _can_move
	add_child(simulation)
	var snapshot: Dictionary = field.snapshot
	simulation.stock = int(snapshot.stock)
	simulation.delivered = int(snapshot.delivered)
	simulation.dropped = int(snapshot.dropped)
	for id in snapshot.units:
		var data: Dictionary = snapshot.units[id]
		var position := Vector2(data.position[0], data.position[1])
		var unit := simulation.spawn(Vector2i(position.round()), 0, id)
		if unit == null:
			return false
		unit.cell_position = position
		unit.health = int(data.health)
		unit.cargo = int(data.cargo)
		unit.reserved = data.reserved
		unit.cooldown = float(data.cooldown)
	busy = false
	save_due = Time.get_ticks_msec() + 2000
	print("FIELD_AUTHORITY_READY revision=", revision)
	return true

func _can_move(from: Vector2, to: Vector2) -> bool:
	var at := nav.world_xz(to)
	if not nav.walkable(at):
		return false
	var height := nav.samples.ground_at(at.x, at.y)
	var query := PhysicsRayQueryParameters3D.create(Vector3(at.x, height + 16, at.y), Vector3(at.x, height - 16, at.y), 1)
	var hit := session.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty() or hit.normal.y < cos(deg_to_rad(30.0)):
		return false
	var previous := nav.world_xz(from)
	return absf(hit.position.y - nav.samples.ground_at(previous.x, previous.y)) <= from.distance_to(to) * nav.CELL * nav.MAX_SLOPE + 2.0

func _physics_process(delta: float) -> void:
	if busy or simulation == null or session.finished or not session.state_ready:
		return
	if Time.get_ticks_msec() >= deadline:
		busy = true
		session._fail("Field writer lease expired")
		return
	if Time.get_ticks_msec() >= save_due:
		_save()
		return
	simulation.step(delta)

func snapshot() -> Dictionary:
	var units := {}
	for unit: FieldUnit in simulation.units.values():
		units[unit.unit_id] = {"position": [unit.cell_position.x, unit.cell_position.y], "health": unit.health, "cargo": unit.cargo, "reserved": unit.reserved, "cooldown": unit.cooldown}
	return {"schema": 1, "stock": simulation.stock, "delivered": simulation.delivered, "dropped": simulation.dropped, "units": units}

func _save() -> void:
	busy = true
	var response := await _request("save", {"revision": revision, "snapshot": snapshot()})
	if response.has("error"):
		session._fail("Field checkpoint failed; simulation stopped")
		return
	revision = int(response.state.field.revision)
	save_due = Time.get_ticks_msec() + 2000
	busy = false
	print("FIELD_CHECKPOINT_COMMITTED ", revision)

func _request(action: String, payload: Dictionary) -> Dictionary:
	var body := payload.duplicate(true)
	body.merge({"generation": session.generation, "world": session.world, "writer": writer, "command_id": Crypto.new().generate_random_bytes(16).hex_encode()})
	var started := Time.get_ticks_msec()
	var result: Dictionary = {}
	for attempt in 3:
		result = await BlockHTTP.post(session, session.config.admission_url + "/v1/internal/field/" + action, session.config.server_secret, body, 2.0)
		if session.finished:
			return {"error": "session_finished"}
		if not result.has("error"):
			if action != "load":
				var field: Dictionary = result.get("state", {}).get("field", {})
				if field.get("writer") != writer or field.get("generation") != session.generation:
					return {"error": "writer_fenced"}
				var remaining := float(result.get("lease_remaining_seconds", 0.0))
				deadline = started + int(minf(12.0, remaining - 1.0) * 1000.0)
				if Time.get_ticks_msec() >= deadline:
					return {"error": "lease_expired"}
			return result
		if not BlockHTTP.retryable(result):
			return result
		await get_tree().create_timer(0.5).timeout
	return result
