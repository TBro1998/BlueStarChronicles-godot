class_name FieldAuthority
extends Node
## Opt-in dedicated-server executor. Stop-and-save; never advance during ambiguous IO.
const VehicleSync = preload("res://scripts/network/vehicle_sync.gd")
var session: LifecycleSession
var simulation: FieldSimulation
var writer := ""
## Why the last `start()` returned false. Empty once startup succeeds; the caller prints it so a
## failed boot names its cause instead of only its failure.
var startup_error := ""
var revision := 0
var journal_sequence := 0
var deadline := 0
var save_due := 0
var busy := true
var nav: FieldTerrainNavigation
var committed: Dictionary = {}
var task_queue: Array[Dictionary] = []
var view_due := 0
var view_sequence := 0
var build_due := 0
var industry: RefCounted
var vehicle_sent: Dictionary = {} # peer -> {epoch, hashes} of blueprint contents already pushed
var vehicle_sync: Dictionary = {} # VehicleSync server memory for the shared view
var vehicle_sync_peers: Dictionary = {} # "peer:epoch" -> full vehicle publishes still owed
var terrain_solids: Array[Vector2i] = []
var nav_revision := 0 # bumped whenever nav.grid solids are rewritten
## Nav cells water may have flooded or drained since the last refresh: `Vector2i -> true`.
## Collected from every water step and re-read at most once a `WATER_REFRESH_MSEC`, because water
## moves four times a second and a grid rebuild per step would be wasted on cells still filling.
var _water_cells: Dictionary = {}
var _water_due := 0
const WATER_REFRESH_MSEC := 1000

func start(owner_session: LifecycleSession) -> bool:
	session = owner_session
	writer = Crypto.new().generate_random_bytes(16).hex_encode()
	var response := await _request("load", {})
	if response.has("error"):
		# Say *why*. Every other failure in this file names its cause, and this one used to
		# return a bare `false`, which the caller reported as "Field authority startup failed":
		# the least informative sentence in the whole startup path. The real reasons (a fenced
		# writer, a stale lease, a payload the server rejected) all arrive here as an error
		# string, so printing it is the difference between diagnosing and guessing.
		startup_error = str(response.error)
		return false
	var field: Dictionary = response.state.get("field", {})
	if session.config.get("online_residents", false) and field.is_empty():
		var eligible := false
		for resident: Dictionary in response.state.residents.values():
			if resident.work == null or resident.work == "gather_scrap": eligible = true
		if not response.state.has("campaign") and (response.state.get("owner") == null or not eligible):
			committed = response.state
			busy = false
			save_due = Time.get_ticks_msec() + 2000
			print("FIELD_WAITING_FOR_COLONY")
			return true
	var creating: bool = field.is_empty() and not response.state.has("dormant_field")
	var dormant: Dictionary = response.state.get("dormant_field", {})
	var placement: Dictionary = field if not field.is_empty() else dormant
	if placement.is_empty() and response.state.has("construction"):
		placement = response.state.construction
	var center := Vector2(session.origin.x, session.origin.z)
	if not placement.is_empty():
		center = Vector2(placement.layout.origin[0], placement.layout.origin[1]) + Vector2.ONE * 32.0
	nav = FieldTerrainNavigation.new()
	nav.metrics = session.runtime_metrics
	# The session hands over a voxel surface when the world is voxel terrain and nothing
	# when it is a heightfield (the local laboratory and the GUT fixtures). The nav itself
	# decides which one it is querying, so this stays a single call.
	if not nav.configure(session.loaded.samples, session.loaded.ground, center, session.surface):
		# The nav's own reason, which distinguishes bad geographic data from a surface that was
		# never bound.
		startup_error = nav.error if nav.error != "" else "navigation grid could not be built"
		return false
	# The nav grid only sees blocks that exist, and blocks only exist around the voxel
	# viewer. On the server nothing else moves that viewer, so the field centre becomes the
	# streaming centre before the grid is built: a grid built on unstreamed columns would
	# read air as "not walkable" and refuse every route.
	if nav.uses_voxels and session.solid != null:
		session.solid.follow(Vector3(center.x, 0.0, center.y))
		var edge := float(nav.WIDTH) * nav.CELL * 0.5
		var covered := true
		for offset in [Vector2(edge, 0.0), Vector2(-edge, 0.0), Vector2(0.0, edge), Vector2(0.0, -edge)]:
			if not session.solid.covers(Vector3(center.x + offset.x, 0.0, center.y + offset.y)):
				covered = false
				break
		if not covered:
			# Not fatal: columns outside the radius fall back to the OSM surface, which is
			# the right answer for undug ground. Printed because a field that is large
			# relative to the streaming radius would then be planning on a mix of sources.
			print("FIELD_GRID_PARTLY_UNSTREAMED edge_m=", edge)
	var layout := {"origin": [nav.origin.x, nav.origin.y], "source": [nav.source.x, nav.source.y], "depot": [nav.depot.x, nav.depot.y], "terrain": session.world.heightfield}
	if not placement.is_empty():
		var saved_layout: Dictionary = placement.layout
		if Vector2(saved_layout.origin[0], saved_layout.origin[1]) != nav.origin or Vector2i(saved_layout.source[0], saved_layout.source[1]) != nav.source or Vector2i(saved_layout.depot[0], saved_layout.depot[1]) != nav.depot or saved_layout.terrain != session.world.heightfield:
			# A saved layout is a promise about where the ground is. If it no longer matches, the
			# block's own data changed underneath it (a terrain revision bump, a different world
			# payload) and silently adopting the new grid would move every resident's home.
			startup_error = "saved field layout does not match the terrain"
			return false
	response = await _request("acquire", {"layout": layout, "online": session.config.get("online_residents", false)})
	if response.has("error"):
		startup_error = "acquire refused: " + str(response.error)
		return false
	field = response.state.field
	revision = int(field.revision)
	simulation = FieldSimulation.new()
	simulation.terrain_navigation = nav
	simulation.movement_guard = _can_move
	simulation.vehicle_guard = _vehicle_guard
	add_child(simulation)
	var snapshot: Dictionary = field.snapshot
	var occupied := {}
	simulation.stock = int(snapshot.stock)
	simulation.delivered = int(snapshot.delivered)
	simulation.delivered_by = restored_delivery_counters(snapshot.get("delivered_by", {}))
	simulation.dropped = int(snapshot.dropped)
	for id in snapshot.units:
		var data: Dictionary = snapshot.units[id]
		var position := Vector2(data.position[0], data.position[1])
		if creating and field.get("online", false) and response.state.residents[id].work == null:
			# Distinct nearby idle stations; selected by authority, never client cosmetics.
			for offset in [Vector2i.ZERO, Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]:
				var cell: Vector2i = nav.source + offset
				if occupied.has(cell) or not nav.grid.is_in_boundsv(cell) or nav.grid.is_point_solid(cell): continue
				if nav.find_path(nav.source, cell).is_empty() or not _can_move(Vector2(cell), Vector2(cell)): continue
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
	rebuild_terrain_solids()
	# Terrain patches are replayed before the build grid is applied: the build
	# grid only sets solidity, while the heightfield feeds walkable()/gentle().
	mark_terrain()
	install_terrain()
	install_construction()
	industry = load("res://scripts/simulation/industry_executor.gd").new()
	industry.authority = self
	build_due = Time.get_ticks_msec() + 2200
	busy = false
	save_due = Time.get_ticks_msec() + 2000 + int(hash(str(session.world.block_id) + ":field") % 401)
	print("FIELD_AUTHORITY_READY revision=", revision)
	return true

