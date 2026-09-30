extends RefCounted
## Deterministic blueprint validation and stat derivation. Client designers use
## it for live feedback; the dedicated server repeats it before any stock moves.
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const SCHEMA := 1
const GRAVITY := 9.8
const MIN_MARGIN := 0.3 # metres from centre of mass to the support edge
const MIN_TIP_DEGREES := 12.0
const MIN_ACCEL := 0.8
const LIFT_MARGIN := 1.2 # rotor lift must exceed weight by this factor
## water: crosses open water; air: flies over terrain (buildings still block).
const LOCOMOTION := {
	"wheel": {"name": "轮式", "speed": 12.0, "ref_accel": 6.0, "turn": 70.0, "slope": 25.0},
	"track": {"name": "履带", "speed": 7.0, "ref_accel": 4.0, "turn": 90.0, "slope": 40.0},
	"leg": {"name": "足式", "speed": 5.0, "ref_accel": 3.5, "turn": 120.0, "slope": 45.0},
	"hover": {"name": "悬浮", "speed": 10.0, "ref_accel": 5.0, "turn": 80.0, "slope": 20.0, "water": true},
	"rotor": {"name": "旋翼", "speed": 14.0, "ref_accel": 3.0, "turn": 90.0, "slope": 90.0, "water": true, "air": true}}
const ERRORS := {
	"invalid_blueprint": "蓝图格式无效",
	"no_parts": "蓝图没有部件",
	"too_many_parts": "部件超过 %d 个" % Parts.MAX_PARTS,
	"invalid_part": "未知部件或参数无效",
	"duplicate_uid": "部件编号重复",
	"invalid_rotation": "该部件不允许这个朝向",
	"out_of_bounds": "超出 8×4×8m 装配空间",
	"overlap": "部件相互重叠",
	"core_required": "需要一个控制核心",
	"multiple_cores": "只能有一个控制核心",
	"disconnected": "有部件未连回控制核心",
	"power_required": "需要发动机或电池",
	"locomotion_required": "需要轮子、履带、机械腿、悬浮垫或旋翼",
	"mixed_locomotion": "不支持混用不同移动方式",
	"locomotion_not_grounded": "移动部件必须位于最低层触地",
	"ground_clearance": "车身部件须离地至少一格（0.5m）",
	"steering_required": "轮式载具至少需要一个转向轮",
	"track_pair_required": "履带需要左右各至少一条",
	"unstable": "重心超出支撑范围，容易倾覆",
	"top_heavy": "重心过高，容易倾覆",
	"underpowered": "驱动力不足以推动车身",
	"rotor_blocked": "旋翼正上方必须留空",
	"lift_insufficient": "旋翼升力不足以托起机身（需超过重量 20%）",
	"rotor_unbalanced": "重心不在旋翼之间，无法平稳悬停"}

static func message(code: String) -> String:
	return str(ERRORS.get(code, code))

static func _vec(value) -> Variant:
	if not (value is Array) or value.size() != 3: return null
	for n in value:
		if not (n is int or (n is float and n == floorf(n))): return null
	return Vector3i(int(value[0]), int(value[1]), int(value[2]))

## Parses parts into {uid, def, pos, rot} with typed values. Returns error code
## string on malformed input so validation never trusts client shapes.
static func _parse(blueprint) -> Variant:
	if not (blueprint is Dictionary) or not (blueprint.get("schema") is int or blueprint.get("schema") is float) or int(blueprint.schema) != SCHEMA or not (blueprint.get("parts") is Array): return "invalid_blueprint"
	var raw: Array = blueprint.parts
	if raw.is_empty(): return "no_parts"
	if raw.size() > Parts.MAX_PARTS: return "too_many_parts"
	var parsed := []
	var uids := {}
	for p in raw:
		if not (p is Dictionary) or not Parts.PARTS.has(str(p.get("def", ""))): return "invalid_part"
		var pos = _vec(p.get("pos"))
		var uid = p.get("uid")
		var rot = p.get("rot", 0)
		if pos == null or not (uid is int or (uid is float and uid == floorf(uid))) or int(uid) < 0: return "invalid_part"
		if not (rot is int or (rot is float and rot == floorf(rot))) or int(rot) < 0 or int(rot) >= Parts.rotations().size(): return "invalid_rotation"
		if uids.has(int(uid)): return "duplicate_uid"
		uids[int(uid)] = true
		if int(rot) not in Parts.allowed(str(p.def)): return "invalid_rotation"
		parsed.append({"uid": int(uid), "def": str(p.def), "pos": pos, "rot": int(rot)})
	parsed.sort_custom(func(a, b): return a.uid < b.uid)
	return parsed

