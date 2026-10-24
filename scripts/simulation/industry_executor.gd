extends RefCounted
## Godot executes gameplay rules; Go persists fenced consistent snapshots.
var authority: FieldAuthority
var queue: Array[Dictionary] = []
var due := 0
var status := "未配置加工"
var production_due := 0
const Equipment = preload("res://scripts/player/equipment.gd")
## Harvest targets are metre columns of the voxel world now, so the executor asks the world
## through `harvest()` instead of a separate resource table. See `voxel_harvest.gd`.
const VoxelHarvestScript = preload("res://scripts/world/voxel/voxel_harvest.gd")
const VoxelMine = preload("res://scripts/world/voxel/voxel_mine.gd")
const VehicleRules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Drive = preload("res://scripts/vehicle/vehicle_drive.gd")
const VehicleDamage = preload("res://scripts/vehicle/vehicle_damage.gd")
const VehicleBrain = preload("res://scripts/vehicle/vehicle_brain.gd")
const VEHICLE_CLIENT_ACTIONS := ["save_blueprint", "delete_blueprint", "queue_vehicle", "cancel_vehicle", "dismantle_vehicle", "vehicle_order",
	"repair_vehicle", "vehicle_task", "vehicle_board", "vehicle_leave"]
const DRIVER_BONUS := 1.1 # speed and turn rate with a resident in the cockpit
const VEHICLE_REACH := 8.0 # player to factory or wreck for hands-on commands
const VEHICLE_HARVEST_REACH := 4.5 # vehicle centre to a resource, metres
const VEHICLE_ANCHOR := 3 # nav cells around a harvest anchor that count as "on site"
const VEHICLE_ESCORT := 4 # nav cells an escort lets its owner get ahead
const ROTOR_CRUISE := 4.0 # metres a rotorcraft climbs above the ground or water while flying
const PERSON_RADIUS := 0.4 # players and residents as upright cylinders, matching the nav radius
const PERSON_HEIGHT := 1.8
const LIVE_REACH := 12.0 # metres around a held-up vehicle whose moving bodies a replan avoids
const TURRET_RANGE := 20.0 # metres from a turret muzzle to the enemy it engages
const TURRET_MUZZLE := 2.4 # muzzle height above the ground at the turret's cell
const VEHICLE_REPLANS := 3 # replans around a hold before a vehicle stops short
const PERSON_DETOUR := 6.0 # resident nav weight on cells under a parked vehicle, so paths go round it
## One harvest layer per authority, rebuilt when its surface is replaced. It owns no state of
## its own beyond the surface's, so this is a cache of the binding, not of the world.
var harvest_layer: RefCounted
## Mining reads and writes metres of the same surface. Separate from the harvest layer because
## a pickaxe and an axe answer different questions (`voxel_mine.gd` / `voxel_harvest.gd`).
var mine_layer: RefCounted
## In-memory driving state per vehicle id; only the parked cell and the goal
## are committed, so a restarted server resumes from the last committed cell.
var vehicle_motion: Dictionary = {}
var vehicle_stats_cache: Dictionary = {}
var vehicle_terrain_cache: Dictionary = {}
var vehicle_terrain_key := ""
var vehicle_clock := 0
var vehicle_commit_due := 0
var vehicle_backoff: Dictionary = {}
var vehicle_chore_due: Dictionary = {} # vehicle id -> msec before its next harvest/route write
var vehicle_obstacle_cache: Dictionary = {} # vehicle bodies people walk round, see vehicle_obstacles()
var vehicle_obstacle_frame := -1
var vehicle_weighted: Dictionary = {} # resident nav cell -> true while it carries PERSON_DETOUR
var vehicle_fire_due := 0
var vehicle_shots: Dictionary = {} # vehicle id -> {"to": Vector3, "n": int} for tracers
var vehicle_shot_seq := 0
var turret_shots: Dictionary = {} # turret building id -> {"to": Vector3, "n": int}
var turret_shot_seq := 0
var brain: Node # VehicleBrain under the authority node, created on first use

func vehicle_brain() -> Node:
	if brain == null or not is_instance_valid(brain):
		brain = VehicleBrain.new()
		brain.name = "VehicleBrain"
		brain.executor = self
		authority.add_child(brain)
	return brain

func modern() -> bool:
	return authority.committed.has("campaign")

func base_building(id: String) -> String:
	return str(authority.committed.get("campaign", {}).get("assets", {}).get(id, {}).get("building", ""))

func base_position(id: String) -> Vector3:
	var core: Dictionary = authority.committed.get("construction", {}).get("buildings", {}).get(base_building(id), {})
	if not core.is_empty():
		var at := authority.nav.world_xz(Vector2(core.cell[0], core.cell[1]))
		return Vector3(at.x, float(core.height) + 0.9, at.y)
	var cell: Array = authority.committed.get("campaign", {}).get("assets", {}).get(id, {}).get("cell", [16, 16])
	var center := Vector2i(cell[0], cell[1])
	# Bases use a reachable marker; no unsynchronised collision is introduced.
	if authority.nav.grid.is_point_solid(center) or authority.nav.find_path(center, authority.nav.source).is_empty():
		center = authority.nav.depot
	return position(Vector2(center))


func data() -> Dictionary:
	return authority.committed.get("industry", {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {}})

func dangerous() -> bool:
	return data().defense.status == "active"

func worker() -> String:
	var order: Dictionary = data().order
	return str(order.get("resident", "")) if order.get("enabled", false) or order.get("phase", "idle") != "idle" else ""

func position(cell: Vector2) -> Vector3:
	var p := authority.nav.world_xz(cell)
	return Vector3(p.x, authority.nav.ground_at(p.x, p.y) + 0.9, p.y)

func enemy_position() -> Vector3:
	var cell: Array = data().defense.get("cell", [0, 0])
	return position(Vector2(cell[0], cell[1]))

func health(id: String) -> int:
	return int(data().players.get(id, {}).get("health", 100))

func apply_health() -> void:
	for index in authority.session.actor_ids.size():
		var id: String = authority.session.actor_ids[index]
		authority.session.actors[index].combat_dead = health(id) <= 0
		authority.session.actors[index].set_loadout(data().players.get(id, {}))

func clear_line(from: Vector3, to: Vector3, target_building: String = "") -> bool:
	var query := PhysicsRayQueryParameters3D.create(from, to, 1)
	var hit := authority.session.get_world_3d().direct_space_state.intersect_ray(query)
	return hit.is_empty() or (not target_building.is_empty() and hit.collider.get_meta("building_id", "") == target_building)

## Whether a pickaxe swing can reach one metre. A voxel target is the opposite of a player or a
## vehicle: the ray is *supposed* to arrive at the block, so hitting the terrain is the success
## case rather than the obstruction. Judging it with `clear_line` rejected every surface block,
## because the segment from the eye to a block's centre always crosses that block's own near
## face first — a player could not mine the ground they were standing on.
##
## The test is therefore "is the first thing the ray meets on this metre's own surface": the
## body it strikes must be the voxel terrain, and the strike point must lie on the target's
## cube including its faces. Anything else (a wall between, another player, a loaded mesh) is a
## real obstruction.
##
## Including the faces is not cosmetic. A ray aimed at a surface block lands on its *top*, at
## exactly `y + 1.0`, and `floori` of that point names the block above — so an exact-cell
## comparison rejected every surface block a second time, one metre out instead of one face
## out. A face is shared by the two blocks that meet there, and reaching it does reach the lane.
## Whether a strike point counts as reaching one metre. Split out from the raycast because it is
## the part that was wrong: it used to compare whole cells, which rejected every surface block
## twice over (once for the target's own face blocking the segment, once for that face naming
## the block above). A face is shared, so the test is a cube test with sub-millimetre slack.
static func strike_reaches(metre: Vector3i, point: Vector3) -> bool:
	var low := Vector3(metre) - Vector3.ONE * FACE_EPSILON
	var high := Vector3(metre) + Vector3.ONE * (1.0 + FACE_EPSILON)
	return point.x >= low.x and point.y >= low.y and point.z >= low.z \
		and point.x <= high.x and point.y <= high.y and point.z <= high.z

func clear_to_metre(from: Vector3, metre: Vector3i) -> bool:
	var centre := Vector3(metre) + Vector3.ONE * 0.5
	var query := PhysicsRayQueryParameters3D.create(from, centre, 1)
	var hit := authority.session.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		# Nothing solid between here and there: the metre itself was already read as solid, so
		# this is a hit on a block whose collision is not loaded yet.
		return true
	return strike_reaches(metre, hit.position)

## Slack for a strike point that lands exactly on a shared face. Sub-millimetre: enough to absorb
## float error at a face, far too small to accept a neighbouring metre.
const FACE_EPSILON := 0.001

func base_distance(from: Vector3, id: String) -> float:
	var core: Dictionary = authority.committed.get("construction", {}).get("buildings", {}).get(base_building(id), {})
	var delta := from - base_position(id)
	if core.is_empty(): return delta.length()
	var half := ConstructionSite.half_size(int(core.rotation))
	return Vector3(maxf(0, absf(delta.x) - half.x), delta.y, maxf(0, absf(delta.z) - half.y)).length()

func base_route(from: Vector2i, id: String) -> Array[Vector2i]:
	var base := base_position(id)
	var center := Vector2i(((Vector2(base.x, base.z) - authority.nav.origin) / authority.nav.CELL).round())
	if base_building(id).is_empty(): return authority.nav.find_path(from, center)
	# Core centers are solid. Approach a reachable perimeter cell, never the
	# building interior or the old unrelated depot fallback.
	var best: Array[Vector2i] = []
	for y in range(center.y - 3, center.y + 4):
		for x in range(center.x - 3, center.x + 4):
			var cell := Vector2i(x, y)
			if not authority.nav.grid.is_in_boundsv(cell) or authority.nav.grid.is_point_solid(cell): continue
			if base_distance(position(Vector2(cell)), id) > 2.5: continue
			var route: Array[Vector2i] = authority.nav.find_path(from, cell)
			if not route.is_empty() and (best.is_empty() or route.size() < best.size()): best = route
	return best

