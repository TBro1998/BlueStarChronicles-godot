extends GutTest
## The drawn grass field: where blades are allowed to stand, and where they must not.
##
## The rule under test is the one that keeps the drawn grass and the harvested grass from
## disagreeing: blades stand on undug `DIRT` of a grass cover class with air above it, and
## nowhere else. A blade over a crop, over a placed floor or over a cut tuft would be grass a
## player can see and cannot interact with, standing inside something they can.
##
## The field itself is a node, so these tests drive it a frame at a time with a stub surface
## rather than streaming a world: the streaming behaviour is the voxel plugin's, and what this
## file owns is which metres get blades.

const GrassFieldScript = preload("res://scripts/world/voxel/grass_field.gd")

class PlainSamples extends WorldSamples:
	## Vector2i -> land-cover code, over a default of grassland (30).
	var classes := {}
	func _init() -> void:
		block_id = "grass-test"
		extent_m = Vector2(256, 256)
	func class_at(x: float, z: float) -> int:
		return int(classes.get(Vector2i(floori(x), floori(z)), 30))
	# The smooth surface stands at 9.0, so the top solid metre is 8 (`VoxelBlockCatalog.surface_of`).
	func ground_at(_x: float, _z: float) -> float: return 9.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100, 0, 8)

## A flat dirt plain standing in for `VoxelSurface`. Only `height_at` and `block_at` are stubbed,
## the two reads the real surface answers from voxels; `top_block` is deliberately left to the
## real implementation, because a stub that returned a block id from it is what hid the field
## comparing a *height* against `GRASS`.
class PlainSurface extends VoxelSurface:
	const GROUND := 8
	## Vector3i -> block id, over a default world of `DIRT` up to `GROUND` and air above it.
	var blocks := {}
	## Columns dug one metre down: their surface metre is air and the ground sits a metre lower.
	var dug := {}

	func _init() -> void:
		samples = PlainSamples.new()

	## False stands for ground the voxel stream has not delivered yet.
	var covered := true

	func covers(_x: float, _z: float) -> bool:
		return covered

	func height_at(x: float, z: float) -> float:
		return float(GROUND if dug.has(Vector2i(floori(x), floori(z))) else GROUND + 1)

	func block_at(at: Vector3i) -> int:
		if blocks.has(at):
			return int(blocks[at])
		var top := GROUND - 1 if dug.has(Vector2i(at.x, at.z)) else GROUND
		if at.y > top:
			return VoxelBlockCatalog.AIR
		# The generated skin metre of a grass cover is meadow; everything under it is dirt.
		return VoxelBlockCatalog.GRASS if at.y == top else VoxelBlockCatalog.DIRT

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

## Drives frames until every tile in range is built from the current world. Tiles are read on
## worker threads and land over several frames, so neither a fixed frame count nor "the tile
## count stopped changing" means the field is done: a rebuild after `invalidate()` replaces tiles
## without changing their number.
func _settle() -> void:
	for _frame in 600:
		await wait_process_frames(1)
		if _field.settled():
			return
	fail_test("grass field did not settle")

func test_grass_metres_grow_blades() -> void:
	await _settle()
	# A 5 x 5 tile window around the camera: 25 tiles at 24 m each. Only the tiles in range are
	# asked for blades, and every one of them is flat grass here, so none may come back empty.
	assert_gt(_instances(), 0, "a plain of grass must draw blades")
	assert_gt(_field.tiles.size(), 0)

func test_no_blade_stands_over_something_that_is_not_grassland() -> void:
	# One column of each case next to the camera that must stay bare: a crop, a placed floor, a
	# harvested tuft, shallow water, and dirt under cropland and built-up cover.
	var g := PlainSurface.GROUND
	var samples := _surface.samples as PlainSamples
	_surface.blocks[Vector3i(20, g + 1, 20)] = VoxelBlockCatalog.CROP_WHEAT
	_surface.blocks[Vector3i(21, g, 20)] = VoxelBlockCatalog.BLOCK_FLOOR
	_surface.blocks[Vector3i(23, g + 1, 20)] = VoxelBlockCatalog.GRASS_TUFT
	_surface.blocks[Vector3i(24, g + 1, 20)] = VoxelBlockCatalog.WATER
	samples.classes[Vector2i(25, 20)] = 40
	samples.classes[Vector2i(26, 20)] = 50
	var bare := [Vector2i(20, 20), Vector2i(21, 20), Vector2i(23, 20), Vector2i(24, 20),
		Vector2i(25, 20), Vector2i(26, 20)]
	for column: Vector2i in bare:
		assert_false(_field.grows_blades(column.x, column.y, float(g + 1)), "bare %s" % str(column))
	assert_true(_field.grows_blades(22, 20, float(g + 1)), "plain grassland dirt grows blades")
	await _settle()
	for origin: Vector3 in _blade_origins():
		var column := Vector2i(floori(origin.x), floori(origin.z))
		assert_false(column in bare, "blade over %s" % str(column))

func test_digging_the_grass_away_removes_the_blades_over_it() -> void:
	await _settle()
	var before := _instances()
	assert_gt(before, 0)
	# Dig the top metre out of a whole 24 m tile's worth of columns: the field rebuilds when it
	# is told the world changed, and every blade over the dug columns has to go with the grass,
	# even though the metre now exposed is dirt as well.
	for z in range(12, 36):
		for x in range(12, 36):
			_surface.dug[Vector2i(x, z)] = true
	_field.invalidate()
	await _settle()
	var after := _instances()
	assert_lt(after, before, "blades over dug ground must not survive the rebuild")
	for origin: Vector3 in _blade_origins():
		var column := Vector2i(floori(origin.x), floori(origin.z))
		assert_false(_surface.dug.has(column), "blade survived over dug column %s" % str(column))