static func restored_delivery_counters(saved: Dictionary) -> Dictionary:
	# JSON numbers arrive as floats; unchanged counters must also be integers
	# on the first post-crash checkpoint (the Go authority rejects 17.0).
	var result := {}
	for id in saved: result[id] = int(saved[id])
	return result

func prepare_sleep() -> Dictionary:
	if busy or not task_queue.is_empty() or (industry != null and not industry.queue.is_empty()): return {}
	busy = true
	if simulation == null: return {"inactive": true}
	return {"command_id": Crypto.new().generate_random_bytes(16).hex_encode(), "writer": writer, "revision": revision, "snapshot": snapshot()}

func cancel_sleep() -> void:
	busy = false

func _can_move(from: Vector2, to: Vector2) -> bool:
	var at := nav.world_xz(to)
	if not nav.walkable(at):
		return false
	var height := nav.ground_at(at.x, at.y)
	var query := PhysicsRayQueryParameters3D.create(Vector3(at.x, height + 16, at.y), Vector3(at.x, height - 16, at.y), 1)
	var hit := session.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty() or hit.normal.y < cos(deg_to_rad(30.0)):
		return false
	var previous := nav.world_xz(from)
	return absf(hit.position.y - nav.ground_at(previous.x, previous.y)) <= from.distance_to(to) * nav.CELL * nav.MAX_SLOPE + 2.0

## Residents on foot keep out of vehicles; a driver rides with theirs.
func _vehicle_guard(unit: FieldUnit, from: Vector2, to: Vector2) -> bool:
	if industry == null or simulation.work_orders.get(unit.unit_id, "") == "driving": return true
	var at := nav.world_xz(from)
	return not industry.person_blocked(at, nav.world_xz(to), nav.ground_at(at.x, at.y))

## Players on foot keep out of vehicles (server side; see ArenaActor).
func _player_guard(from: Vector3, to: Vector3) -> bool:
	return industry == null or not industry.person_blocked(Vector2(from.x, from.z), Vector2(to.x, to.z), from.y)

func _physics_process(delta: float) -> void:
	for actor: ArenaActor in session.actors:
		if not actor.movement_guard.is_valid(): actor.movement_guard = _player_guard
	if busy or session.finished or not session.state_ready or session.membership_busy:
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
	if Time.get_ticks_msec() >= build_due:
		build_due = Time.get_ticks_msec() + 2200
		for id: String in committed.get("construction", {}).get("buildings", {}):
			if committed.construction.buildings[id].status == "constructing":
				_step_construction(id)
				return
	if industry != null:
		simulation.externally_working = industry.worker()
		if industry.tick(delta): return
	if not _water_cells.is_empty() and Time.get_ticks_msec() >= _water_due:
		_refresh_water_cells()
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
	var result := {"schema": 1, "stock": simulation.stock, "delivered": simulation.delivered, "dropped": simulation.dropped, "units": units}
	if committed.has("campaign"): result["delivered_by"] = simulation.delivered_by.duplicate(true)
	return result

func _needs_refill() -> bool:
	if not committed.field.get("online", false) or preload("res://scripts/simulation/resource_ledger.gd").loose_scrap(committed.resources) <= 0 or simulation.stock > 0 or simulation.dropped >= 12: return false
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
		session._fail("Field checkpoint failed; simulation stopped: " + str(response.error))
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
	# Connection refusal may return immediately. Count-based retries can spend
	# only 1.5s of a valid lease and needlessly kill the block during a restart.
	# Keep the exact body/command ID while simulation stays paused, bounded by
	# both field and deployment authority; never renew from a local retry.
	var retry_until := mini(started + 10000, session.lease_deadline)
	if deadline > 0: retry_until = mini(retry_until, deadline)
	while Time.get_ticks_msec() < retry_until:
		var timeout := minf(2.0, float(retry_until - Time.get_ticks_msec()) / 1000.0)
		result = await BlockHTTP.post(session, session.config.admission_url + "/v1/internal/field/" + action, session.config.server_secret, body, timeout)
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
	return result if result.has("error") else {"error": "lease_expired"}

