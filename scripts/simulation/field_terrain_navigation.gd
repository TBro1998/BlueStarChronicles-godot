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
## When bound, every height and walkability question is answered by the live voxel world
## instead of the immutable Terrain3D heightfield. The heightfield is still the source of
## `samples`, water classification and the block extent, but it is no longer what a body
## stands on: digging and placing move the ground, and a heightfield cannot follow that.
var voxel_source: VoxelSurface
## Terrain patch log, replayed into `heights` in the heightfield path only. In the voxel
## path the equivalent of a patch is a dig or a placement, so replaying a log would apply
## the same edit twice.
var uses_voxels := false
## Working copy of the shared 4m node grid with confirmed terrain edits folded
## in. Keeping it beside the immutable base means queries read one array no
## matter how many patches are applied.
var heights := PackedFloat32Array()
var height_size := Vector2i.ZERO
var source := Vector2i(-1, -1)
var depot := Vector2i(-1, -1)
var error := ""
var metrics: Node

func find_path(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	var started := Time.get_ticks_usec()
	var path := grid.get_id_path(from, to)
	if metrics != null: metrics.record("navigation_ms", (Time.get_ticks_usec() - started) / 1000.0)
	return path

## `voxels` is optional: pass a bound VoxelSurface to build the grid on the voxel world,
## leave it null to keep the Terrain3D heightfield path (tests, previews, the local
## laboratory). The two paths share the grid topology, source/depot selection and every
## query, so a caller never has to know which one it got.
func configure(data: WorldSamples, terrain: GeographicTerrain, center: Vector2,
		voxels: VoxelSurface = null) -> bool:
	source = Vector2i(-1, -1)
	depot = Vector2i(-1, -1)
	error = ""
	samples = data
	ground = terrain
	# Acceptance is the caller's bind, not a second check here: a surface is usable once it has
	# been bound to a world, and demanding a specific node type would make the voxel path
	# untestable without streaming a whole terrain.
	voxel_source = voxels
	uses_voxels = voxel_source != null
	if samples == null or (not uses_voxels and (ground == null or ground.heights.is_empty())):
		error = "地形尚未就绪"
		return false
	if not center.is_finite() or not samples.generation_issues.is_empty():
		error = "地理数据未通过校验"
		return false
	origin = (center / CELL).floor() * CELL - Vector2.ONE * (WIDTH / 2 * CELL)
	base_heights()
	grid.region = Rect2i(0, 0, WIDTH, WIDTH)
	grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	grid.update()
	for y in WIDTH:
		for x in WIDTH:
			var cell := Vector2i(x, y)
			grid.set_point_solid(cell, not cell_safe(cell))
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

## Every half metre across the cell, including body-radius margin, is walkable. Adjacent safe
## cells cover the full axis-aligned movement corridor.
func cell_safe(cell: Vector2i) -> bool:
	for dz in range(-3, 4):
		for dx in range(-3, 4):
			if not walkable(world_xz(Vector2(cell)) + Vector2(dx, dz) * 0.5):
				return false
	return true

## Grid cells whose walkability can depend on the metre at `at`: every cell whose samples
## (`cell_safe`, 1.5 m around the centre) or slope probes (half a metre beyond those) reach it.
func cells_touching(at: Vector3i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var local := (Vector2(at.x + 0.5, at.z + 0.5) - origin) / CELL
	var reach := 2.5 / CELL
	for cz in range(floori(local.y - reach), ceili(local.y + reach) + 1):
		for cx in range(floori(local.x - reach), ceili(local.x + reach) + 1):
			var cell := Vector2i(cx, cz)
			if grid.is_in_boundsv(cell):
				out.append(cell)
	return out

func world_xz(cell: Vector2) -> Vector2:
	return origin + cell * CELL

## Reset the working grid to the immutable base, then replay the confirmed
## patches. Called on activation and after every accepted terrain edit.
func base_heights() -> void:
	# Voxel mode keeps no height copy: the voxel world is already the ground truth, and a
	# duplicate would go stale on the first dig. `heights` empty is the flag `gentle()`
	# uses to route to the voxel slope test.
	if ground == null or uses_voxels:
		heights = PackedFloat32Array()
		height_size = Vector2i.ZERO
		return
	heights = ground.heights.duplicate()
	height_size = ground.size

## Rebuild the working grid from the base plus every confirmed patch, in a
## stable order so two servers with the same log agree node for node.
func replay(patches: Array) -> void:
	base_heights()
	if uses_voxels:
		# A terrain patch is a heightfield operation. In the voxel world the same player
		# action is a dig or a placement, which has already happened to the blocks, so
		# replaying the log would apply it a second time.
		return
	for patch: Dictionary in patches:
		if patch.get("status", "applied") == "applied": apply_edit(patch)

## Fold one ``construction.terrain`` patch into the working heights. The edit
## names a nav cell and a radius in cells, so replay is independent of how the
## client drew the preview. Heights are clamped to the base range the field can
## express; FieldAuthority rejects any patch that would leave it.
func apply_edit(patch: Dictionary) -> void:
	if uses_voxels: return
	if heights.is_empty(): base_heights()
	var centre := Vector2i(int(patch.cell[0]), int(patch.cell[1]))
	var radius := int(patch.get("radius", 1))
	var target := float(patch.get("height", 0.0))
	var fill := str(patch.get("kind", "flatten")) == "fill"
	var centre_world := world_xz(Vector2(centre))
	var node := Vector2i(floori(centre_world.x / GeographicTerrain.SPACING), floori(centre_world.y / GeographicTerrain.SPACING))
	var span := int(ceil(float(radius) * CELL / GeographicTerrain.SPACING)) + 1
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			var at := node + Vector2i(dx, dz)
			if at.x < 0 or at.y < 0 or at.x >= height_size.x or at.y >= height_size.y: continue
			var cell_at := Vector2(at.x, at.y) * GeographicTerrain.SPACING
			var distance := cell_at.distance_to(centre_world)
			if distance > float(radius) * CELL: continue
			# Linear falloff to the rim so a flattened pad meets its neighbours
			# instead of leaving a cliff exactly one node outside the radius.
			var weight := 1.0 - distance / (float(radius) * CELL)
			var index := at.y * height_size.x + at.x
			if fill:
				heights[index] = heights[index] + target * weight
			else:
				heights[index] = heights[index] + (target - heights[index]) * weight

## Height of the working grid at a world position, matching samples.ground_at's
## bilinear convention but reading the edited copy.
func ground_at(x_m: float, z_m: float) -> float:
	if uses_voxels: return voxel_source.stand_height(x_m, z_m)
	if heights.is_empty(): return samples.ground_at(x_m, z_m)
	var x := x_m / GeographicTerrain.SPACING
	var z := z_m / GeographicTerrain.SPACING
	var x0 := floori(x)
	var z0 := floori(z)
	var x1 := mini(x0 + 1, height_size.x - 1)
	var z1 := mini(z0 + 1, height_size.y - 1)
	x0 = clampi(x0, 0, height_size.x - 1)
	z0 = clampi(z0, 0, height_size.y - 1)
	var fx := x - x0
	var fz := z - z0
	return lerpf(lerpf(heights[z0 * height_size.x + x0], heights[z0 * height_size.x + x1], fx),
		lerpf(heights[z1 * height_size.x + x0], heights[z1 * height_size.x + x1], fx), fz)

## Slope probe on the voxel surface: four metre-steps around the sample, so a one-block
## ledge reads as the cliff it is. Same 30 degree limit as the heightfield path, computed
## from tops rather than from a triangulated grid.
func _gentle_voxel(at: Vector2) -> bool:
	var here: float = voxel_source.stand_height(at.x, at.y)
	if not is_finite(here): return false
	var span := 0.5
	var east: float = voxel_source.stand_height(at.x + span, at.y)
	var west: float = voxel_source.stand_height(at.x - span, at.y)
	var south: float = voxel_source.stand_height(at.x, at.y + span)
	var north: float = voxel_source.stand_height(at.x, at.y - span)
	if not (is_finite(east) and is_finite(west) and is_finite(south) and is_finite(north)): return false
	var dx := maxf(absf(east - here), absf(here - west)) / span
	var dz := maxf(absf(south - here), absf(here - north)) / span
	return Vector2(dx, dz).length() <= MAX_SLOPE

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
	if uses_voxels or ground == null:
		return at.x - RADIUS >= 0.0 and at.y - RADIUS >= 0.0 and at.x + RADIUS < samples.extent_m.x and at.y + RADIUS < samples.extent_m.y
	return ground.contains(Vector3(at.x - RADIUS, 0, at.y - RADIUS)) and ground.contains(Vector3(at.x + RADIUS, 0, at.y + RADIUS))

## Open water from the OSM solution, wetland cover, or — in the voxel world — water standing on
## the ground right now, which is how a flooded channel or a drained bank reaches the grid.
func wet(at: Vector2) -> bool:
	if samples.water_column_at(at.x, at.y).x < 1.0 or samples.class_at(at.x, at.y) in [80, 90, 95]:
		return true
	return uses_voxels and voxel_source.water_over(at.x, at.y)

func gentle(at: Vector2) -> bool:
	if uses_voxels: return _gentle_voxel(at)
	if heights.is_empty() and not ground.heights.is_empty(): base_heights()
	if height_size.x < 2 or height_size.y < 2: return false
	var cell := Vector2i((at / GeographicTerrain.SPACING).floor())
	cell.x = clampi(cell.x, 0, height_size.x - 2)
	cell.y = clampi(cell.y, 0, height_size.y - 2)
	var i := cell.y * height_size.x + cell.x
	var a := heights[i]
	var b := heights[i + 1]
	var c := heights[i + height_size.x]
	var d := heights[i + height_size.x + 1]
	# Bound both triangle gradients irrespective of heightfield diagonal.
	var dx := maxf(absf(b - a), absf(d - c)) / GeographicTerrain.SPACING
	var dz := maxf(absf(c - a), absf(d - b)) / GeographicTerrain.SPACING
	return is_finite(a) and is_finite(b) and is_finite(c) and is_finite(d) and Vector2(dx, dz).length() <= MAX_SLOPE