static func error(blueprint) -> String:
	var errors: Array = validate(blueprint).errors
	return "" if errors.is_empty() else str(errors[0])

## Returns {"errors": [codes...], "stats": {...}, "flagged": [uids]}.
## Malformed or overlapping layouts stop early with empty stats; design errors
## accumulate so the designer can show every problem at once. `flagged` lists
## the parts to highlight (out of bounds, overlapping or disconnected).
static func validate(blueprint) -> Dictionary:
	var result = _parse(blueprint)
	if result is String: return {"errors": [result], "stats": {}, "flagged": []}
	var parsed: Array = result
	var occupancy := {}
	var part_cells := {}
	for p in parsed:
		var list := Parts.cells(p.def, p.pos, p.rot)
		for c in list:
			if c.x < 0 or c.y < 0 or c.z < 0 or c.x >= Parts.BOUNDS.x or c.y >= Parts.BOUNDS.y or c.z >= Parts.BOUNDS.z:
				return {"errors": ["out_of_bounds"], "stats": {}, "flagged": [p.uid]}
			if occupancy.has(c): return {"errors": ["overlap"], "stats": {}, "flagged": [occupancy[c], p.uid]}
			occupancy[c] = p.uid
		part_cells[p.uid] = list
	var errors: Array[String] = []
	var cores := parsed.filter(func(p): return Parts.PARTS[p.def].get("core", false))
	if cores.is_empty(): errors.append("core_required")
	elif cores.size() > 1: errors.append("multiple_cores")
	var disconnected := _disconnected(parsed, cores[0].uid if cores.size() == 1 else -1)
	if cores.size() == 1 and not disconnected.is_empty(): errors.append("disconnected")
	var stats := derive(parsed, part_cells)
	if stats.power <= 0: errors.append("power_required")
	var kinds: Array = stats.locomotion_kinds
	if kinds.is_empty(): errors.append("locomotion_required")
	elif kinds.size() > 1: errors.append("mixed_locomotion")
	else:
		errors.append_array(stats.ground_errors)
		if kinds[0] == "wheel" and not stats.steering: errors.append("steering_required")
		if kinds[0] == "track" and not stats.track_pair: errors.append("track_pair_required")
		if kinds[0] == "rotor" and stats.lift < stats.mass * GRAVITY * LIFT_MARGIN: errors.append("lift_insufficient")
		if stats.ground_errors.is_empty():
			if stats.margin < MIN_MARGIN: errors.append("rotor_unbalanced" if kinds[0] == "rotor" else "unstable")
			elif stats.tip_degrees < MIN_TIP_DEGREES: errors.append("top_heavy")
			if stats.power > 0 and stats.accel < MIN_ACCEL and "lift_insufficient" not in errors: errors.append("underpowered")
	return {"errors": errors, "stats": stats, "flagged": disconnected if cores.size() == 1 else []}

