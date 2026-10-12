class_name GameplayAuthority
extends RefCounted
## Pure rules for menu commands, gathering escrow and dormant simulation.
## No IO or wall clock here. All inputs are recorded in the journal by the host.
const Construction = preload("res://scripts/simulation/construction_authority.gd")
const Industry = preload("res://scripts/simulation/industry_authority.gd")
const EMPTY_INVENTORY = {"scrap": 0, "parts": 0, "grain": 0, "food": 0}

static func apply(state: Dictionary, command: Dictionary, rules: Dictionary) -> Dictionary:
	var s := state.duplicate(true)
	var kind: String = command.get("type", "")
	if kind == "campaign_migrate":
		_migrate(s, str(command.get("block", "")))
		for id in command.get("profiles", {}):
			var p: Dictionary = command.profiles[id].duplicate(true)
			s.industry.players[id] = p
			if s.campaign.assets.has(id) and (p.get("ship_block") != command.block or p.get("ship_status") != "active"):
				s.campaign.assets[id].kind = "outpost"
		return {"state": s}
	if s.has("campaign"):
		for id in command.get("profiles", {}):
			s.industry.players[id] = command.profiles[id].duplicate(true)
		return _campaign(s, command, rules)
	if kind.begins_with("field_build_"): return Construction.apply(s, command)
	if kind.begins_with("field_industry_"): return Industry.apply(s, command)
	if kind.begins_with("field_"): return _field(s, command)
	return _legacy(s, command, rules)

static func _player(s: Dictionary, actor: String) -> Dictionary:
	if not s.industry.players.has(actor): s.industry.players[actor] = Construction.profile(s, actor)
	return s.industry.players[actor]

static func _migrate(s: Dictionary, block: String) -> void:
	if s.has("campaign"): return
	s.campaign = {"schema": 1, "block": block, "assets": {}, "production_revision": 0}
	if not s.has("industry"):
		s.industry = {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {}}
	for p: Dictionary in s.industry.players.values():
		p.merge({"life": "alive" if int(p.get("health", 0)) > 0 else "downed", "ship_block": "", "ship_status": "unplaced", "respawns": 0}, true)
	var owner: String = str(s.get("owner", "")) if s.get("owner") != null else ""
	if not owner.is_empty():
		s.campaign.assets[owner] = {"kind": "ship", "status": "active", "health": 200, "shield": 100, "inventory": s.inventory.duplicate(true), "cell": [16, 16]}
		var p := _player(s, owner)
		p.ship_block = block
		p.ship_status = "active"
		for r: Dictionary in s.residents.values(): r.owner = owner
		for b: Dictionary in s.get("construction", {}).get("buildings", {}).values(): b.owner = owner
		if not s.industry.order.is_empty(): s.industry.order.owner = owner
	if s.has("field"):
		s.field.campaign = true
		s.field.snapshot.delivered_by = {}
	s.erase("owner")
	s.inventory = EMPTY_INVENTORY.duplicate()

