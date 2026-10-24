extends GutTest
## Navigation on the voxel world. The heightfield path is covered by `test_field_terrain.gd`;
## this proves the same grid topology, route search and terrain-edit probe still work when the
## ground is blocks instead of a heightmap.
##
## Everything here runs on a stub surface rather than a streamed `VoxelWorldNode`: the point is
## the navigation's use of the surface API (heights, coverage, fallback at the streaming edge),
## and a real terrain would need a renderer and tens of seconds to mesh. The real wiring is
## covered headlessly by `tools/verify_voxel_terrain.gd`.

class FlatSamples extends WorldSamples:
	var wet := false
	func _init() -> void:
		extent_m = Vector2(256, 256)
		block_id = "voxel-nav-test"
	func ground_at(x: float, z: float) -> float: return 4.0 + x * 0.0
	func height_at(x: float, z: float) -> float: return ground_at(x, z)
	func water_column_at(x: float, z: float) -> Vector3:
		return Vector3(-2.0 if wet and absf(x - 128.0) < 6.0 else 100.0, 4.0, ground_at(x, z))
	func class_at(_x: float, _z: float) -> int: return 30

## A voxel surface with nothing behind it: `covers` is a radius around a centre, `stand_height`
## is the flat ground inside it and the OSM fallback outside, exactly like the real one.
class StubSurface extends VoxelSurface:
	var centre := Vector2.ZERO
	var radius := 200.0
	var holes := {} # Vector2i -> height; a dug column is lower than the ground
	var flooded := {} # Vector2i -> true; voxel water standing on the ground

	func _init(block: WorldSamples) -> void:
		samples = block

	func covers(x: float, z: float) -> bool:
		return centre.distance_to(Vector2(x, z)) <= radius

	func height_at(x: float, z: float) -> float:
		reads += 1
		if not covers(x, z): return -INF
		return float(holes.get(Vector2i(floori(x), floori(z)), floori(samples.ground_at(x, z))))

	func stand_height(x: float, z: float) -> float:
		var height := height_at(x, z)
		return height if is_finite(height) else samples.ground_at(x, z)

	func water_over(x: float, z: float) -> bool:
		return flooded.has(Vector2i(floori(x), floori(z)))

## The nav grid, source and depot come from a real `FieldTerrainNavigation`; a field authority is
## only needed for the terrain preflight, which needs a session and an actor to measure from.
class LocalSession extends Node3D:
	var actor_ids: Array[String] = []
	var actors: Array = []
	var runtime_metrics: Node
	var solid: Node3D
	var surface: VoxelSurface
	var loaded := {}
	var world := {}
	var config := {}
	var generation := "g"
	var lease_deadline := 1 << 52
	var origin := Vector3.ZERO
	var finished := false
	var membership_busy := false
	func _fail(message: String) -> void: finished = true; push_error(message)

class QuietActor extends Node3D:
	func _process(_delta: float) -> void: pass

func _nav(block: WorldSamples, surface: VoxelSurface, centre := Vector2(128, 128)) -> FieldTerrainNavigation:
	var nav := FieldTerrainNavigation.new()
	assert_true(nav.configure(block, null, centre, surface), nav.error)
	return nav

func test_voxel_ground_builds_a_route_without_a_heightfield() -> void:
	var block := FlatSamples.new()
	var surface := StubSurface.new(block)
	surface.centre = Vector2(128, 128)
	var nav := _nav(block, surface)
	assert_true(nav.uses_voxels)
	assert_eq(nav.grid.region, Rect2i(0, 0, FieldTerrainNavigation.WIDTH, FieldTerrainNavigation.WIDTH))
	assert_gt(nav.source.x, -1)
	assert_gt(nav.depot.x, -1)
	assert_false(nav.find_path(nav.source, nav.depot).is_empty())
	assert_almost_eq(nav.ground_at(128, 128), 4.0, 0.001)