func tick(delta: float) -> bool:
	apply_health()
	if not authority.committed.resources.has("ruins"):
		settle("seed_ruins", {"ruin_ids": authority.nav.samples.ruins.keys()})
		return true
	if not queue.is_empty():
		command(queue.pop_front())
		return true
	if modern() and vehicles_step(): return true
	if dangerous():
		status = "危险：居民避险，加工暂停"
		if Time.get_ticks_msec() >= due:
			due = Time.get_ticks_msec() + 1100
			defense_step()
		return true
	if modern() and Time.get_ticks_msec() >= production_due:
		production_due = Time.get_ticks_msec() + 1100
		for building_id in authority._construction().buildings:
			var b: Dictionary = authority._construction().buildings[building_id]
			if b.status != "completed" or b.get("type") not in ["farm", "hospital"]: continue
			if Time.get_unix_time_from_system() < float(b.get("last_production", 0)) + 10: continue
			if not authority.can_manage(str(b.get("owner", ""))): continue
			var stock := authority.inventory(str(b.owner))
			if b.type == "hospital" and (int(stock.get("herbs", 0)) < 2 or int(stock.get("medicine", 0)) >= 20): continue
			if b.type == "farm" and int(stock.get(b.get("crop", "wheat"), 0)) >= 100: continue
			settle("produce", {"building": building_id})
			return true
	var id := worker()
	if id.is_empty():
		status = "未配置加工" if data().order.is_empty() else "已停工"
		return false
	var sim := authority.simulation
	var unit: FieldUnit = sim.units.get(id)
	if unit == null or unit.health <= 0:
		status = "工人不可用"
		return false
	if unit.cargo > 0 or unit.reserved:
		status = "先交付回收货物"
		return false
	var order: Dictionary = data().order
	if modern() and not authority.can_manage(str(order.get("owner", ""))):
		status = "据点已失守，生产停止"
		return false
	var stock: Dictionary = authority.inventory(str(order.get("owner", ""))) if modern() else authority.committed.inventory
	var goal := authority.nav.depot
	if order.phase == "input":
		goal = station(str(order.building), Vector2i(unit.cell_position.round()))
	if goal.x < 0:
		status = "无路：工位不可达"
		return false
	if order.phase == "idle":
		if int(stock.get("alloy", 0)) >= 20:
			status = "加工材料已满（20）"
			return false
		if int(stock.get("scrap", 0)) < 2:
			status = "缺料：需要 2 废料"
			return false
	status = "搬运原料 → 工位" if order.phase == "input" else ("搬运成品 → 仓库" if order.phase == "output" else "领取原料")
	if not sim._move(unit, goal, delta):
		if unit.path.is_empty(): status = "无路：运输暂停"
		return false
	if Time.get_ticks_msec() < due: return false
	due = Time.get_ticks_msec() + 1100
	var action := "pickup" if order.phase == "idle" else ("process" if order.phase == "input" else "deliver")
	status = "加工 %d/3" % int(order.progress) if action == "process" else status
	settle(action, {})
	return true

func station(building_id: String, from: Vector2i) -> Vector2i:
	var building: Dictionary = authority._construction().buildings.get(building_id, {})
	if building.is_empty(): return Vector2i(-1, -1)
	var center := Vector2i(building.cell[0], building.cell[1])
	for offset in [Vector2i(0, 3), Vector2i(3, 0), Vector2i(0, -3), Vector2i(-3, 0)]:
		var target: Vector2i = center + offset
		if authority.nav.grid.is_in_boundsv(target) and not authority.nav.grid.is_point_solid(target) and not authority.nav.find_path(from, target).is_empty(): return target
	return Vector2i(-1, -1)

func settle(action: String, payload: Dictionary) -> Dictionary:
	authority.busy = true
	# Medical commands retain the client's revision so two distinct clicks on
	# the same state cannot charge twice. Journal retries keep command_id.
	if action not in ["heal", "revive", "start", "crop", "repair", "die", "respawn", "craft_armor", "wear_armor", "charge_shield", "queue_vehicle", "cancel_vehicle", "dismantle_vehicle", "repair_vehicle"]:
		payload["industry_revision"] = int(data().revision)
	var response := await authority.industry_commit(action, payload)
	if not response.has("error"):
		authority._accept_state(response)
		apply_health()
		if action == "spawn_resident": place_resident(payload)
	elif BlockHTTP.retryable(response):
		authority.session._fail("Industry persistence ambiguous; stopped")
	else:
		status = {"gather_cargo_pending": "等待回收货物存档确认", "industry_not_due": "等待加工／攻击间隔", "insufficient_inventory": "缺料：需要 2 废料", "alloy_capacity": "加工材料已满（20）"}.get(str(response.error), "暂停：" + str(response.error))
		if action in ["pickup", "process", "deliver", "tick"] and response.error not in ["gather_cargo_pending", "industry_not_due", "insufficient_inventory", "alloy_capacity"]:
			authority.session._fail("Industry step rejected: " + str(response.error))
	authority.busy = false
	return response

func shot_error(from: Vector3, aim: Vector3, target: Vector3, target_building: String = "") -> String:
	var offset := target - from
	if offset.length() > 24.0: return "out_of_range"
	var direction := (aim - from).normalized()
	var projection := direction.dot(offset)
	if projection <= 0 or (offset - direction * projection).length() > 0.9: return "aim_missed"
	if not clear_line(from, target, target_building): return "shot_blocked"
	return ""

## The mining layer over this authority's voxel surface, or `null` on the heightfield path,
## where the world is not made of blocks and there is nothing a pickaxe can break.
func mining() -> RefCounted:
	if authority == null: return null
	var source: VoxelSurface = authority.nav.voxel_source if authority.nav != null else null
	if source == null: return null
	if mine_layer == null or mine_layer.surface != source:
		mine_layer = VoxelMine.new(source)
	return mine_layer

## Apply the swings that just settled, and hand back the edits so the session can broadcast
## them. Blocks are only removed after the reducer committed, for the same reason a tree is
## only felled after the counter reached its limit: a rejected or retried command must not
## leave a hole behind.
func mine_world(hits: Array) -> Array[Dictionary]:
	var layer := mining()
	if layer == null: return []
	return layer.take(hits)

## The harvest layer over this authority's voxel surface, or `null` on the heightfield path
## (tests and the local laboratory), where there is no vegetation in the world to harvest.
## Passing `null` back is deliberate: a caller that assumes it can always harvest would
## otherwise credit resources for a block that was never generated.
func harvest() -> RefCounted:
	if authority == null:
		return null
	# Prefer the session's layer: the server executor and the client reconcile then share one
	# felled-id memory, so a tree cannot be removed twice in a single run.
	var shared := authority.session.harvest_layer if authority.session != null else null
	if shared != null:
		return shared
	var source: VoxelSurface = authority.nav.voxel_source if authority.nav != null else null
	if source == null:
		# Heightfield path (tests, local laboratory): no vegetation exists in the world, so
		# there is nothing to harvest and no counter to advance.
		harvest_layer = null
		return null
	if harvest_layer == null or harvest_layer.surface != source:
		harvest_layer = VoxelHarvestScript.new(source)
	return harvest_layer

## Counters the world must agree with: what the committed snapshot says was already harvested.
func harvested() -> Dictionary:
	return authority.committed.resources.get("harvested", {}) if authority != null else {}

func harvest_error(from: Vector3, resource: Dictionary, action: String) -> String:
	if resource.is_empty() or resource.kind != ("tree" if action == "chop" else "crop"): return "resource_missing"
	var target: Vector3 = resource.position + Vector3.UP * 0.6
	if from.distance_to(target) > 4.0: return "harvest_out_of_range"
	if not clear_line(from, target): return "shot_blocked"
	return ""

func workshop_error(actor: String, building_id: String, kind: String = Equipment.WORKSHOP) -> String:
	var index := authority.session.actor_ids.find(actor)
	var b: Dictionary = authority._construction().buildings.get(building_id, {})
	if index < 0 or health(actor) <= 0: return "player_dead"
	if b.get("type") != kind or b.get("status") != "completed" or b.get("owner") != actor: return "equipment_workshop_required" if kind == Equipment.WORKSHOP else "vehicle_factory_required"
	var at := authority.nav.world_xz(Vector2(b.cell[0], b.cell[1]))
	var target := Vector3(at.x, float(b.height) + 1.0, at.y)
	var from: Vector3 = authority.session.actors[index].position
	if from.distance_to(target) > 8.0: return "workshop_out_of_range"
	return "" if clear_line(from, target, building_id) else "shot_blocked"

## Backpack stock moves only beside the actor's own active base (ship marker or
## outpost core) or one of their completed scrap stores in this block.
func stash_error(actor: String) -> String:
	var index := authority.session.actor_ids.find(actor)
	if index < 0 or health(actor) <= 0: return "player_dead"
	var anchors := {}
	if authority.committed.get("campaign", {}).get("assets", {}).get(actor, {}).get("status") == "active":
		anchors[base_building(actor)] = base_position(actor)
	var buildings: Dictionary = authority._construction().buildings
	for id: String in buildings:
		var b: Dictionary = buildings[id]
		if b.get("owner") == actor and b.get("type") == "scrap_store" and b.get("status") == "completed":
			var at := authority.nav.world_xz(Vector2(b.cell[0], b.cell[1]))
			anchors[id] = Vector3(at.x, float(b.height) + 1.0, at.y)
	if anchors.is_empty(): return "asset_required"
	var from: Vector3 = authority.session.actors[index].position + Vector3.UP * 0.3
	for id: String in anchors:
		if from.distance_to(anchors[id]) <= Equipment.STASH_REACH and clear_line(from, anchors[id], id): return ""
	return "stash_out_of_range"