static func _campaign(s: Dictionary, cmd: Dictionary, rules: Dictionary) -> Dictionary:
	var kind: String = cmd.get("type", "")
	var actor: String = cmd.get("actor", "")
	var c: Dictionary = s.campaign
	var assets: Dictionary = c.assets
	match kind:
		"expedition_migrate":
			c.schema = 2
			return {"state": s}
		"campaign_arrive":
			_player(s, actor).current_block = c.block
			# Arriving is all that entering a block requires. A player who owns no
			# active ship is given one here; the one-active-ship rule is unchanged,
			# so travelling to a second block never grants a second ship.
			_auto_deploy(s, c, actor)
			return {"state": s}
		# Frozen historical/oracle rules only. Admission and Journal reject these
		# retired menu commands for all new player requests; never expose in UI.
		"load_scrap", "unload_scrap":
			if int(c.schema) < 2: return {"error": "expedition_required"}
			var p := _player(s, actor)
			if p.life != "alive": return {"error": "player_incapacitated"}
			if assets.get(actor, {}).get("status") != "active": return {"error": "asset_required"}
			var inv: Dictionary = assets[actor].inventory
			if p.get("current_block") != c.block: return {"error": "cargo_at_current_block"}
			if not p.has("items"): p.items = {}
			var items: Dictionary = p.items
			if kind == "load_scrap":
				if int(inv.get("scrap", 0)) < 4: return {"error": "scrap_required"}
				if int(items.get("scrap", 0)) > 16: return {"error": "cargo_capacity"}
				inv.scrap = int(inv.scrap) - 4
				items.scrap = int(items.get("scrap", 0)) + 4
				c.exported_scrap = int(c.get("exported_scrap", 0)) + 4
			else:
				if int(items.get("scrap", 0)) < 4: return {"error": "cargo_required"}
				items.scrap = int(items.scrap) - 4
				inv.scrap = int(inv.get("scrap", 0)) + 4
				c.imported_scrap = int(c.get("imported_scrap", 0)) + 4
			return {"state": s}
		# establish_outpost is retained only to verify old saves. New outposts
		# are activated by ConstructionAuthority when outpost_core completes.
		"deploy_ship", "establish_outpost":
			if not Construction.valid_id(actor): return {"error": "invalid_identifier"}
			var p := _player(s, actor)
			if p.life == "downed": return {"error": "player_incapacitated"}
			if kind == "deploy_ship":
				if p.ship_status == "active": return {"error": "ship_already_deployed"}
				if p.ship_block == c.block and p.ship_status == "escaping": return {"error": "choose_new_ship_block"}
			else:
				if p.life != "alive": return {"error": "player_incapacitated"}
				if p.ship_status != "active": return {"error": "ship_required"}
			if assets.get(actor, {}).get("status") == "active": return {"error": "asset_exists"}
			var asset_kind := "outpost"
			if kind == "deploy_ship":
				asset_kind = "ship"
				p.ship_block = c.block
				p.ship_status = "active"
			var positions := [10, 22, 4, 28]
			var cell: Array = assets.get(actor, {}).get("cell", [positions[assets.size() % 4], positions[(assets.size() / 4) % 4]])
			if assets.size() >= 16 and not assets.has(actor): return {"error": "asset_capacity"}
			var old_inv: Dictionary = assets.get(actor, {}).get("inventory", {})
			c.lost_scrap_equivalent = int(c.get("lost_scrap_equivalent", 0)) + int(old_inv.get("scrap", 0)) + 2 * int(old_inv.get("alloy", 0))
			var scrap := 12
			var food := 100
			if int(c.schema) >= 2:
				if kind == "establish_outpost":
					if int(p.get("items", {}).get("scrap", 0)) < 4: return {"error": "cargo_required"}
					p.items.scrap = int(p.items.scrap) - 4
					c.outpost_scrap_spent = int(c.get("outpost_scrap_spent", 0)) + 4
					c.imported_scrap = int(c.get("imported_scrap", 0)) + 4
					scrap = 0
					food = 0
				else: p.ship_supply_grants = int(p.get("ship_supply_grants", 0)) + 1
			c.issued_scrap = int(c.get("issued_scrap", 0)) + scrap
			assets[actor] = {"kind": asset_kind, "status": "active", "health": 200, "shield": 100, "cell": cell.duplicate(), "inventory": {"scrap": scrap, "parts": 0, "grain": 0, "food": food, "alloy": 0, "wheat": 0, "herbs": 0, "fruit": 0, "medicine": 0}}
			return {"state": s}
		"assign", "unregister", "consume":
			if _player(s, actor).life != "alive": return {"error": "player_incapacitated"}
			if assets.get(actor, {}).get("status") != "active": return {"error": "asset_required"}
			if kind != "consume" and s.residents.get(cmd.get("resident", ""), {}).get("owner") != actor:
				return {"error": "asset_owner_required"}
			s.inventory = assets[actor].inventory
			s.erase("campaign")
			var result := _legacy(s, cmd, rules)
			if result.has("error"): return result
			s.campaign = c
			s.erase("owner")
			assets[actor].inventory = s.inventory
			s.inventory = EMPTY_INVENTORY.duplicate()
			return {"state": s}
	if kind.begins_with("field_build_"): return Construction.apply(s, cmd)
	if kind.begins_with("field_industry_"): return Industry.apply(s, cmd)
	if kind == "field_task":
		if _player(s, actor).life != "alive": return {"error": "player_incapacitated"}
		if assets.get(actor, {}).get("status") != "active": return {"error": "asset_required"}
		if s.residents.get(cmd.get("resident", ""), {}).get("owner") != actor: return {"error": "asset_owner_required"}
		s.owner = actor
	if kind == "field_acquire": s.owner = "field-executor"
	if kind.begins_with("field_"):
		if kind in ["field_save", "field_refill", "field_sleep", "field_release"]:
			var previous: Dictionary = s.get("field", {}).get("snapshot", {}).get("delivered_by", {})
			var totals: Dictionary = cmd.get("snapshot", {}).get("delivered_by", {})
			var delta := int(cmd.get("snapshot", {}).get("delivered", 0)) - int(s.get("field", {}).get("snapshot", {}).get("delivered", 0))
			var credited := 0
			for id in previous:
				if not totals.has(id) or int(totals[id]) < int(previous[id]): return {"error": "delivery_reversal"}
			for id in totals:
				if not Construction.whole(totals[id], 0, 1 << 53): return {"error": "invalid_field_integer"}
				var q := int(totals[id]) - int(previous.get(id, 0))
				if q < 0: return {"error": "delivery_reversal"}
				credited += q
				var owner: String = s.residents.get(id, {}).get("owner", "")
				if owner.is_empty() or not assets.has(owner): return {"error": "resident_missing"}
				assets[owner].inventory.scrap = int(assets[owner].inventory.get("scrap", 0)) + q
			if credited != delta: return {"error": "delivery_not_conserved"}
		var result := _field(s, cmd)
		if result.has("error"): return result
		s.erase("owner")
		s.inventory = EMPTY_INVENTORY.duplicate()
		return {"state": s}
	if kind == "advance":
		# Campaign sleep only completes previously withheld cargo. No new offline
		# production, healing or combat; keep the established campaign semantics.
		for id in s.get("dormant_field", {}).get("units", {}):
			var u: Dictionary = s.dormant_field.units[id]
			if int(u.cargo) > 0 or u.reserved:
				var owner: String = s.residents.get(id, {}).get("owner", "")
				if assets.has(owner):
					assets[owner].inventory.scrap = int(assets[owner].inventory.get("scrap", 0)) + int(u.cargo) + int(u.reserved)
				u.cargo = 0
				u.reserved = false
		s.cursor = cmd.get("through")
		return {"state": s}
	return {"error": "unknown_campaign_command"}