func _accept_state(response: Dictionary) -> void:
	committed = response.state
	journal_sequence = int(response.sequence)
	revision = int(committed.field.revision)
	if committed.field.get("online", false):
		for id in simulation.units:
			var owner := str(committed.residents[id].get("owner", ""))
			simulation.work_orders[id] = committed.residents[id].work if not committed.has("campaign") or can_manage(owner) else null
		# A resident in a cockpit stays parked in the field sim until they leave.
		var vehicles: Dictionary = committed.get("industry", {}).get("vehicles", {})
		for vid in vehicles:
			var driver := str(vehicles[vid].get("driver", ""))
			if simulation.units.has(driver): simulation.work_orders[driver] = "driving"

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
	var vehicle_wire := {}
	var units := {}
	for id in simulation.units:
		var unit: FieldUnit = simulation.units[id]
		var point := nav.world_xz(unit.cell_position)
		var work: Variant = committed.residents[id].work
		var activity := "idle"
		var seat: String = industry.vehicle_driven_by(id) if industry != null else ""
		if not seat.is_empty():
			activity = "driving"
			var v: Dictionary = industry.data().vehicles[seat]
			var at: Vector3 = industry.vehicle_position(seat, v)
			point = Vector2(at.x, at.z)
		elif unit.cargo > 0: activity = "carrying"
		elif unit.reserved: activity = "gathering"
		elif work == "gather_scrap": activity = ("waiting_batch" if preload("res://scripts/simulation/resource_ledger.gd").loose_scrap(committed.resources) > 0 else "resource_exhausted") if simulation.stock <= 0 else "gathering"
		if industry != null and seat.is_empty():
			if industry.dangerous(): activity = "danger_paused"
			elif id == industry.worker(): activity = "processing"
		units[id] = {"position": Vector3(point.x, nav.ground_at(point.x, point.y), point.y),
			"cargo": unit.cargo, "work": work, "activity": activity, "sex": str(committed.residents[id].get("sex", ""))}
	var source_point := nav.world_xz(Vector2(nav.source))
	var depot_point := nav.world_xz(Vector2(nav.depot))
	view_sequence += 1
	var view := {"construction": committed.get("construction", {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {}}).duplicate(true),
		"construction_origin": [nav.origin.x, nav.origin.y], "sequence": view_sequence, "checkpoint": revision,
		"task_revision": committed.field.task_revision, "inventory": committed.inventory.duplicate(true),
		"resources": committed.resources.duplicate(true), "batch_stock": simulation.stock,
		"delivered": committed.field.snapshot.delivered, "units": units,
		"source": Vector3(source_point.x, nav.ground_at(source_point.x, source_point.y), source_point.y),
		"depot": Vector3(depot_point.x, nav.ground_at(depot_point.x, depot_point.y), depot_point.y)}
	view.resources.erase("ruins")
	view.resources.erase("harvested")
	view.resources["loose_scrap"] = preload("res://scripts/simulation/resource_ledger.gd").loose_scrap(committed.resources)
	if industry != null:
		view["industry"] = committed.get("industry", industry.data()).duplicate(true)
		# Blueprint contents go out once per hash over a reliable RPC; the
		# shared view carries only per-vehicle pose and each peer's slot index.
		for pid in view.industry.get("players", {}): view.industry.players[pid].erase("blueprints")
		view.industry.erase("vehicles")
		# Vehicle rows go out as changed groups plus periodic keyframes; see
		# vehicle_sync.gd. The client rebuilds full rows.
		vehicle_wire = VehicleSync.encode(industry.vehicle_view(), vehicle_sync, view_sequence)
		view["vehicles"] = vehicle_wire.full if VehicleSync.keyframe(view_sequence) else vehicle_wire.delta
		view["industry_status"] = industry.status
		view["enemy_position"] = industry.enemy_position()
		# Turret tracers mirror the vehicle rows: a short-lived per-building row
		# carrying the muzzle target and a monotonic sequence.
		var turret_shots: Dictionary = industry.turret_view()
		view["turret_shots"] = {}
		if not turret_shots.is_empty(): view["turret_shots"] = turret_shots
		if committed.has("campaign"):
			view["base_positions"] = {}
			for actor in committed.campaign.assets: view.base_positions[actor] = industry.base_position(actor)
	# Shared immutable view; only the permission bit varies by recipient.
	var owed := {}
	var metrics: Node = session.runtime_metrics
	if metrics != null:
		metrics.increment("resident_publishes", 1)
		if industry != null and VehicleSync.keyframe(view_sequence): metrics.increment("resident_vehicle_keyframes", 1)
	for id in session.members:
		if id not in session.multiplayer.get_peers(): continue
		var payload := view.duplicate(false)
		payload["ruins"] = {}
		payload["harvested"] = {}
		var actor_index := session.actor_ids.find(str(session.members[id].player_id))
		if actor_index >= 0:
			var position: Vector3 = session.actors[actor_index].position
			var tile := Vector2i(floori(position.x / 24.0), floori(position.z / 24.0))
			for resource_id: String in committed.resources.get("harvested", {}):
				var parts := resource_id.split(":")
				if parts.size() == 4 and absi(int(parts[1]) - tile.x) <= 3 and absi(int(parts[2]) - tile.y) <= 3:
					payload.harvested[resource_id] = committed.resources.harvested[resource_id]
			for ruin_id in nav.samples.ruins:
				var at: Array = nav.samples.ruins[ruin_id].position
				if Vector2(position.x, position.z).distance_squared_to(Vector2(at[0], at[1])) < 10000.0:
					payload.ruins[ruin_id] = int(committed.resources.get("ruins", {}).get(ruin_id, 0))
		payload["can_assign"] = can_manage(str(session.members[id].player_id))
		if industry != null:
			# A peer that just joined (or rejoined) gets the whole fleet a few times.
			var key := "%d:%d" % [id, int(session.members[id].epoch)]
			var left := int(vehicle_sync_peers.get(key, VehicleSync.RESEND))
			if left > 0:
				payload["vehicles"] = vehicle_wire.full
				if metrics != null: metrics.increment("resident_vehicle_full_sends", 1)
			owed[key] = maxi(0, left - 1)
		if committed.has("campaign"):
			payload["campaign"] = committed.campaign.duplicate(true)
			payload["inventory"] = inventory(str(session.members[id].player_id)).duplicate(true)
			payload["actor"] = str(session.members[id].player_id)
			payload["resident_owners"] = {}
			for rid in committed.residents: payload.resident_owners[rid] = committed.residents[rid].get("owner", "")
			if industry != null: payload["my_blueprints"] = _vehicle_blueprints(id, str(session.members[id].player_id))
		if metrics != null:
			# Per recipient and after the join-time full fleet, so bursts count.
			# Uncompressed Variant bytes: attribution only, never a wire figure.
			metrics.increment("resident_payload_bytes", var_to_bytes(payload).size())
			if payload.has("vehicles"): metrics.increment("resident_vehicle_payload_bytes", var_to_bytes(payload.vehicles).size())
			metrics.increment("resident_messages", 1)
		session.resident_state.rpc_id(id, session.generation, int(session.members[id].epoch), payload)
	vehicle_sync_peers = owed
	if session.runtime_metrics != null:
		session.runtime_metrics.record("resident_publish_ms", (Time.get_ticks_usec() - view_started) / 1000.0)

