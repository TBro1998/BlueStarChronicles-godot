class_name ConstructionAuthority
extends RefCounted
## Dedicated-server construction reducer. Terrain/path validation remains in
## FieldAuthority. Work on a copy; only persistence success publishes the result.
const Equipment = preload("res://scripts/player/equipment.gd")
const OUTPOST := "outpost_core"

static func outpost_error(state: Dictionary, actor: String) -> String:
	if not state.has("campaign"): return "campaign_required"
	var p := profile(state, actor)
	if p.get("life") != "alive": return "player_incapacitated"
	if p.get("current_block") != state.campaign.block: return "outpost_current_block_required"
	if p.get("ship_status") != "active": return "ship_required"
	if p.get("ship_block") == state.campaign.block: return "outpost_other_block_required"
	if state.campaign.assets.get(actor, {}).get("status") == "active": return "asset_exists"
	var reserved: Dictionary = state.campaign.assets.duplicate()
	for b: Dictionary in state.get("construction", {}).get("buildings", {}).values():
		if b.get("type") == OUTPOST and b.get("status") == "constructing":
			if b.get("owner") == actor: return "outpost_under_construction"
			reserved[b.owner] = true
	if not reserved.has(actor) and reserved.size() >= 16: return "asset_capacity"
	if int(Equipment.backpack(p).get("items", {}).get("scrap", 0)) < 4: return "backpack_scrap_required"
	return ""

static func whole(v: Variant, low: int, high: int) -> bool:
	return (v is int or v is float) and is_finite(float(v)) and float(v) == floor(float(v)) and v >= low and v <= high

static func profile(state: Dictionary, actor: String) -> Dictionary:
	var players: Dictionary = state.industry.players
	return players.get(actor, {"health": 100, "life": "alive", "ship_block": "", "ship_status": "unplaced", "respawns": 0})