## Nearest free, walkable nav cell around the actor's ship marker (or the
## depot fallback base_position uses) with a route to the gathering source;
## (-1, -1) when the ship is crowded in.
func resident_spawn_cell(actor: String) -> Vector2i:
	var nav := authority.nav
	var cell: Array = authority.committed.get("campaign", {}).get("assets", {}).get(actor, {}).get("cell", [16, 16])
	var center := Vector2i(cell[0], cell[1])
	if nav.grid.is_point_solid(center) or nav.find_path(center, nav.source).is_empty(): center = nav.depot
	var taken := {}
	for unit: FieldUnit in authority.simulation.units.values(): taken[Vector2i(unit.cell_position.round())] = true
	for radius in range(1, 4):
		for y in range(center.y - radius, center.y + radius + 1):
			for x in range(center.x - radius, center.x + radius + 1):
				var candidate := Vector2i(x, y)
				if maxi(absi(x - center.x), absi(y - center.y)) != radius or taken.has(candidate): continue
				if not nav.grid.is_in_boundsv(candidate) or nav.grid.is_point_solid(candidate): continue
				if nav.find_path(candidate, nav.source).is_empty() or not authority._can_move(Vector2(candidate), Vector2(candidate)): continue
				return candidate
	return Vector2i(-1, -1)

## The committed resident enters the running field at its committed cell. The
## cell was checked before commit; failing now would desynchronise the roster.
func place_resident(payload: Dictionary) -> void:
	var id := str(payload.resident)
	# A replayed receipt may name a resident restored from the field snapshot.
	if not authority.simulation.units.has(id) and authority.simulation.spawn(Vector2i(payload.cell[0], payload.cell[1]), 0, id) == null:
		authority.session._fail("Committed resident could not be placed; stopped")
		return
	authority.simulation.work_orders[id] = authority.committed.residents[id].work

func command(task: Dictionary) -> void:
	var session := authority.session
	var peer := int(task.peer)
	if not session.members.has(peer) or session.members[peer].epoch != task.epoch: return
	var error := ""
	var payload := task.duplicate(true)
	for key in ["action", "request_id", "aim"]: payload.erase(key)
	if task.action == "respawn" and modern():
		if session.barrier >= 31 or session.requests.size() >= 16:
			if peer in session.multiplayer.get_peers(): session.industry_result.rpc_id(peer, session.generation, task.request_id, "busy_or_unavailable")
		else:
			session.requests.append({"kind": "respawn", "peer": peer, "epoch": task.epoch, "actor": task.actor, "request_id": task.request_id, "payload": payload})
		return
	if not modern() and task.actor != authority.committed.get("owner"): error = "owner_required"
	elif task.action == "configure" and int(task.industry_revision) != int(data().revision): error = "industry_revision_conflict"
	elif task.action in ["craft_armor", "charge_shield"]:
		error = workshop_error(str(task.actor), str(task.building))
	elif task.action in ["deposit", "withdraw"]:
		error = stash_error(str(task.actor))
	elif task.action == "spawn_resident":
		var at := resident_spawn_cell(str(task.actor))
		if at.x < 0: error = "resident_spawn_blocked"
		else:
			# Request-derived id: a retried command reuses it and the journal dedupes.
			payload.resident = "r" + str(task.request_id).left(12)
			payload.sex = task.target
			payload.cell = [at.x, at.y]
			for key in ["building", "enabled", "target", "slot"]: payload.erase(key)
	elif task.action in ["queue_vehicle", "cancel_vehicle", "dismantle_vehicle", "repair_vehicle"]:
		var v: Dictionary = data().get("vehicles", {}).get(str(task.get("vehicle", "")), {})
		var building := str(task.get("building", "")) if task.action == "queue_vehicle" else str(v.get("factory", ""))
		error = workshop_error(str(task.actor), building, "vehicle_factory")
		# A wreck or a crippled vehicle can be salvaged where it lies.
		if not error.is_empty() and task.action == "dismantle_vehicle" and v.get("status") in ["ready", "wrecked"] and not vehicle_state(v).get("mobile", false):
			error = vehicle_reach_error(str(task.actor), str(task.vehicle), v)
	elif task.action == "vehicle_board":
		var unit: FieldUnit = authority.simulation.units.get(str(task.get("resident", "")))
		if unit == null or unit.health <= 0: error = "resident_unavailable"
		elif unit.cargo > 0 or unit.reserved: error = "gather_cargo_pending"
	elif task.action in ["vehicle_order", "vehicle_task"]:
		var v: Dictionary = data().get("vehicles", {}).get(str(task.get("vehicle", "")), {})
		var point = task.get("goal") if task.action == "vehicle_order" else task.get("anchor")
		var requested := Vector2i(int(point[0]), int(point[1])) if point is Array and point.size() == 2 and (point[0] is int or point[0] is float) and (point[1] is int or point[1] is float) else Vector2i(-1, -1)
		if v.get("owner") != task.actor: error = "vehicle_owner_required"
		elif v.get("status") == "wrecked": error = "vehicle_wrecked"
		elif v.get("status") != "ready": error = "vehicle_not_ready"
		elif task.action == "vehicle_task" and task.get("task") != "harvest": payload.erase("anchor")
		elif not vehicle_state(v).get("mobile", false): error = "vehicle_immobile"
		else:
			var target := vehicle_goal(str(task.vehicle), v, requested)
			if target.x < 0: error = "vehicle_no_route"
			else: payload["goal" if task.action == "vehicle_order" else "anchor"] = [target.x, target.y]
	elif task.action == "start":
		var spawn_cell := Vector2i(-1, -1)
		for offset in [Vector2i(0, -6), Vector2i(6, 0), Vector2i(-6, 0), Vector2i(0, 6)]:
			var candidate: Vector2i = authority.nav.source + offset
			if not authority.nav.grid.is_in_boundsv(candidate) or authority.nav.grid.is_point_solid(candidate): continue
			if authority.nav.find_path(candidate, authority.nav.source).is_empty(): continue
			var clear := true
			for actor: ArenaActor in session.actors:
				if position(Vector2(candidate)).distance_to(actor.position) < 8.0: clear = false
			if clear:
				spawn_cell = candidate
				break
		if spawn_cell.x < 0: error = "enemy_spawn_blocked"
		else: payload.cell = [spawn_cell.x, spawn_cell.y]
	elif task.action in ["heal", "revive"] and session.actor_ids.find(task.target) < 0:
		error = "active_target_required"
	elif task.action in ["heal", "revive"] and modern():
		var healer: int = session.actor_ids.find(task.actor)
		var patient: int = session.actor_ids.find(task.target)
		if healer < 0 or patient < 0: error = "active_target_required"
		elif session.actors[healer].position.distance_to(session.actors[patient].position) > 4.0: error = "medical_out_of_range"
		elif not clear_line(session.actors[healer].position + Vector3.UP, session.actors[patient].position + Vector3.UP): error = "shot_blocked"
	elif task.action in ["chop", "harvest"]:
		var index: int = session.actor_ids.find(task.actor)
		var layer := harvest()
		if index < 0 or health(task.actor) <= 0: error = "player_dead"
		elif layer == null: error = "resource_missing"
		else:
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			# The world answers, not a claim: a target whose blocks are already gone resolves empty
			# even when the client is certain it is standing in front of a tree.
			error = harvest_error(from, layer.resolve(task.target, harvested()), task.action)
	elif task.action == "dig":
		# Retired: a dig used to name an OSM building and spend one of its two units. Mining is
		# now per metre through `melee`, where the world decides what is reachable and the block
		# decides what it pays. The command stays rejected rather than silently doing nothing so
		# an old client gets an answer it can display.
		error = "dig_retired"
	elif task.action == "place":
		# A placed block still has to be a metre the player can reach and one the world is
		# currently empty at. The reducer owns the price and the legality of the block id; this
		# owns "is that metre actually empty in front of you".
		#
		# The block id arrives in the `slot` field because that is what the shared industry
		# command already carries for free integers; it is moved to `block` here so the reducer
		# reads one name instead of two.
		payload.block = int(task.get("slot", VoxelBlockCatalog.AIR))
		payload.erase("slot")
		var index: int = session.actor_ids.find(task.actor)
		var metre: Vector3i = VoxelMine.parse(str(task.get("target", "")))
		var mine := mining()
		if index < 0 or health(task.actor) <= 0: error = "player_dead"
		elif mine == null: error = "block_not_placeable"
		elif metre.x == VoxelMine.INVALID: error = "invalid_field_integer"
		else:
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			if from.distance_to(Vector3(metre) + Vector3.ONE * 0.5) > VoxelWorldNode.DIG_REACH: error = "block_out_of_range"
			elif not session.surface.covers(float(metre.x) + 0.5, float(metre.z) + 0.5): error = "block_out_of_range"
			elif not VoxelWorldNode.open_for_placing(session.surface.block_at(metre)): error = "block_occupied"
	elif task.action == "melee":
		var index: int = session.actor_ids.find(task.actor)
		var item := Equipment.equipped(Equipment.backpack(data().players.get(task.actor, {})))
		if index < 0 or health(task.actor) <= 0: error = "player_dead"
		elif item == "gun": error = "melee_required"
		else:
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			payload.melee_targets = resolve_melee(str(task.actor), from, task.aim, item)
	elif task.action == "shoot":
		var index: int = session.actor_ids.find(task.actor)
		if index < 0 or health(task.actor) <= 0: error = "player_dead"
		elif Equipment.equipped(Equipment.backpack(data().players.get(task.actor, {}))) != "gun": error = "gun_required"
		elif modern():
			var hit := resolve_shot(str(task.actor), session.actors[index].position + Vector3.UP * 0.3, task.aim)
			error = str(hit.get("error", ""))
			if error.is_empty():
				task.action = hit.action
				payload.target = hit.target
				if hit.has("part"): payload.part = hit.part
		elif not dangerous(): error = "defense_inactive"
		else:
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			error = shot_error(from, task.aim, enemy_position())
	if error.is_empty():
		var response := await settle(task.action, payload)
		error = str(response.get("error", ""))
		# A harvest that reached its hit limit now leaves the world: the reducer owns the counter
		# and the credit, this owns the blocks. Only the commit decides, so a rejected or retried
		# command cannot fell a tree twice.
		if error.is_empty() and task.action in ["chop", "harvest"] and payload.has("target"):
			var layer := harvest()
			if layer != null: layer.reconcile(harvested())
		if error.is_empty() and task.action == "place" and payload.has("target"):
			# Placement is written from the state the reducer just charged for, so the metre and
			# the block cannot differ from what was paid.
			if session.solid != null:
				var metre: Vector3i = VoxelMine.parse(str(payload.get("target", "")))
				if session.solid.place(metre, int(payload.get("block", VoxelBlockCatalog.AIR))):
					if session.surface != null: session.surface.refresh()
					session.broadcast_voxel_edits([{"position": metre, "block": int(payload.get("block", VoxelBlockCatalog.AIR))}])
		if error.is_empty() and task.action == "melee" and payload.has("melee_targets"):
			# The same split as a felling: the reducer settled the payout, this removes the metres
			# it paid for, and only after the commit. `take()` re-reads each metre through `dig`,
			# so a block somebody else already removed contributes no edit and no duplicate
			# broadcast.
			var edits := mine_world(payload.melee_targets)
			if not edits.is_empty(): session.broadcast_voxel_edits(edits)
	if peer in session.multiplayer.get_peers(): session.industry_result.rpc_id(peer, session.generation, task.request_id, error)
	authority._publish_view()