## Slot index for this peer's own designs, and a one-off reliable push of any
## blueprint content (own slots, vehicles in the field) the peer has not seen
## this epoch.
func _vehicle_blueprints(peer: int, actor: String) -> Dictionary:
	var epoch := int(session.members[peer].epoch)
	if int(vehicle_sent.get(peer, {}).get("epoch", -1)) != epoch:
		for gone in vehicle_sent.keys():
			if not session.members.has(gone): vehicle_sent.erase(gone)
		vehicle_sent[peer] = {"epoch": epoch, "hashes": {}}
	var sent: Dictionary = vehicle_sent[peer].hashes
	var fresh := {}
	var slots := {}
	var own: Dictionary = committed.get("industry", {}).get("players", {}).get(actor, {}).get("blueprints", {})
	for slot in own:
		var digest := preload("res://scripts/vehicle/vehicle_rules.gd").blueprint_hash(own[slot])
		slots[slot] = {"hash": digest, "name": own[slot].get("name", "")}
		if not sent.has(digest): fresh[digest] = own[slot]
	var vehicles: Dictionary = committed.get("industry", {}).get("vehicles", {})
	for vid in vehicles:
		if not sent.has(str(vehicles[vid].hash)): fresh[str(vehicles[vid].hash)] = vehicles[vid].blueprint
	if not fresh.is_empty():
		for digest in fresh: sent[digest] = true
		session.vehicle_blueprints.rpc_id(peer, session.generation, epoch, fresh)
	return slots

func can_manage(actor: String) -> bool:
	if committed.has("campaign"):
		return committed.campaign.assets.get(actor, {}).get("status") == "active"
	return actor == committed.get("owner")

func inventory(actor: String) -> Dictionary:
	if committed.has("campaign"):
		return committed.campaign.assets.get(actor, {}).get("inventory", {"scrap": 0, "parts": 0, "grain": 0, "food": 0})
	return committed.get("inventory", {})

func _construction() -> Dictionary:
	return committed.get("construction", {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {}, "terrain": {"schema": 1, "revision": 0, "edits": {}}})

## Replay the confirmed terrain log into the nav's working height grid. The
## build grid is recomputed by install_construction, so callers pair the two.
func install_terrain() -> void:
	if nav == null or nav.samples == null: return
	nav.replay(ConstructionAuthority.terrain_patches(committed))

## Cheap signature of the applied terrain log, so a 5Hz view never re-sends
## patches and the executor never rebuilds heights it already has.
func terrain_mark() -> String:
	return str(_construction().get("terrain", {}).get("revision", 0)) + ":" + str(_construction().get("collision_revision", 0))

var terrain_signature := ""

func mark_terrain() -> void:
	terrain_signature = terrain_mark()

## Snapshot of the cells the terrain itself forbids, so a build or an edit only has to
## re-apply the building solids instead of re-walking the whole grid. In the voxel world this
## must be re-derived after a confirmed edit: the ground moved, and a stale snapshot keeps
## cells walkable that are now a ledge.
func rebuild_terrain_solids() -> void:
	terrain_solids.clear()
	if nav == null: return
	for y in nav.WIDTH:
		for x in nav.WIDTH:
			var cell := Vector2i(x, y)
			if nav.grid.is_point_solid(cell): terrain_solids.append(cell)

## Re-read the ground for every cell of the grid. The heightfield path never needed this: its
## heights changed only through the patch log, which the nav replayed itself. Blocks change
## through a digest or a flatten, so after one the grid's terrain cells have to come from the
## world again instead of from the picture taken at activation.
##
## Costs one cached column read per metre of the grid, which is why it runs only after a
## confirmed edit and never per frame.
func refresh_terrain_cells() -> void:
	if nav == null or not nav.uses_voxels: return
	for y in nav.WIDTH:
		for x in nav.WIDTH:
			var cell := Vector2i(x, y)
			var blocked := not nav.walkable(nav.world_xz(Vector2(cell)))
			if blocked and not terrain_solids.has(cell): terrain_solids.append(cell)
			elif not blocked and terrain_solids.has(cell): terrain_solids.erase(cell)