## Breadth-first walk from the core. A face (cell c, direction d) is keyed by
## its doubled midpoint 2c + d, which both neighbours share; two different
## parts exposing the same key are joined (cells never overlap, so they sit on
## opposite sides).
static func _disconnected(parsed: Array, core_uid: int) -> Array:
	var face_owners := {}
	for p in parsed:
		for f in Parts.faces(p.def, p.pos, p.rot):
			var key: Vector3i = f[0] * 2 + f[1]
			if not face_owners.has(key): face_owners[key] = []
			if p.uid not in face_owners[key]: face_owners[key].append(p.uid)
	var links := {}
	for owners in face_owners.values():
		if owners.size() != 2: continue
		for i in 2:
			if not links.has(owners[i]): links[owners[i]] = []
			links[owners[i]].append(owners[1 - i])
	var seen := {}
	if core_uid >= 0:
		var queue := [core_uid]
		seen[core_uid] = true
		while not queue.is_empty():
			var uid: int = queue.pop_front()
			for next in links.get(uid, []):
				if not seen.has(next):
					seen[next] = true
					queue.append(next)
	var result := []
	for p in parsed:
		if not seen.has(p.uid): result.append(p.uid)
	return result

static func _center(list: Array) -> Vector3:
	var sum := Vector3.ZERO
	for c in list: sum += Vector3(c)
	return sum / list.size() * Parts.CELL