static func apply(state: Dictionary, command: Dictionary) -> Dictionary:
	var s := state.duplicate(true)
	var kind: String = command.get("type", "")
	if kind not in ["field_build_plan", "field_build_cancel", "field_build_step"]: return {"error": "unknown_construction_command"}
	var modern := s.has("campaign")
	var actor: String = command.get("actor", "")
	var building_id: String = command.get("building", "")
	var building_type: String = command.get("building_type", "scrap_store")
	if kind != "field_build_plan":
		building_type = s.get("construction", {}).get("buildings", {}).get(building_id, {}).get("type", "scrap_store")
	var outpost := modern and building_type == OUTPOST
	if modern:
		if kind != "field_build_step":
			if profile(s, actor).life != "alive": return {"error": "player_incapacitated"}
			if kind == "field_build_cancel" and s.get("construction", {}).get("buildings", {}).get(building_id, {}).get("owner") != actor: return {"error": "asset_owner_required"}
			if outpost:
				if kind == "field_build_plan":
					var error := outpost_error(s, actor)
					if not error.is_empty(): return {"error": error}
				elif profile(s, actor).get("current_block") != s.campaign.block:
					return {"error": "outpost_current_block_required"}
				var pack := Equipment.ensure(s.industry.players[actor])
				if kind == "field_build_cancel":
					var refund := pack.duplicate(true)
					refund.items.scrap = int(refund.items.get("scrap", 0)) + 4
					if not Equipment.can_store(refund): return {"error": "backpack_full"}
				s.inventory = pack.items
			else:
				var asset: Dictionary = s.campaign.assets.get(actor, {})
				if asset.get("status") != "active": return {"error": "asset_required"}
				s.inventory = asset.inventory
		if building_type not in ["scrap_store", "farm", "hospital", OUTPOST, Equipment.WORKSHOP, "vehicle_factory"]: return {"error": "invalid_building_type"}
		s.owner = actor
	var f: Dictionary = s.get("field", {})
	var at: Variant = command.get("now")
	if not whole(at, 0, 1 << 53): return {"error": "invalid_field_integer"}
	if not f.get("online", false): return {"error": "online_field_required"}
	if f.get("generation") != command.get("generation") or f.get("writer") != command.get("writer") or int(f.get("lease_until", 0)) <= int(at): return {"error": "field_writer_fenced"}
	if s.get("construction", {}).is_empty():
		s.construction = {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {}, "world": f.world.duplicate(true), "layout": f.layout.duplicate(true)}
	var c: Dictionary = s.construction
	if not whole(command.get("build_revision"), 0, 1 << 53) or int(command.build_revision) != int(c.revision): return {"error": "build_revision_conflict"}
	if not valid_id(building_id): return {"error": "invalid_identifier"}
	if kind != "field_build_step" and s.get("owner") != command.get("actor"): return {"error": "owner_required"}
	var buildings: Dictionary = c.buildings
	match kind:
		"field_build_plan":
			if buildings.has(building_id): return {"error": "building_exists"}
			if buildings.size() >= 128: return {"error": "building_capacity"}
			var cell: Variant = command.get("cell")
			if not cell is Array or cell.size() != 2: return {"error": "invalid_build_cell"}
			if not whole(cell[0], 2, 30) or not whole(cell[1], 2, 30) or not whole(command.get("rotation"), 0, 3): return {"error": "invalid_field_integer"}
			var height: Variant = command.get("height")
			if not (height is int or height is float) or not is_finite(float(height)) or height < -10000 or height > 10000: return {"error": "invalid_field_number"}
			var rotation := int(command.rotation)
			var half := Vector2i(2, 1) if rotation % 2 == 0 else Vector2i(1, 2)
			for b: Dictionary in buildings.values():
				if b.status == "cancelled": continue
				var other := Vector2i(2, 1) if int(b.rotation) % 2 == 0 else Vector2i(1, 2)
				var delta := Vector2i((int(cell[0]) - int(b.cell[0])) * 2, (int(cell[1]) - int(b.cell[1])) * 2)
				if absi(delta.x) < half.x + other.x + 1 and absi(delta.y) < half.y + other.y + 1: return {"error": "build_occupied"}
			for key in ["source", "depot"]:
				var site: Array = f.layout[key]
				if absf((cell[0] - site[0]) * 2) <= half.x + 2 and absf((cell[1] - site[1]) * 2) <= half.y + 2: return {"error": "build_work_site"}
			if int(s.inventory.get("scrap", 0)) < 4: return {"error": "insufficient_inventory"}
			s.inventory.scrap = int(s.inventory.scrap) - 4
			buildings[building_id] = {"type": "scrap_store", "cell": cell.duplicate(), "rotation": rotation, "height": height, "status": "constructing", "progress": 0, "last_step": int(at), "cost": 4}
			c.collision_revision = int(c.collision_revision) + 1
		"field_build_cancel", "field_build_step":
			var b: Dictionary = buildings.get(building_id, {})
			if b.get("status") != "constructing": return {"error": "building_not_constructing"}
			if kind == "field_build_cancel":
				b.status = "cancelled"
				s.inventory.scrap = int(s.inventory.get("scrap", 0)) + int(b.cost)
				c.collision_revision = int(c.collision_revision) + 1
			else:
				if int(at) < int(b.last_step) + 2: return {"error": "construction_not_due"}
				b.progress = int(b.progress) + 1
				b.last_step = int(at)
				if int(b.progress) == 5: b.status = "completed"
	c.revision = int(c.revision) + 1
	if modern:
		s.erase("owner")
		if kind != "field_build_step" and not outpost: s.campaign.assets[actor].inventory = s.inventory
		s.inventory = {"scrap": 0, "parts": 0, "grain": 0, "food": 0}
		if kind == "field_build_plan":
			var b: Dictionary = buildings[building_id]
			b.type = building_type
			b.owner = actor
			b.crop = "wheat"
			b.last_production = int(at)
		if outpost and kind == "field_build_step" and buildings[building_id].status == "completed":
			var b: Dictionary = buildings[building_id]
			var old: Dictionary = s.campaign.assets.get(b.owner, {})
			if old.get("status") == "active": return {"error": "asset_exists"}
			var inv: Dictionary = old.get("inventory", {})
			if not inv.is_empty():
				s.campaign.lost_scrap_equivalent = int(s.campaign.get("lost_scrap_equivalent", 0)) + int(inv.get("scrap", 0)) + 2 * int(inv.get("alloy", 0))
			s.campaign.assets[b.owner] = {"kind": "outpost", "building": building_id, "status": "active", "health": 200, "shield": 100, "cell": b.cell.duplicate(), "inventory": {"scrap": 0, "parts": 0, "grain": 0, "food": 0, "alloy": 0, "wheat": 0, "herbs": 0, "fruit": 0, "medicine": 0}}
	return {"state": s}

static func valid_id(value: String) -> bool:
	if value.length() < 1 or value.length() > 80: return false
	var regex := RegEx.new()
	regex.compile("^[\\p{L}\\p{N}_-]+$")
	return regex.search(value) != null