## Told by the session about every metre its water just changed. Only records which cells to
## re-read; `_refresh_water_cells` does the reading.
func water_moved(positions: Array) -> void:
	if nav == null or not nav.uses_voxels: return
	for at: Vector3i in positions:
		for cell: Vector2i in nav.cells_touching(at):
			_water_cells[cell] = true

## Re-read the cells water touched, and when one changed, lay the grid again and send every
## resident whose route now crosses water to plan a new one. A resident standing in new water
## keeps its cell until it walks out; nothing here teleports it.
func _refresh_water_cells() -> void:
	_water_due = Time.get_ticks_msec() + WATER_REFRESH_MSEC
	var changed := false
	for cell: Vector2i in _water_cells:
		var blocked := not nav.cell_safe(cell)
		if blocked and not terrain_solids.has(cell):
			terrain_solids.append(cell)
			changed = true
		elif not blocked and terrain_solids.has(cell):
			terrain_solids.erase(cell)
			changed = true
	_water_cells.clear()
	if not changed: return
	_apply_build_grid(_construction().buildings)
	if simulation == null: return
	for unit: FieldUnit in simulation.units.values():
		for step: Vector2i in unit.path:
			if nav.grid.is_point_solid(step):
				unit.path.clear()
				unit.destination = Vector2i(-1, -1)
				break

func _apply_build_grid(buildings: Dictionary) -> void:
	nav_revision += 1
	for y in nav.WIDTH:
		for x in nav.WIDTH: nav.grid.set_point_solid(Vector2i(x, y), false)
	for cell in terrain_solids: nav.grid.set_point_solid(cell, true)
	for building: Dictionary in buildings.values():
		if building.status == "cancelled": continue
		for y in nav.WIDTH:
			for x in nav.WIDTH:
				# Buildings block a body-radius collar around their own cell, never
				# the neighbouring build cells: a 2x2m single cell plus the nav
				# body margin, not the old 4x2m block plus a 1.5m halo.
				if ConstructionSite.contains_point(building, Vector2(x, y) * nav.CELL, 0.5):
					nav.grid.set_point_solid(Vector2i(x, y), true)

func install_construction() -> void:
	if simulation == null: return
	session.ensure_construction_site().install(_construction(), nav.origin)
	_apply_build_grid(_construction().buildings)
	for unit: FieldUnit in simulation.units.values():
		unit.path.clear()
		unit.destination = Vector2i(-1, -1)

func _is_ground(collider: Node) -> bool:
	var node := collider
	while node != null:
		if node.name == "AuthoritativeGround" or node.is_in_group("planning_ground"): return true
		node = node.get_parent()
	return false

func _outpost_task(task: Dictionary) -> bool:
	if task.action == "plan": return task.get("building_type") == ConstructionAuthority.OUTPOST
	return _construction().buildings.get(task.building, {}).get("type") == ConstructionAuthority.OUTPOST

## Terrain preflight: the reducer owns cost, ownership and concurrency, but only
## the live heightfield can say whether a patch stays dry, stays off the
## buildings, and keeps the depot reachable. Runs the patch on the working copy
## and restores it, exactly like _validate_build does with the build grid.
func _validate_terrain(task: Dictionary) -> String:
	# Anywhere in the block, like a building (2026-10-28): the samples below refuse a patch that
	# would leave it, and the 24 m reach keeps it on ground the player's own viewer streams.
	var centre := nav.world_xz(Vector2(task.cell[0], task.cell[1]))
	var index: int = session.actor_ids.find(task.actor)
	if index < 0 or Vector2(session.actors[index].position.x, session.actors[index].position.z).distance_to(centre) > 24.0: return "out_of_range"
	var radius := int(task.get("radius", 1))
	var target := float(task.get("height", 0.0))
	var reach := float(radius) * nav.CELL
	# The rim is sampled in half-metre steps, the same density the planner uses
	# for placement, so a patch cannot sneak a cliff through a gap.
	for dz in range(-int(reach * 2), int(reach * 2) + 1):
		for dx in range(-int(reach * 2), int(reach * 2) + 1):
			var sample := centre + Vector2(dx, dz) * 0.5
			if Vector2(dx, dz).length() * 0.5 > reach: continue
			if not nav.inside(sample): return "terrain_outside_block"
			# Water and shore protection: a held water level cannot follow a dig.
			if nav.wet(sample): return "terrain_wet_refused"
			var base := nav.ground_at(sample.x, sample.y)
			if absf(target - base) > ConstructionAuthority.TERRAIN_MAX_RISE: return "terrain_step_too_large"
	# A patch may not swallow a standing building's cell or its collider.
	var origin_cell := Vector2i(task.cell[0], task.cell[1])
	for b: Dictionary in _construction().get("buildings", {}).values():
		if b.get("status") == "cancelled": continue
		var gap := (origin_cell - ConstructionAuthority.cell_of(b)).abs()
		if gap.x <= radius + 1 and gap.y <= radius + 1: return "terrain_edit_building"
	# Replaying the patch must leave the depot reachable and the layer walkable.
	# The probe runs on the working copy and is then rolled back, so a rejected
	# or never-committed edit cannot leave the nav on unconfirmed heights.
	#
	# Blocks have no working copy to probe: the voxel branch reshapes the real world and puts
	# it back, which is the same guarantee and the only one a 1 m pillar respects.
	#
	# A patch off the field cannot cut a route that only exists on it, and probing it would
	# reshape real ground twice for nothing.
	if not _touches_field(centre, reach): return ""
	if nav.uses_voxels: return _voxel_terrain_route(centre, radius, target)
	nav.apply_edit({"kind": task.get("terrain_kind", "flatten"), "cell": [task.cell[0], task.cell[1]], "radius": radius, "height": target})
	var blocked := not nav.walkable(nav.world_xz(Vector2(nav.source))) or not nav.walkable(nav.world_xz(Vector2(nav.depot)))
	if not blocked: blocked = nav.find_path(nav.source, nav.depot).is_empty()
	install_terrain()
	return "terrain_blocks_route" if blocked else ""

