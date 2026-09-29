extends RefCounted
## V1 server-side driving: grid routing plus a kinematic path follower. Pure
## functions of the terrain grid and derived stats, so the executor, tests and
## a restarted server all produce the same route. Vehicles stay on the route
## polyline (no physics, no collision with actors); stats only change how fast
## they go and how they take corners.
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

## Cheapest 8-connected route from `from` to `to`. The start cell may be
## blocked (a building finished around a parked vehicle); every later cell must
## be clear for the class and every step within the slope limit. Diagonals may
## not cut blocked corners. Returns [] when unreachable.
static func route(terrain: Dictionary, from: Vector2i, to: Vector2i, slope_degrees: float, clearance: int) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if not inside(terrain, from) or not clear(terrain, to, clearance): return result
	if from == to:
		result.append(from)
		return result
	var cost := {from: 0.0}
	var parent := {}
	var open: Array = [[0.0, from]]
	while not open.is_empty():
		var best := 0
		for i in open.size():
			if open[i][0] < open[best][0]: best = i
		var entry: Array = open[best]
		open.remove_at(best)
		var at: Vector2i = entry[1]
		if at == to: break
		if entry[0] > float(cost[at]) + Vector2(at).distance_to(Vector2(to)) + 0.0001: continue
		for d in NEIGHBOURS:
			var next := at + d
			if not clear(terrain, next, clearance) or not step_ok(terrain, at, next, slope_degrees): continue
			if d.x != 0 and d.y != 0 and (not clear(terrain, at + Vector2i(d.x, 0), clearance) or not clear(terrain, at + Vector2i(0, d.y), clearance)): continue
			var g: float = float(cost[at]) + (1.41421356 if d.x != 0 and d.y != 0 else 1.0)
			if cost.has(next) and float(cost[next]) <= g: continue
			cost[next] = g
			parent[next] = at
			open.append([g + Vector2(next).distance_to(Vector2(to)), next])
	if not parent.has(to): return result
	var c := to
	while c != from:
		result.push_front(c)
		c = parent[c]
	result.push_front(from)
	return result

## Every cell a vehicle could reach from `from` under the same rules as route();
## used to snap an order to the nearest reachable cell without one search per
## candidate.
static func reachable(terrain: Dictionary, from: Vector2i, slope_degrees: float, clearance: int) -> Dictionary:
	var seen := {from: true}
	if not inside(terrain, from): return {}
	var queue: Array[Vector2i] = [from]
	var index := 0
	while index < queue.size():
		var at := queue[index]
		index += 1
		for d in NEIGHBOURS:
			var next := at + d
			if seen.has(next) or not clear(terrain, next, clearance) or not step_ok(terrain, at, next, slope_degrees): continue
			if d.x != 0 and d.y != 0 and (not clear(terrain, at + Vector2i(d.x, 0), clearance) or not clear(terrain, at + Vector2i(0, d.y), clearance)): continue
			seen[next] = true
			queue.append(next)
	return seen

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

## Advances one tick. Wheels roll through corners while slowing to the heading
## error; tracks and legs brake and pivot in place when the error is large.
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
	var target := top * maxf(factor, WHEEL_MIN_FACTOR) if kind == "wheel" else (0.0 if absf(error) > deg_to_rad(PIVOT_DEGREES) else top * factor)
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