func resolve_melee(actor: String, from: Vector3, aim: Vector3, item: String) -> Array:
	var candidates: Array[Dictionary] = []
	if dangerous(): candidates.append({"kind": "enemy", "id": "", "position": enemy_position()})
	for index in authority.session.actor_ids.size():
		var id: String = authority.session.actor_ids[index]
		if id != actor and health(id) > 0:
			candidates.append({"kind": "player", "id": id, "position": authority.session.actors[index].position + Vector3.UP * 0.3})
	if modern():
		for id: String in data().get("vehicles", {}):
			var v: Dictionary = data().vehicles[id]
			if v.owner == actor or v.status != "ready": continue
			var points := vehicle_points(id, v)
			var nearest := -1
			for uid: int in points:
				if nearest < 0 or from.distance_squared_to(points[uid]) < from.distance_squared_to(points[nearest]): nearest = uid
			if nearest >= 0: candidates.append({"kind": "vehicle", "id": id, "part": nearest, "position": points[nearest]})
	var reach := float(Equipment.ITEMS[item].reach)
	var layer := harvest()
	if layer != null:
		# One sweep covers the weapon's own reach, so a hedge cannot hide a tree further away
		# than the arm can hit. `targets()` reads the blocks that exist, which is why this no
		# longer needs the per-tile RNG cache `melee_tiles` used to hold.
		for entry: Dictionary in layer.targets(from, reach, "", harvested()):
			candidates.append({"kind": entry.kind, "id": entry.id, "position": entry.position + Vector3.UP * 0.6})
	if item == "pickaxe":
		# Mining is a swing like any other: the world answers with the metres the pickaxe can
		# actually reach, so a client cannot name a block it is not standing next to and a
		# stale click on a hole the server already dug resolves to nothing. The old ruin loop
		# walked 30039 OSM footprints per swing; this walks a 3 m neighbourhood.
		var mine := mining()
		if mine != null:
			for entry: Dictionary in mine.swing(from, aim, reach):
				candidates.append(entry)
	candidates.sort_custom(func(a: Dictionary, b: Dictionary): return from.distance_squared_to(a.position) < from.distance_squared_to(b.position))
	var hits: Array = []
	for candidate in candidates:
		var voxel: bool = candidate.kind == "voxel"
		var metre := VoxelMine.parse(str(candidate.get("id", ""))) if voxel else Vector3i.ZERO
		var reachable := clear_to_metre(from, metre) if voxel else clear_line(from, candidate.position)
		if Equipment.in_sector(from, aim, candidate.position, item) and reachable:
			var hit := {"kind": candidate.kind, "id": candidate.id}
			if candidate.has("part"): hit.part = candidate.part
			# A mined metre travels with its block id: the reducer derives the payout from it,
			# and the executor re-reads the same metre before the blocks come out.
			if candidate.has("block"): hit.block = candidate.block
			if voxel and metre.x != VoxelMine.INVALID: hit.metre = metre
			hits.append(hit)
			if hits.size() >= 64: break
	return hits

func should_approach(distance: float) -> bool:
	return distance > 2.5

func approach_cell(current: Vector2, waypoint: Vector2, player_cell: Vector2) -> Vector2:
	# A full 2m step can overshoot the melee gap when the player is off-grid.
	var step := clampf(current.distance_to(player_cell) - 1.0, 0.0, 1.0)
	return current.move_toward(waypoint, step)

func defense_step() -> void:
	var session := authority.session
	var cell: Array = data().defense.cell
	var current := Vector2(cell[0], cell[1])
	var next := current
	# The nearest live player or working part of any vehicle.
	var mark := {}
	var distance := INF
	for index in session.actor_ids.size():
		if health(session.actor_ids[index]) <= 0: continue
		var candidate: float = position(current).distance_to(session.actors[index].position)
		if candidate < distance:
			distance = candidate
			mark = {"player": session.actor_ids[index], "point": session.actors[index].position + Vector3.UP * 0.3}
	if modern():
		for id: String in data().get("vehicles", {}):
			var v: Dictionary = data().vehicles[id]
			if v.status != "ready": continue
			var points := vehicle_points(id, v)
			for uid: int in points:
				var candidate: float = position(current).distance_to(points[uid])
				if candidate < distance:
					distance = candidate
					mark = {"vehicle": id, "part": uid, "point": points[uid]}
	var victim := ""
	var struck := {}
	if not mark.is_empty():
		var point: Vector3 = mark.point
		var player_cell := (Vector2(point.x, point.z) - authority.nav.origin) / authority.nav.CELL
		var goal := Vector2i(player_cell.round())
		if should_approach(distance) and authority.nav.grid.is_in_boundsv(goal) and not authority.nav.grid.is_point_solid(goal):
			var path := authority.nav.find_path(Vector2i(current.round()), goal)
			if path.size() > 1: next = approach_cell(current, Vector2(path[1]), player_cell)
		if position(next).distance_to(point) <= 2.5 and clear_line(position(next), point):
			if mark.has("player"): victim = mark.player
			else: struck = mark
	var hit_base := false
	if modern():
		var base_id := str(data().defense.base)
		var base := base_position(base_id)
		if mark.is_empty() or base_distance(position(current), base_id) < distance:
			victim = ""
			struck = {}
			var route := base_route(Vector2i(current.round()), base_id)
			if base_distance(position(current), base_id) > 2.5 and route.size() > 1: next = approach_cell(current, Vector2(route[1]), Vector2(route[-1]))
			hit_base = base_distance(position(next), base_id) <= 2.5 and clear_line(position(next), base, base_building(base_id))
	var payload := {"cell": [next.x, next.y], "target": victim}
	var volleys := []
	var enemy := position(next)
	if modern():
		payload["hit_base"] = hit_base
		if not struck.is_empty():
			payload.vehicle = struck.vehicle
			payload.part = struck.part
		for id: String in data().get("vehicles", {}):
			var v: Dictionary = data().vehicles[id]
			var stats := vehicle_stats(v)
			if v.status != "ready" or int(stats.get("damage", 0)) <= 0: continue
			var muzzle := vehicle_muzzle(id, v)
			if muzzle.distance_to(enemy) <= float(stats.range) and clear_line(muzzle, enemy): volleys.append(id)
		if not volleys.is_empty(): payload.volleys = volleys
	var defense: Dictionary = data().defense
	var turrets := turret_volleys(enemy, str(defense.get("base", ""))) if defense.status == "active" else []
	if not turrets.is_empty(): payload.turrets = turrets
	# Cover is the executor's attestation: the reducer cannot see geometry.
	if not victim.is_empty() and in_cover(victim): payload.cover = true
	var response := await settle("tick", payload)
	if not response.has("error"):
		for id in volleys: vehicle_shot(id, enemy)
		for id in turrets: turret_shot(id, enemy)

## Built turrets that can currently bear on the enemy, bounded by the same
## limit the reducer enforces. Ownership is the defender's: a turret belongs to
## the base it stands in, so only the defended owner's turrets open fire.
## Completed sentries of the same owner extend that reach; the bonus is capped
## so a wall of sentries can never outrange the field.
func turret_volleys(enemy: Vector3, base_id: String) -> Array:
	var ready: Array = []
	var reach := TURRET_RANGE + sentry_bonus(base_id)
	for id: String in authority._construction().get("buildings", {}):
		var b: Dictionary = authority._construction().buildings[id]
		if b.get("type") != "turret" or b.get("status") != "completed": continue
		if str(b.get("owner", "")) != base_id: continue
		var muzzle := turret_muzzle(b)
		if muzzle.distance_to(enemy) > reach: continue
		if not clear_line(muzzle, enemy): continue
		ready.append(id)
		if ready.size() >= IndustryAuthority.BLOCK_TURRET_LIMIT: break
	return ready