## Whether a disc of `reach` metres around `centre` can change any cell of the field's nav grid.
## A cell reads ground up to 2 m from its centre (`cell_safe` samples 1.5 m out, the slope probe
## half a metre beyond), so the grid's footprint is widened by that much.
func _touches_field(centre: Vector2, reach: float) -> bool:
	var low := nav.world_xz(Vector2.ZERO) - Vector2.ONE * 2.0
	var high := nav.world_xz(Vector2.ONE * float(nav.WIDTH - 1)) + Vector2.ONE * 2.0
	return centre.x + reach >= low.x and centre.y + reach >= low.y and centre.x - reach <= high.x and centre.y - reach <= high.y

## Route probe for a voxel flatten. The heightfield path tests a patch by applying it to a
## working copy of the heights; blocks have no such copy, so the same guarantee is kept by
## applying the flatten to the world, asking the route, and putting every column back.
##
## The probe is not free (it rewrites a disc of columns twice), but it is the only way to
## answer the question the reducer's rules depend on: a 1 m pillar in a one-cell gap does
## sever a corridor, and a height comparison would not see it.
func _voxel_terrain_route(centre: Vector2, radius: int, target: float) -> String:
	var terrain := nav.voxel_source.terrain
	# Without a world behind the surface there is nothing to reshape: the water, building and
	# grid-distance rules above already ran, and the route question is answered by the surface
	# the caller supplied. Only the real session has blocks to move.
	if terrain == null:
		return ""
	var reach := float(radius) * nav.CELL
	var saved := {}
	var span := ceili(reach)
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			if Vector2(dx, dz).length() > reach: continue
			var x := floori(centre.x) + dx
			var z := floori(centre.y) + dz
			if not nav.voxel_source.covers(float(x), float(z)): continue
			saved[Vector2i(x, z)] = true
	# The undo list holds every voxel the flatten wrote, with the distance and material it had, so
	# the probe puts a dug slope back exactly instead of rounding it to a flat column.
	var undo: Array = []
	var changed := terrain.flatten(Vector3(centre.x, 0.0, centre.y), target, reach, false, undo)
	nav.voxel_source.refresh()
	var blocked := not nav.walkable(nav.world_xz(Vector2(nav.source))) or not nav.walkable(nav.world_xz(Vector2(nav.depot)))
	if not blocked: blocked = nav.find_path(nav.source, nav.depot).is_empty()
	terrain.undo(undo)
	if changed > 0: nav.voxel_source.refresh()
	return "terrain_blocks_route" if blocked else ""

func _validate_build(task: Dictionary) -> String:
	if int(task.rotation) < 0 or int(task.rotation) > 3: return "invalid_rotation"
	var cell := Vector2i(task.cell[0], task.cell[1])
	# Anywhere in the block (2026-10-28), except the types whose purpose runs on the field grid.
	if not ConstructionAuthority.cell_allowed(str(task.get("building_type", "scrap_store")), cell): return "outside_construction_grid"
	var point := nav.world_xz(Vector2(cell))
	if not nav.inside(point - Vector2.ONE) or not nav.inside(point + Vector2.ONE): return "build_outside_block"
	var building := {"cell": task.cell, "rotation": task.rotation, "status": "constructing"}
	if committed.has("campaign") and industry != null:
		for id in committed.campaign.assets:
			if committed.campaign.assets[id].status != "active": continue
			var base: Vector3 = industry.base_position(id)
			if ConstructionSite.contains_point(building, Vector2(base.x, base.z) - nav.origin, 2.0): return "build_base_occupied"
	var player_index: int = session.actor_ids.find(task.actor)
	if player_index < 0 or Vector2(session.actors[player_index].position.x, session.actors[player_index].position.z).distance_to(point) > 24.0: return "out_of_range"
	for actor: ArenaActor in session.actors:
		if ConstructionSite.contains_point(building, Vector2(actor.position.x, actor.position.z) - nav.origin, 1.5): return "build_actor_occupied"
	for unit: FieldUnit in simulation.units.values():
		if ConstructionSite.contains_point(building, unit.cell_position * nav.CELL, 1.5): return "build_resident_occupied"
	var half := ConstructionSite.half_size(int(task.rotation))
	for z in range(-int(half.y * 2), int(half.y * 2) + 1):
		for x in range(-int(half.x * 2), int(half.x * 2) + 1):
			var sample := point + Vector2(x, z) * 0.5
			if not nav.walkable(sample): return "build_wet_or_steep"
			var h := nav.ground_at(sample.x, sample.y)
			var query := PhysicsRayQueryParameters3D.create(Vector3(sample.x, h + 16, sample.y), Vector3(sample.x, h - 16, sample.y), 1)
			var hit := session.get_world_3d().direct_space_state.intersect_ray(query)
			if hit.is_empty(): return "build_wet_or_steep"
			if hit.collider.has_meta("building_id"): return "build_occupied"
			if not _is_ground(hit.collider) or hit.normal.y < cos(deg_to_rad(20.0)): return "build_wet_or_steep"
	var candidate: Dictionary = _construction().buildings.duplicate(true)
	for existing: Dictionary in candidate.values():
		if existing.status == "cancelled": continue
		if not ConstructionAuthority.separated(cell, ConstructionAuthority.cell_of(existing)): return "build_occupied"
	# Only the field's grid carries the residents' route; a building off it cannot cut it.
	if not _touches_field(point, 2.0): return ""
	candidate[task.building] = building
	_apply_build_grid(candidate)
	var blocked := nav.grid.is_point_solid(nav.source) or nav.grid.is_point_solid(nav.depot)
	if not blocked: blocked = nav.find_path(nav.source, nav.depot).is_empty()
	for unit: FieldUnit in simulation.units.values():
		var current := Vector2i(unit.cell_position.round())
		if nav.grid.is_point_solid(current) or (not blocked and nav.find_path(current, nav.depot).is_empty()): blocked = true
	_apply_build_grid(_construction().buildings)
	return "build_blocks_route" if blocked else ""

