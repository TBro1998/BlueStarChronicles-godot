class_name ConstructionAuthority
extends RefCounted
## Dedicated-server construction reducer. Terrain/path validation remains in
## FieldAuthority. Work on a copy; only persistence success publishes the result.
const Equipment = preload("res://scripts/player/equipment.gd")
const OUTPOST := "outpost_core"
## Every building is a single 2x2m cell (2026-10-17 placement decision). The grid
## spacing is nav CELL 2.0, so a plan names exactly one cell and `rotation` only
## chooses the art's facing. Free-form part snapping and stacked floors are
## explicitly out of scope, so no connection faces are checked here.
const BUILDING_TYPES := ["scrap_store", "farm", "hospital", OUTPOST, Equipment.WORKSHOP, "vehicle_factory", "turret", "wall", "barricade", "bunker", "sentry"]

## Cells are counted from the field grid's origin, but a plan may name any cell in the block
## (2026-10-28): a player builds wherever they stand. The reducer has no block extent to check
## against, so it bounds the number instead — 8192 cells is 16 km either way, past the edge of
## any block — and `FieldAuthority` checks the footprint is really inside the block.
const CELL_LIMIT := 8192
## The field's own build cells. Two types still have to sit inside them, because what they
## serve runs on the field's 2 m nav grid: raiders walk that grid to an outpost core, and a
## vehicle factory sets its vehicles down on a grid cell beside it.
const FIELD_CELL_MIN := 2
const FIELD_CELL_MAX := 30
const FIELD_BOUND_TYPES := [OUTPOST, "vehicle_factory"]

## Whether a plan of this type may sit on this cell. Shared by the reducer, the field's
## preflight and the client's build cursor, so the three cannot disagree.
static func cell_allowed(building_type: String, cell: Vector2i) -> bool:
	if building_type in FIELD_BOUND_TYPES:
		return cell.x >= FIELD_CELL_MIN and cell.y >= FIELD_CELL_MIN and cell.x <= FIELD_CELL_MAX and cell.y <= FIELD_CELL_MAX
	return absi(cell.x) <= CELL_LIMIT and absi(cell.y) <= CELL_LIMIT

## One price list for every plan, in block scrap. The 2026-10-17 batch kept a
## flat 4 for turret/wall; the defence batch prices the three new emplacements
## by what they do: a cheap low barrier, an expensive full-height cover block
## and a mid-priced support structure that only buffs turrets.
const BUILDING_COSTS := {"barricade": 2, "bunker": 6, "sentry": 4}
const DEFAULT_BUILDING_COST := 4

## Terrain edits are a separate, append-only log beside the buildings: each plan
## patches a radius of the shared heightfield, so it is replayed rather than
## stored as a second copy of the whole grid.
const TERRAIN_KINDS := ["flatten", "fill"]
const TERRAIN_EDIT_LIMIT := 64
const TERRAIN_COST := 2
## Bounds are in grid cells of the field's 2m nav grid. A 2-cell radius covers
## roughly 4m of ground, which is the smallest edit a 2x2m building can sit on.
const TERRAIN_RADIUS_MIN := 1
const TERRAIN_RADIUS_MAX := 4
## Height in metres, quantised so a replayed patch lands on identical samples.
const TERRAIN_HEIGHT_LIMIT := 24.0
const TERRAIN_QUANTUM := 0.01
const TERRAIN_MAX_RISE := 8.0 # metres a single edit may move any sample

static func cost_of(building_type: String) -> int:
	return int(BUILDING_COSTS.get(building_type, DEFAULT_BUILDING_COST))

## A terrain edit names one grid cell and one radius; the reducer validates the
## numbers, while terrain-adjacency and passability belong to FieldAuthority.
static func quantize(value: float) -> float:
	return snappedf(value, TERRAIN_QUANTUM)