## Stacked reach from this owner's completed sentries, capped at the reducer's
## limit. Read from committed buildings so a client cannot claim the bonus.
func sentry_bonus(base_id: String) -> float:
	var count := 0
	for id: String in authority._construction().get("buildings", {}):
		var b: Dictionary = authority._construction().buildings[id]
		if b.get("type") == "sentry" and b.get("status") == "completed" and str(b.get("owner", "")) == base_id: count += 1
	return minf(IndustryAuthority.SENTRY_RANGE_LIMIT, float(count) * IndustryAuthority.SENTRY_RANGE_BONUS)

## A defender standing inside a completed bunker of their own takes reduced
## enemy damage. Cover is derived from committed cells and the defender's real
## position, so the client never submits it.
func in_cover(actor: String) -> bool:
	var index := authority.session.actor_ids.find(actor)
	if index < 0 or index >= authority.session.actors.size(): return false
	var at: Vector2 = Vector2(authority.session.actors[index].position.x, authority.session.actors[index].position.z)
	for id: String in authority._construction().get("buildings", {}):
		var b: Dictionary = authority._construction().buildings[id]
		if b.get("type") != "bunker" or b.get("status") != "completed": continue
		if str(b.get("owner", "")) != actor: continue
		var centre := authority.nav.world_xz(Vector2(b.cell[0], b.cell[1]))
		if centre.distance_to(at) <= IndustryAuthority.BUNKER_COVER_RADIUS: return true
	return false

## Muzzle point: the cell centre, raised above the hatch the art sits on.
func turret_muzzle(building: Dictionary) -> Vector3:
	var at := authority.nav.world_xz(Vector2(building.cell[0], building.cell[1]))
	return Vector3(at.x, authority.nav.ground_at(at.x, at.y) + TURRET_MUZZLE, at.y)

func resolve_shot(actor: String, from: Vector3, aim: Vector3) -> Dictionary:
	var candidates: Array[Dictionary] = []
	if dangerous(): candidates.append({"action": "shoot", "target": "", "position": enemy_position()})
	for index in authority.session.actor_ids.size():
		var id: String = authority.session.actor_ids[index]
		if id == actor or data().players.get(id, {}).get("life") == "dead": continue
		candidates.append({"action": "execute" if health(id) <= 0 else "attack_player", "target": id, "position": authority.session.actors[index].position + Vector3.UP * 0.3})
	for id in authority.committed.campaign.assets:
		if id == actor or authority.committed.campaign.assets[id].status != "active": continue
		candidates.append({"action": "attack_base", "target": id, "position": base_position(id), "building": base_building(id)})
	for id: String in data().get("vehicles", {}):
		var v: Dictionary = data().vehicles[id]
		if v.owner == actor or v.status != "ready": continue
		var points := vehicle_points(id, v)
		for uid: int in points: candidates.append({"action": "attack_vehicle", "target": id, "part": uid, "position": points[uid]})
	var best := INF
	var hit := {"error": "aim_missed"}
	for candidate in candidates:
		var distance: float = from.distance_to(candidate.position)
		if distance < best and shot_error(from, aim, candidate.position, str(candidate.get("building", ""))).is_empty():
			best = distance
			hit = candidate
	return hit

## Condition after the committed part damage, cached per blueprint and damage.
func vehicle_state(v: Dictionary) -> Dictionary:
	var key := str(v.get("hash", "")) + JSON.stringify(v.get("damage", {}), "", true)
	if not vehicle_stats_cache.has(key):
		if vehicle_stats_cache.size() > 64: vehicle_stats_cache.clear()
		vehicle_stats_cache[key] = VehicleDamage.condition(v.get("blueprint", {}), v.get("damage", {}))
	return vehicle_stats_cache[key]

## Id of the vehicle a resident is driving, or "".
func vehicle_driven_by(resident: String) -> String:
	var vehicles: Dictionary = data().get("vehicles", {})
	for id in vehicles:
		if str(vehicles[id].get("driver", "")) == resident: return str(id)
	return ""

## Stats used for motion: a resident driver lifts top speed and turn rate.
static func vehicle_driven(v: Dictionary, stats: Dictionary) -> Dictionary:
	if not v.has("driver"): return stats
	var out := stats.duplicate()
	out.speed = float(stats.get("speed", 1.0)) * DRIVER_BONUS
	out.turn = float(stats.get("turn", 60.0)) * DRIVER_BONUS
	return out

## Stats of the parts still working; empty for a wreck.
func vehicle_stats(v: Dictionary) -> Dictionary:
	return vehicle_state(v).get("stats", {})

func vehicle_position(id: String, v: Dictionary) -> Vector3:
	var at := vehicle_planar(id, v)
	return Vector3(at.x, vehicle_height(id, v, at), at.y)

## Locomotion of the working parts; a crippled mix falls back to ground rules.
static func vehicle_kind(stats: Dictionary) -> String:
	var kinds: Array = stats.get("locomotion_kinds", [])
	return str(kinds[0]) if kinds.size() == 1 else "wheel"

## Ride height: ground vehicles sit on the (lowered) bed, hovercraft on the
## water surface, and rotorcraft climb to cruise height along a route (45°
## take-off and landing) or hold it while parked over water.
func vehicle_height(id: String, v: Dictionary, at: Vector2) -> float:
	var samples := authority.nav.samples
	var y := authority.nav.ground_at(at.x, at.y)
	var kind := vehicle_kind(vehicle_stats(v))
	if kind not in ["hover", "rotor"]: return y
	var column := samples.water_column_at(at.x, at.y)
	if column.x < 0.0: y = maxf(y, column.y)
	if kind != "rotor": return y
	if vehicle_motion.has(id):
		var m: Dictionary = vehicle_motion[id].motion
		var s := float(m.s)
		return y + minf(ROTOR_CRUISE, minf(s, Drive.length(m.points) - s))
	return y + (ROTOR_CRUISE if column.x < 0.0 else 0.0)

func vehicle_muzzle(id: String, v: Dictionary) -> Vector3:
	return vehicle_position(id, v) + Vector3.UP * 1.5

## World-space centre of every working part, keyed by uid.
func vehicle_points(id: String, v: Dictionary) -> Dictionary:
	var key := "centers:" + str(v.get("hash", ""))
	if not vehicle_stats_cache.has(key): vehicle_stats_cache[key] = VehicleDamage.centers(v.get("blueprint", {}))
	var centers: Dictionary = vehicle_stats_cache[key]
	var at := vehicle_position(id, v)
	var yaw := vehicle_yaw(id, v)
	var out := {}
	for uid in vehicle_state(v).get("alive", []):
		if centers.has(uid): out[uid] = VehicleDamage.world_point(centers[uid], at, yaw)
	return out

func vehicle_reach_error(actor: String, id: String, v: Dictionary) -> String:
	var index := authority.session.actor_ids.find(actor)
	if index < 0 or health(actor) <= 0: return "player_dead"
	return "" if authority.session.actors[index].position.distance_to(vehicle_position(id, v)) <= VEHICLE_REACH else "vehicle_out_of_range"

static func cell_gap(a: Variant, b: Variant) -> int:
	return maxi(absi(int(a[0]) - int(b[0])), absi(int(a[1]) - int(b[1])))

## Mirrors the reducer: parked on a committed cell beside its own factory.
func vehicle_docked(v: Dictionary) -> bool:
	var b: Dictionary = authority._construction().buildings.get(str(v.get("factory", "")), {})
	if b.get("status") != "completed" or v.has("goal") or not v.has("cell"): return false
	return cell_gap(v.cell, b.cell) <= IndustryAuthority.VEHICLE_DOCK

func vehicle_shot(id: String, to: Vector3) -> void:
	vehicle_shot_seq += 1
	vehicle_shots[id] = {"to": to, "n": vehicle_shot_seq}

## Tracer rows for turrets, keyed by building id, published with the rest of the
## view. `n` is a monotonic sequence so a peer fires exactly one tracer per
## observed volley, whether or not it saw every intermediate frame.
func turret_view() -> Dictionary:
	var out := {}
	for id: String in turret_shots: out[id] = turret_shots[id]
	return out

func turret_shot(id: String, to: Vector3) -> void:
	turret_shot_seq += 1
	turret_shots[id] = {"to": to, "n": turret_shot_seq}

func vehicle_clearance(stats: Dictionary) -> int:
	return int(Drive.CLEARANCE.get(str(stats.get("nav_class", "small")), 0))