func preflight_construction(task: Dictionary) -> String:
	if simulation == null: return "online_field_required"
	if not _outpost_task(task) and not can_manage(str(task.actor)): return "asset_required"
	if task.action == "plan" and not _construction().buildings.has(task.building):
		if int(task.build_revision) != int(_construction().revision): return "build_revision_conflict"
		if _outpost_task(task):
			var error := ConstructionAuthority.outpost_error(committed, str(task.actor))
			if not error.is_empty(): return error
		elif int(inventory(str(task.actor)).get("scrap", 0)) < ConstructionAuthority.cost_of(str(task.get("building_type", "scrap_store"))): return "insufficient_inventory"
		return _validate_build(task)
	return ""

## Terrain commands share the construction request slot and result channel.
func preflight_terrain(task: Dictionary) -> String:
	if simulation == null: return "online_field_required"
	if not can_manage(str(task.actor)): return "asset_required"
	if task.action == "cancel": return ""
	if int(task.build_revision) != int(_construction().revision): return "build_revision_conflict"
	if int(inventory(str(task.actor)).get("scrap", 0)) < ConstructionAuthority.TERRAIN_COST: return "insufficient_inventory"
	return _validate_terrain(task)

func terrain(task: Dictionary) -> String:
	if simulation == null: return "online_field_required"
	if not can_manage(str(task.actor)): return "asset_required"
	var body := task.duplicate(true)
	for key in ["kind", "action", "request_id"]: body.erase(key)
	if task.action == "edit":
		var reason := _validate_terrain(task)
		if not reason.is_empty(): return reason
	busy = true
	var response := await _construction_commit("field_terrain_" + str(task.action), body)
	var error: String = str(response.get("error", ""))
	if error.is_empty():
		_accept_state(response)
		# A confirmed voxel edit is applied to blocks here, once, on the side that owns the
		# world; the log stays as the record both sides read to agree on what was edited.
		if nav.uses_voxels: apply_voxel_terrain(task, body)
		# Replaying the confirmed log also covers a cancel, which drops a patch.
		install_terrain()
		install_construction()
		await rebuild_ground()
	else:
		# _validate_terrain probed the patch on the working copy; a rejection
		# after that point must not leave the server on unconfirmed heights.
		install_terrain()
		if BlockHTTP.retryable(response): session._fail("Terrain persistence ambiguous; stopped")
	busy = false
	return error

## The voxel form of a confirmed terrain patch: reshape a disc of columns to the requested
## top. `kind == "fill"` only raises, matching the heightfield patch, so a filled pad cannot
## excavate the ground it was meant to raise.
func apply_voxel_terrain(task: Dictionary, body: Dictionary) -> void:
	if nav == null or not nav.uses_voxels: return
	var centre := nav.world_xz(Vector2(int(body.get("cell", [0, 0])[0]), int(body.get("cell", [0, 0])[1])))
	var radius := float(int(body.get("radius", 1))) * nav.CELL
	var height := float(body.get("height", 0.0))
	var fill_only := str(body.get("terrain_kind", "flatten")) == "fill"
	var changed := nav.voxel_source.terrain.flatten(Vector3(centre.x, 0.0, centre.y), height, radius, fill_only)
	nav.voxel_source.refresh()
	if changed > 0:
		print("FIELD_TERRAIN_VOXELS columns=", changed, " height=", height, " radius=", body.get("radius", 1))
		# The blocks are what a body now stands on, so the grid's terrain cells are re-read from
		# them and the build solids are laid back on top. Without this, a pad that steepens a
		# cell keeps its old "walkable" bit and the route probe disagrees with the world for the
		# rest of the session.
		refresh_terrain_cells()
		_apply_build_grid(_construction().buildings)

## The shared CPU collision was built from the immutable base. After a patch is
## confirmed the authoritative shapes must follow the edited heights, because
## both the headless server and prediction read them.
##
## In the voxel world there is nothing to rebuild: the edit already rewrote blocks, and
## the terrain's own collision follows them on the streaming threads. Adding a heightmap
## body here would put a second, unedited floor under the dug ground.
func rebuild_ground() -> void:
	if nav == null or nav.uses_voxels:
		if nav != null: nav.voxel_source.refresh()
		return
	var old := session.get_node_or_null("AuthoritativeGround")
	if old != null:
		session.remove_child(old)
		old.queue_free()
	session.add_child(nav.ground.create_server_collision(nav.heights))
	for _frame in range(2): await get_tree().physics_frame