func test_a_tile_over_unstreamed_ground_is_built_once_the_ground_arrives() -> void:
	# Building it at once would cache an empty tile as "no grass here", and nothing would ask
	# again until the next edit. The field must wait for the ground instead.
	_surface.covered = false
	for _frame in 10:
		await wait_process_frames(1)
	assert_eq(_field.tiles.size(), 0, "no tile may be built over ground that is not streamed")
	_surface.covered = true
	await _settle()
	assert_gt(_instances(), 0, "the field fills in once the ground is streamed")

func test_a_rebuild_keeps_the_old_blades_until_the_new_ones_land() -> void:
	await _settle()
	var before := _field.tiles.size()
	_field.invalidate()
	await wait_process_frames(1)
	# The tiles are being re-read, but every one of them is still drawn meanwhile.
	assert_eq(_field.tiles.size(), before, "an edit must not blink the field")
	await _settle()

func test_an_edit_batch_rebuilds_only_the_tiles_it_touched() -> void:
	await _settle()
	var before := {}
	for key: Vector2i in _field.tiles:
		before[key] = _field.tiles[key]
	# One metre inside tile (1, 1), away from its west and north edges.
	_field.invalidate_at([Vector3i(30, 9, 30)])
	await _settle()
	for key: Vector2i in before:
		if key == Vector2i(1, 1):
			assert_ne(_field.tiles[key], before[key], "the touched tile must be read again")
		else:
			assert_eq(_field.tiles[key], before[key], "tile %s was not touched" % str(key))

func test_steady_edits_do_not_starve_a_tile() -> void:
	# Flowing water sends several batches a second. A tile edited again while its read is in
	# flight must still end up drawn from the latest world, not wait forever for a quiet moment.
	await _settle()
	for z in range(24, 48):
		for x in range(24, 48):
			_surface.dug[Vector2i(x, z)] = true
	for _frame in 6:
		_field.invalidate_at([Vector3i(30, 9, 30)])
		await wait_process_frames(1)
	await _settle()
	assert_eq(_field.count_for(Vector2i(1, 1)), 0, "every column of the dug tile is bare")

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

## The versioned overrides under `scripts/art/` exist so the grass path never parses the plugin's
## own resources, which reference their shaders by a hard-coded `uid://`. That is worth a test
## because the copies can silently rot: a plugin upgrade changes the scene, and a copy that still
## loads would keep drawing yesterday's singletons without anything failing.
const PluginScene := "res://addons/simplegrasstextured/singleton.tscn"
const CopyScene := "res://scripts/art/grass_singleton.tscn"
const PluginMaterial := "res://addons/simplegrasstextured/materials/grass.tres"
const CopyMaterial := "res://scripts/art/grass_material.tres"

func test_the_scene_copy_still_matches_the_plugin_it_stands_in_for() -> void:
	# Same node tree, by name and parent: the plugin's script is `@onready` on every one of these
	# paths, so a renamed node in a newer plugin must show up here as a failure, not as a null.
	var plugin := _node_paths(PluginScene)
	var copy := _node_paths(CopyScene)
	assert_gt(copy.size(), 0, "the copy must not be empty")
	assert_eq(copy, plugin, "copy drifted from %s; regenerate scripts/art/grass_singleton.tscn" % PluginScene)

## Node identities of a scene file, read as text so the check does not depend on instantiating a
## scene whose singletons want a live viewport.
func _node_paths(path: String) -> Array:
	var out: Array = []
	var text := FileAccess.get_file_as_string(path)
	for line: String in text.split("
"):
		if not line.begins_with("[node "):
			continue
		var name_start := line.find('name="') + 6
		if name_start < 6:
			continue
		var name := line.substr(name_start, line.find('"', name_start) - name_start)
		var parent := ""
		var parent_start := line.find('parent="')
		if parent_start >= 0:
			parent_start += 8
			parent = line.substr(parent_start, line.find('"', parent_start) - parent_start)
		out.append("%s/%s" % [parent, name])
	return out

func test_the_material_copy_references_its_shader_by_path() -> void:
	# The whole point of the copy. A `uid=` that creeps back in is the bug it was made to avoid.
	var text := FileAccess.get_file_as_string(CopyMaterial)
	assert_false(text.is_empty(), "copy material missing")
	var shader_line := ""
	for line: String in text.split("
"):
		if line.begins_with("[ext_resource") and line.contains(".gdshader"):
			shader_line = line
	assert_ne(shader_line, "", "copy must reference a shader")
	assert_false(shader_line.contains("uid="), "the copy must reference its shader by path only")
	assert_true(shader_line.contains("res://addons/simplegrasstextured/shaders/grass.gdshader"))

func test_installing_the_material_takes_over_the_plugin_path() -> void:
	# After the takeover the plugin's own `load()` of that path returns the versioned copy, which
	# is what keeps the stale file from being parsed at all.
	GrassFieldScript.install_material()
	assert_true(ResourceLoader.has_cached(PluginMaterial))
	var loaded := load(PluginMaterial) as ShaderMaterial
	assert_not_null(loaded, "plugin path must resolve to the copy once installed")
	assert_not_null(loaded.shader, "the copy must carry its shader")
