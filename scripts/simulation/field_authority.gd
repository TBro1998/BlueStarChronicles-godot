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
var committed: Dictionary = {}
var task_queue: Array[Dictionary] = []
var view_due := 0
var view_sequence := 0

func start(owner_session: LifecycleSession) -> bool:
	session = owner_session
	writer = Crypto.new().generate_random_bytes(16).hex_encode()
	var response := await _request("load", {})
	if response.has("error"):
		return false
	var field: Dictionary = response.state.get("field", {})
	if session.config.get("online_residents", false) and field.is_empty():
		var eligible := false
		for resident: Dictionary in response.state.residents.values():
			if resident.work == null or resident.work == "gather_scrap": eligible = true
		if response.state.owner == null or not eligible:
			committed = response.state
			busy = false
			save_due = Time.get_ticks_msec() + 2000
			print("FIELD_WAITING_FOR_COLONY")
			return true
	var creating: bool = field.is_empty() and not response.state.has("dormant_field")
	var dormant: Dictionary = response.state.get("dormant_field", {})
	var placement: Dictionary = field if not field.is_empty() else dormant
	var center := Vector2(session.origin.x, session.origin.z)
	if not placement.is_empty():
		center = Vector2(placement.layout.origin[0], placement.layout.origin[1]) + Vector2.ONE * 32.0
	nav = FieldTerrainNavigation.new()
	if not nav.configure(session.loaded.samples, session.loaded.ground, center):
		return false
	var layout := {"origin": [nav.origin.x, nav.origin.y], "source": [nav.source.x, nav.source.y], "depot": [nav.depot.x, nav.depot.y], "terrain": session.world.heightfield}
	if not placement.is_empty():
		var saved_layout: Dictionary = placement.layout
		if Vector2(saved_layout.origin[0], saved_layout.origin[1]) != nav.origin or Vector2i(saved_layout.source[0], saved_layout.source[1]) != nav.source or Vector2i(saved_layout.depot[0], saved_layout.depot[1]) != nav.depot or saved_layout.terrain != session.world.heightfield:
			return false
	response = await _request("acquire", {"layout": layout, "online": session.config.get("online_residents", false)})
	if response.has("error"):
		return false
	field = response.state.field
	revision = int(field.revision)
	simulation = FieldSimulation.new()
	simulation.terrain_navigation = nav
	simulation.movement_guard = _can_move
	add_child(simulation)
	var snapshot: Dictionary = field.snapshot
	var occupied := {}
	simulation.stock = int(snapshot.stock)
	simulation.delivered = int(snapshot.delivered)
	simulation.dropped = int(snapshot.dropped)
	for id in snapshot.units:
		var data: Dictionary = snapshot.units[id]
		var position := Vector2(data.position[0], data.position[1])
		if creating and field.get("online", false) and response.state.residents[id].work == null:
			# Distinct nearby idle stations; selected by authority, never client cosmetics.
			for offset in [Vector2i.ZERO, Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]:
				var cell: Vector2i = nav.source + offset
				if occupied.has(cell) or not nav.grid.is_in_boundsv(cell) or nav.grid.is_point_solid(cell): continue
				if nav.grid.get_id_path(nav.source, cell).is_empty() or not _can_move(Vector2(cell), Vector2(cell)): continue
				position = Vector2(cell)
				occupied[cell] = true
				break
		var unit := simulation.spawn(Vector2i(position.round()), 0, id)
		if unit == null:
			return false
		unit.cell_position = position
		unit.health = int(data.health)
		unit.cargo = int(data.cargo)
		unit.reserved = data.reserved
		unit.cooldown = float(data.cooldown)
	_accept_state(response)
	busy = false
	save_due = Time.get_ticks_msec() + 2000 + int(hash(str(session.world.block_id) + ":field") % 401)
	print("FIELD_AUTHORITY_READY revision=", revision)
	return true

func prepare_sleep() -> Dictionary:
	if busy or not task_queue.is_empty(): return {}
	busy = true
	if simulation == null: return {"inactive": true}
	return {"command_id": Crypto.new().generate_random_bytes(16).hex_encode(), "writer": writer, "revision": revision, "snapshot": snapshot()}

func cancel_sleep() -> void:
	busy = false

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
	if busy or session.finished or not session.state_ready:
		return
	if simulation == null:
		if Time.get_ticks_msec() >= save_due: _try_activate()
		return
	if Time.get_ticks_msec() >= deadline:
		busy = true
		session._fail("Field writer lease expired")
		return
	if Time.get_ticks_msec() >= view_due:
		view_due = Time.get_ticks_msec() + 200
		_publish_view()
	if Time.get_ticks_msec() >= save_due:
		_save()
		return
	if not task_queue.is_empty():
		_task(task_queue.pop_front())
		return
	if _needs_refill():
		_save(true)
		return
	var step_started := Time.get_ticks_usec()
	simulation.step(delta)
	if session.runtime_metrics != null:
		session.runtime_metrics.record("resident_step_ms", (Time.get_ticks_usec() - step_started) / 1000.0)

func _try_activate() -> void:
	busy = true
	if not await start(session):
		session._fail("Field authority activation failed")

func snapshot() -> Dictionary:
	var units := {}
	for unit: FieldUnit in simulation.units.values():
		units[unit.unit_id] = {"position": [unit.cell_position.x, unit.cell_position.y], "health": unit.health, "cargo": unit.cargo, "reserved": unit.reserved, "cooldown": unit.cooldown}
	return {"schema": 1, "stock": simulation.stock, "delivered": simulation.delivered, "dropped": simulation.dropped, "units": units}