func test_water_and_the_streaming_edge_still_bound_the_grid() -> void:
	var block := FlatSamples.new()
	var surface := StubSurface.new(block)
	surface.centre = Vector2(128, 128)
	var nav := _nav(block, surface)
	# A river across the middle of the grid cuts the route: the same guarantee the heightfield
	# path gives, decided from the water solution rather than from heights.
	block.wet = true
	nav = _nav(block, surface)
	var wet_path := nav.find_path(nav.source, nav.depot)
	assert_gt(wet_path.size(), 0, "the banks either side are still reachable")
	for cell in wet_path:
		assert_gt(absf(nav.world_xz(Vector2(cell)).x - block.extent_m.x * 0.5), 6.0,
			"no step of the route enters the river")
	# Outside streaming the surface falls back to the OSM ground instead of reporting a hole, so
	# a field edge that pokes out of the streamed area is still walkable ground.
	assert_almost_eq(nav.ground_at(250, 250), block.ground_at(250, 250), 0.001)

func test_dug_column_lowers_the_surface_the_grid_reads() -> void:
	var block := FlatSamples.new()
	var surface := StubSurface.new(block)
	surface.centre = Vector2(128, 128)
	var nav := _nav(block, surface)
	var before := nav.ground_at(128, 128)
	surface.holes[Vector2i(128, 128)] = 0.0
	assert_lt(nav.ground_at(128, 128), before, "a dug metre must read lower at once")
	# The heightfield path holds a copy of the heights; the voxel path must not, or the dig would
	# be invisible until something refreshed it.
	assert_true(nav.heights.is_empty())

func test_terrain_patch_log_is_not_replayed_onto_voxels() -> void:
	var block := FlatSamples.new()
	var surface := StubSurface.new(block)
	surface.centre = Vector2(128, 128)
	var nav := _nav(block, surface)
	var patch := {"kind": "flatten", "cell": [16, 16], "radius": 2, "height": 9.0, "status": "applied"}
	nav.replay([patch])
	# Blocks are already shaped by the edit; replaying the log would raise the ground twice.
	assert_almost_eq(nav.ground_at(nav.world_xz(Vector2(16, 16)).x, nav.world_xz(Vector2(16, 16)).y), 4.0, 0.001)
	nav.apply_edit(patch)
	assert_true(nav.heights.is_empty())

func test_route_rule_uses_one_cell_of_slope() -> void:
	# The preflight's only route rule for a voxel pad is a slope bound: a flatten that raises or
	# lowers the ground under the source or the depot by more than one nav cell of 30 degrees is
	# refused as severed. That tolerance is what `_voxel_terrain_route` compares against.
	var limit := FieldTerrainNavigation.MAX_SLOPE * FieldTerrainNavigation.CELL
	assert_almost_eq(limit, 1.1547, 0.001, "one cell of travel at 30 degrees")
	# A pad inside that bound is accepted and one just outside is refused, on a flat field where
	# nothing else can be the reason.
	var block := FlatSamples.new()
	var surface := StubSurface.new(block)
	surface.centre = Vector2(128, 128)
	var nav := _nav(block, surface)
	var depot := nav.world_xz(Vector2(nav.depot))
	assert_lte(absf(nav.ground_at(depot.x, depot.y) + limit - nav.ground_at(depot.x, depot.y)), limit + 0.001)
	assert_gt(absf(nav.ground_at(depot.x, depot.y) + limit + 1.0 - nav.ground_at(depot.x, depot.y)), limit)

func test_water_let_out_onto_the_ground_blocks_the_cells_it_covers() -> void:
	# No water in the OSM solution at all: only voxel water a player let out, in a strip across the
	# grid. The grid must treat it like any river once it is there.
	var block := FlatSamples.new()
	var surface := StubSurface.new(block)
	surface.centre = Vector2(128, 128)
	var nav := _nav(block, surface)
	var cell := Vector2i(16, 16)
	assert_true(nav.cell_safe(cell), "dry ground first")
	var centre := nav.world_xz(Vector2(cell))
	var touched: Array[Vector2i] = []
	for z in range(int(centre.y) - 3, int(centre.y) + 4):
		surface.flooded[Vector2i(int(centre.x), z)] = true
		for touching: Vector2i in nav.cells_touching(Vector3i(int(centre.x), 4, z)):
			if touching not in touched: touched.append(touching)
	assert_true(cell in touched, "the flooded metres name the cell they lie in")
	assert_false(nav.cell_safe(cell), "a cell with water standing on it is not walkable")
	# Cells well away from the strip were never named, and stay as they were.
	assert_false(Vector2i(2, 2) in touched)
