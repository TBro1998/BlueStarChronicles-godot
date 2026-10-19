class_name IndustryAuthority
extends RefCounted
## Dedicated-server pure reducer for production, medicine, combat and respawn.
## Inputs are committed state plus server-validated intent; output is not applied
## to the live simulation until the matching persistence transaction succeeds.
const Construction = preload("res://scripts/simulation/construction_authority.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
const Vehicle = preload("res://scripts/vehicle/vehicle_rules.gd")
const VehicleDamage = preload("res://scripts/vehicle/vehicle_damage.gd")
const Residents = preload("res://scripts/simulation/resident_rules.gd")
## Mining is settled per metre now, so the reducer needs the block vocabulary and the id
## grammar. Both are plain class references with no scene dependencies, so a headless server
## and a GUT fixture can load the reducer without touching a streamed world.
const VoxelMine = preload("res://scripts/world/voxel/voxel_mine.gd")
const VoxelBlockCatalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const VEHICLE_FACTORY := "vehicle_factory"
## Client commands first; the rest are issued only by the field executor
## (actor "") and never create a player profile.
const VEHICLE_COMMANDS := ["save_blueprint", "delete_blueprint", "queue_vehicle", "cancel_vehicle", "dismantle_vehicle", "vehicle_order",
	"repair_vehicle", "vehicle_task", "vehicle_board", "vehicle_leave", "vehicle_complete", "vehicle_arrive", "vehicle_route", "vehicle_harvest", "vehicle_unload", "vehicle_fire", "vehicle_place"]
const VEHICLE_INTERNAL := ["vehicle_place", "vehicle_complete", "vehicle_arrive", "vehicle_route", "vehicle_harvest", "vehicle_unload", "vehicle_fire"]
const VEHICLE_TASKS := ["idle", "harvest", "escort"]
const VEHICLE_DOCK := 6 # nav cells from the factory centre that count as "at the factory" (covers the exit pad ring)
const VEHICLE_FIRE_COOLDOWN := 2 # seconds between volleys at players
const BLUEPRINT_SLOTS := 8
const VEHICLE_LIMIT := 4 # per player, including vehicles still in production
const BLOCK_VEHICLE_LIMIT := 12
const BLOCK_TURRET_LIMIT := 32 # built turrets that may fire in one enemy step
const TURRET_DAMAGE := 15 # per turret volley; same weapon tier as the player gun
## Defense buildings beyond the first turret/wall pair (2026-10-18).
const SENTRY_RANGE_BONUS := 6.0 # metres a completed sentry adds to its owner's turrets
const SENTRY_RANGE_LIMIT := 12.0 # stacked bonus cap, so a row of sentries never snipes the map
const BUNKER_REDUCTION := 0.5 # fraction of enemy damage a bunkered defender still takes
const BUNKER_COVER_RADIUS := 4.0 # metres from a completed bunker that count as cover
var s: Dictionary
var cmd: Dictionary
var error := ""

static func apply(state: Dictionary, command: Dictionary) -> Dictionary:
	var reducer = load("res://scripts/simulation/industry_authority.gd").new()
	reducer.s = state.duplicate(true)
	reducer.cmd = command.duplicate(true)
	reducer.run()
	return {"error":reducer.error} if not reducer.error.is_empty() else {"state":reducer.s}

func require_value(condition: bool, code: String) -> bool:
	if not condition and error.is_empty(): error = code
	return condition

func player(id: String) -> Dictionary:
	if not s.industry.players.has(id): s.industry.players[id] = {"health":100,"life":"alive","ship_block":"","ship_status":"unplaced","respawns":0}
	return s.industry.players[id]

func alive(id: String) -> bool:
	var p := player(id)
	return require_value(p.get("life", "alive") == "alive" and int(p.get("health", 100)) > 0, "player_incapacitated")

func inventory(id: String) -> Dictionary:
	var asset: Dictionary = s.campaign.assets.get(id,{})
	if not require_value(asset.get("status") == "active", "asset_required"): return {}
	return asset.inventory

func cell(value: Variant) -> Array:
	if not require_value(value is Array and value.size() == 2,"invalid_enemy_cell"): return []
	for v in value:
		if not require_value((v is int or v is float) and is_finite(float(v)) and v >= 0 and v <= 32,"invalid_field_number"): return []
	return value.duplicate()

func damage(p: Dictionary, amount: int) -> void:
	if p.get("life", "alive") != "alive": return
	var absorbed := mini(Equipment.shield_points(p), maxi(0, amount))
	if absorbed > 0: p.shield_charge = int(p.shield_charge) - absorbed
	p.health = maxi(0, int(p.health) - maxi(0, amount - absorbed))
	if p.health == 0: p.life = "downed"

func attack_asset(target: String, amount: int) -> void:
	var asset: Dictionary = s.campaign.assets.get(target,{})
	if not require_value(asset.get("status") == "active","asset_inactive"): return
	var shield := int(asset.get("shield",0))
	asset.shield = maxi(0,shield-amount)
	asset.health = maxi(0,int(asset.get("health",0))-maxi(0,amount-shield))
	if asset.health == 0:
		asset.status = "destroyed"
		if asset.kind == "ship": player(target).ship_status = "escaping"

func run() -> void:
	var f: Dictionary = s.get("field",{})
	var at: Variant = cmd.get("now")
	if not require_value(Construction.whole(at,0,1<<53),"invalid_field_integer"): return
	if not require_value(f.get("online",false),"online_field_required"): return
	if not require_value(f.get("generation") == cmd.get("generation") and f.get("writer") == cmd.get("writer") and int(f.get("lease_until",0)) > int(at),"field_writer_fenced"): return
	if s.get("industry",{}).is_empty(): s.industry = {"schema":1,"revision":0,"order":{},"defense":{"status":"ready"},"players":{}}
	if not require_value(Construction.whole(cmd.get("industry_revision"),0,1<<53) and int(cmd.industry_revision) == int(s.industry.revision),"industry_revision_conflict"): return
	var actor_id := str(cmd.get("actor", ""))
	var previous_occupied := 0
	if s.industry.players.has(actor_id):
		previous_occupied = Equipment.occupied(Equipment.backpack(s.industry.players[actor_id]))
	else:
		previous_occupied = Equipment.occupied(Equipment.starter())
	if str(cmd.type) in ["field_industry_craft_armor", "field_industry_wear_armor", "field_industry_charge_shield"]: armor_command()
	elif str(cmd.type) in ["field_industry_equip", "field_industry_assign", "field_industry_melee"]: equipment_command()
	elif str(cmd.type).trim_prefix("field_industry_") in VEHICLE_COMMANDS: vehicle_command()
	elif s.has("campaign"): modern()
	elif str(cmd.type) in ["field_industry_chop", "field_industry_harvest"]: harvest_command(false)
	elif str(cmd.type) in ["field_industry_seed_ruins", "field_industry_dig"]: ruin_command(false)
	elif str(cmd.type) == "field_industry_place": place_command(false)
	else: legacy()
	if error.is_empty() and s.industry.players.has(actor_id):
		var profile: Dictionary = s.industry.players[actor_id]
		if profile.has("backpack"):
			var occupied := Equipment.occupied(profile.backpack)
			if not require_value(occupied <= Equipment.CAPACITY or occupied <= previous_occupied, "backpack_full"): return
	if error.is_empty(): s.industry.revision = int(s.industry.revision)+1

func armor_command() -> void:
	var actor := str(cmd.get("actor", ""))
	if not require_value(s.has("campaign"), "campaign_required"): return
	if not alive(actor): return
	var p := player(actor)
	Equipment.ensure_armor(p)
	var part := str(cmd.get("target", ""))
	var kind := str(cmd.type).trim_prefix("field_industry_")
	if not require_value(Equipment.ARMOR.has(part), "invalid_armor"): return
	if kind == "wear_armor":
		if not require_value(Equipment.owned(p, part), "armor_not_owned"): return
		if not require_value(cmd.get("enabled") is bool, "invalid_armor_state"): return
		var dependency_error := Equipment.installation_error(p, part, cmd.enabled)
		if not require_value(dependency_error.is_empty(), dependency_error): return
		var old_max := Equipment.max_health(p)
		if not p.has("armor"): p.armor = {}
		p.armor[part] = cmd.enabled
		# Preserve health fraction (round down): toggling armor cannot heal wounds.
		var adjusted := floori(float(p.health) * Equipment.max_health(p) / old_max)
		if not require_value(adjusted > 0, "armor_low_health"): return
		p.health = adjusted
		return
	var b: Dictionary = s.get("construction", {}).get("buildings", {}).get(cmd.get("building", ""), {})
	if not require_value(b.get("owner") == actor and b.get("type") == Equipment.WORKSHOP and b.get("status") == "completed", "equipment_workshop_required"): return
	var inv := inventory(actor)
	if not error.is_empty(): return
	var cost := int(Equipment.ARMOR[part].cost)
	if kind == "charge_shield":
		if not require_value(part == "shield" and p.get("armor_owned", {}).get("shield", false) == true, "armor_not_owned"): return
		if not require_value(int(p.get("shield_charge", 0)) < Equipment.SHIELD_CAPACITY, "shield_full"): return
		cost = 2
	else:
		if not require_value(not p.get("armor_owned", {}).get(part, false), "armor_already_owned"): return
	if not require_value(int(inv.get("scrap", 0)) >= cost, "armor_materials_required"): return
	inv.scrap = int(inv.scrap) - cost
	s.industry.armor_scrap_spent = int(s.industry.get("armor_scrap_spent", 0)) + cost
	if not p.has("armor_owned"): p.armor_owned = {}
	p.armor_owned[part] = true
	if part == "shield": p.shield_charge = Equipment.SHIELD_CAPACITY

## Parse-valid, in-bounds, non-overlapping blueprint stored canonically. Design
## errors (disconnected, unstable...) are allowed so work in progress can be
## saved; production re-validates everything.
func vehicle_blueprint(value: Variant) -> Dictionary:
	var report := Vehicle.validate(value)
	if not require_value(not report.stats.is_empty(), str(report.errors[0]) if not report.errors.is_empty() else "invalid_blueprint"): return {}
	var parts := []
	for p in Vehicle._parse(value): parts.append(Vehicle.part(p.uid, p.def, p.pos, p.rot))
	var name = value.get("name", "")
	return {"schema": Vehicle.SCHEMA, "name": name.strip_edges().left(24) if name is String else "", "parts": parts}

func vehicle_cell(value: Variant) -> Array:
	if not require_value(value is Array and value.size() == 2, "invalid_vehicle_cell"): return []
	for v in value:
		if not require_value(Construction.whole(v, 0, 32), "invalid_vehicle_cell"): return []
	return [int(value[0]), int(value[1])]

func vehicle_refund(inv: Dictionary, cost: Dictionary, share: float) -> void:
	var m: Dictionary = s.industry
	for material in cost:
		var amount := floori(int(cost[material]) * share)
		inv[material] = int(inv.get(material, 0)) + amount
		var key := "vehicle_%s_spent" % material
		m[key] = int(m.get(key, 0)) - amount

## Functional condition of a built vehicle after its recorded part damage.
func vehicle_condition(v: Dictionary) -> Dictionary:
	return VehicleDamage.condition(v.get("blueprint", {}), v.get("damage", {}))

## A parked vehicle whose committed cell is beside its own completed factory.
func vehicle_docked(v: Dictionary) -> bool:
	var b: Dictionary = s.get("construction", {}).get("buildings", {}).get(str(v.get("factory", "")), {})
	if b.get("status") != "completed" or v.has("goal") or not v.has("cell"): return false
	return maxi(absi(int(v.cell[0]) - int(b.cell[0])), absi(int(v.cell[1]) - int(b.cell[1]))) <= VEHICLE_DOCK

## One hit on one live part, reduced by the armor still attached. The defense
## enemy attacks as ""; nobody damages their own vehicle. Losing the core wrecks
## the vehicle. A vehicle hit while moving keeps its goal so the executor can
## write where it actually stopped.
func vehicle_hit(id: String, uid: Variant, amount: int, attacker: String) -> void:
	var v: Dictionary = s.industry.get("vehicles", {}).get(id, {})
	if not require_value(v.get("status") == "ready", "vehicle_target_invalid"): return
	if not require_value(v.owner != attacker, "friendly_target"): return
	if not require_value((uid is int or uid is float) and float(uid) == floorf(float(uid)), "vehicle_part_invalid"): return
	var before := vehicle_condition(v)
	if not require_value(int(uid) in before.get("alive", []), "vehicle_part_invalid"): return
	var def := ""
	for part in v.blueprint.parts:
		if int(part.uid) == int(uid): def = str(part.def)
	if not v.has("damage"): v.damage = {}
	var lost := VehicleDamage.lost(v.damage, int(uid)) + VehicleDamage.mitigated(amount, int(before.stats.get("armor", 0)))
	v.damage[str(int(uid))] = mini(VehicleDamage.health(def), lost)
	var after := vehicle_condition(v)
	if int(after.stats.get("seats", 0)) <= 0: v.erase("driver") # cockpit lost: the driver bails out
	if after.wrecked:
		v.status = "wrecked"
		v.wrecked_at = int(cmd.now)
		for key in ["task", "anchor", "result", "driver"]: v.erase(key)

func vehicle_command() -> void:
	if not require_value(s.has("campaign"), "campaign_required"): return
	var m: Dictionary = s.industry
	if not m.has("vehicles"): m.vehicles = {}
	var vehicles: Dictionary = m.vehicles
	var kind := str(cmd.type).trim_prefix("field_industry_")
	var at := int(cmd.now)
	var actor := str(cmd.get("actor", ""))
	if kind == "vehicle_fire":
		vehicle_fire(vehicles, at)
		return
	if kind in VEHICLE_INTERNAL:
		var v: Dictionary = vehicles.get(str(cmd.get("vehicle", "")), {})
		if not require_value(not v.is_empty(), "vehicle_missing"): return
		match kind:
			"vehicle_complete", "vehicle_arrive", "vehicle_place":
				var at_cell := vehicle_cell(cmd.get("cell"))
				if not error.is_empty(): return
				if not require_value((cmd.get("yaw") is float or cmd.get("yaw") is int) and is_finite(float(cmd.yaw)), "invalid_vehicle_yaw"): return
				if kind == "vehicle_place":
					# A vehicle carried in from another block rolls off beside
					# its owner's factory here, which becomes its new home.
					if not require_value(v.status == "arriving", "vehicle_not_arriving"): return
					v.status = "ready"
					v.factory = vehicle_home(s.get("construction", {}), str(v.owner))
					v.arrived_at = at
				elif kind == "vehicle_complete":
					if not require_value(v.status == "building", "vehicle_not_building"): return
					if not require_value(at >= int(v.started_at) + int(v.duration), "vehicle_not_ready"): return
					v.status = "ready"
					v.completed_at = at
				else:
					# A vehicle wrecked or crippled en route records where it stopped.
					if not require_value(v.status in ["ready", "wrecked"] and v.has("goal"), "vehicle_not_moving"): return
					if not require_value(vehicle_cell(cmd.get("goal")) == [int(v.goal[0]), int(v.goal[1])], "vehicle_order_changed"): return
					v.erase("goal")
					v.result = "arrived" if at_cell == [int(cmd.goal[0]), int(cmd.goal[1])] else "blocked"
					if v.status == "wrecked": v.erase("result")
					v.arrived_at = at
				v.cell = at_cell
				v.yaw = snappedf(wrapf(float(cmd.yaw), -PI, PI), 0.001)
			"vehicle_route":
				if not require_value(v.status == "ready" and v.get("task", "idle") in ["harvest", "escort"], "vehicle_task_required"): return
				if not require_value(vehicle_condition(v).mobile, "vehicle_immobile"): return
				v.goal = vehicle_cell(cmd.get("goal"))
				if not error.is_empty(): return
				v.ordered_at = at
				v.erase("result")
			"vehicle_harvest":
				vehicle_harvest(v, at)
			"vehicle_unload":
				if not require_value(v.status == "ready" and vehicle_docked(v), "vehicle_not_at_factory"): return
				var cargo: Dictionary = v.get("cargo", {})
				if not require_value(VehicleDamage.cargo_total(cargo) > 0, "vehicle_cargo_empty"): return
				var inv := inventory(str(v.owner))
				if not error.is_empty(): return
				for item in cargo: inv[item] = int(inv.get(item, 0)) + int(cargo[item])
				v.erase("cargo")
		return
	if not alive(actor): return
	var p := player(actor)
	match kind:
		"save_blueprint", "delete_blueprint":
			if not require_value(Construction.whole(cmd.get("slot"), 0, BLUEPRINT_SLOTS - 1), "invalid_blueprint_slot"): return
			if not p.has("blueprints"): p.blueprints = {}
			var slot := str(int(cmd.slot))
			if kind == "delete_blueprint":
				if not require_value(p.blueprints.has(slot), "blueprint_missing"): return
				p.blueprints.erase(slot)
				return
			var blueprint := vehicle_blueprint(cmd.get("blueprint"))
			if not error.is_empty(): return
			p.blueprints[slot] = blueprint
		"queue_vehicle":
			var factory_id := str(cmd.get("building", ""))
			var b: Dictionary = s.get("construction", {}).get("buildings", {}).get(factory_id, {})
			if not require_value(b.get("owner") == actor and b.get("type") == VEHICLE_FACTORY and b.get("status") == "completed", "vehicle_factory_required"): return
			for id in vehicles:
				if not require_value(vehicles[id].get("factory") != factory_id or vehicles[id].status != "building", "vehicle_factory_busy"): return
			var owned := vehicles.values().filter(func(v): return v.owner == actor).size()
			if not require_value(owned < VEHICLE_LIMIT, "vehicle_limit"): return
			if not require_value(vehicles.size() < BLOCK_VEHICLE_LIMIT, "block_vehicle_limit"): return
			var blueprint := vehicle_blueprint(cmd.get("blueprint"))
			if not error.is_empty(): return
			var report := Vehicle.validate(blueprint)
			if not require_value(report.errors.is_empty(), "vehicle_design_invalid"): return
			var inv := inventory(actor)
			if not error.is_empty(): return
			var cost: Dictionary = report.stats.cost
			for material in cost:
				if not require_value(int(inv.get(material, 0)) >= int(cost[material]), "vehicle_materials_required"): return
			for material in cost:
				inv[material] = int(inv.get(material, 0)) - int(cost[material])
				var key := "vehicle_%s_spent" % material
				m[key] = int(m.get(key, 0)) + int(cost[material])
			m.vehicle_seq = int(m.get("vehicle_seq", 0)) + 1
			vehicles["v%d" % int(m.vehicle_seq)] = {"owner": actor, "factory": factory_id, "blueprint": blueprint,
				"hash": Vehicle.blueprint_hash(blueprint), "name": blueprint.name, "status": "building", "started_at": at,
				"duration": 5 + 2 * blueprint.parts.size(), "cost": cost.duplicate()}
		"cancel_vehicle", "dismantle_vehicle", "vehicle_order", "repair_vehicle", "vehicle_task", "vehicle_board", "vehicle_leave":
			var v: Dictionary = vehicles.get(str(cmd.get("vehicle", "")), {})
			if not require_value(v.get("owner") == actor, "vehicle_owner_required"): return
			if kind in ["vehicle_board", "vehicle_leave"]:
				vehicle_crew(v, kind == "vehicle_board", actor)
				return
			if kind in ["vehicle_order", "vehicle_task"]:
				if not require_value(v.status != "wrecked", "vehicle_wrecked"): return
				if not require_value(v.status == "ready", "vehicle_not_ready"): return
				var state := vehicle_condition(v)
				# A manual order takes the vehicle off any autonomous task.
				var task := "idle" if kind == "vehicle_order" else str(cmd.get("task", ""))
				if not require_value(task in VEHICLE_TASKS, "invalid_vehicle_task"): return
				if not require_value(kind == "vehicle_task" and task == "idle" or state.mobile, "vehicle_immobile"): return
				if task == "harvest":
					if not require_value(int(state.stats.get("harvest", 0)) > 0 and int(state.stats.get("cargo", 0)) > 0, "vehicle_harvester_required"): return
					v.anchor = vehicle_cell(cmd.get("anchor"))
					if not error.is_empty(): return
				else: v.erase("anchor")
				if task == "idle": v.erase("task")
				else: v.task = task
				if kind == "vehicle_order":
					v.goal = vehicle_cell(cmd.get("goal"))
					if not error.is_empty(): return
					v.ordered_at = at
					v.erase("result")
				return
			var inv := inventory(actor)
			if not error.is_empty(): return
			match kind:
				"cancel_vehicle":
					if not require_value(v.status == "building", "vehicle_not_building"): return
					vehicle_refund(inv, v.cost, 1.0)
				"dismantle_vehicle":
					if not require_value(v.status in ["ready", "wrecked"], "vehicle_not_ready"): return
					vehicle_refund(inv, VehicleDamage.salvage(v.blueprint, v.get("damage", {})), 1.0)
					for item in v.get("cargo", {}): inv[item] = int(inv.get(item, 0)) + int(v.cargo[item])
				"repair_vehicle":
					if not require_value(v.status in ["ready", "wrecked"], "vehicle_not_ready"): return
					if not require_value(vehicle_docked(v), "vehicle_not_at_factory"): return
					if not require_value(not v.get("damage", {}).is_empty(), "vehicle_full_health"): return
					var cost := VehicleDamage.repair_cost(v.blueprint, v.damage)
					for material in cost:
						if not require_value(int(inv.get(material, 0)) >= int(cost[material]), "vehicle_materials_required"): return
					for material in cost:
						inv[material] = int(inv.get(material, 0)) - int(cost[material])
						var key := "vehicle_%s_spent" % material
						m[key] = int(m.get(key, 0)) + int(cost[material])
					v.erase("damage")
					v.erase("wrecked_at")
					v.status = "ready"
					return
			vehicles.erase(str(cmd.vehicle))

## First completed vehicle factory the owner has in this block (by id), or "".
static func vehicle_home(construction: Dictionary, owner: String) -> String:
	var buildings: Dictionary = construction.get("buildings", {})
	var ids := buildings.keys()
	ids.sort()
	for id in ids:
		var b: Dictionary = buildings[id]
		if b.get("owner") == owner and b.get("type") == VEHICLE_FACTORY and b.get("status") == "completed": return str(id)
	return ""

## Id of the vehicle a resident is driving, or "".
func vehicle_driven_by(resident: String) -> String:
	var vehicles: Dictionary = s.get("industry", {}).get("vehicles", {})
	for id in vehicles:
		if str(vehicles[id].get("driver", "")) == resident: return str(id)
	return ""

## A resident takes (or leaves) the cockpit of an owned, ready vehicle. The
## seat is a reservation: a driving resident is parked in the field sim and no
## workstation order may claim them until they leave or the vehicle is lost.
func vehicle_crew(v: Dictionary, board: bool, actor: String) -> void:
	if not board:
		if not require_value(v.has("driver"), "vehicle_no_driver"): return
		v.erase("driver")
		return
	var rid := str(cmd.get("resident", ""))
	if not require_value(Construction.valid_id(rid), "invalid_identifier"): return
	if not require_value(s.get("residents", {}).get(rid, {}).get("owner") == actor, "asset_owner_required"): return
	if not require_value(int(s.get("field", {}).get("snapshot", {}).get("units", {}).get(rid, {}).get("health", 0)) > 0, "resident_unavailable"): return
	if not require_value(v.status == "ready", "vehicle_not_ready"): return
	if not require_value(int(vehicle_condition(v).stats.get("seats", 0)) > 0, "vehicle_no_seat"): return
	if not require_value(not v.has("driver"), "vehicle_occupied"): return
	if not require_value(vehicle_driven_by(rid).is_empty(), "resident_driving"): return
	var order: Dictionary = s.industry.get("order", {})
	if not require_value(not order.get("enabled", false) or str(order.get("resident", "")) != rid, "resident_busy"): return
	v.driver = rid

## Harvester arm on a parked vehicle: each write lands `harvest` hits on one
## tree or crop (yield on the last hit, as with bare-handed gathering) or takes
## up to `harvest` scrap from one ruin, into the vehicle's own cargo.
func vehicle_harvest(v: Dictionary, at: int) -> void:
	if not require_value(v.status == "ready" and not v.has("goal"), "vehicle_not_parked"): return
	var state := vehicle_condition(v)
	var power := int(state.stats.get("harvest", 0))
	if not require_value(power > 0, "vehicle_harvester_required"): return
	var room := int(state.stats.get("cargo", 0)) - VehicleDamage.cargo_total(v.get("cargo", {}))
	var id := str(cmd.get("target", ""))
	var kind_hit := str(cmd.get("kind", ""))
	if kind_hit in ["tree", "crop"]:
		var parts := id.split(":")
		if not require_value(parts.size() == 4 and parts[0] == kind_hit, "resource_missing"): return
		for index in range(1, 4):
			if not require_value(parts[index].is_valid_int(), "resource_missing"): return
		var limit := 3 if kind_hit == "tree" else 1
		var amount := 3 if kind_hit == "tree" else 1
		if not require_value(room >= amount, "vehicle_cargo_full"): return
		if not s.resources.has("harvested"): s.resources.harvested = {}
		var hits := int(s.resources.harvested.get(id, 0))
		if not require_value(hits < limit, "resource_exhausted"): return
		var step := mini(power, limit - hits)
		s.resources.harvested[id] = hits + step
		if hits + step >= limit:
			if not v.has("cargo"): v.cargo = {}
			var material := "wood" if kind_hit == "tree" else "wheat"
			v.cargo[material] = int(v.cargo.get(material, 0)) + amount
	elif kind_hit == "voxel":
		# A harvester arm takes metres out of the ground, so it pays the block's own yield.
		# The arm's power limits how many metres one bite may break, which is the same shape
		# the ruin branch below used to have with its `stock` cap.
		var metre: Vector3i = VoxelMine.parse(id)
		if not require_value(VoxelMine.in_bounds(metre), "invalid_field_integer"): return
		var broken := int(cmd.get("block", VoxelBlockCatalog.AIR))
		if not require_value(VoxelBlockCatalog.is_diggable(broken), "block_not_diggable"): return
		var harvested := VoxelBlockCatalog.yield_of(broken)
		var total := 0
		for material in harvested: total += int(harvested[material])
		if not require_value(room >= total, "vehicle_cargo_full"): return
		if not s.resources.has("dug"): s.resources.dug = {}
		var mark := "%d:%d:%d" % [metre.x, metre.y, metre.z]
		if not require_value(not s.resources.dug.has(mark), "block_already_mined"): return
		s.resources.dug[mark] = broken
		if not v.has("cargo"): v.cargo = {}
		for material in harvested:
			var amount := int(harvested[material])
			if material == "scrap":
				# Same rule as a hand mine: the pool pays what it has. Cargo already written
				# above only counts what the pool could actually cover.
				amount = mini(amount, maxi(0, int(s.resources.get("scrap", 0))))
				s.resources.scrap = maxi(0, int(s.resources.get("scrap", 0)) - amount)
			if amount <= 0: continue
			v.cargo[material] = int(v.cargo.get(material, 0)) + amount
		s.industry.mined = int(s.industry.get("mined", 0)) + 1
	elif kind_hit == "ruin":
		var stock := int(s.resources.get("ruins", {}).get(id, 0))
		if not require_value(stock > 0 and int(s.resources.get("scrap", 0)) > 0, "ruin_exhausted"): return
		if not require_value(room > 0, "vehicle_cargo_full"): return
		var taken := mini(mini(power, stock), mini(room, int(s.resources.scrap)))
		s.resources.ruins[id] = stock - taken
		s.resources.scrap = int(s.resources.scrap) - taken
		if not v.has("cargo"): v.cargo = {}
		v.cargo.scrap = int(v.cargo.get("scrap", 0)) + taken
	else:
		error = "invalid_targets"
		return
	v.harvested_at = at

## Turret volleys at hostile players: in a block every player other than the
## owner is hostile. Range and line of sight are checked by the executor.
func vehicle_fire(vehicles: Dictionary, at: int) -> void:
	var shots = cmd.get("shots")
	if not require_value(shots is Array and not shots.is_empty() and shots.size() <= BLOCK_VEHICLE_LIMIT, "invalid_targets"): return
	var used := {}
	for shot in shots:
		if not require_value(shot is Dictionary, "invalid_targets"): return
		var id := str(shot.get("vehicle", ""))
		var target := str(shot.get("target", ""))
		var v: Dictionary = vehicles.get(id, {})
		if not require_value(not used.has(id) and v.get("status") == "ready", "vehicle_target_invalid"): return
		used[id] = true
		if not require_value(at >= int(v.get("fired_at", -VEHICLE_FIRE_COOLDOWN)) + VEHICLE_FIRE_COOLDOWN, "weapon_cooldown"): return
		var power := int(vehicle_condition(v).stats.get("damage", 0))
		if not require_value(power > 0, "vehicle_weapon_required"): return
		if not require_value(target != v.owner and s.industry.players.has(target), "friendly_target"): return
		var victim := player(target)
		if not require_value(victim.get("life", "alive") == "alive" and int(victim.get("health", 100)) > 0, "target_incapacitated"): return
		damage(victim, power / 2)
		v.fired_at = at

## Turrets join the defense: each listed vehicle deals its current firepower
## once per enemy step while the enemy is still standing. The same step may
## have wrecked a listed vehicle or its turret, which then simply stays silent.
func vehicle_volleys(at: int) -> void:
	var volleys = cmd.get("volleys", [])
	if not require_value(volleys is Array and volleys.size() <= BLOCK_VEHICLE_LIMIT, "invalid_targets"): return
	var used := {}
	for id in volleys:
		var v: Dictionary = s.industry.get("vehicles", {}).get(str(id), {})
		if not require_value(not used.has(str(id)) and not v.is_empty(), "vehicle_target_invalid"): return
		used[str(id)] = true
		if v.status != "ready" or s.industry.defense.status != "active": continue
		var power := int(vehicle_condition(v).stats.get("damage", 0))
		if power > 0: enemy_damage(power, at)

## Turrets join the defense: each listed building deals its firepower once per
## enemy step. Range, line of sight and ownership are checked by the executor
## against committed state; the reducer only settles the damage, so a tampered
## list cannot exceed one volley per building per step.
func turret_volleys(at: int) -> void:
	var volleys = cmd.get("turrets", [])
	if not require_value(volleys is Array and volleys.size() <= BLOCK_TURRET_LIMIT, "invalid_targets"): return
	var used := {}
	for id in volleys:
		var key := str(id)
		var b: Dictionary = s.get("construction", {}).get("buildings", {}).get(key, {})
		if not require_value(not used.has(key) and not b.is_empty(), "turret_target_invalid"): return
		used[key] = true
		if s.industry.defense.status != "active": continue
		if b.get("type") != "turret" or b.get("status") != "completed": continue
		enemy_damage(TURRET_DAMAGE, at)

## Damages the defense enemy; defeating it rewards the defended base.
func enemy_damage(amount: int, at: int) -> void:
	var defense: Dictionary = s.industry.defense
	defense.health = maxi(0, int(defense.health) - amount)
	if defense.health > 0: return
	defense.status = "won"
	defense.ended_at = at
	if not s.has("campaign"): return
	var inv := inventory(defense.base)
	if not error.is_empty(): return
	inv.alloy = int(inv.get("alloy", 0)) + 2
	s.industry.defense_rewards = int(s.industry.get("defense_rewards", 0)) + 2

func equipment_command() -> void:
	var actor: String = cmd.get("actor", "")
	if not s.has("campaign") and not require_value(s.get("owner") == actor, "owner_required"): return
	if not alive(actor): return
	var p := player(actor)
	var pack := Equipment.ensure(p)
	var kind: String = str(cmd.type).trim_prefix("field_industry_")
	if kind in ["equip", "assign"]:
		if not require_value(Construction.whole(cmd.get("slot"), 0, 9), "invalid_slot"): return
		var slot := int(cmd.slot)
		if kind == "assign":
			var item: String = cmd.get("target", "")
			if not require_value(item.is_empty() or Equipment.equippable(item) and int(pack.items.get(item, 0)) > 0 and (Equipment.stored_count(pack, item) > 0 or pack.slots.has(item)), "item_not_owned"): return
			# A single owned tool occupies one slot. Assigning moves it, not duplicates it.
			for index in pack.slots.size():
				if not item.is_empty() and pack.slots[index] == item: pack.slots[index] = ""
			pack.slots[slot] = item
		pack.selected = slot
		return
	var item := Equipment.equipped(pack)
	if not require_value(item != "gun", "melee_required"): return
	var at := int(cmd.now)
	if not require_value(at >= int(p.get("last_attack", -1)) + 1 and at >= int(p.get("last_shot", -1)) + 1, "weapon_cooldown"): return
	p.last_attack = at
	var targets: Array = cmd.get("melee_targets", [])
	if not require_value(targets.size() <= 64, "invalid_targets"): return
	var seen := {}
	for hit: Dictionary in targets:
		var kind_hit: String = hit.get("kind", "")
		var id: String = hit.get("id", "")
		var key := kind_hit + ":" + id
		if not require_value(not seen.has(key), "invalid_targets"): return
		seen[key] = true
		if kind_hit in ["tree", "crop"]:
			var parts := id.split(":")
			if not require_value(parts.size() == 4 and parts[0] == kind_hit, "resource_missing"): return
			for index in range(1, 4):
				if not require_value(parts[index].is_valid_int(), "resource_missing"): return
			if not s.resources.has("harvested"): s.resources.harvested = {}
			var hits := int(s.resources.harvested.get(id, 0))
			var limit := 3 if kind_hit == "tree" else 1
			if not require_value(hits < limit, "resource_exhausted"): return
			var step := 2 if kind_hit == "tree" and item == "axe" else 1
			s.resources.harvested[id] = mini(limit, hits + step)
			if hits + step >= limit:
				var material := "wood" if kind_hit == "tree" else "wheat"
				var amount := (5 if item == "axe" else 3) if kind_hit == "tree" else 1
				pack.items[material] = int(pack.items.get(material, 0)) + amount
		elif kind_hit == "voxel":
			# One mined metre. The payout is derived from the block that was broken, and the
			# executor re-reads the world at this coordinate before the reducer runs, so the id
			# and the block cannot disagree by the time this settles.
			#
			# Scrap comes out of `resources.scrap`, the block's own pool, and only as much as
			# the pool still holds: a wreck body is hundreds of metres and the pool is 50-ish,
			# so an uncapped payout would mint scrap the block never had. Ore yields (alloy,
			# parts) never lived in that pool and are not capped by it; the world is what
			# bounds them, because a vein that is not there cannot be mined.
			if not require_value(item == "pickaxe", "pickaxe_required"): return
			var metre: Vector3i = VoxelMine.parse(id)
			if not require_value(VoxelMine.in_bounds(metre), "invalid_field_integer"): return
			var broken := int(hit.get("block", VoxelBlockCatalog.AIR))
			if not require_value(VoxelBlockCatalog.is_diggable(broken), "block_not_diggable"): return
			var yielded := VoxelBlockCatalog.yield_of(broken)
			if not s.resources.has("dug"): s.resources.dug = {}
			var paid := mini(int(yielded.get("scrap", 0)), maxi(0, int(s.resources.get("scrap", 0))))
			s.resources.scrap = maxi(0, int(s.resources.get("scrap", 0)) - paid)
			for material in yielded:
				var amount := int(yielded[material])
				if material == "scrap": amount = paid
				if amount <= 0: continue
				pack.items[material] = int(pack.items.get(material, 0)) + amount
			# The metre is recorded once. A replay of the same swing is rejected here rather
			# than paid twice, and the record is what lets the Go validator recompute the
			# payout from the block id alone.
			var mark := "%d:%d:%d" % [metre.x, metre.y, metre.z]
			var digs: Dictionary = s.resources.dug
			if not require_value(not digs.has(mark), "block_already_mined"): return
			digs[mark] = broken
			s.resources.dug = digs
			s.industry.mined = int(s.industry.get("mined", 0)) + 1
			# Scrap that left the block pool for a portable backpack. The stash and vehicle
			# ledgers already count against this same number.
			if paid > 0: s.industry.dug_scrap = int(s.industry.get("dug_scrap", 0)) + paid
		elif kind_hit == "enemy":
			if not require_value(s.industry.defense.status == "active", "defense_inactive"): return
			enemy_damage(Equipment.attack_damage(p, item), at)
			if not error.is_empty(): return
		elif kind_hit == "vehicle":
			vehicle_hit(id, hit.get("part"), Equipment.attack_damage(p, item), actor)
			if not error.is_empty(): return
		elif kind_hit == "player":
			if not require_value(id != actor and Construction.valid_id(id), "friendly_target"): return
			var victim := player(id)
			if not victim.has("life"): victim.life = "alive" if int(victim.get("health", 100)) > 0 else "downed"
			damage(victim, Equipment.attack_damage(p, item))
		else:
			error = "invalid_targets"
			return

## Moves materials between the portable backpack and the actor's active base
## in this block, atomically for every listed item. Reach is checked by the
## executor; the backpack capacity check in run() covers withdrawals.
func stash(actor: String, kind: String) -> void:
	if not alive(actor): return
	var inv := inventory(actor)
	if not error.is_empty(): return
	var items = cmd.get("items")
	if not require_value(items is Dictionary and items.size() >= 1 and items.size() <= Equipment.STASH_MATERIALS.size(), "invalid_stash"): return
	var pack := Equipment.ensure(player(actor))
	var source: Dictionary = pack.items if kind == "deposit" else inv
	var sink: Dictionary = inv if kind == "deposit" else pack.items
	for material in items:
		if not require_value(material in Equipment.STASH_MATERIALS and Construction.whole(items[material], 1, Equipment.STASH_LIMIT), "invalid_stash"): return
		if not require_value(int(source.get(material, 0)) >= int(items[material]), "stash_insufficient"): return
	var ledger := "stash_deposited" if kind == "deposit" else "stash_withdrawn"
	if not s.industry.has(ledger): s.industry[ledger] = {}
	for material in items:
		var amount := int(items[material])
		source[material] = int(source[material]) - amount
		sink[material] = int(sink.get(material, 0)) + amount
		s.industry[ledger][material] = int(s.industry[ledger].get(material, 0)) + amount

## The actor's active ship turns its stock into one resident of the chosen sex.
## The resident joins the roster and the live field together, at the free cell
## the executor picked beside the ship, idle until given work.
func spawn_resident(actor: String) -> void:
	if not alive(actor): return
	var inv := inventory(actor)
	if not error.is_empty(): return
	if not require_value(s.campaign.assets[actor].get("kind") == "ship", "resident_ship_required"): return
	var rid := str(cmd.get("resident", ""))
	if not require_value(Construction.valid_id(rid), "invalid_identifier"): return
	if not require_value(cmd.get("sex") in Residents.SEXES, "invalid_sex"): return
	var at: Variant = cmd.get("cell")
	if not require_value(at is Array and at.size() == 2 and Construction.whole(at[0], 0, 32) and Construction.whole(at[1], 0, 32), "invalid_field_integer"): return
	var f: Dictionary = s.field
	if not require_value(not s.residents.has(rid), "resident_exists"): return
	if not require_value(f.residents.size() < Residents.FIELD_CAP and s.residents.size() < Residents.ROSTER_LIMIT, "resident_capacity"): return
	for item in Residents.COST:
		if not require_value(int(inv.get(item, 0)) >= int(Residents.COST[item]), "resident_materials_required"): return
	if not s.industry.has("resident_spawn_spent"): s.industry.resident_spawn_spent = {}
	for item in Residents.COST:
		inv[item] = int(inv[item]) - int(Residents.COST[item])
		s.industry.resident_spawn_spent[item] = int(s.industry.resident_spawn_spent.get(item, 0)) + int(Residents.COST[item])
	s.residents[rid] = {"hunger": 0, "fatigue": 0, "work": null, "progress": 0, "status": "idle", "owner": actor, "sex": cmd.sex}
	f.residents.append(rid)
	f.snapshot.units[rid] = {"position": [int(at[0]), int(at[1])], "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0}

func gun_ready(p: Dictionary) -> bool:
	if not require_value(Equipment.equipped(Equipment.backpack(p)) == "gun", "gun_required"): return false
	return require_value(int(cmd.now) >= int(p.get("last_attack", -1)) + 1, "weapon_cooldown")

func harvest_command(campaign: bool) -> void:
	var actor: String = cmd.get("actor", "")
	if campaign:
		if not alive(actor): return
	elif not require_value(s.get("owner") == actor, "owner_required"): return
	var inv: Dictionary = inventory(actor) if campaign else s.inventory
	if not error.is_empty(): return
	var tree: bool = cmd.type == "field_industry_chop"
	var id: String = cmd.get("target", "")
	var parts := id.split(":")
	if not require_value(parts.size() == 4 and parts[0] == ("tree" if tree else "crop"), "resource_missing"): return
	for i in range(1, 4):
		if not require_value(parts[i].is_valid_int(), "resource_missing"): return
	var deposits: Dictionary = s.resources.get("harvested", {})
	var hits := int(deposits.get(id, 0))
	var maximum := 3 if tree else 1
	if not require_value(hits < maximum, "resource_exhausted"): return
	var p: Dictionary = player(actor) if campaign else s.industry.players.get(actor, {})
	if not require_value(int(cmd.now) >= int(p.get("last_harvest", -1)) + 1, "harvest_cooldown"): return
	p.last_harvest = int(cmd.now)
	s.industry.players[actor] = p
	deposits[id] = hits + 1
	s.resources.harvested = deposits
	if hits + 1 == maximum:
		var item := "wood" if tree else "wheat"
		inv[item] = int(inv.get(item, 0)) + (3 if tree else 1)

func ruin_command(campaign: bool) -> void:
	var resources: Dictionary = s.resources
	if cmd.type == "field_industry_seed_ruins":
		if resources.has("ruins"): return
		var ids: Array = cmd.get("ruin_ids", [])
		ids.sort()
		var budget := int(resources.get("scrap", 0))
		resources.ruins = {}
		for id in ids:
			if budget <= 0: break
			if resources.ruins.has(id): continue
			var amount := mini(2, budget)
			resources.ruins[id] = amount
			budget -= amount
		return
	var actor: String = cmd.get("actor", "")
	if campaign:
		if not alive(actor): return
	elif not require_value(s.get("owner") == actor, "owner_required"): return
	var inv: Dictionary = inventory(actor) if campaign else s.inventory
	if not error.is_empty(): return
	var ruins: Dictionary = resources.get("ruins", {})
	var id: String = cmd.get("target", "")
	if not require_value(int(ruins.get(id, 0)) > 0, "ruin_exhausted"): return
	if not require_value(int(resources.get("scrap", 0)) > 0, "ruin_exhausted"): return
	var p: Dictionary = player(actor) if campaign else s.industry.players.get(actor, {})
	if not require_value(int(cmd.now) >= int(p.get("last_dig", -1)) + 1, "dig_cooldown"): return
	p.last_dig = int(cmd.now)
	s.industry.players[actor] = p
	ruins[id] = int(ruins[id]) - 1
	resources.scrap = int(resources.scrap) - 1
	inv.scrap = int(inv.get("scrap", 0)) + 1

## Placing one build block. Kept in the industry reducer rather than in the voxel layer
## because placing costs scrap and spends a cooldown, and both of those are inventory rules the
## reducer already owns and the Go snapshot already checks.
##
## Only `PLACEABLE` ids get here. The terrain is not placeable: a player who could write STONE
## or WATER would be rewriting the world the generator derives from OSM, and the archive would
## then hold edits that nobody could tell apart from a generation bug.
func place_command(campaign: bool) -> void:
	var actor: String = cmd.get("actor", "")
	if campaign:
		if not alive(actor): return
	elif not require_value(s.get("owner") == actor, "owner_required"): return
	var inv: Dictionary = inventory(actor) if campaign else s.inventory
	if not error.is_empty(): return
	var block := int(cmd.get("block", VoxelBlockCatalog.AIR))
	if not require_value(VoxelBlockCatalog.is_placeable(block), "block_not_placeable"): return
	var metre: Vector3i = VoxelMine.parse(str(cmd.get("target", "")))
	if not require_value(VoxelMine.in_bounds(metre), "invalid_field_integer"): return
	var p: Dictionary = player(actor) if campaign else s.industry.players.get(actor, {})
	if not require_value(int(cmd.now) >= int(p.get("last_attack", -1)) + 1, "weapon_cooldown"): return
	var cost := int(VoxelBlockCatalog.PLACE_COST.get("scrap", 1))
	if not require_value(int(inv.get("scrap", 0)) >= cost, "insufficient_inventory"): return
	# One metre, one record: a retried placement cannot charge twice for the same metre.
	if not s.resources.has("placed"): s.resources.placed = {}
	var mark := "%d:%d:%d" % [metre.x, metre.y, metre.z]
	if not require_value(not s.resources.placed.has(mark), "block_already_placed"): return
	p.last_attack = int(cmd.now)
	if campaign: s.industry.players[actor] = p
	inv.scrap = int(inv.get("scrap", 0)) - cost
	s.resources.placed[mark] = block
	s.industry.placed = int(s.industry.get("placed", 0)) + 1

func legacy() -> void:
	var m: Dictionary = s.industry
	var inv: Dictionary = s.inventory
	var order: Dictionary = m.order
	var defense: Dictionary = m.defense
	var kind: String = str(cmd.type).trim_prefix("field_industry_")
	var at := int(cmd.now)
	if kind in ["configure","start","shoot","heal","revive"]:
		if not require_value(s.get("owner") == cmd.get("actor"),"owner_required"): return
	match kind:
		"configure":
			if not require_value(cmd.get("enabled") is bool,"invalid_enabled"): return
			var enabled: bool = cmd.enabled
			if not require_value(order.is_empty() or order.get("phase") == "idle" or not enabled,"industry_in_transit"): return
			if not enabled:
				if not require_value(not order.is_empty(),"industry_unconfigured"): return
				order.enabled = false
				return
			var building: String = cmd.get("building","")
			var resident: String = cmd.get("resident","")
			if not require_value(Construction.valid_id(building) and Construction.valid_id(resident),"invalid_identifier"): return
			if not require_value(s.get("construction",{}).get("buildings",{}).get(building,{}).get("status") == "completed","building_not_completed"): return
			if not require_value(int(s.field.snapshot.units.get(resident,{}).get("health",0)) > 0,"resident_unavailable"): return
			if not require_value(vehicle_driven_by(resident).is_empty(),"resident_driving"): return
			m.order = {"building":building,"resident":resident,"enabled":true,"phase":"idle","progress":0,"last_step":at}
		"pickup","process","deliver":
			if not require_value(not order.is_empty(),"industry_unconfigured"): return
			if not require_value(defense.status != "active","danger_paused"): return
			var unit: Dictionary = s.field.snapshot.units.get(order.resident,{})
			if not require_value(int(unit.get("health",0)) > 0,"resident_unavailable"): return
			if not require_value(int(unit.get("cargo",0)) == 0 and not unit.get("reserved",false),"gather_cargo_pending"): return
			if kind == "pickup":
				if not require_value(order.get("enabled",false) and order.phase == "idle","industry_stopped"): return
				if not require_value(int(inv.get("alloy",0)) < 20,"alloy_capacity"): return
				if not require_value(int(inv.get("scrap",0)) >= 2,"insufficient_inventory"): return
				inv.scrap = int(inv.scrap)-2
				order.phase = "input"
				order.progress = 0
				order.last_step = at
			elif kind == "process":
				if not require_value(order.phase == "input","industry_wrong_phase"): return
				if not require_value(at >= int(order.last_step)+1,"industry_not_due"): return
				order.progress = int(order.progress)+1
				order.last_step = at
				if order.progress == 3: order.phase = "output"
			else:
				if not require_value(order.phase == "output","industry_wrong_phase"): return
				if not require_value(int(inv.get("alloy",0)) < 20,"alloy_capacity"): return
				inv.alloy = int(inv.get("alloy",0))+1
				order.phase = "idle"
				order.progress = 0
		"heal","revive":
			if not require_value(defense.status != "active","medical_danger"): return
			if not require_value(Construction.valid_id(cmd.get("building","")),"invalid_identifier"): return
			if not require_value(s.get("construction",{}).get("buildings",{}).get(cmd.building,{}).get("status") == "completed","building_not_completed"): return
			var target: String = cmd.get("target","")
			if not require_value(Construction.valid_id(target),"invalid_identifier"): return
			var p: Dictionary = m.players.get(target,{})
			var health := int(p.get("health",100))
			if kind == "heal":
				if not require_value(health > 0,"medical_requires_alive"): return
				if not require_value(health < Equipment.max_health(p),"medical_full_health"): return
			elif not require_value(health == 0,"medical_requires_dead"): return
			if not require_value(int(inv.get("alloy",0)) >= 1,"alloy_required"): return
			inv.alloy = int(inv.alloy)-1
			m.medical_alloy_spent = int(m.get("medical_alloy_spent",0))+1
			p.health = mini(Equipment.max_health(p),health+50)
			m.players[target] = p
		"start":
			if not require_value(defense.status == "ready","defense_already_started"): return
			if not require_value(int(inv.get("alloy",0)) > 0,"alloy_required"): return
			var location := cell(cmd.get("cell"))
			if not error.is_empty(): return
			m.defense = {"status":"active","health":100,"cell":location,"steps":0,"last_step":at}
		"tick":
			if not tick_position(defense,at): return
			if cmd.get("target") != "":
				var target: String = cmd.get("target","")
				if not require_value(Construction.valid_id(target),"invalid_identifier"): return
				if not m.players.has(target): m.players[target] = {"health":100,"last_shot":-1}
				# Cover is attested by the executor from committed buildings;
				# the reducer only clamps the resulting amount.
				var hit := 10
				if cmd.get("cover", false): hit = maxi(1, roundi(hit * BUNKER_REDUCTION))
				damage(m.players[target], hit)
			if int(defense.steps) >= 90: defense.status = "retreated"
		"shoot":
			if not require_value(defense.status == "active","defense_inactive"): return
			var id: String = cmd.get("actor","")
			if not m.players.has(id): m.players[id] = {"health":100,"last_shot":-1}
			var p: Dictionary = m.players[id]
			if not gun_ready(p): return
			if not require_value(int(p.health) > 0,"player_dead"): return
			if not require_value(at >= int(p.get("last_shot",0))+1,"weapon_cooldown"): return
			p.last_shot = at
			defense.health = maxi(0,int(defense.health)-Equipment.attack_damage(p, "gun"))
			if defense.health == 0: defense.status = "won"
		_: error = "unknown_industry_command"

func tick_position(defense: Dictionary, at: int) -> bool:
	if not require_value(defense.status == "active","defense_inactive"): return false
	if not require_value(at >= int(defense.last_step)+1,"industry_not_due"): return false
	var next := cell(cmd.get("cell"))
	if not error.is_empty(): return false
	var old: Array = defense.cell
	if not require_value(pow(float(next[0])-float(old[0]),2)+pow(float(next[1])-float(old[1]),2) <= 1.0001,"enemy_speed_invalid"): return false
	defense.cell = next
	defense.steps = int(defense.steps)+1
	defense.last_step = at
	return true

func modern() -> void:
	var m: Dictionary = s.industry
	var c: Dictionary = s.campaign
	var assets: Dictionary = c.assets
	var defense: Dictionary = m.defense
	var actor: String = cmd.get("actor","")
	var kind: String = str(cmd.type).trim_prefix("field_industry_")
	var at := int(cmd.now)
	match kind:
		"chop", "harvest":
			harvest_command(true)
		"seed_ruins", "dig":
			ruin_command(true)
		"place":
			place_command(true)
		"configure","pickup","process","deliver":
			var order: Dictionary = m.order
			if kind == "configure":
				if not alive(actor): return
				if not require_value(order.is_empty() or order.get("owner") == actor or order.get("phase") == "idle" and not order.get("enabled",false),"workstation_busy"): return
				if cmd.get("enabled") == true:
					var building: Dictionary = s.get("construction",{}).get("buildings",{}).get(cmd.get("building",""),{})
					if not require_value(building.get("owner") == actor and building.get("type") == "scrap_store","asset_owner_required"): return
					if not require_value(s.residents.get(cmd.get("resident",""),{}).get("owner") == actor,"asset_owner_required"): return
			else: actor = order.get("owner","")
			s.owner = actor
			s.inventory = inventory(actor)
			if not error.is_empty(): return
			legacy()
			if not error.is_empty(): return
			m.order.owner = actor
			assets[actor].inventory = s.inventory
			s.inventory = {"scrap":0,"parts":0,"grain":0,"food":0}
			s.erase("owner")
		"crop":
			if not alive(actor): return
			var b: Dictionary = s.get("construction",{}).get("buildings",{}).get(cmd.get("building",""),{})
			if not require_value(b.get("owner") == actor and b.get("type") == "farm" and b.get("status") == "completed","farm_required"): return
			if not require_value(cmd.get("target") in ["wheat","herbs","fruit"],"invalid_crop"): return
			b.crop = cmd.target
			b.last_production = at
		"produce":
			var b: Dictionary = s.get("construction",{}).get("buildings",{}).get(cmd.get("building",""),{})
			if not require_value(b.get("status") == "completed","building_not_completed"): return
			if not require_value(defense.status != "active","danger_paused"): return
			if not require_value(at >= int(b.get("last_production",0))+10,"production_not_due"): return
			var inv := inventory(b.get("owner",""))
			if not error.is_empty(): return
			if b.type == "farm":
				var crop: String = b.get("crop","")
				if not require_value(int(inv.get(crop,0)) < 100,"crop_capacity"): return
				inv[crop] = int(inv.get(crop,0))+1
			else:
				if not require_value(b.type == "hospital","hospital_required"): return
				if not require_value(int(inv.get("herbs",0)) >= 2,"herbs_required"): return
				if not require_value(int(inv.get("medicine",0)) < 20,"medicine_capacity"): return
				inv.herbs = int(inv.herbs)-2
				inv.medicine = int(inv.get("medicine",0))+1
			b.last_production = at
		"take_medicine":
			if not alive(actor): return
			var inv := inventory(actor)
			if not error.is_empty(): return
			if not require_value(int(inv.get("medicine",0)) > 0,"medicine_required"): return
			var p := player(actor)
			if not p.has("items"): p.items = {}
			if not require_value(int(p.items.get("medicine",0)) < 20,"medicine_capacity"): return
			inv.medicine = int(inv.medicine)-1
			p.items.medicine = int(p.items.get("medicine",0))+1
		"deposit","withdraw":
			stash(actor, kind)
		"spawn_resident":
			spawn_resident(actor)
		"heal","revive":
			if not alive(actor): return
			if not require_value(Construction.valid_id(cmd.get("target","")),"invalid_identifier"): return
			var p := player(cmd.target)
			if not require_value(p.life != "dead","target_dead"): return
			if not require_value(int(p.health) < Equipment.max_health(p),"medical_full_health"): return
			var items: Dictionary = player(actor).get("items",{})
			if not require_value(int(items.get("medicine",0)) > 0,"medicine_required"): return
			items.medicine = int(items.medicine)-1
			p.health = mini(Equipment.max_health(p),int(p.health)+50)
			p.life = "alive"
			m.medicine_spent = int(m.get("medicine_spent",0))+1
		"die":
			var p := player(actor)
			if not require_value(p.life == "downed","downed_required"): return
			p.life = "dead"
		"respawn":
			var p := player(actor)
			if not require_value(p.life == "dead","dead_required"): return
			if not require_value(p.ship_status == "active","ship_required"): return
			if not require_value(p.ship_block == c.block,"respawn_at_ship"): return
			p.health = Equipment.max_health(p)
			p.life = "alive"
			p.respawns = int(p.get("respawns",0))+1
		"repair":
			if not alive(actor): return
			var inv := inventory(actor)
			if not error.is_empty(): return
			var asset: Dictionary = assets[actor]
			if not require_value(defense.status != "active","danger_paused"): return
			if not require_value(int(asset.shield) < 100 or int(asset.health) < 200,"asset_full_health"): return
			if not require_value(int(inv.get("alloy",0)) >= 2,"alloy_required"): return
			inv.alloy = int(inv.alloy)-2
			m.repair_alloy_spent = int(m.get("repair_alloy_spent",0))+2
			asset.shield = 100
			asset.health = 200
		"start":
			if not alive(actor): return
			inventory(actor)
			if not error.is_empty(): return
			if not require_value(defense.status != "active","defense_already_started"): return
			if not require_value(at >= int(defense.get("ended_at",0))+10,"defense_cooldown"): return
			if not require_value(int(assets[actor].shield) > 0,"repair_required"): return
			var location := cell(cmd.get("cell"))
			if not error.is_empty(): return
			m.defense = {"status":"active","health":100,"cell":location,"steps":0,"last_step":at,"round":int(defense.get("round",0))+1,"base":actor}
		"tick":
			if not tick_position(defense,at): return
			var target: String = cmd.get("target","")
			if not target.is_empty():
				# Cover is the executor's attestation from committed bunkers;
				# the reducer only clamps the resulting amount.
				damage(player(target), 5 if cmd.get("cover", false) else 10)
			if cmd.has("vehicle"): vehicle_hit(str(cmd.vehicle), cmd.get("part"), 10, "")
			if cmd.get("hit_base",false): attack_asset(defense.base,10)
			if not error.is_empty(): return
			if assets.get(defense.base,{}).get("status") != "active":
				defense.status = "lost"
				defense.ended_at = at
			elif int(defense.steps) >= 90:
				defense.status = "retreated"
				defense.ended_at = at
			vehicle_volleys(at)
			turret_volleys(at)
		"shoot","attack_player","attack_base","execute","attack_vehicle":
			if not alive(actor): return
			var p := player(actor)
			if not gun_ready(p): return
			if not require_value(at >= int(p.get("last_shot",0))+1,"weapon_cooldown"): return
			var target: String = cmd.get("target","")
			if kind == "shoot":
				if not require_value(defense.status == "active","defense_inactive"): return
				enemy_damage(Equipment.attack_damage(p, "gun"), at)
			elif kind == "attack_vehicle":
				vehicle_hit(target, cmd.get("part"), Equipment.attack_damage(p, "gun"), actor)
			else:
				if not require_value(target != actor,"friendly_target"): return
				if kind == "attack_base": attack_asset(target,Equipment.attack_damage(p, "gun"))
				else:
					if not require_value(Construction.valid_id(target),"invalid_identifier"): return
					var victim := player(target)
					if kind == "execute":
						if not require_value(victim.life == "downed","downed_required"): return
						victim.life = "dead"
					else:
						if not require_value(victim.life == "alive","target_incapacitated"): return
						damage(victim,Equipment.attack_damage(p, "gun"))
			if not error.is_empty(): return
			p.last_shot = at
		_: error = "unknown_industry_command"