## Heights and terrain blocks are fixed per field origin and locomotion
## mode; building blocks follow the live nav grid. Ground vehicles use the nav
## grid as is (water, steep ground and every non-cancelled building). Hovercraft
## also cross open water at its surface height. Rotorcraft fly level over any
## terrain; only buildings stop them.
func vehicle_terrain(kind := "wheel") -> Dictionary:
	var nav := authority.nav
	var mode := kind if kind in ["hover", "rotor"] else "ground"
	if vehicle_terrain_key != str(nav.origin):
		vehicle_terrain_cache = {}
		vehicle_terrain_key = str(nav.origin)
	if not vehicle_terrain_cache.has(mode):
		var heights := PackedFloat32Array()
		heights.resize(nav.WIDTH * nav.WIDTH)
		var blocked := {}
		for y in nav.WIDTH:
			for x in nav.WIDTH:
				var at := nav.world_xz(Vector2(x, y))
				if mode == "rotor": continue
				heights[y * nav.WIDTH + x] = nav.ground_at(at.x, at.y)
				if mode != "hover": continue
				var column := nav.samples.water_column_at(at.x, at.y)
				if column.x < 0.0: heights[y * nav.WIDTH + x] = maxf(heights[y * nav.WIDTH + x], column.y)
				if not nav.floatable(Vector2i(x, y)): blocked[Vector2i(x, y)] = true
		var terrain_only := {}
		for c in authority.terrain_solids: terrain_only[c] = true
		vehicle_terrain_cache[mode] = {"width": nav.WIDTH, "cell": nav.CELL, "height": heights, "blocked": blocked, "terrain": terrain_only}
	# The live terrain is rebuilt only when the building grid changes, so its
	# memoised passability masks (Drive.passable) are shared by every route.
	var live_key := mode + ":" + str(authority.nav_revision)
	if vehicle_terrain_cache.has(live_key): return vehicle_terrain_cache[live_key]
	for key in vehicle_terrain_cache.keys():
		if str(key).begins_with(mode + ":"): vehicle_terrain_cache.erase(key)
	var base: Dictionary = vehicle_terrain_cache[mode]
	var solid := {}
	for y in nav.WIDTH:
		for x in nav.WIDTH:
			var c := Vector2i(x, y)
			if base.blocked.has(c) or (nav.grid.is_point_solid(c) and (mode == "ground" or not base.terrain.has(c))): solid[c] = true
	vehicle_terrain_cache[live_key] = {"width": base.width, "cell": base.cell, "height": base.height, "solid": solid}
	return vehicle_terrain_cache[live_key]

func vehicle_to_cell(at: Vector2) -> Vector2i:
	return Vector2i(((at - authority.nav.origin) / authority.nav.CELL).round())

## Planar world position: live motion first, otherwise the committed cell.
func vehicle_planar(id: String, v: Dictionary) -> Vector2:
	if vehicle_motion.has(id): return Drive.position(vehicle_motion[id].motion)
	var c: Array = v.get("cell", [0, 0])
	return authority.nav.world_xz(Vector2(float(c[0]), float(c[1])))

func vehicle_yaw(id: String, v: Dictionary) -> float:
	return float(vehicle_motion[id].motion.yaw) if vehicle_motion.has(id) else float(v.get("yaw", 0.0))

## Collision footprint of the parts still standing (a wreck keeps its whole
## blueprint): planar radius and height in metres, and clearance class. The
## box is the stats size, the union of the COL_ proxies (which hug the part
## cells), so the server collides without loading any model files.
func vehicle_shape(v: Dictionary) -> Dictionary:
	var stats := vehicle_stats(v)
	if stats.is_empty():
		var key := "full:" + str(v.get("hash", ""))
		if not vehicle_stats_cache.has(key): vehicle_stats_cache[key] = VehicleRules.validate(v.get("blueprint", {})).stats
		stats = vehicle_stats_cache[key]
	var size: Array = stats.get("size", [1.0, 1.0, 1.0])
	return {"radius": maxf(0.5, 0.5 * maxf(float(size[0]), float(size[2]))), "height": float(size[1]), "clearance": vehicle_clearance(stats)}

## Everything a vehicle must not drive into, keyed by id: every placed vehicle
## (wrecks included), live players and residents on foot (unless `people` is
## false). Each body is an upright cylinder {at, y0, y1, radius} plus its nav
## cell and clearance.
func vehicle_bodies(vehicles: Dictionary, people := true) -> Dictionary:
	var nav := authority.nav
	var out := {}
	for id: String in vehicles:
		var v: Dictionary = vehicles[id]
		if v.status in ["building", "arriving"] or not (v.has("cell") or vehicle_motion.has(id)): continue
		var shape := vehicle_shape(v)
		var at := vehicle_planar(id, v)
		var y := vehicle_height(id, v, at)
		out[id] = {"at": at, "y0": y, "y1": y + float(shape.height), "radius": float(shape.radius), "clearance": int(shape.clearance), "cell": vehicle_to_cell(at), "moving": vehicle_motion.has(id)}
	if not people: return out
	var session := authority.session
	if session != null:
		for i in mini(session.actor_ids.size(), session.actors.size()):
			var actor := str(session.actor_ids[i])
			if health(actor) <= 0: continue
			var p: Vector3 = session.actors[i].position
			out["actor:" + actor] = vehicle_person(Vector2(p.x, p.z), p.y)
	var simulation := authority.simulation
	if simulation != null:
		for unit_id: String in simulation.units:
			var unit: FieldUnit = simulation.units[unit_id]
			if unit.health <= 0 or str(simulation.work_orders.get(unit_id, "")) == "driving": continue
			var at := nav.world_xz(unit.cell_position)
			out["unit:" + unit_id] = vehicle_person(at, nav.ground_at(at.x, at.y))
	return out

func vehicle_person(at: Vector2, y: float) -> Dictionary:
	return {"at": at, "y0": y, "y1": y + PERSON_HEIGHT, "radius": PERSON_RADIUS, "clearance": 0, "cell": vehicle_to_cell(at), "moving": true, "person": true}

## Vehicle bodies as obstacles for people, rebuilt at most once a physics frame
## and after every vehicle step.
func vehicle_obstacles() -> Dictionary:
	var frame := Engine.get_physics_frames()
	if frame != vehicle_obstacle_frame:
		vehicle_obstacle_frame = frame
		vehicle_obstacle_cache = vehicle_bodies(data().get("vehicles", {}), false)
	return vehicle_obstacle_cache

## True when a player or resident stepping from `from` to `to` (world xz, feet
## at height y) would walk further into a vehicle. Standing still and walking
## away are always allowed, so nobody is wedged by a vehicle parked on them.
func person_blocked(from: Vector2, to: Vector2, y: float) -> bool:
	return not vehicle_hit("", vehicle_obstacles(), from, to, y, y + PERSON_HEIGHT, PERSON_RADIUS).is_empty()

## Parked vehicles weigh down the resident nav cells people would overlap, so
## resident paths are planned round them instead of into a hold. Weights are
## runtime only and follow the parked set.
func vehicle_nav_weights(bodies: Dictionary) -> void:
	var nav := authority.nav
	var want := {}
	for id: String in bodies:
		var b: Dictionary = bodies[id]
		if b.get("person", false) or b.moving: continue
		var reach := float(b.radius) + PERSON_RADIUS
		var span := ceili(reach / nav.CELL)
		var c: Vector2i = b.cell
		for y in range(c.y - span, c.y + span + 1):
			for x in range(c.x - span, c.x + span + 1):
				var n := Vector2i(x, y)
				if nav.grid.is_in_boundsv(n) and nav.world_xz(Vector2(n)).distance_to(b.at) < reach: want[n] = true
	for n: Vector2i in vehicle_weighted:
		if not want.has(n) and nav.grid.is_in_boundsv(n): nav.grid.set_point_weight_scale(n, 1.0)
	for n: Vector2i in want:
		if not vehicle_weighted.has(n): nav.grid.set_point_weight_scale(n, PERSON_DETOUR)
	vehicle_weighted = want

## Id of the body a vehicle would drive further into by moving from `from` to
## `to` (planar, with height range y0..y1 at `to`), or "". Bodies only meet
## where their height ranges overlap, so a cruising rotorcraft passes over
## ground traffic. Moving away from an overlap is always allowed, so nothing
## is wedged for good by a body it started inside.
static func vehicle_hit(me: String, bodies: Dictionary, from: Vector2, to: Vector2, y0: float, y1: float, radius: float) -> String:
	for id: String in bodies:
		if id == me: continue
		var b: Dictionary = bodies[id]
		if y1 <= float(b.y0) or float(b.y1) <= y0: continue
		var at: Vector2 = b.at
		var reach := radius + float(b.radius)
		var near := to.distance_squared_to(at)
		if near < reach * reach and near < from.distance_squared_to(at) - 0.000001: return id
	return ""

## Occupancy mask (Drive.occupancy) for routing vehicle `me` with `clearance`:
## parked vehicles only, or with `live` every body within LIVE_REACH as well
## (a replan around whatever holds it up). A body so close that its dilated
## footprint covers every cell next to ours is left out, so a vehicle boxed
## in by it can still drive out (the start cell itself is always exempt).
func vehicle_occupancy(me: String, bodies: Dictionary, clearance: int, live := false) -> PackedByteArray:
	var list := []
	var mine: Dictionary = bodies.get(me, {})
	var cell: Vector2i = mine.get("cell", Vector2i(-99, -99))
	var here: Vector2 = mine.get("at", Vector2.INF)
	for id: String in bodies:
		if id == me: continue
		var b: Dictionary = bodies[id]
		if b.moving and not (live and here.distance_to(b.at) <= LIVE_REACH): continue
		var c: Vector2i = b.cell
		if maxi(absi(c.x - cell.x), absi(c.y - cell.y)) < int(b.clearance) + clearance: continue
		list.append([c, int(b.clearance)])
	return Drive.occupancy(authority.nav.WIDTH, list, clearance)

## Nearest cell to `requested` (within 3 cells) reachable from `from` without
## entering `occupied`; (-1, -1) when none.
func vehicle_snap(terrain: Dictionary, from: Vector2i, requested: Vector2i, stats: Dictionary, occupied: PackedByteArray) -> Vector2i:
	var reach := Drive.reach(terrain, from, float(stats.slope), vehicle_clearance(stats), occupied)
	if reach.is_empty(): return Vector2i(-1, -1)
	var w := int(terrain.width)
	for radius in 4:
		var best := Vector2i(-1, -1)
		for y in range(-radius, radius + 1):
			for x in range(-radius, radius + 1):
				var c := requested + Vector2i(x, y)
				if maxi(absi(x), absi(y)) != radius or not Drive.inside(terrain, c) or reach[c.y * w + c.x] == 0: continue
				if best.x < 0 or Vector2(c - requested).length() < Vector2(best - requested).length(): best = c
		if best.x >= 0: return best
	return Vector2i(-1, -1)

