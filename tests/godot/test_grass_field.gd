extends GutTest
## The drawn grass field: where blades are allowed to stand, and where they must not.
##
## The rule under test is the one that keeps the drawn grass and the harvested grass from
## disagreeing: blades stand on a metre whose top block is `GRASS` and nothing else. A blade
## over a crop, over a placed floor or over a cut tuft would be grass a player can see and
## cannot interact with, standing inside something they can.
##
## The field itself is a node, so these tests drive it a frame at a time with a stub surface
## rather than streaming a world: the streaming behaviour is the voxel plugin's, and what this
## file owns is which metres get blades.

const GrassFieldScript = preload("res://scripts/world/voxel/grass_field.gd")

class PlainSamples extends WorldSamples:
	func _init() -> void:
		block_id = "grass-test"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return 30
	func ground_at(_x: float, _z: float) -> float: return 8.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100, 0, 8)

## A flat plain of one block type per column, standing in for `VoxelSurface`.
class PlainSurface extends VoxelSurface:
	const GROUND := 8
	var blocks := {} # Vector2i -> top block id

	func _init() -> void:
		samples = PlainSamples.new()

	func covers(_x: float, _z: float) -> bool:
		return true

	func height_at(_x: float, _z: float) -> float:
		return float(GROUND + 1)

	func top_block(x: float, z: float) -> int:
		return int(blocks.get(Vector2i(floori(x), floori(z)), VoxelBlockCatalog.GRASS))

var _field: GrassFieldScript
var _surface: PlainSurface

func before_each() -> void:
	_field = GrassFieldScript.new()
	_surface = PlainSurface.new()
	_field.surface = _surface
	_field.focus = func() -> Vector3: return Vector3(20, 8, 20)
	add_child_autofree(_field)

## Blades currently built, across every tile the field kept.
##
## Counted from the field's own record, not from the tiles' multi-meshes: a `MultiMesh` in a
## `--headless` run discards every transform written to it (measured), so reading one back
## returns zeros and a test built on it would assert against nothing.
func _instances() -> int:
	return int(_field.stats().instances)

## World-space origins of every blade the field placed.
func _blade_origins() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for key: Vector2i in _field.tiles:
		for transform: Transform3D in _field.blades_for(key):
			out.append(transform.origin + _field.tiles[key].position)
	return out

## Drives frames until the field has stopped growing. The field builds at most two tiles per
## frame on purpose, so a fixed frame count measures a half-built field and any comparison of
## instance counts across a rebuild turns into a comparison of two different windows.
func _settle() -> void:
	var previous := -1
	for _frame in 200:
		await wait_process_frames(1)
		if _field.tiles.size() == previous:
			return
		previous = _field.tiles.size()

func test_grass_metres_grow_blades() -> void:
	await _settle()
	# A 5 x 5 tile window around the camera: 25 tiles at 24 m each. Only the tiles in range are
	# asked for blades, and every one of them is flat grass here, so none may come back empty.
	assert_gt(_instances(), 0, "a plain of grass must draw blades")
	assert_gt(_field.tiles.size(), 0)

func test_no_blade_stands_over_something_that_is_not_grass() -> void:
	# One column of each non-grass top next to the camera: a crop, a placed floor, bare soil and
	# a harvested tuft. None of them may carry blades.
	_surface.blocks[Vector2i(20, 20)] = VoxelBlockCatalog.CROP_WHEAT
	_surface.blocks[Vector2i(21, 20)] = VoxelBlockCatalog.BLOCK_FLOOR
	_surface.blocks[Vector2i(22, 20)] = VoxelBlockCatalog.DIRT
	_surface.blocks[Vector2i(23, 20)] = VoxelBlockCatalog.GRASS_TUFT
	_surface.blocks[Vector2i(24, 20)] = VoxelBlockCatalog.WATER
	await _settle()
	# Blades sit inside their metre with a small spread, so each origin is checked against the
	# block under the metre it stands in rather than against an exact column.
	for origin: Vector3 in _blade_origins():
		var column := Vector2i(floori(origin.x), floori(origin.z))
		assert_eq(_surface.top_block(float(column.x) + 0.5, float(column.y) + 0.5),
			VoxelBlockCatalog.GRASS, "blade over %s" % str(column))

func test_digging_the_grass_away_removes_the_blades_over_it() -> void:
	await _settle()
	var before := _instances()
	assert_gt(before, 0)
	# Dig the top metre out of a whole 24 m tile's worth of columns: the field rebuilds when it
	# is told the world changed, and every blade over the dug columns has to go with the grass.
	for z in range(12, 36):
		for x in range(12, 36):
			_surface.blocks[Vector2i(x, z)] = VoxelBlockCatalog.DIRT
	_field.invalidate()
	await _settle()
	var after := _instances()
	assert_lt(after, before, "blades over dug ground must not survive the rebuild")
	for origin: Vector3 in _blade_origins():
		var column := Vector2i(floori(origin.x), floori(origin.z))
		assert_eq(_surface.top_block(float(column.x) + 0.5, float(column.y) + 0.5),
			VoxelBlockCatalog.GRASS, "blade survived over dug column %s" % str(column))

func test_the_field_draws_nothing_without_a_surface() -> void:
	# Headless runs and the dedicated server never bind a surface. The field must then stay
	# inert rather than reading through a null and drawing blades for a camera that is not there.
	var field := GrassFieldScript.new()
	add_child_autofree(field)
	for _frame in 3:
		await wait_process_frames(1)
	assert_eq(field.tiles.size(), 0)
	assert_eq(field.stats().instances, 0)

func test_blades_are_culled_beyond_the_draw_distance() -> void:
	# Each tile carries its own visibility budget, so a field twice the readable radius does not
	# pay for blades that are a texture at that distance.
	await _settle()
	for key: Vector2i in _field.tiles:
		var tile: Node3D = _field.tiles[key]
		var blades := tile.get_node_or_null("Blades")
		if blades == null:
			continue
		assert_gt(blades.visibility_range_end, 0.0, "blades need a draw distance")
		assert_lt(blades.visibility_range_end, GrassFieldScript.RADIUS * GrassFieldScript.TILE * 2.0,
			"blades must stop before the terrain does")