## Arriving at a block deploys the player's ship when they own none. This grants
## access, never extra assets: a player already flying a ship keeps exactly that
## one, and a player with an active base here receives nothing. Mirrors the Go
## campaignAutoDeploy path exactly so parity vectors stay byte-identical.
static func _auto_deploy(s: Dictionary, c: Dictionary, actor: String) -> void:
	if not Construction.valid_id(actor): return
	var assets: Dictionary = c.assets
	var p := _player(s, actor)
	# Only an able player takes delivery of a ship: staying dead or downed across
	# a transfer must never be silently undone by arriving somewhere.
	if p.ship_status == "active" or p.life != "alive": return
	if assets.get(actor, {}).get("status") == "active": return
	var positions := [10, 22, 4, 28]
	var cell: Array = assets.get(actor, {}).get("cell", [positions[assets.size() % 4], positions[(assets.size() / 4) % 4]])
	if assets.size() >= 16 and not assets.has(actor): return
	var old_inv: Dictionary = assets.get(actor, {}).get("inventory", {})
	c.lost_scrap_equivalent = int(c.get("lost_scrap_equivalent", 0)) + int(old_inv.get("scrap", 0)) + 2 * int(old_inv.get("alloy", 0))
	var scrap := 12
	var food := 100
	if int(c.schema) >= 2: p.ship_supply_grants = int(p.get("ship_supply_grants", 0)) + 1
	c.issued_scrap = int(c.get("issued_scrap", 0)) + scrap
	p.ship_block = c.block
	p.ship_status = "active"
	assets[actor] = {"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": cell.duplicate(), "inventory": {"scrap": scrap, "parts": 0, "grain": 0, "food": food, "alloy": 0, "wheat": 0, "herbs": 0, "fruit": 0, "medicine": 0}}

