extends RefCounted
## Godot executes gameplay rules; Go persists fenced consistent snapshots.
var authority: FieldAuthority
var queue: Array[Dictionary] = []
var due := 0
var status := "未配置加工"
var production_due := 0
const Equipment = preload("res://scripts/player/equipment.gd")
const HarvestResources = preload("res://scripts/world/harvest_resources.gd")
var melee_tiles: Dictionary = {}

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
	return Vector3(p.x, authority.nav.samples.ground_at(p.x, p.y) + 0.9, p.y)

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
	if action not in ["heal", "revive", "start", "crop", "repair", "die", "respawn", "craft_armor", "wear_armor", "charge_shield"]:
		payload["industry_revision"] = int(data().revision)
	var response := await authority.industry_commit(action, payload)
	if not response.has("error"):
		authority._accept_state(response)
		apply_health()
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

func harvest_error(from: Vector3, resource: Dictionary, action: String) -> String:
	if resource.is_empty() or resource.kind != ("tree" if action == "chop" else "crop"): return "resource_missing"
	var target: Vector3 = resource.position + Vector3.UP * 0.6
	if from.distance_to(target) > 4.0: return "harvest_out_of_range"
	if not clear_line(from, target): return "shot_blocked"
	return ""

func workshop_error(actor: String, building_id: String) -> String:
	var index := authority.session.actor_ids.find(actor)
	var b: Dictionary = authority._construction().buildings.get(building_id, {})
	if index < 0 or health(actor) <= 0: return "player_dead"
	if b.get("type") != Equipment.WORKSHOP or b.get("status") != "completed" or b.get("owner") != actor: return "equipment_workshop_required"
	var at := authority.nav.world_xz(Vector2(b.cell[0], b.cell[1]))
	var target := Vector3(at.x, float(b.height) + 1.0, at.y)
	var from: Vector3 = authority.session.actors[index].position
	if from.distance_to(target) > 8.0: return "workshop_out_of_range"
	return "" if clear_line(from, target, building_id) else "shot_blocked"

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
		if index < 0 or health(task.actor) <= 0: error = "player_dead"
		else:
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			var resource := preload("res://scripts/world/harvest_resources.gd").resolve(authority.nav.samples, task.target, from)
			error = harvest_error(from, resource, task.action)
	elif task.action == "dig":
		var index: int = session.actor_ids.find(task.actor)
		var ruin: Dictionary = authority.nav.samples.ruins.get(task.target, {})
		if index < 0 or health(task.actor) <= 0: error = "player_dead"
		elif ruin.is_empty(): error = "ruin_missing"
		else:
			var point := Vector2(ruin.position[0], ruin.position[1])
			var target := Vector3(point.x, authority.nav.samples.ground_at(point.x, point.y) + 0.6, point.y)
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			if from.distance_to(target) > 4.0: error = "dig_out_of_range"
			elif authority.nav.samples.water_column_at(point.x, point.y).x < 0.0: error = "ruin_underwater"
			elif not clear_line(from, target): error = "shot_blocked"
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
		elif not dangerous(): error = "defense_inactive"
		else:
			var from: Vector3 = session.actors[index].position + Vector3.UP * 0.3
			error = shot_error(from, task.aim, enemy_position())
	if error.is_empty():
		var response := await settle(task.action, payload)
		error = str(response.get("error", ""))
	if peer in session.multiplayer.get_peers(): session.industry_result.rpc_id(peer, session.generation, task.request_id, error)
	authority._publish_view()

func resolve_melee(actor: String, from: Vector3, aim: Vector3, item: String) -> Array:
	var candidates: Array[Dictionary] = []
	if dangerous(): candidates.append({"kind": "enemy", "id": "", "position": enemy_position()})
	for index in authority.session.actor_ids.size():
		var id: String = authority.session.actor_ids[index]
		if id != actor and health(id) > 0:
			candidates.append({"kind": "player", "id": id, "position": authority.session.actors[index].position + Vector3.UP * 0.3})
	var reach := float(Equipment.ITEMS[item].reach)
	var used := {}
	for z in range(floori((from.z - reach) / 24.0), floori((from.z + reach) / 24.0) + 1):
		for x in range(floori((from.x - reach) / 24.0), floori((from.x + reach) / 24.0) + 1):
			var key := Vector2i(x, z)
			if not melee_tiles.has(key): melee_tiles[key] = HarvestResources.tile(authority.nav.samples, key)
			used[key] = melee_tiles[key]
			for id: String in melee_tiles[key]:
				var resource: Dictionary = melee_tiles[key][id]
				if int(authority.committed.resources.get("harvested", {}).get(id, 0)) >= HarvestResources.limit(resource.kind): continue
				candidates.append({"kind": resource.kind, "id": id, "position": resource.position + Vector3.UP * 0.6})
	melee_tiles = used # Bound the cache to this swing's neighbouring tiles.
	if item == "pickaxe":
		for id: String in authority.nav.samples.ruins:
			if int(authority.committed.resources.get("ruins", {}).get(id, 0)) <= 0: continue
			var at: Array = authority.nav.samples.ruins[id].position
			if authority.nav.samples.water_column_at(at[0], at[1]).x < 0: continue
			candidates.append({"kind": "ruin", "id": id, "position": Vector3(at[0], authority.nav.samples.ground_at(at[0], at[1]) + 0.6, at[1])})
	candidates.sort_custom(func(a: Dictionary, b: Dictionary): return from.distance_squared_to(a.position) < from.distance_squared_to(b.position))
	var hits: Array = []
	for candidate in candidates:
		if Equipment.in_sector(from, aim, candidate.position, item) and clear_line(from, candidate.position):
			hits.append({"kind": candidate.kind, "id": candidate.id})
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
	var nearest := -1
	var distance := INF
	for index in session.actor_ids.size():
		if health(session.actor_ids[index]) <= 0: continue
		var candidate: float = position(current).distance_to(session.actors[index].position)
		if candidate < distance:
			distance = candidate
			nearest = index
	var victim := ""
	if nearest >= 0:
		var point: Vector3 = session.actors[nearest].position
		var player_cell := (Vector2(point.x, point.z) - authority.nav.origin) / authority.nav.CELL
		var goal := Vector2i(player_cell.round())
		if should_approach(distance) and authority.nav.grid.is_in_boundsv(goal) and not authority.nav.grid.is_point_solid(goal):
			var path := authority.nav.find_path(Vector2i(current.round()), goal)
			if path.size() > 1: next = approach_cell(current, Vector2(path[1]), player_cell)
		if position(next).distance_to(point) <= 2.5 and clear_line(position(next), point + Vector3.UP * 0.3): victim = session.actor_ids[nearest]
	var hit_base := false
	if modern():
		var base_id := str(data().defense.base)
		var base := base_position(base_id)
		if nearest < 0 or base_distance(position(current), base_id) < distance:
			victim = ""
			var route := base_route(Vector2i(current.round()), base_id)
			if base_distance(position(current), base_id) > 2.5 and route.size() > 1: next = approach_cell(current, Vector2(route[1]), Vector2(route[-1]))
			hit_base = base_distance(position(next), base_id) <= 2.5 and clear_line(position(next), base, base_building(base_id))
	var payload := {"cell": [next.x, next.y], "target": victim}
	if modern(): payload["hit_base"] = hit_base
	await settle("tick", payload)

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
	var best := INF
	var hit := {"error": "aim_missed"}
	for candidate in candidates:
		var distance: float = from.distance_to(candidate.position)
		if distance < best and shot_error(from, aim, candidate.position, str(candidate.get("building", ""))).is_empty():
			best = distance
			hit = candidate
	return hit