func construct(task: Dictionary) -> String:
	if simulation == null: return "online_field_required"
	if not _outpost_task(task) and not can_manage(str(task.actor)): return "asset_required"
	var body := task.duplicate(true)
	for key in ["kind", "action", "request_id"]: body.erase(key)
	if task.action == "plan":
		# A replay still reaches the journal; do not reject its own occupied footprint.
		if not _construction().buildings.has(task.building):
			var reason := _validate_build(task)
			if not reason.is_empty(): return reason
		var point := nav.world_xz(Vector2(task.cell[0], task.cell[1]))
		body.height = nav.ground_at(point.x, point.y)
	busy = true
	var response := await _construction_commit("field_build_" + str(task.action), body)
	var error: String = str(response.get("error", ""))
	if error.is_empty(): _accept_state(response)
	elif BlockHTTP.retryable(response): session._fail("Construction persistence ambiguous; stopped")
	busy = false
	return error

func construction_safe_position(point: Vector3) -> Vector3:
	if simulation == null: return point
	var local := Vector2(point.x, point.z) - nav.origin
	var occupied := false
	for building: Dictionary in _construction().buildings.values():
		if building.status != "cancelled" and ConstructionSite.contains_point(building, local, 1.5): occupied = true
	if not occupied: return point
	# Off the field there is no grid to search, and the grid search below would carry a player
	# who stood in a building across the block back to the field. Step out of it instead.
	if not _touches_field(Vector2(point.x, point.z), 0.0): return _clear_of_buildings(point)
	var best := INF
	var result := point
	for y in nav.WIDTH:
		for x in nav.WIDTH:
			if nav.grid.is_point_solid(Vector2i(x, y)): continue
			var at := nav.world_xz(Vector2(x, y))
			var distance := at.distance_squared_to(Vector2(point.x, point.z))
			if distance < best:
				best = distance
				result = Vector3(at.x, nav.ground_at(at.x, at.y) + 2.0, at.y)
	return result

## Nearest walkable spot outside every building's collar, in rings of one cell out to six, for a
## point off the field grid. The same lift as the grid search. The point itself when nothing in
## reach is free, which leaves the body where it was rather than somewhere arbitrary.
func _clear_of_buildings(point: Vector3) -> Vector3:
	for ring in range(1, 7):
		var distance := float(ring) * nav.CELL
		for step in 16:
			var angle := TAU * float(step) / 16.0
			var at := Vector2(point.x, point.z) + Vector2(cos(angle), sin(angle)) * distance
			if not nav.walkable(at): continue
			var local := at - nav.origin
			var free := true
			for building: Dictionary in _construction().buildings.values():
				if building.status != "cancelled" and ConstructionSite.contains_point(building, local, 1.5):
					free = false
					break
			if free: return Vector3(at.x, nav.ground_at(at.x, at.y) + 2.0, at.y)
	return point

func industry_commit(action: String, payload: Dictionary) -> Dictionary:
	var intent := payload.duplicate(true)
	intent["action"] = action
	if payload.has("command_id"):
		var previous := await _request("snapshot_receipt", {"command_id": payload.command_id, "domain": "industry", "intent": intent})
		if previous.has("error") or previous.get("found", false): return previous
	var inputs := {"actor": payload.get("actor", "")}
	if action in ["heal", "revive", "attack_player", "execute", "tick"]:
		inputs["target"] = payload.get("target", "")
	if action == "melee":
		inputs["targets"] = []
		for hit: Dictionary in payload.get("melee_targets", []):
			if hit.kind == "player": inputs.targets.append(hit.id)
	if action == "vehicle_fire":
		inputs["targets"] = payload.get("shots", []).map(func(shot): return shot.target)
	var current := await _request("industry_inputs", inputs)
	if current.has("error"): return current
	var command := payload.duplicate(true)
	command.merge({"type": "field_industry_" + action, "now": int(Time.get_unix_time_from_system()), "generation": session.generation, "writer": writer}, true)
	var transition: Dictionary = preload("res://scripts/simulation/industry_authority.gd").apply(current.state, command)
	if transition.has("error"): return transition
	var request := {"expected_sequence": int(current.sequence), "state": transition.state, "profile_versions": current.profile_versions, "intent": intent}
	if payload.has("command_id"): request.command_id = payload.command_id
	return await _request("industry_snapshot", request)

func _construction_commit(kind: String, payload: Dictionary) -> Dictionary:
	var input_state := committed
	var input_sequence := journal_sequence
	var intent := payload.duplicate(true)
	intent["action"] = kind
	if payload.has("command_id"):
		var previous := await _request("snapshot_receipt", {"command_id": payload.command_id, "domain": "construction", "intent": intent})
		if previous.has("error") or previous.get("found", false): return previous
		input_state = previous.state
		input_sequence = int(previous.sequence)
	# Construction may consume/refund the portable backpack. Load authoritative
	# global profiles and fence their versions in the same persistence transaction.
	var current := await _request("construction_inputs", {"actor": payload.get("actor", "")})
	if current.has("error"): return current
	input_state = current.state
	input_sequence = int(current.sequence)
	var command := payload.duplicate(true)
	command.merge({"type": kind, "now": int(Time.get_unix_time_from_system()), "generation": session.generation, "writer": writer}, true)
	var transition: Dictionary = preload("res://scripts/simulation/construction_authority.gd").apply(input_state, command)
	if transition.has("error"): return transition
	var request := {"expected_sequence": input_sequence, "state": transition.state, "intent": intent, "profile_versions": current.profile_versions}
	if payload.has("command_id"): request.command_id = payload.command_id
	return await _request("construction_snapshot", request)

func _step_construction(id: String) -> void:
	busy = true
	var response := await _construction_commit("field_build_step", {"building": id, "build_revision": int(_construction().revision)})
	if response.has("error"):
		if response.error not in ["construction_not_due", "profile_version_conflict", "sequence_conflict"]: session._fail("Construction progress persistence failed: " + str(response.error))
	else:
		_accept_state(response)
		session.ensure_construction_site().refresh(_construction())
	busy = false