## Exact cell coordinates of a plan, written in cell units on both axes.
static func cell_of(building: Dictionary) -> Vector2i:
	var value: Variant = building.get("cell", [0, 0])
	if not value is Array or value.size() != 2: return Vector2i.ZERO
	return Vector2i(int(value[0]), int(value[1]))

## True when the two cells keep at least `gap` empty grid cells between them.
## Two 2x2m single-cell buildings need 1 empty cell, which is the pre-2026-10-17
## one-cell rule expressed in cells instead of the old 4x2m half extents.
static func separated(one: Vector2i, other: Vector2i, gap: int = 1) -> bool:
	var delta := (one - other).abs()
	return delta.x > gap or delta.y > gap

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
	if kind.begins_with("field_terrain_"): return apply_terrain(s, command)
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
		if building_type not in BUILDING_TYPES: return {"error": "invalid_building_type"}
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
			if not whole(cell[0], -CELL_LIMIT, CELL_LIMIT) or not whole(cell[1], -CELL_LIMIT, CELL_LIMIT) or not whole(command.get("rotation"), 0, 3): return {"error": "invalid_field_integer"}
			if not cell_allowed(building_type, Vector2i(int(cell[0]), int(cell[1]))): return {"error": "outside_construction_grid"}
			var height: Variant = command.get("height")
			if not (height is int or height is float) or not is_finite(float(height)) or height < -10000 or height > 10000: return {"error": "invalid_field_number"}
			var rotation := int(command.rotation)
			var other := Vector2i(int(cell[0]), int(cell[1]))
			for b: Dictionary in buildings.values():
				if b.status == "cancelled": continue
				if not separated(other, cell_of(b)): return {"error": "build_occupied"}
			for key in ["source", "depot"]:
				var site: Array = f.layout[key]
				if not separated(other, Vector2i(int(site[0]), int(site[1])), 2): return {"error": "build_work_site"}
			# Legacy types keep the flat 4 the frozen Go oracle charges, so the
			# differential vectors stay comparable for those three types.
			var cost := cost_of(building_type) if building_type in BUILDING_COSTS else DEFAULT_BUILDING_COST
			if int(s.inventory.get("scrap", 0)) < cost: return {"error": "insufficient_inventory"}
			s.inventory.scrap = int(s.inventory.scrap) - cost
			buildings[building_id] = {"type": "scrap_store", "cell": cell.duplicate(), "rotation": rotation, "height": height, "status": "constructing", "progress": 0, "last_step": int(at), "cost": cost}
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