## Cell a vehicle commits when it stops short of its goal: where it stands if
## no parked vehicle's footprint covers it, else the nearest free neighbour.
func vehicle_rest(id: String, v: Dictionary, at: Vector2, bodies: Dictionary) -> Vector2i:
	var here := vehicle_to_cell(at)
	var stats := vehicle_stats(v)
	if stats.is_empty(): return here
	var clearance := vehicle_clearance(stats)
	var occupied := vehicle_occupancy(id, bodies, clearance)
	var w := authority.nav.WIDTH
	var terrain := vehicle_terrain(vehicle_kind(stats))
	var free := func(c: Vector2i) -> bool: return Drive.inside(terrain, c) and (occupied.is_empty() or occupied[c.y * w + c.x] == 0)
	if free.call(here): return here
	var best := here
	for y in range(-1, 2):
		for x in range(-1, 2):
			var c := here + Vector2i(x, y)
			if c == here or not free.call(c) or not Drive.clear(terrain, c, clearance): continue
			if best == here or at.distance_to(authority.nav.world_xz(Vector2(c))) < at.distance_to(authority.nav.world_xz(Vector2(best))): best = c
	return best

## Nearest cell to `requested` (within 3 cells) the vehicle can actually reach
## from where it is now, beside rather than on a parked vehicle; (-1, -1) when
## none. Orders to a building or a player's feet therefore land beside them
## instead of failing.
func vehicle_goal(id: String, v: Dictionary, requested: Vector2i) -> Vector2i:
	if requested.x < 0: return requested
	var stats := vehicle_stats(v)
	if stats.is_empty(): return Vector2i(-1, -1)
	var occupied := vehicle_occupancy(id, vehicle_bodies(data().get("vehicles", {})), vehicle_clearance(stats))
	return vehicle_snap(vehicle_terrain(vehicle_kind(stats)), vehicle_to_cell(vehicle_planar(id, v)), requested, stats, occupied)

## Exit pad: nearest clear cell around the factory whose footprint touches no
## other vehicle's (parked, wrecked or on the move), preferring cells a
## vehicle of this class could leave from.
func vehicle_exit(id: String, v: Dictionary) -> Vector2i:
	var b: Dictionary = authority._construction().buildings.get(str(v.get("factory", "")), {})
	var center := Vector2i(int(b.cell[0]), int(b.cell[1])) if not b.is_empty() else authority.nav.depot
	var stats := vehicle_stats(v)
	var terrain := vehicle_terrain(vehicle_kind(stats))
	var clearance := vehicle_clearance(stats)
	var list := []
	var bodies := vehicle_bodies(data().get("vehicles", {}))
	for other_id: String in bodies:
		if other_id != id and not bodies[other_id].has("person"): list.append([bodies[other_id].cell, int(bodies[other_id].clearance)])
	var w := authority.nav.WIDTH
	var taken := Drive.occupancy(w, list, clearance)
	for radius in range(2, 7):
		var best := Vector2i(-1, -1)
		for y in range(-radius, radius + 1):
			for x in range(-radius, radius + 1):
				var c := center + Vector2i(x, y)
				if maxi(absi(x), absi(y)) != radius or not Drive.clear(terrain, c, clearance): continue
				if not taken.is_empty() and taken[c.y * w + c.x] == 1: continue
				if best.x < 0 or Vector2(c - center).length() < Vector2(best - center).length(): best = c
		if best.x >= 0: return best
	return Vector2i(-1, -1)

## Advances every moving vehicle on wall-clock time (physics frames can be
## skipped while a commit is in flight) and starts at most one commit: a
## finished build or an arrival. Returns true when a commit was started.
func vehicles_step() -> bool:
	var now_ms := Time.get_ticks_msec()
	var delta := clampf((now_ms - vehicle_clock) / 1000.0, 0.0, 0.25) if vehicle_clock > 0 else 0.0
	vehicle_clock = now_ms
	var vehicles: Dictionary = data().get("vehicles", {})
	for id in vehicle_motion.keys():
		if not vehicles.get(id, {}).has("goal"): vehicle_motion.erase(id)
	vehicle_brain().prune(vehicles)
	var collision := int(authority._construction().get("collision_revision", 0))
	var bodies := vehicle_bodies(vehicles)
	vehicle_nav_weights(bodies)
	var pending := {}
	for id: String in vehicles:
		var v: Dictionary = vehicles[id]
		var state := vehicle_state(v)
		if state.is_empty(): continue
		var stats: Dictionary = state.stats
		var blocked := now_ms < int(vehicle_backoff.get(id, 0))
		if v.status == "building":
			if pending.is_empty() and not blocked and Time.get_unix_time_from_system() >= float(v.started_at) + float(v.duration):
				var exit := vehicle_exit(id, v)
				if exit.x >= 0:
					var b: Dictionary = authority._construction().buildings.get(str(v.factory), {})
					var from := Vector2(float(b.cell[0]), float(b.cell[1])) if not b.is_empty() else Vector2(exit)
					pending = {"id": id, "action": "vehicle_complete", "payload": {"vehicle": id, "cell": [exit.x, exit.y], "yaw": Drive.heading(Vector2(exit) - from) if Vector2(exit) != from else 0.0}}
			continue
		if v.status == "arriving":
			# Carried in from another block: set down beside the owner's factory
			# (or the depot when they have none here).
			if pending.is_empty() and not blocked:
				var home := v.duplicate()
				home.factory = IndustryAuthority.vehicle_home(authority._construction(), str(v.owner))
				var spot := vehicle_exit(id, home)
				if spot.x >= 0: pending = {"id": id, "action": "vehicle_place", "payload": {"vehicle": id, "cell": [spot.x, spot.y], "yaw": 0.0}}
			continue
		if not v.has("goal"): continue
		var goal := Vector2i(int(v.goal[0]), int(v.goal[1]))
		var m: Dictionary = vehicle_motion.get(id, {})
		if v.status != "ready" or not state.mobile:
			# Wrecked or crippled on the way: it stays where it stopped.
			if pending.is_empty() and not blocked:
				var here := vehicle_to_cell(vehicle_planar(id, v))
				pending = {"id": id, "action": "vehicle_arrive", "payload": {"vehicle": id, "goal": [goal.x, goal.y], "cell": [here.x, here.y], "yaw": vehicle_yaw(id, v)}}
			continue
		# Held up by a body for longer than this vehicle's patience: replan
		# around everything nearby, and after a few tries stop short.
		var replan := m.has("held") and now_ms - int(m.held) > vehicle_patience(id)
		if replan and int(m.get("replans", 0)) >= VEHICLE_REPLANS:
			if pending.is_empty() and not blocked:
				var rest := vehicle_rest(id, v, Drive.position(m.motion), bodies)
				pending = {"id": id, "action": "vehicle_arrive", "payload": {"vehicle": id, "goal": [goal.x, goal.y], "cell": [rest.x, rest.y], "yaw": float(m.motion.yaw)}}
			continue
		if m.is_empty() or m.goal != goal or m.ordered != int(v.get("ordered_at", 0)) or m.collision != collision or replan:
			var start := vehicle_planar(id, v)
			var yaw := vehicle_yaw(id, v)
			var route := vehicle_route(id, stats, start, goal, bodies, replan)
			if route.is_empty() and replan:
				# Nowhere to go round it yet: keep waiting on the current route.
				m.held = now_ms
				m.replans = int(m.get("replans", 0)) + 1
			elif route.is_empty():
				vehicle_motion.erase(id)
				if pending.is_empty() and not blocked:
					var rest := vehicle_rest(id, v, start, bodies)
					pending = {"id": id, "action": "vehicle_arrive", "payload": {"vehicle": id, "goal": [goal.x, goal.y], "cell": [rest.x, rest.y], "yaw": yaw}}
				continue
			else:
				var points := PackedVector2Array([start])
				for i in range(1, route.size()): points.append(authority.nav.world_xz(Vector2(route[i])))
				if route.size() == 1: points.append(authority.nav.world_xz(Vector2(route[0])))
				var replans := int(m.get("replans", 0)) + (1 if replan else 0)
				m = {"goal": goal, "ordered": int(v.get("ordered_at", 0)), "collision": collision, "motion": Drive.motion(points, yaw), "started": now_ms, "budget": Drive.budget(points, stats), "replans": replans}
				vehicle_motion[id] = m
		var done := vehicle_advance(id, v, m, vehicle_driven(v, stats), delta, bodies, now_ms)
		if (done or (now_ms - int(m.started)) / 1000.0 > float(m.budget)) and pending.is_empty() and not blocked:
			var at := Drive.position(m.motion)
			var here := vehicle_to_cell(at) if done else vehicle_rest(id, v, at, bodies)
			pending = {"id": id, "action": "vehicle_arrive", "payload": {"vehicle": id, "goal": [goal.x, goal.y], "cell": [here.x, here.y], "yaw": float(m.motion.yaw)}}
	vehicle_obstacle_frame = -1 # vehicles moved: people see the new positions
	if now_ms < vehicle_commit_due: return false
	if pending.is_empty(): pending = vehicle_chore(vehicles, now_ms)
	if pending.is_empty(): return false
	vehicle_commit_due = now_ms + 400
	vehicle_commit(pending)
	return true

