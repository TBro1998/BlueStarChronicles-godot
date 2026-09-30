class_name FieldTerrainNavigation
extends RefCounted
## Bounded local grid in metres. Conservative terrain/water clearance, not a navmesh.
const CELL := 2.0
const WIDTH := 33
const RADIUS := 0.4
const MAX_SLOPE := 0.577350269 # tan(30 degrees)
var origin := Vector2.ZERO
var grid := AStarGrid2D.new()
var samples: WorldSamples
var ground: GeographicTerrain
var source := Vector2i(-1, -1)
var depot := Vector2i(-1, -1)
var error := ""
var metrics: Node

func find_path(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	var started := Time.get_ticks_usec()
	var path := grid.get_id_path(from, to)
	if metrics != null: metrics.record("navigation_ms", (Time.get_ticks_usec() - started) / 1000.0)
	return path

func configure(data: WorldSamples, terrain: GeographicTerrain, center: Vector2) -> bool:
	source = Vector2i(-1, -1)
	depot = Vector2i(-1, -1)
	error = ""
	samples = data
	ground = terrain
	if ground == null or samples == null or ground.heights.is_empty():
		error = "地形尚未就绪"
		return false
	if not center.is_finite() or not samples.generation_issues.is_empty():
		error = "地理数据未通过校验"
		return false
	origin = (center / CELL).floor() * CELL - Vector2.ONE * (WIDTH / 2 * CELL)
	grid.region = Rect2i(0, 0, WIDTH, WIDTH)
	grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	grid.update()
	for y in WIDTH:
		for x in WIDTH:
			var cell := Vector2i(x, y)
			var safe := true
			# Every half metre across the cell, including body-radius margin.
			# Adjacent safe cells cover the full axis-aligned movement corridor.
			for dz in range(-3, 4):
				for dx in range(-3, 4):
					if not walkable(world_xz(Vector2(cell)) + Vector2(dx, dz) * 0.5):
						safe = false
						break
				if not safe:
					break
			grid.set_point_solid(cell, not safe)
	var best := INF
	for y in WIDTH:
		for x in WIDTH:
			var cell := Vector2i(x, y)
			var distance := world_xz(Vector2(cell)).distance_squared_to(center)
			if not grid.is_point_solid(cell) and distance < best:
				best = distance
				source = cell
	if source.x < 0:
		error = "附近没有安全干燥地面，请飞到平缓陆地后重试"
		return false
	# BFS chooses a reachable depot, never an independently selected island.
	var queue: Array[Vector2i] = [source]
	var seen := {source: true}
	var index := 0
	depot = source
	while index < queue.size():
		var cell := queue[index]
		index += 1
		if cell.distance_squared_to(source) > depot.distance_squared_to(source):
			depot = cell
		for direction in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
			var next: Vector2i = cell + direction
			if grid.is_in_boundsv(next) and not grid.is_point_solid(next) and not seen.has(next):
				seen[next] = true
				queue.append(next)
	if source.distance_to(depot) < 4.0:
		error = "附近连续可行走区域太小，无法布置搬运路线"
		return false
	return true

func world_xz(cell: Vector2) -> Vector2:
	return origin + cell * CELL

func walkable(at: Vector2) -> bool:
	return inside(at) and not wet(at) and gentle(at)

## Every sample of the cell is either open water or gentle ground: the terrain
## a hovercraft may cross (buildings are added by the caller).
func floatable(cell: Vector2i) -> bool:
	for dz in range(-3, 4):
		for dx in range(-3, 4):
			var at := world_xz(Vector2(cell)) + Vector2(dx, dz) * 0.5
			if not inside(at) or not (wet(at) or gentle(at)): return false
	return true

func inside(at: Vector2) -> bool:
	return ground.contains(Vector3(at.x - RADIUS, 0, at.y - RADIUS)) and ground.contains(Vector3(at.x + RADIUS, 0, at.y + RADIUS))

func wet(at: Vector2) -> bool:
	return samples.water_column_at(at.x, at.y).x < 1.0 or samples.class_at(at.x, at.y) in [80, 90, 95]

func gentle(at: Vector2) -> bool:
	var cell := Vector2i((at / GeographicTerrain.SPACING).floor())
	var i := cell.y * ground.size.x + cell.x
	var a := ground.heights[i]
	var b := ground.heights[i + 1]
	var c := ground.heights[i + ground.size.x]
	var d := ground.heights[i + ground.size.x + 1]
	# Bound both triangle gradients irrespective of heightfield diagonal.
	var dx := maxf(absf(b - a), absf(d - c)) / GeographicTerrain.SPACING
	var dz := maxf(absf(c - a), absf(d - b)) / GeographicTerrain.SPACING
	return is_finite(a) and is_finite(b) and is_finite(c) and is_finite(d) and Vector2(dx, dz).length() <= MAX_SLOPE
