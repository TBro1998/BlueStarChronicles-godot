extends RefCounted
## V2 part damage for built vehicles. An instance stores only `damage`
## ({uid string: lost durability}); everything else is derived here so the
## reducer, the field executor, the panel and presentation agree exactly.
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
## Errors after losses that stop the vehicle outright. Stability and steering
## losses only degrade the derived stats.
const IMMOBILE := ["power_required", "locomotion_required", "mixed_locomotion"]
const CARGO_ITEMS := ["scrap", "wood", "wheat"]

static func lost(damage: Dictionary, uid: int) -> int:
	return int(damage.get(str(uid), 0))

static func health(def: String) -> int:
	return int(Parts.PARTS[def].health)

## Returns {alive, detached, destroyed, intact, wrecked, mobile, stats, errors}.
## Destroyed parts are removed, then everything no longer linked to the core
## falls off (`detached`). Only `alive` parts count towards stats and
## function; a wreck keeps its intact parts on the ground for presentation.
static func condition(blueprint, damage: Dictionary) -> Dictionary:
	var parsed = Rules._parse(blueprint)
	if parsed is String: return {}
	var intact := []
	var destroyed := []
	var core := -1
	for p in parsed:
		if lost(damage, p.uid) >= health(p.def):
			destroyed.append(p.uid)
			continue
		intact.append(p)
		if Parts.PARTS[p.def].get("core", false): core = p.uid
	var detached: Array = Rules._disconnected(intact, core) if core >= 0 else []
	var alive := []
	var alive_parts := []
	for p in intact:
		if core >= 0 and p.uid not in detached:
			alive.append(p.uid)
			alive_parts.append(Rules.part(p.uid, p.def, p.pos, p.rot))
	var report := Rules.validate({"schema": Rules.SCHEMA, "name": "", "parts": alive_parts}) if not alive_parts.is_empty() else {"errors": ["core_required"], "stats": {}}
	var stats: Dictionary = report.stats
	var mobile: bool = core >= 0 and not stats.is_empty() and float(stats.speed) > 0.05
	for code in IMMOBILE:
		if code in report.errors: mobile = false
	return {"alive": alive, "detached": detached, "destroyed": destroyed, "intact": intact.map(func(p): return p.uid),
		"wrecked": core < 0, "mobile": mobile, "stats": stats, "errors": report.errors}

## Part centres in vehicle-local metres (vehicle origin at 0, facing -Z),
## matching `VehicleBuilder` node placement.
static func centers(blueprint) -> Dictionary:
	var out := {}
	var parsed = Rules._parse(blueprint)
	if parsed is String: return out
	var origin = Rules.validate(blueprint).stats.get("origin", [0, 0, 0])
	var offset := Vector3(origin[0], origin[1], origin[2])
	for p in parsed:
		out[p.uid] = Rules._center(Parts.cells(p.def, p.pos, p.rot)) - offset
	return out

static func local_point(world: Vector3, vehicle_pos: Vector3, yaw: float) -> Vector3:
	return (world - vehicle_pos).rotated(Vector3.UP, -yaw)

static func world_point(local: Vector3, vehicle_pos: Vector3, yaw: float) -> Vector3:
	return vehicle_pos + local.rotated(Vector3.UP, yaw)

## The listed part closest to a vehicle-local point: an attacker hits the
## outer shell facing it. Ties resolve to the lower uid. -1 when none.
static func hit(blueprint, uids: Array, local: Vector3) -> int:
	var best := -1
	var distance := INF
	var list := centers(blueprint)
	var ordered := uids.duplicate()
	ordered.sort()
	for uid in ordered:
		if not list.has(int(uid)): continue
		var d: float = local.distance_squared_to(list[int(uid)])
		if d < distance - 0.0001:
			distance = d
			best = int(uid)
	return best

static func mitigated(amount: int, armor: int) -> int:
	return maxi(1, roundi(amount * 10.0 / (10.0 + maxi(0, armor))))

## Materials to restore every damaged part: cost × lost share, summed per
## material, then rounded up. Detached but intact parts reattach for free.
static func repair_cost(blueprint, damage: Dictionary) -> Dictionary:
	var parsed = Rules._parse(blueprint)
	var total := {}
	if parsed is String: return total
	for p in parsed:
		var share := minf(1.0, float(lost(damage, p.uid)) / health(p.def))
		if share <= 0.0: continue
		var cost: Dictionary = Parts.PARTS[p.def].cost
		for m in cost: total[m] = float(total.get(m, 0.0)) + int(cost[m]) * share
	var out := {}
	for m in total: out[m] = ceili(float(total[m]) - 0.0001)
	return out

## Dismantling returns half the cost of every part that still exists, rounded
## down per material. An undamaged vehicle refunds exactly as in V1.
static func salvage(blueprint, damage: Dictionary) -> Dictionary:
	var parsed = Rules._parse(blueprint)
	var total := {}
	if parsed is String: return total
	for p in parsed:
		if lost(damage, p.uid) >= health(p.def): continue
		var cost: Dictionary = Parts.PARTS[p.def].cost
		for m in cost: total[m] = int(total.get(m, 0)) + int(cost[m])
	for m in total: total[m] = floori(int(total[m]) * 0.5)
	return total

## Remaining durability as a share of the blueprint total (0..1).
static func integrity(blueprint, damage: Dictionary) -> float:
	var parsed = Rules._parse(blueprint)
	if parsed is String: return 0.0
	var total := 0
	var left := 0
	for p in parsed:
		total += health(p.def)
		left += maxi(0, health(p.def) - lost(damage, p.uid))
	return float(left) / maxi(1, total)

static func cargo_total(cargo: Dictionary) -> int:
	var sum := 0
	for item in cargo: sum += int(cargo[item])
	return sum