## Route from `start` to the committed goal around parked vehicles (and, on a
## `live` replan, everything moving nearby). A goal another vehicle now covers
## is swapped for the nearest free cell beside it; the arrival still names the
## committed goal, so the reducer records the stop as blocked.
func vehicle_route(id: String, stats: Dictionary, start: Vector2, goal: Vector2i, bodies: Dictionary, live: bool) -> Array[Vector2i]:
	var terrain := vehicle_terrain(vehicle_kind(stats))
	var clearance := vehicle_clearance(stats)
	var occupied := vehicle_occupancy(id, bodies, clearance, live)
	var from := vehicle_to_cell(start)
	var target := goal
	if not occupied.is_empty() and Drive.inside(terrain, goal) and occupied[goal.y * int(terrain.width) + goal.x] == 1:
		target = vehicle_snap(terrain, from, goal, stats, occupied)
	var none: Array[Vector2i] = []
	if target.x < 0: return none
	return Drive.route(terrain, from, target, float(stats.slope), clearance, occupied)

## One motion tick that holds short of any body the vehicle would drive
## further into: the step is undone and the vehicle stops, recording when the
## hold began. Keeps `bodies` current for the vehicles stepped after it.
func vehicle_advance(id: String, v: Dictionary, m: Dictionary, stats: Dictionary, delta: float, bodies: Dictionary, now_ms: int) -> bool:
	var motion: Dictionary = m.motion
	var s0 := float(motion.s)
	var from := Drive.position(motion)
	var done := Drive.advance(motion, stats, delta)
	var to := Drive.position(motion)
	var shape := vehicle_shape(v)
	var y := vehicle_height(id, v, to)
	if vehicle_hit(id, bodies, from, to, y, y + float(shape.height), float(shape.radius)) != "":
		motion.s = s0
		motion.speed = 0.0
		done = false
		to = from
		y = vehicle_height(id, v, to)
		if not m.has("held"): m.held = now_ms
	else: m.erase("held")
	if bodies.has(id):
		var body: Dictionary = bodies[id]
		body.at = to
		body.y0 = y
		body.y1 = y + float(shape.height)
		body.cell = vehicle_to_cell(to)
		body.moving = true
	return done

## Milliseconds a held vehicle waits before replanning, staggered per id so
## two vehicles blocking each other do not replan in lockstep.
static func vehicle_patience(id: String) -> int:
	return 1000 + absi(id.hash()) % 1000

func vehicle_commit(pending: Dictionary) -> void:
	var response := await settle(pending.action, pending.payload)
	var now_ms := Time.get_ticks_msec()
	if response.has("error"): vehicle_backoff[pending.id] = now_ms + 5000
	else:
		vehicle_backoff.erase(pending.id)
		for shot in pending.get("shots", []): vehicle_shot(shot.vehicle, shot.to)
		# A harvester bite is a mine: the reducer paid for the metre, this removes it and
		# hands the edit to the session so every peer sees the same hole.
		if pending.action == "vehicle_harvest" and str(pending.payload.get("kind", "")) == "voxel":
			var edits := mine_world([{"kind": "voxel", "id": str(pending.payload.get("target", "")),
				"block": int(pending.payload.get("block", 0))}])
			if not edits.is_empty(): authority.session.broadcast_voxel_edits(edits)
	if pending.has("wait"): vehicle_chore_due[pending.id] = now_ms + int(pending.wait)
	authority._publish_view()

## One autonomous write for parked vehicles: a turret volley at hostile
## players (every 2s), otherwise the chore proposed by the longest-waiting
## vehicle's LimboHSM (unload, harvest bite or the next leg of its task).
func vehicle_chore(vehicles: Dictionary, now_ms: int) -> Dictionary:
	var now := int(Time.get_unix_time_from_system())
	var shots := []
	var aiming := now_ms >= vehicle_fire_due and now_ms >= int(vehicle_backoff.get("", 0))
	var best := {}
	var best_due := 0
	for id: String in vehicles:
		var v: Dictionary = vehicles[id]
		if v.status != "ready" or now_ms < int(vehicle_backoff.get(id, 0)): continue
		var state := vehicle_state(v)
		var stats: Dictionary = state.get("stats", {})
		if stats.is_empty(): continue
		if aiming and int(stats.get("damage", 0)) > 0 and now >=int(v.get("fired_at", -IndustryAuthority.VEHICLE_FIRE_COOLDOWN)) + IndustryAuthority.VEHICLE_FIRE_COOLDOWN:
			var mark := vehicle_mark(id, v, float(stats.range))
			if not mark.is_empty(): shots.append({"vehicle": id, "target": mark.target, "to": mark.to})
		if v.has("goal"): continue
		var due := int(vehicle_chore_due.get(id, 0))
		if now_ms < due or (not best.is_empty() and due >= best_due): continue
		var chore: Dictionary = vehicle_brain().think(id, v, state, now_ms)
		if not chore.has("action"):
			vehicle_chore_due[id] = maxi(int(vehicle_chore_due.get(id, 0)), now_ms + int(chore.wait)) # nothing to do: look again later
			continue
		chore.id = id
		best = chore
		best_due = due
	if aiming: vehicle_fire_due = now_ms + (2000 if not shots.is_empty() else 500)
	if not shots.is_empty():
		return {"id": "", "action": "vehicle_fire", "shots": shots,
			"payload": {"shots": shots.map(func(shot): return {"vehicle": shot.vehicle, "target": shot.target})}}
	return best

## Nearest live hostile player in turret range with a clear line.
func vehicle_mark(id: String, v: Dictionary, reach: float) -> Dictionary:
	var muzzle := vehicle_muzzle(id, v)
	var best := {}
	var distance := reach
	for index in authority.session.actor_ids.size():
		var target: String = authority.session.actor_ids[index]
		var profile: Dictionary = data().players.get(target, {})
		if target == v.owner or profile.is_empty() or profile.get("life", "alive") != "alive" or health(target) <= 0: continue
		var point: Vector3 = authority.session.actors[index].position + Vector3.UP * 0.3
		var gap := muzzle.distance_to(point)
		if gap <= distance and clear_line(muzzle, point):
			distance = gap
			best = {"target": target, "to": point}
	return best

## Closest tree, crop or ruin within the arm's reach whose yield still fits.
func vehicle_bite(id: String, v: Dictionary, room: int) -> Dictionary:
	if room <= 0: return {}
	var at := vehicle_position(id, v)
	var here := Vector2(at.x, at.z)
	var samples := authority.nav.samples
	var resources: Dictionary = authority.committed.resources
	var best := {}
	var distance := VEHICLE_HARVEST_REACH
	var layer := harvest()
	if layer != null:
		# A felled tree yields three wood, so a vehicle with one spare slot must leave it and
		# pick a crop instead: the fit check is the only reason the kind is consulted here.
		for entry: Dictionary in layer.targets(at, VEHICLE_HARVEST_REACH, "", harvested()):
			if room < (3 if entry.kind == "tree" else 1): continue
			var gap := here.distance_to(Vector2(entry.position.x, entry.position.z))
			if gap < distance:
				distance = gap
				best = {"kind": entry.kind, "id": entry.id}
	if int(resources.get("scrap", 0)) > 0:
		# Wreck metres the arm can reach, taken from the world rather than from the OSM catalog:
		# the body underneath a footprint is what a harvester can actually bite, and a metre
		# already dug is gone. `nearest_body()` scans the reach cylinder once, so this costs one
		# pass over ~40 columns instead of a sector cast per candidate.
		var mine := mining()
		if mine != null:
			for entry: Dictionary in mine.nearest_body(at, VEHICLE_HARVEST_REACH, room):
				var gap := here.distance_to(Vector2(entry.position.x, entry.position.z))
				if gap < distance:
					distance = gap
					best = {"kind": "voxel", "id": entry.id, "block": int(entry.block)}
	return best

## Cell of the escorted owner, or (-1, -1) while they are offline, dead or
## elsewhere.
func vehicle_escort_target(v: Dictionary) -> Vector2i:
	var index := authority.session.actor_ids.find(str(v.owner))
	if index < 0 or health(str(v.owner)) <= 0: return Vector2i(-1, -1)
	var point: Vector3 = authority.session.actors[index].position
	return vehicle_to_cell(Vector2(point.x, point.z))

## Pose and progress for the shared view; blueprint contents travel separately.
func vehicle_view() -> Dictionary:
	var out := {}
	var vehicles: Dictionary = data().get("vehicles", {})
	var now := Time.get_unix_time_from_system()
	for id: String in vehicles:
		var v: Dictionary = vehicles[id]
		var row := {"owner": v.owner, "status": v.status, "hash": v.hash, "name": v.get("name", ""), "factory": v.get("factory", "")}
		if v.status == "arriving": pass
		elif v.status == "building":
			row.progress = clampf((now - float(v.started_at)) / maxf(1.0, float(v.duration)), 0.0, 1.0)
		else:
			var at := vehicle_planar(id, v)
			row.pos = Vector3(at.x, vehicle_height(id, v, at), at.y)
			row.yaw = vehicle_yaw(id, v)
			row.moving = vehicle_motion.has(id)
			if v.has("goal"): row.goal = v.goal
			if v.has("result"): row.result = v.result
			var state := vehicle_state(v)
			row.mobile = state.get("mobile", false)
			if v.has("damage"):
				row.damage = v.damage
				row.alive = state.get("intact" if v.status == "wrecked" else "alive", [])
			if v.has("task"):
				row.task = v.task
				row.mode = VehicleBrain.LABELS.get(vehicle_brain().mode(id), "")
			var capacity := int(state.get("stats", {}).get("cargo", 0))
			var cargo := VehicleDamage.cargo_total(v.get("cargo", {}))
			if capacity > 0 or cargo > 0:
				row.cargo = cargo
				row.capacity = capacity
			if vehicle_shots.has(id): row.shot = vehicle_shots[id]
			if v.has("driver"): row.driver = v.driver
			elif int(state.get("stats", {}).get("seats", 0)) > 0: row.seats = true
		out[id] = row
	return out