static func _cancel(s: Dictionary, rid: String) -> void:
	for item in s.reservations.get(rid, {}):
		s.inventory[item] = int(s.inventory.get(item, 0)) + int(s.reservations[rid][item])
	s.reservations.erase(rid)
	s.residents[rid].progress = 0

static func _legacy(s: Dictionary, cmd: Dictionary, rules: Dictionary) -> Dictionary:
	if s.has("field"): return {"error": "field_executor_active"}
	var residents: Dictionary = s.residents
	var inv: Dictionary = s.inventory
	var rid: String = cmd.get("resident", "")
	match cmd.get("type"):
		"claim":
			var owner: Variant = cmd.get("owner")
			if not owner is String or not Construction.valid_id(owner): return {"error": "invalid_identifier"}
			if s.get("owner") != null and s.owner != owner: return {"error": "colony_owned"}
			if s.get("owner") == null: inv.food = int(inv.get("food", 0)) + int(rules.starter_food)
			s.owner = owner
		# Frozen legacy replay and trusted fixtures only; no player command reaches it.
		"register":
			if not Construction.valid_id(rid): return {"error": "invalid_identifier"}
			if residents.has(rid) or residents.size() >= 500: return {"error": "resident_exists_or_capacity"}
			residents[rid] = {"hunger": 0, "fatigue": 0, "work": null, "progress": 0, "status": "idle"}
		"assign":
			if not residents.has(rid): return {"error": "resident_missing"}
			var work: Variant = cmd.get("work")
			if work != null and work not in ["gather_scrap", "gather_grain"] and not rules.recipes.has(work): return {"error": "invalid_work"}
			_cancel(s, rid)
			residents[rid].work = work
			residents[rid].status = "idle"
		"unregister":
			if not residents.has(rid): return {"error": "resident_missing"}
			var units: Dictionary = s.get("dormant_field", {}).get("units", {})
			if int(units.get(rid, {}).get("cargo", 0)) != 0 or units.get(rid, {}).get("reserved", false): return {"error": "resident_has_pending_goods"}
			units.erase(rid)
			_cancel(s, rid)
			residents.erase(rid)
		"consume":
			if not Construction.whole(cmd.get("quantity"), 1, 1000000): return {"error": "invalid_quantity"}
			var item: String = cmd.get("item", "")
			if not inv.has(item) or int(inv[item]) < int(cmd.quantity): return {"error": "insufficient_inventory"}
			inv[item] = int(inv[item]) - int(cmd.quantity)
		"advance":
			if not Construction.whole(cmd.get("through"), int(s.cursor), 1 << 53): return {"error": "time_reversal"}
			var steps := (int(cmd.through) - int(s.cursor)) / int(rules.step_seconds)
			if steps > 240: return {"error": "catchup_batch_limit"}
			for i in range(steps):
				var ids: Array = residents.keys()
				ids.sort()
				for id: String in ids: _step(s, id, rules)
				s.cursor = int(s.cursor) + int(rules.step_seconds)
		_: return {"error": "unknown_command"}
	return {"state": s}

