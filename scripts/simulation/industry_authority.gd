class_name IndustryAuthority
extends RefCounted
## Dedicated-server pure reducer for production, medicine, combat and respawn.
## Inputs are committed state plus server-validated intent; output is not applied
## to the live simulation until the matching persistence transaction succeeds.
const Construction = preload("res://scripts/simulation/construction_authority.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
const Vehicle = preload("res://scripts/vehicle/vehicle_rules.gd")
const VEHICLE_FACTORY := "vehicle_factory"
## Client commands first; vehicle_complete / vehicle_arrive are issued only by
## the field executor and never create a player profile.
const VEHICLE_COMMANDS := ["save_blueprint", "delete_blueprint", "queue_vehicle", "cancel_vehicle", "dismantle_vehicle", "vehicle_order", "vehicle_complete", "vehicle_arrive"]
const BLUEPRINT_SLOTS := 8
const VEHICLE_LIMIT := 4 # per player, including vehicles still in production
const BLOCK_VEHICLE_LIMIT := 12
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

func vehicle_command() -> void:
	if not require_value(s.has("campaign"), "campaign_required"): return
	var m: Dictionary = s.industry
	if not m.has("vehicles"): m.vehicles = {}
	var vehicles: Dictionary = m.vehicles
	var kind := str(cmd.type).trim_prefix("field_industry_")
	var at := int(cmd.now)
	var actor := str(cmd.get("actor", ""))
	if kind in ["vehicle_complete", "vehicle_arrive"]:
		var v: Dictionary = vehicles.get(str(cmd.get("vehicle", "")), {})
		if not require_value(not v.is_empty(), "vehicle_missing"): return
		var at_cell := vehicle_cell(cmd.get("cell"))
		if not error.is_empty(): return
		if not require_value((cmd.get("yaw") is float or cmd.get("yaw") is int) and is_finite(float(cmd.yaw)), "invalid_vehicle_yaw"): return
		if kind == "vehicle_complete":
			if not require_value(v.status == "building", "vehicle_not_building"): return
			if not require_value(at >= int(v.started_at) + int(v.duration), "vehicle_not_ready"): return
			v.status = "ready"
			v.completed_at = at
		else:
			if not require_value(v.status == "ready" and v.has("goal"), "vehicle_not_moving"): return
			if not require_value(vehicle_cell(cmd.get("goal")) == [int(v.goal[0]), int(v.goal[1])], "vehicle_order_changed"): return
			v.erase("goal")
			v.result = "arrived" if at_cell == [int(cmd.goal[0]), int(cmd.goal[1])] else "blocked"
			v.arrived_at = at
		v.cell = at_cell
		v.yaw = snappedf(wrapf(float(cmd.yaw), -PI, PI), 0.001)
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
			if not require_value(report.stats.locomotion_kinds != ["leg"], "leg_production_v2"): return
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
		"cancel_vehicle", "dismantle_vehicle", "vehicle_order":
			var v: Dictionary = vehicles.get(str(cmd.get("vehicle", "")), {})
			if not require_value(v.get("owner") == actor, "vehicle_owner_required"): return
			if kind == "vehicle_order":
				if not require_value(v.status == "ready", "vehicle_not_ready"): return
				v.goal = vehicle_cell(cmd.get("goal"))
				if not error.is_empty(): return
				v.ordered_at = at
				v.erase("result")
				return
			var inv := inventory(actor)
			if not error.is_empty(): return
			if kind == "cancel_vehicle":
				if not require_value(v.status == "building", "vehicle_not_building"): return
				vehicle_refund(inv, v.cost, 1.0)
			else:
				if not require_value(v.status == "ready", "vehicle_not_ready"): return
				vehicle_refund(inv, v.cost, 0.5)
			vehicles.erase(str(cmd.vehicle))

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
		elif kind_hit == "ruin":
			if not require_value(item == "pickaxe", "pickaxe_required"): return
			if not require_value(int(s.resources.get("ruins", {}).get(id, 0)) > 0 and int(s.resources.scrap) > 0, "ruin_exhausted"): return
			s.resources.ruins[id] = int(s.resources.ruins[id]) - 1
			s.resources.scrap = int(s.resources.scrap) - 1
			pack.items.scrap = int(pack.items.get("scrap", 0)) + 1
		elif kind_hit == "enemy":
			if not require_value(s.industry.defense.status == "active", "defense_inactive"): return
			var defense: Dictionary = s.industry.defense
			defense.health = maxi(0, int(defense.health) - Equipment.attack_damage(p, item))
			if defense.health == 0:
				defense.status = "won"
				defense.ended_at = at
				if s.has("campaign"):
					var inv := inventory(defense.base)
					if not error.is_empty(): return
					inv.alloy = int(inv.get("alloy", 0)) + 2
					s.industry.defense_rewards = int(s.industry.get("defense_rewards", 0)) + 2
		elif kind_hit == "player":
			if not require_value(id != actor and Construction.valid_id(id), "friendly_target"): return
			var victim := player(id)
			if not victim.has("life"): victim.life = "alive" if int(victim.get("health", 100)) > 0 else "downed"
			damage(victim, Equipment.attack_damage(p, item))
		else:
			error = "invalid_targets"
			return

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
				damage(m.players[target], 10)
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
			if not target.is_empty(): damage(player(target),10)
			if cmd.get("hit_base",false): attack_asset(defense.base,10)
			if not error.is_empty(): return
			if assets.get(defense.base,{}).get("status") != "active":
				defense.status = "lost"
				defense.ended_at = at
			elif int(defense.steps) >= 90:
				defense.status = "retreated"
				defense.ended_at = at
		"shoot","attack_player","attack_base","execute":
			if not alive(actor): return
			var p := player(actor)
			if not gun_ready(p): return
			if not require_value(at >= int(p.get("last_shot",0))+1,"weapon_cooldown"): return
			var target: String = cmd.get("target","")
			if kind == "shoot":
				if not require_value(defense.status == "active","defense_inactive"): return
				defense.health = maxi(0,int(defense.health)-Equipment.attack_damage(p, "gun"))
				if defense.health == 0:
					defense.status = "won"
					defense.ended_at = at
					var inv := inventory(defense.base)
					if not error.is_empty(): return
					inv.alloy = int(inv.get("alloy",0))+2
					m.defense_rewards = int(m.get("defense_rewards",0))+2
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
