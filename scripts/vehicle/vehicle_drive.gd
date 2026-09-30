extends RefCounted
## V1 server-side driving: grid routing plus a kinematic path follower. Pure
## functions of the terrain grid and derived stats, so the executor, tests and
## a restarted server all produce the same route. Vehicles stay on the route
## polyline (no physics bodies); stats only change how fast they go and how
## they take corners. Collision is the executor's job: routes avoid parked
## vehicles through occupancy(), and moving vehicles hold short of anything
## whose body() they would overlap.
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const CLEARANCE := {"small": 0, "medium": 1, "large": 2}
const NEIGHBOURS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)]
const PIVOT_DEGREES := 30.0 # tracks/legs stop and turn in place above this heading error
const WHEEL_MIN_FACTOR := 0.3 # wheels keep rolling through turns at this share of top speed
const BRAKE_FACTOR := 2.0

## terrain = {"width": int, "cell": float, "solid": {Vector2i: true}, "height": PackedFloat32Array(width²)}.
static func height(terrain: Dictionary, c: Vector2i) -> float:
	return terrain.height[c.y * int(terrain.width) + c.x]

static func inside(terrain: Dictionary, c: Vector2i) -> bool:
	return c.x >= 0 and c.y >= 0 and c.x < int(terrain.width) and c.y < int(terrain.width)

## A cell is drivable when every cell within the class clearance (Chebyshev
## radius) is in bounds and not solid.
static func clear(terrain: Dictionary, c: Vector2i, clearance: int) -> bool:
	for y in range(-clearance, clearance + 1):
		for x in range(-clearance, clearance + 1):
			var n := c + Vector2i(x, y)
			if not inside(terrain, n) or terrain.solid.has(n): return false
	return true

static func step_ok(terrain: Dictionary, a: Vector2i, b: Vector2i, slope_degrees: float) -> bool:
	var run := float(terrain.cell) * (1.41421356 if a.x != b.x and a.y != b.y else 1.0)
	return rad_to_deg(atan(absf(height(terrain, b) - height(terrain, a)) / run)) <= slope_degrees

## Per-cell clear() for one clearance class as a flat width² mask, memoised on
## the terrain dictionary: a terrain must not change once it has been routed on
## (the executor builds a fresh one whenever the building grid changes).
static func passable(terrain: Dictionary, clearance: int) -> PackedByteArray:
	var memo: Dictionary = terrain.get_or_add("passable", {})
	if memo.has(clearance): return memo[clearance]
	var w := int(terrain.width)
	var out := PackedByteArray()
	out.resize(w * w)
	out.fill(1)
	for y in w:
		for x in w:
			if mini(mini(x, y), w - 1 - maxi(x, y)) < clearance: out[y * w + x] = 0
	for c: Vector2i in terrain.solid:
		for y in range(maxi(0, c.y - clearance), mini(w, c.y + clearance + 1)):
			for x in range(maxi(0, c.x - clearance), mini(w, c.x + clearance + 1)): out[y * w + x] = 0
	memo[clearance] = out
	return out

## Connected-component label per cell under the step rules (clear() for the
## class, the slope limit, no corner cutting), memoised on the terrain like
## passable(); 0 marks a blocked cell. Steps are symmetric, so two cells with
## different labels can never be joined and route() can refuse at once instead
## of flooding the grid. Occupancy only removes cells, so this stays a valid
## necessary condition with any occupancy mask.
static func regions(terrain: Dictionary, clearance: int, slope_degrees: float) -> PackedInt32Array:
	var memo: Dictionary = terrain.get_or_add("regions", {})
	var key := "%d:%s" % [clearance, slope_degrees]
	if memo.has(key): return memo[key]
	var w := int(terrain.width)
	var ok := passable(terrain, clearance)
	var heights: PackedFloat32Array = terrain.height
	var rises := _rises(terrain, slope_degrees)
	var straight_rise: float = rises[0]
	var diagonal_rise: float = rises[1]
	var out := PackedInt32Array()
	out.resize(w * w)
	var queue := PackedInt32Array()
	queue.resize(w * w)
	var label := 0
	for seed in w * w:
		if ok[seed] == 0 or out[seed] != 0: continue
		label += 1
		out[seed] = label
		queue[0] = seed
		var head := 0
		var tail := 1
		while head < tail:
			var i := queue[head]
			head += 1
			var x := i % w
			var y := i / w
			# Same rules as _steps(), inlined: this runs once per cell.
			for d in NEIGHBOURS:
				var nx := x + d.x
				var ny := y + d.y
				if nx < 0 or ny < 0 or nx >= w or ny >= w: continue
				var n := ny * w + nx
				if ok[n] == 0 or out[n] != 0: continue
				var diagonal := d.x != 0 and d.y != 0
				if absf(heights[n] - heights[i]) > (diagonal_rise if diagonal else straight_rise): continue
				if diagonal and (ok[y * w + nx] == 0 or ok[ny * w + x] == 0): continue
				out[n] = label
				queue[tail] = n
				tail += 1
	memo[key] = out
	return out