static func _step(s: Dictionary, rid: String, rules: Dictionary) -> void:
	var r: Dictionary = s.residents[rid]
	var inv: Dictionary = s.inventory
	r.hunger = mini(int(rules.max_need), int(r.hunger) + int(rules.needs_per_step))
	if int(r.hunger) >= 60 and int(inv.get("food", 0)) > 0:
		inv.food = int(inv.food) - 1
		r.hunger = maxi(0, int(r.hunger) - int(rules.food_relief))
	if int(r.hunger) >= 100:
		r.status = "hungry"
		return
	if int(r.fatigue) >= 80 or (r.status == "resting" and int(r.fatigue) > 20):
		r.fatigue = maxi(0, int(r.fatigue) - int(rules.rest_per_step))
		r.status = "resting"
		return
	var dormant: Dictionary = s.get("dormant_field", {})
	var u: Dictionary = dormant.get("units", {}).get(rid, {})
	if not u.is_empty() and int(u.health) <= 0:
		r.status = "dead"
		return
	if int(u.get("cargo", 0)) > 0 or u.get("reserved", false):
		inv.scrap = int(inv.get("scrap", 0)) + 1
		u.cargo = 0
		u.reserved = false
		u.position = dormant.layout.depot.duplicate()
		u.cooldown = 0.0
		r.fatigue = mini(100, int(r.fatigue) + int(rules.fatigue_per_step))
		r.status = "working"
		return
	if r.work == null:
		r.fatigue = maxi(0, int(r.fatigue) - int(rules.rest_per_step))
		r.status = "idle"
		return
	var work: String = r.work
	if work.begins_with("gather_"):
		var item := work.trim_prefix("gather_")
		if (preload("res://scripts/world/ruin_resources.gd").available(s.resources) if item == "scrap" else int(s.resources.get(item, 0))) <= 0:
			r.status = "resource_exhausted"
			return
		s.resources[item] = int(s.resources[item]) - 1
		inv[item] = int(inv.get(item, 0)) + 1
	else:
		var recipe: Dictionary = rules.recipes[work]
		if not s.reservations.has(rid):
			for item in recipe.inputs:
				if int(inv.get(item, 0)) < int(recipe.inputs[item]):
					r.status = "waiting_materials"
					return
			for item in recipe.inputs: inv[item] = int(inv.get(item, 0)) - int(recipe.inputs[item])
			s.reservations[rid] = recipe.inputs.duplicate(true)
		r.progress = int(r.progress) + 1
		if int(r.progress) >= int(recipe.steps):
			s.reservations.erase(rid)
			for item in recipe.outputs: inv[item] = int(inv.get(item, 0)) + int(recipe.outputs[item])
			r.progress = 0
	r.fatigue = mini(100, int(r.fatigue) + int(rules.fatigue_per_step))
	r.status = "working"

static func _number(v: Variant, lo: float, hi: float) -> bool:
	return (v is int or v is float) and is_finite(float(v)) and v >= lo and v <= hi

static func _exact(value: Variant, expected: Array) -> bool:
	if not value is Dictionary or value.size() != expected.size(): return false
	for key in expected:
		if not value.has(key): return false
	return true

static func _layout(value: Variant) -> String:
	if not _exact(value, ["origin", "source", "depot", "terrain"]): return "invalid_field_layout"
	if not value.terrain is String or value.terrain.length() != 64: return "invalid_field_terrain"
	for key in ["origin", "source", "depot"]:
		if not value[key] is Array or value[key].size() != 2: return "invalid_field_vector"
		for v in value[key]:
			if key == "origin":
				if not _number(v, -100000, 100000): return "invalid_field_number"
			elif not Construction.whole(v, 0, 32): return "invalid_field_integer"
	if value.source == value.depot: return "invalid_field_route"
	return ""

static func _snapshot(value: Variant, f: Dictionary) -> String:
	var shape := ["schema", "stock", "delivered", "dropped", "units"]
	if f.has("campaign"): shape.append("delivered_by")
	if not _exact(value, shape): return "invalid_field_snapshot"
	if not Construction.whole(value.schema, 1, 1): return "invalid_field_schema"
	var total := 0
	for key in ["stock", "delivered", "dropped"]:
		if not Construction.whole(value[key], 0, int(f.budget)): return "invalid_field_integer"
		total += int(value[key])
	if not value.units is Dictionary or value.units.size() != f.residents.size(): return "field_roster_mismatch"
	for rid in f.residents:
		if not value.units.has(rid): return "field_roster_mismatch"
	for u: Variant in value.units.values():
		if not _exact(u, ["position", "health", "cargo", "reserved", "cooldown"]): return "invalid_field_unit"
		if not u.position is Array or u.position.size() != 2: return "invalid_field_position"
		for x in u.position:
			if not _number(x, 0, 32): return "invalid_field_number"
		if not Construction.whole(u.health, 0, 100) or not Construction.whole(u.cargo, 0, 1): return "invalid_field_integer"
		if not u.reserved is bool: return "invalid_field_reservation"
		if not _number(u.cooldown, 0, 1): return "invalid_field_number"
		if int(u.cargo) > 0 and u.reserved: return "field_double_carry"
		if int(u.health) <= 0 and (int(u.cargo) != 0 or u.reserved): return "field_dead_cargo"
		total += int(u.cargo) + int(u.reserved)
	if total != int(f.budget): return "field_stock_not_conserved"
	var previous: Dictionary = f.get("snapshot", {})
	if not previous.is_empty():
		for rid in value.units:
			if int(value.units[rid].health) > int(previous.units.get(rid, {}).get("health", 0)): return "field_health_reversal"
		if int(value.delivered) < int(previous.delivered) or int(value.dropped) < int(previous.dropped): return "field_counter_reversal"
	return ""