func _needs_refill() -> bool:
	if not committed.field.get("online", false) or int(committed.resources.scrap) <= 0 or simulation.stock > 0 or simulation.dropped >= 12: return false
	var gathering := false
	for unit: FieldUnit in simulation.units.values():
		if unit.cargo > 0 or unit.reserved: return false
		if unit.health > 0 and simulation.work_orders.get(unit.unit_id) == "gather_scrap": gathering = true
	return gathering

func _save(refill: bool = false) -> void:
	var checkpoint_started := Time.get_ticks_usec()
	busy = true
	var response := await _request("refill" if refill else "save", {"revision": revision, "snapshot": snapshot()})
	if response.has("error"):
		session._fail("Field checkpoint failed; simulation stopped")
		return
	_accept_state(response)
	if refill:
		simulation.stock = int(committed.field.snapshot.stock)
		print("FIELD_BATCH_REFILLED revision=", revision)
	save_due = Time.get_ticks_msec() + 2000
	if session.runtime_metrics != null:
		session.runtime_metrics.record("field_refill_commit_ms" if refill else "field_checkpoint_commit_ms", (Time.get_ticks_usec() - checkpoint_started) / 1000.0)
	busy = false
	print("FIELD_CHECKPOINT_COMMITTED ", revision)

func _request(action: String, payload: Dictionary) -> Dictionary:
	var body := payload.duplicate(true)
	body.merge({"generation": session.generation, "world": session.world, "writer": writer, "command_id": Crypto.new().generate_random_bytes(16).hex_encode()}, false)
	var started := Time.get_ticks_msec()
	var result: Dictionary = {}
	for attempt in 3:
		result = await BlockHTTP.post(session, session.config.admission_url + "/v1/internal/field/" + action, session.config.server_secret, body, 2.0)
		if session.runtime_metrics != null:
			session.runtime_metrics.record("field_http_ms", float(Time.get_ticks_msec() - started))
			if result.has("error"): session.runtime_metrics.increment("field_http_errors", 1)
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

func _accept_state(response: Dictionary) -> void:
	committed = response.state
	revision = int(committed.field.revision)
	if committed.field.get("online", false):
		for id in simulation.units:
			simulation.work_orders[id] = committed.residents[id].work

func queue_task(peer_id: int, request_id: String, resident: String, work: String, task_revision: int) -> void:
	if not committed.get("field", {}).get("online", false) or task_queue.size() >= 16:
		session.resident_task_result.rpc_id(peer_id, session.generation, request_id, "busy_or_unavailable")
		return
	var member: Dictionary = session.members[peer_id]
	task_queue.append({"peer": peer_id, "epoch": member.epoch, "actor": member.player_id,
		"command_id": str(member.player_id) + "_" + request_id, "request_id": request_id,
		"resident": resident, "work": null if work == "idle" else work, "task_revision": task_revision})

func _task(task: Dictionary) -> void:
	var peer_id := int(task.peer)
	if not session.members.has(peer_id) or session.members[peer_id].epoch != task.epoch:
		return
	busy = true
	var body := task.duplicate(true)
	body.erase("request_id")
	var response := await _request("task", body)
	var error: String = str(response.get("error", ""))
	if error.is_empty():
		_accept_state(response)
	elif BlockHTTP.retryable(response):
		# An ambiguous task must not let simulation continue with an unknown work order.
		session._fail("Field task persistence unavailable")
		return
	busy = false
	if peer_id in session.multiplayer.get_peers():
		session.resident_task_result.rpc_id(peer_id, session.generation, task.request_id, error)
	_publish_view()

func _publish_view() -> void:
	if not committed.get("field", {}).get("online", false):
		return
	var view_started := Time.get_ticks_usec()
	var units := {}
	for id in simulation.units:
		var unit: FieldUnit = simulation.units[id]
		var point := nav.world_xz(unit.cell_position)
		var work: Variant = committed.residents[id].work
		var activity := "idle"
		if unit.cargo > 0: activity = "carrying"
		elif unit.reserved: activity = "gathering"
		elif work == "gather_scrap": activity = ("waiting_batch" if int(committed.resources.scrap) > 0 else "resource_exhausted") if simulation.stock <= 0 else "gathering"
		units[id] = {"position": Vector3(point.x, nav.samples.ground_at(point.x, point.y), point.y),
			"cargo": unit.cargo, "work": work, "activity": activity}
	var source_point := nav.world_xz(Vector2(nav.source))
	var depot_point := nav.world_xz(Vector2(nav.depot))
	view_sequence += 1
	var view := {"sequence": view_sequence, "checkpoint": revision,
		"task_revision": committed.field.task_revision, "inventory": committed.inventory.duplicate(true),
		"resources": committed.resources.duplicate(true), "batch_stock": simulation.stock,
		"delivered": committed.field.snapshot.delivered, "units": units,
		"source": Vector3(source_point.x, nav.samples.ground_at(source_point.x, source_point.y), source_point.y),
		"depot": Vector3(depot_point.x, nav.samples.ground_at(depot_point.x, depot_point.y), depot_point.y)}
	# Shared immutable view; only the permission bit varies by recipient.
	var payload_bytes := 0
	if session.runtime_metrics != null:
		view["can_assign"] = false
		payload_bytes = var_to_bytes(view).size()
	for id in session.members:
		if id not in session.multiplayer.get_peers(): continue
		var payload := view.duplicate(false)
		payload["can_assign"] = session.members[id].player_id == committed.owner
		if session.runtime_metrics != null:
			session.runtime_metrics.increment("resident_payload_bytes", payload_bytes)
			session.runtime_metrics.increment("resident_messages", 1)
		session.resident_state.rpc_id(id, session.generation, int(session.members[id].epoch), payload)
	if session.runtime_metrics != null:
		session.runtime_metrics.record("resident_publish_ms", (Time.get_ticks_usec() - view_started) / 1000.0)