## Physical and gameplay summary. Metres, kilograms, newtons, m/s, degrees.
static func derive(parsed: Array, part_cells: Dictionary) -> Dictionary:
	var s := {"mass": 0, "health": 0, "armor": 0, "cargo": 0, "harvest": 0, "damage": 0, "range": 0.0, "seats": 0,
		"power": 0, "power_use": 0, "force": 0.0, "cost": {}, "locomotion_kinds": [], "steering": false, "track_pair": false,
		"ground_errors": [], "margin": 0.0, "tip_degrees": 0.0, "accel": 0.0, "speed": 0.0, "turn": 0.0, "slope": 0.0, "lift": 0.0}
	var weighted := Vector3.ZERO
	var lo := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var hi := -lo
	var ground_y := 1 << 20
	for p in parsed:
		var def: Dictionary = Parts.PARTS[p.def]
		s.mass += int(def.mass)
		s.health += int(def.health)
		for key in ["armor", "cargo", "harvest", "damage", "seats", "power", "power_use"]: s[key] += int(def.get(key, 0))
		s.range = maxf(s.range, float(def.get("range", 0.0)))
		for m in def.cost: s.cost[m] = int(s.cost.get(m, 0)) + int(def.cost[m])
		weighted += _center(part_cells[p.uid]) * int(def.mass)
		for c in part_cells[p.uid]:
			lo = Vector3i(mini(lo.x, c.x), mini(lo.y, c.y), mini(lo.z, c.z))
			hi = Vector3i(maxi(hi.x, c.x), maxi(hi.y, c.y), maxi(hi.z, c.z))
		if def.has("locomotion"):
			if def.locomotion not in s.locomotion_kinds: s.locomotion_kinds.append(def.locomotion)
			for c in part_cells[p.uid]: ground_y = mini(ground_y, c.y)
	var com: Vector3 = weighted / maxi(1, s.mass)
	s.com = [com.x, com.y, com.z]
	s.efficiency = 1.0 if s.power_use <= 0 else minf(1.0, float(s.power) / s.power_use)
	s.size = [(hi.x - lo.x + 1) * Parts.CELL, (hi.y - lo.y + 1) * Parts.CELL, (hi.z - lo.z + 1) * Parts.CELL]
	var longest := maxf(s.size[0], s.size[2])
	s.nav_class = "small" if longest <= 2.0 else ("medium" if longest <= 4.0 else "large")
	if s.locomotion_kinds.size() != 1:
		s.origin = [(lo.x + hi.x) * 0.5 * Parts.CELL, (lo.y - 0.5) * Parts.CELL, (lo.z + hi.z) * 0.5 * Parts.CELL]
		return s
	var kind: String = s.locomotion_kinds[0]
	var spec: Dictionary = LOCOMOTION[kind]
	var support := PackedVector2Array()
	var left := false
	var right := false
	if kind == "rotor":
		# Rotorcraft land on the body's lowest layer and hang from their
		# rotors: the rotor footprint plays the role of the support polygon.
		ground_y = lo.y
		var occupied := {}
		for uid in part_cells:
			for c in part_cells[uid]: occupied[c] = true
		for p in parsed:
			var def: Dictionary = Parts.PARTS[p.def]
			if not def.has("locomotion"): continue
			s.force += float(def.force)
			for c in part_cells[p.uid]:
				for y in range(c.y + 1, Parts.BOUNDS.y):
					if occupied.has(Vector3i(c.x, y, c.z)) and "rotor_blocked" not in s.ground_errors: s.ground_errors.append("rotor_blocked")
				var center := Vector2(c.x, c.z) * Parts.CELL
				var half := Parts.CELL * 0.5
				for corner in [Vector2(-half, -half), Vector2(half, -half), Vector2(half, half), Vector2(-half, half)]: support.append(center + corner)
		s.force *= s.efficiency
		s.lift = s.force
		# Horizontal authority is whatever lift is left over after hovering.
		s.accel = maxf(0.0, s.force - s.mass * GRAVITY) / maxi(1, s.mass)
	else:
		for p in parsed:
			var def: Dictionary = Parts.PARTS[p.def]
			var bottom := 1 << 20
			for c in part_cells[p.uid]: bottom = mini(bottom, c.y)
			if not def.has("locomotion"):
				if bottom <= ground_y and "ground_clearance" not in s.ground_errors: s.ground_errors.append("ground_clearance")
				continue
			if bottom != ground_y:
				if "locomotion_not_grounded" not in s.ground_errors: s.ground_errors.append("locomotion_not_grounded")
				continue
			s.force += float(def.force)
			s.steering = s.steering or def.get("steer", false)
			var side := _center(part_cells[p.uid]).x - com.x
			left = left or side < 0.0
			right = right or side > 0.0
			for c in part_cells[p.uid]:
				if c.y != ground_y: continue
				var center := Vector2(c.x, c.z) * Parts.CELL
				var half := Parts.CELL * 0.5
				for corner in [Vector2(-half, -half), Vector2(half, -half), Vector2(half, half), Vector2(-half, half)]: support.append(center + corner)
		s.track_pair = left and right
		s.force *= s.efficiency
		s.accel = s.force / maxi(1, s.mass)
	s.speed = spec.speed * minf(1.0, s.accel / spec.ref_accel)
	s.turn = spec.turn * s.efficiency
	var planar := Vector2(com.x, com.z)
	var hull := Geometry2D.convex_hull(support)
	if hull.size() >= 4 and Geometry2D.is_point_in_polygon(planar, hull):
		var margin := INF
		for i in hull.size() - 1:
			margin = minf(margin, planar.distance_to(Geometry2D.get_closest_point_to_segment(planar, hull[i], hull[i + 1])))
		s.margin = margin
	var height := com.y - (ground_y - 0.5) * Parts.CELL
	# A hanging load cannot tip over its rotors.
	s.tip_degrees = 90.0 if kind == "rotor" else rad_to_deg(atan2(s.margin, maxf(height, 0.01)))
	s.slope = minf(spec.slope, s.tip_degrees)
	# Vehicle origin sits on the ground plane under the footprint centre.
	s.origin = [(lo.x + hi.x) * 0.5 * Parts.CELL, (ground_y - 0.5) * Parts.CELL, (lo.z + hi.z) * 0.5 * Parts.CELL]
	return s

## Canonical content hash for caching and snapshot identity. Part order in the
## input does not matter; uid, def, pos and rot do.
static func blueprint_hash(blueprint: Dictionary) -> String:
	var parts := []
	for p in blueprint.get("parts", []):
		parts.append([int(p.uid), str(p.def), int(p.pos[0]), int(p.pos[1]), int(p.pos[2]), int(p.get("rot", 0))])
	parts.sort_custom(func(a, b): return a[0] < b[0])
	return JSON.stringify([SCHEMA, parts]).sha256_text()

static func part(uid: int, def: String, pos: Vector3i, rot := 0) -> Dictionary:
	return {"uid": uid, "def": def, "pos": [pos.x, pos.y, pos.z], "rot": rot}