static func _field(s: Dictionary, cmd: Dictionary) -> Dictionary:
	if not Construction.whole(cmd.get("now"), 0, 1 << 53): return {"error": "invalid_field_integer"}
	var at := int(cmd.now)
	var kind: String = cmd.type
	var f: Dictionary = s.get("field", {})
	var resources: Dictionary = s.resources
	match kind:
		"field_acquire":
			if not cmd.get("generation") is String or not Construction.valid_id(cmd.generation) or not cmd.get("writer") is String or not Construction.valid_id(cmd.writer): return {"error": "invalid_identifier"}
			if not cmd.get("world") is Dictionary or not cmd.world.get("heightfield") is String: return {"error": "invalid_field_world"}
			var world: Dictionary = cmd.world
			var construction: Dictionary = s.get("construction", {})
			if not construction.is_empty() and (construction.world != world or construction.layout != cmd.get("layout")): return {"error": "construction_world_migration_required"}
			if f.is_empty():
				if s.get("owner") == null: return {"error": "owner_required"}
				var error := _layout(cmd.get("layout"))
				if not error.is_empty(): return {"error": error}
				var layout: Dictionary = cmd.layout
				if layout.terrain != world.heightfield: return {"error": "field_terrain_mismatch"}
				var residents: Array = []
				var roster: Dictionary = s.residents
				var ids := roster.keys()
				ids.sort()
				for rid in ids:
					if (roster[rid].work == "gather_scrap" or (cmd.get("online", false) and roster[rid].work == null)) and residents.size() < 3: residents.append(rid)
				var units := {}
				var dormant: Dictionary = s.get("dormant_field", {})
				var pending := 0
				if not dormant.is_empty():
					if not cmd.get("online", false): return {"error": "online_field_required"}
					if dormant.world != world or dormant.layout != layout: return {"error": "field_world_migration_required"}
					var candidates := residents
					residents = []
					ids = dormant.units.keys()
					ids.sort()
					for rid in ids:
						if roster.has(rid): residents.append(rid)
					for rid in candidates:
						if not dormant.units.has(rid) and residents.size() < 3: residents.append(rid)
				for rid in residents:
					var u: Dictionary = dormant.get("units", {}).get(rid, {}).duplicate(true)
					if u.is_empty(): u = {"position": layout.source.duplicate(), "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0}
					pending += int(u.cargo) + int(u.reserved)
					units[rid] = u
				if residents.is_empty() and not s.has("campaign"): return {"error": "field_workers_required"}
				var stock := mini(12 - pending, preload("res://scripts/world/ruin_resources.gd").available(resources))
				var budget := stock + pending
				if budget <= 0 and not cmd.get("online", false): return {"error": "field_resources_exhausted"}
				resources.scrap = int(resources.get("scrap", 0)) - stock
				f = {"schema": 1, "world": world.duplicate(true), "layout": layout.duplicate(true), "residents": residents, "budget": budget, "revision": 0, "snapshot": {"schema": 1, "stock": stock, "delivered": 0, "dropped": 0, "units": units}}
				s.erase("dormant_field")
				if cmd.get("online", false):
					f.online = true
					f.task_revision = 0
				if s.has("campaign"):
					f.campaign = true
					f.snapshot.delivered_by = {}
				s.field = f
			else:
				if f.world != world: return {"error": "field_world_migration_required"}
				if f.generation == cmd.generation and f.writer != cmd.writer and int(f.lease_until) > at: return {"error": "field_writer_busy"}
				if cmd.get("online", false) and not f.get("online", false):
					f.online = true
					f.task_revision = 0
			f.generation = cmd.generation
			f.writer = cmd.writer
			f.lease_until = at + 15
		"field_task":
			if not f.get("online", false): return {"error": "online_field_required"}
			if not _writer(f, cmd, at): return {"error": "field_writer_fenced"}
			if s.get("owner") != cmd.get("actor"): return {"error": "owner_required"}
			if not Construction.whole(cmd.get("task_revision"), 0, 1 << 53) or int(cmd.task_revision) != int(f.task_revision): return {"error": "task_revision_conflict"}
			var rid: String = cmd.get("resident", "")
			if not f.snapshot.units.has(rid): return {"error": "resident_missing"}
			if cmd.get("work") != null and cmd.work != "gather_scrap": return {"error": "invalid_work"}
			s.residents[rid].work = cmd.get("work")
			s.residents[rid].status = "idle"
			f.task_revision = int(f.task_revision) + 1
		"field_save", "field_release", "field_sleep", "field_refill":
			if f.is_empty(): return {"error": "field_not_active"}
			if not _writer(f, cmd, at): return {"error": "field_writer_fenced"}
			if not Construction.whole(cmd.get("revision"), 0, 1 << 53) or int(cmd.revision) != int(f.revision): return {"error": "field_revision_conflict"}
			var error := _snapshot(cmd.get("snapshot"), f)
			if not error.is_empty(): return {"error": error}
			var snapshot: Dictionary = cmd.snapshot
			s.inventory.scrap = int(s.inventory.get("scrap", 0)) + int(snapshot.delivered) - int(f.snapshot.delivered)
			f.snapshot = snapshot.duplicate(true)
			f.revision = int(f.revision) + 1
			f.lease_until = at + 15
			if kind == "field_refill":
				if not f.get("online", false): return {"error": "online_field_required"}
				if int(snapshot.stock) != 0 or int(f.budget) != int(snapshot.delivered) + int(snapshot.dropped): return {"error": "field_batch_not_exhausted"}
				var quantity := mini(12 - int(snapshot.dropped), preload("res://scripts/world/ruin_resources.gd").available(resources))
				if quantity <= 0: return {"error": "field_resources_exhausted"}
				resources.scrap = int(resources.get("scrap", 0)) - quantity
				f.budget = int(f.budget) + quantity
				f.snapshot.stock = quantity
			if kind == "field_sleep":
				if not f.get("online", false): return {"error": "online_field_required"}
				resources.scrap = int(resources.get("scrap", 0)) + int(snapshot.stock) + int(snapshot.dropped)
				s.dormant_field = {"world": f.world.duplicate(true), "layout": f.layout.duplicate(true), "units": snapshot.units.duplicate(true)}
				s.erase("field")
				s.cursor = maxi(int(s.cursor), at)
			if kind == "field_release":
				resources.scrap = int(resources.get("scrap", 0)) + int(f.budget) - int(snapshot.delivered)
				s.erase("field")
				s.cursor = maxi(int(s.cursor), at)
		"field_fallback":
			if f.is_empty(): return {"error": "field_not_active"}
			if int(f.lease_until) > at: return {"error": "field_writer_busy"}
			resources.scrap = int(resources.get("scrap", 0)) + int(f.budget) - int(f.snapshot.delivered)
			s.erase("field")
			s.cursor = maxi(int(s.cursor), at)
		_: return {"error": "unknown_field_command"}
	return {"state": s}

static func _writer(f: Dictionary, cmd: Dictionary, at: int) -> bool:
	return f.get("generation") == cmd.get("generation") and f.get("writer") == cmd.get("writer") and int(f.get("lease_until", 0)) > at