## Terrain edits sit beside the buildings in the same construction domain, so
## they share the writer fence, the command receipt and the journal transaction.
## The reducer validates shape, cost and ownership only; water, slope and the
## resulting passability need the live heightfield, so they belong to
## FieldAuthority.preflight_terrain before this reducer ever sees the command.
static func apply_terrain(s: Dictionary, command: Dictionary) -> Dictionary:
	var kind: String = command.get("type", "")
	if kind not in ["field_terrain_edit", "field_terrain_cancel"]: return {"error": "unknown_construction_command"}
	var modern := s.has("campaign")
	var actor: String = command.get("actor", "")
	var edit_id: String = command.get("edit", "")
	var at: Variant = command.get("now")
	if not whole(at, 0, 1 << 53): return {"error": "invalid_field_integer"}
	var f: Dictionary = s.get("field", {})
	if not f.get("online", false): return {"error": "online_field_required"}
	if f.get("generation") != command.get("generation") or f.get("writer") != command.get("writer") or int(f.get("lease_until", 0)) <= int(at): return {"error": "field_writer_fenced"}
	if modern:
		if profile(s, actor).life != "alive": return {"error": "player_incapacitated"}
		var asset: Dictionary = s.campaign.assets.get(actor, {})
		if asset.get("status") != "active": return {"error": "asset_required"}
		s.inventory = asset.inventory
		s.owner = actor
	if s.get("construction", {}).is_empty():
		s.construction = {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {}, "terrain": {"schema": 1, "revision": 0, "edits": {}}, "world": f.world.duplicate(true), "layout": f.layout.duplicate(true)}
	var c: Dictionary = s.construction
	if not c.has("terrain"): c.terrain = {"schema": 1, "revision": 0, "edits": {}}
	if not whole(command.get("build_revision"), 0, 1 << 53) or int(command.build_revision) != int(c.revision): return {"error": "build_revision_conflict"}
	if not valid_id(edit_id): return {"error": "invalid_identifier"}
	if s.get("owner") != actor: return {"error": "owner_required"}
	var t: Dictionary = c.terrain
	var edits: Dictionary = t.edits
	var cost := 0
	match kind:
		"field_terrain_edit":
			if edits.has(edit_id): return {"error": "terrain_edit_exists"}
			if edits.size() >= TERRAIN_EDIT_LIMIT: return {"error": "terrain_edit_capacity"}
			var terrain_kind: String = command.get("terrain_kind", "flatten")
			if terrain_kind not in TERRAIN_KINDS: return {"error": "invalid_terrain_kind"}
			var cell: Variant = command.get("cell")
			if not cell is Array or cell.size() != 2: return {"error": "invalid_build_cell"}
			# Anywhere in the block, like a building: a pad is what lets one stand on uneven ground.
			if not whole(cell[0], -CELL_LIMIT, CELL_LIMIT) or not whole(cell[1], -CELL_LIMIT, CELL_LIMIT): return {"error": "invalid_field_integer"}
			if not whole(command.get("radius"), TERRAIN_RADIUS_MIN, TERRAIN_RADIUS_MAX): return {"error": "invalid_field_integer"}
			var target: Variant = command.get("height")
			if not (target is int or target is float) or not is_finite(float(target)) or target < -TERRAIN_HEIGHT_LIMIT or target > TERRAIN_HEIGHT_LIMIT: return {"error": "invalid_field_number"}
			for b: Dictionary in c.buildings.values():
				if b.get("status") == "cancelled": continue
				# An edit may not lift or sink a standing building's cell.
				var delta := (Vector2i(int(cell[0]), int(cell[1])) - cell_of(b)).abs()
				if delta.x <= int(command.radius) + 1 and delta.y <= int(command.radius) + 1: return {"error": "terrain_edit_building"}
			cost = TERRAIN_COST
			if int(s.inventory.get("scrap", 0)) < cost: return {"error": "insufficient_inventory"}
			s.inventory.scrap = int(s.inventory.scrap) - cost
			edits[edit_id] = {"kind": terrain_kind, "cell": [int(cell[0]), int(cell[1])], "radius": int(command.radius),
				"height": quantize(float(target)), "status": "applied", "cost": cost, "last_step": int(at)}
			t.revision = int(t.revision) + 1
			c.collision_revision = int(c.collision_revision) + 1
		"field_terrain_cancel":
			var e: Dictionary = edits.get(edit_id, {})
			if e.get("status") != "applied": return {"error": "terrain_edit_missing"}
			e.status = "cancelled"
			s.inventory.scrap = int(s.inventory.get("scrap", 0)) + int(e.cost)
			t.revision = int(t.revision) + 1
			c.collision_revision = int(c.collision_revision) + 1
	c.revision = int(c.revision) + 1
	if modern:
		s.erase("owner")
		s.campaign.assets[actor].inventory = s.inventory
		s.inventory = {"scrap": 0, "parts": 0, "grain": 0, "food": 0}
	return {"state": s}

## Applied patches, in a stable order, for the heightfield to replay.
static func terrain_patches(state: Dictionary) -> Array:
	var out: Array = []
	var edits: Dictionary = state.get("construction", {}).get("terrain", {}).get("edits", {})
	var ids: Array = edits.keys()
	ids.sort()
	for id: String in ids:
		if edits[id].get("status") == "applied": out.append(edits[id])
	return out