## Largest height change step_ok() allows for a straight and a diagonal step.
static func _rises(terrain: Dictionary, slope_degrees: float) -> Array:
	if slope_degrees >= 90.0: return [INF, INF]
	var rise := float(terrain.cell) * tan(deg_to_rad(slope_degrees))
	return [rise, rise * 1.41421356]

## Flat indices of the cells one step from `i` under clear() and step_ok(),
## with no diagonal cutting a blocked corner. `occupied` is the live vehicle
## occupancy mask (see route()); empty means no other vehicle blocks anything.
static func _steps(w: int, ok: PackedByteArray, occupied: PackedByteArray, heights: PackedFloat32Array, rises: Array, i: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var x := i % w
	var y := i / w
	for d in NEIGHBOURS:
		var nx := x + d.x
		var ny := y + d.y
		if nx < 0 or ny < 0 or nx >= w or ny >= w: continue
		var n := ny * w + nx
		if ok[n] == 0: continue
		if not occupied.is_empty() and occupied[n] == 1: continue
		var diagonal := d.x != 0 and d.y != 0
		if absf(heights[n] - heights[i]) > float(rises[1 if diagonal else 0]): continue
		if diagonal and (ok[y * w + nx] == 0 or ok[ny * w + x] == 0): continue
		if diagonal and not occupied.is_empty() and (occupied[y * w + nx] == 1 or occupied[ny * w + x] == 1): continue
		out.append(n)
	return out

## Cheapest 8-connected route from `from` to `to`. The start cell may be
## blocked (a building finished around a parked vehicle); every later cell must
## be clear for the class and every step within the slope limit. Diagonals may
## not cut blocked corners. Returns [] when unreachable. A* over flat indices
## with a binary heap and the octile distance as heuristic (exact on an open
## grid, so straight runs expand few cells); a goal in another region() is
## refused without searching. `occupied` (see occupancy()) marks cells other
## vehicles already cover for this clearance; it is a per-call extra layer so
## the memoised passable() mask is never touched, and the start cell stays
## exempt from it like it is from buildings.
static func route(terrain: Dictionary, from: Vector2i, to: Vector2i, slope_degrees: float, clearance: int, occupied: PackedByteArray = PackedByteArray()) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if not inside(terrain, from) or not clear(terrain, to, clearance): return result
	var w := int(terrain.width)
	var busy := not occupied.is_empty()
	if from == to:
		result.append(from)
		return result
	if busy and occupied[to.y * w + to.x] == 1: return result
	var ok := passable(terrain, clearance)
	var heights: PackedFloat32Array = terrain.height
	var rises := _rises(terrain, slope_degrees)
	var straight_rise: float = rises[0]
	var diagonal_rise: float = rises[1]
	var start := from.y * w + from.x
	var goal := to.y * w + to.x
	var region := regions(terrain, clearance, slope_degrees)
	var joined := false
	if ok[start] == 1: joined = region[start] == region[goal]
	else:
		# A blocked start (a building finished around it) joins the regions of
		# the cells it can step to.
		for n in _steps(w, ok, PackedByteArray(), heights, rises, start):
			if region[n] == region[goal]: joined = true
	if not joined: return result
	var cost := PackedFloat64Array()
	cost.resize(w * w)
	cost.fill(INF)
	cost[start] = 0.0
	var parent := PackedInt32Array()
	parent.resize(w * w)
	parent.fill(-1)
	var keys := [0.0]
	var items := [start]
	while not items.is_empty():
		var f: float = keys[0]
		var i: int = items[0]
		_pop(keys, items)
		if i == goal: break
		var x := i % w
		var y := i / w
		if f > cost[i] + _octile(x - to.x, y - to.y) + 0.0001: continue
		# Same rules as _steps(), inlined: this loop is the pathing hot spot.
		for d in NEIGHBOURS:
			var nx := x + d.x
			var ny := y + d.y
			if nx < 0 or ny < 0 or nx >= w or ny >= w: continue
			var n := ny * w + nx
			if ok[n] == 0: continue
			if busy and occupied[n] == 1: continue
			var diagonal := d.x != 0 and d.y != 0
			if absf(heights[n] - heights[i]) > (diagonal_rise if diagonal else straight_rise): continue
			if diagonal and (ok[y * w + nx] == 0 or ok[ny * w + x] == 0): continue
			if diagonal and busy and (occupied[y * w + nx] == 1 or occupied[ny * w + x] == 1): continue
			var g := cost[i] + (1.41421356 if diagonal else 1.0)
			if cost[n] <= g: continue
			cost[n] = g
			parent[n] = i
			_push(keys, items, g + _octile(nx - to.x, ny - to.y), n)
	if parent[goal] < 0: return result
	var c := goal
	while c != start:
		result.push_front(Vector2i(c % w, c / w))
		c = parent[c]
	result.push_front(from)
	return result

## Cheapest 8-connected distance on an open grid, scaled up by a millionth so
## equal-cost keys pop the cell nearer the goal first (open ground is full of
## ties). The excess stays under 1e-4 on a 33-cell grid, below the smallest gap
## between two different route costs there, so routes remain the shortest.
static func _octile(dx: int, dy: int) -> float:
	var a := absi(dx)
	var b := absi(dy)
	return (maxi(a, b) + 0.41421356 * mini(a, b)) * 1.000001

static func _push(keys: Array, items: Array, key: float, item: int) -> void:
	keys.append(key)
	items.append(item)
	var i := keys.size() - 1
	while i > 0:
		var up := (i - 1) >> 1
		if keys[up] <= key: break
		keys[i] = keys[up]
		items[i] = items[up]
		i = up
	keys[i] = key
	items[i] = item

static func _pop(keys: Array, items: Array) -> void:
	var key: float = keys.pop_back()
	var item: int = items.pop_back()
	if keys.is_empty(): return
	var size := keys.size()
	var i := 0
	while true:
		var child := i * 2 + 1
		if child >= size: break
		if child + 1 < size and keys[child + 1] < keys[child]: child += 1
		if keys[child] >= key: break
		keys[i] = keys[child]
		items[i] = items[child]
		i = child
	keys[i] = key
	items[i] = item

## Every cell a vehicle could reach from `from` under the same rules as route(),
## as a flat width² mask (1 = reachable); used to snap an order to the nearest
## reachable cell without one search per candidate. Empty when `from` is off
## the grid.
static func reach(terrain: Dictionary, from: Vector2i, slope_degrees: float, clearance: int, occupied: PackedByteArray = PackedByteArray()) -> PackedByteArray:
	var seen := PackedByteArray()
	if not inside(terrain, from): return seen
	var w := int(terrain.width)
	var busy := not occupied.is_empty()
	var ok := passable(terrain, clearance)
	var heights: PackedFloat32Array = terrain.height
	var rises := _rises(terrain, slope_degrees)
	var straight_rise: float = rises[0]
	var diagonal_rise: float = rises[1]
	seen.resize(w * w)
	var queue := PackedInt32Array()
	queue.resize(w * w)
	queue[0] = from.y * w + from.x
	seen[queue[0]] = 1
	var head := 0
	var tail := 1
	while head < tail:
		var i := queue[head]
		head += 1
		var x := i % w
		var y := i / w
		# Same rules as _steps(), inlined.
		for d in NEIGHBOURS:
			var nx := x + d.x
			var ny := y + d.y
			if nx < 0 or ny < 0 or nx >= w or ny >= w: continue
			var n := ny * w + nx
			if seen[n] == 1 or ok[n] == 0: continue
			if busy and occupied[n] == 1: continue
			var diagonal := d.x != 0 and d.y != 0
			if absf(heights[n] - heights[i]) > (diagonal_rise if diagonal else straight_rise): continue
			if diagonal and (ok[y * w + nx] == 0 or ok[ny * w + x] == 0): continue
			if diagonal and busy and (occupied[y * w + nx] == 1 or occupied[ny * w + x] == 1): continue
			seen[n] = 1
			queue[tail] = n
			tail += 1
	return seen

## reach() as a set of cells.
static func reachable(terrain: Dictionary, from: Vector2i, slope_degrees: float, clearance: int, occupied: PackedByteArray = PackedByteArray()) -> Dictionary:
	var out := {}
	var mask := reach(terrain, from, slope_degrees, clearance, occupied)
	var w := int(terrain.width)
	for i in mask.size():
		if mask[i] == 1: out[Vector2i(i % w, i / w)] = true
	return out

## Occupancy mask for a vehicle of `clearance`: every cell whose clearance
## square would touch another vehicle's. `bodies` is [[Vector2i cell, int
## clearance], ...]; each is dilated by its own clearance plus ours, so two
## vehicles routed on the result never share a cell of their footprints.
static func occupancy(width: int, bodies: Array, clearance: int) -> PackedByteArray:
	var out := PackedByteArray()
	if bodies.is_empty(): return out
	out.resize(width * width)
	for body: Array in bodies:
		var c: Vector2i = body[0]
		var r := int(body[1]) + clearance
		for y in range(maxi(0, c.y - r), mini(width, c.y + r + 1)):
			for x in range(maxi(0, c.x - r), mini(width, c.x + r + 1)): out[y * width + x] = 1
	return out

## Motion state: {"points": PackedVector2Array world xz, "s": metres along the
## polyline, "speed": m/s, "yaw": radians (Godot yaw, forward = -Z)}.
static func motion(points: PackedVector2Array, yaw: float) -> Dictionary:
	return {"points": points, "s": 0.0, "speed": 0.0, "yaw": yaw}

static func length(points: PackedVector2Array) -> float:
	var total := 0.0
	for i in points.size() - 1: total += points[i].distance_to(points[i + 1])
	return total

## Point and segment heading at distance s along the polyline.
static func sample(points: PackedVector2Array, s: float) -> Array:
	var left := s
	for i in points.size() - 1:
		var segment := points[i].distance_to(points[i + 1])
		if segment <= 0.0001: continue
		if left <= segment or i == points.size() - 2:
			var t := clampf(left / segment, 0.0, 1.0)
			return [points[i].lerp(points[i + 1], t), heading(points[i + 1] - points[i])]
		left -= segment
	return [points[-1] if not points.is_empty() else Vector2.ZERO, NAN]

## Godot yaw that faces a planar xz direction (forward = -Z).
static func heading(direction: Vector2) -> float:
	return atan2(-direction.x, -direction.y)

## Advances one tick. Wheels and hovercraft roll through corners while slowing
## to the heading error; tracks and legs brake and pivot in place when the
## error is large; rotorcraft fly the route at full speed and turn on the way.
## Returns true once the vehicle has reached the end of the route and stopped.
static func advance(m: Dictionary, stats: Dictionary, delta: float) -> bool:
	var points: PackedVector2Array = m.points
	var total := length(points)
	var kind: String = str(stats.get("locomotion_kinds", ["wheel"])[0]) if not stats.get("locomotion_kinds", []).is_empty() else "wheel"
	var top := maxf(0.5, float(stats.get("speed", 1.0)))
	var accel := maxf(0.3, float(stats.get("accel", 1.0)))
	var turn := deg_to_rad(maxf(10.0, float(stats.get("turn", 60.0))))
	var at: Array = sample(points, m.s)
	var want: float = at[1]
	var error := 0.0 if is_nan(want) else angle_difference(float(m.yaw), want)
	var factor := cos(minf(absf(error), PI * 0.5))
	var target := top
	if kind in ["wheel", "hover"]: target = top * maxf(factor, WHEEL_MIN_FACTOR)
	elif kind != "rotor": target = 0.0 if absf(error) > deg_to_rad(PIVOT_DEGREES) else top * factor
	var remaining := total - float(m.s)
	target = minf(target, sqrt(maxf(0.0, 2.0 * accel * BRAKE_FACTOR * remaining)))
	var speed := float(m.speed)
	speed = move_toward(speed, target, (accel if target > speed else accel * BRAKE_FACTOR) * delta)
	# Wheels steer through motion: turning needs some roll, so parked wheels
	# still creep round instead of pivoting like tracks.
	var rate := turn * (clampf(speed / (top * 0.5), 0.35, 1.0) if kind == "wheel" else 1.0)
	if not is_nan(want): m.yaw = float(m.yaw) + clampf(error, -rate * delta, rate * delta)
	m.speed = speed
	m.s = minf(total, float(m.s) + speed * delta)
	if total - float(m.s) <= 0.02 and speed <= 0.3:
		m.s = total
		m.speed = 0.0
		return true
	return false

static func position(m: Dictionary) -> Vector2:
	return sample(m.points, m.s)[0]

## Seconds a vehicle of these stats would need, ignoring corners; used as a
## stall guard by the executor.
static func budget(points: PackedVector2Array, stats: Dictionary) -> float:
	return 20.0 + length(points) / maxf(0.3, float(stats.get("speed", 1.0)) * WHEEL_MIN_FACTOR)
