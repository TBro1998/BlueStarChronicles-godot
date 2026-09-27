extends GutTest
const Art = preload("res://scripts/art/vegetation_art.gd")
const Vegetation = preload("res://scripts/world/land_cover_vegetation.gd")
const Resources = preload("res://scripts/world/harvest_resources.gd")
# Cache upstream material outside test execution (its stale UID falls back to path).
const GrassMaterial = preload("res://addons/simplegrasstextured/materials/grass.tres")

class FlatSamples extends WorldSamples:
	var cover := 10
	func _init() -> void:
		block_id = "vegetation-art-test"
		extent_m = Vector2(512, 512)
	func class_at(_x: float, _z: float) -> int: return cover
	func ground_at(_x: float, _z: float) -> float: return 3.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100, 0, 3)

func test_all_assets_have_ground_origin_vertex_colours_and_correct_scale():
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(Art.ROOT + "manifest.json"))
	assert_eq(Art.ASSETS.size(), manifest.assets.size())
	for id in Art.ASSETS:
		var parts := Art.parts(id)
		assert_eq(parts.size(), manifest.assets[id].parts.size(), id)
		var bounds := AABB()
		var first := true
		for part in parts:
			var mesh: Mesh = parts[part]
			assert_eq(mesh.get_surface_count(), 1, id + ": single draw surface")
			var arrays := mesh.surface_get_arrays(0)
			assert_gt(arrays[Mesh.ARRAY_COLOR].size(), 0, id)
			var mat := mesh.surface_get_material(0) as StandardMaterial3D
			assert_true(mat.vertex_color_use_as_albedo, id)
			bounds = mesh.get_aabb() if first else bounds.merge(mesh.get_aabb())
			first = false
		var spec: Dictionary = manifest.assets[id].bounds_blender
		assert_almost_eq(bounds.position.y, float(spec.min[2]), 0.002, id)
		assert_almost_eq(bounds.size.y, float(spec.max[2]) - float(spec.min[2]), 0.002, id)
		assert_almost_eq(bounds.size.x, float(spec.max[0]) - float(spec.min[0]), 0.002, id)
		assert_almost_eq(bounds.size.z, float(spec.max[1]) - float(spec.min[1]), 0.002, id)
		assert_almost_eq(bounds.position.y, 0.0, 0.02, id + ": on ground")
		if id.ends_with("_lod"):
			var high_count := 0
			var low_count := 0
			for p in manifest.assets[id].parts.values(): low_count += int(p.triangles)
			for p in manifest.assets[id.trim_suffix("_lod")].parts.values(): high_count += int(p.triangles)
			assert_lt(low_count, high_count, id)

func test_variants_deterministic_and_cached():
	var variants := {}
	for x in 30:
		var key := Vector2i(x, 3)
		var id := Art.tree_for_tile("test", key)
		assert_eq(id, Art.tree_for_tile("test", key))
		variants[id] = true
	assert_eq(variants.size(), 3)
	assert_same(Art.parts("wheat").crop, Art.parts("wheat").crop)

func test_ground_placement_lod_and_harvest_survive_tile_reload():
	# MultiMesh transform readback needs a real renderer; headless uses Dummy.
	if DisplayServer.get_name() == "headless":
		pending("Run with a real renderer for MultiMesh transform readback")
		return
	var samples := FlatSamples.new()
	var plants := Vegetation.new()
	plants.samples = samples
	plants.center = Vector3(60, 3, 60)
	add_child_autofree(plants)
	plants.set_process(false)
	var key := Vector2i(2, 2)
	var tile := plants._tile(key)
	plants.tiles[key] = tile
	var entries: Dictionary = tile.get_meta("resources")
	var expected := Resources.tile(samples, key)
	assert_eq(entries.size(), expected.size())
	for id in expected:
		assert_eq(entries[id].position, expected[id].position)
	var id: String = entries.keys()[0]
	var entry: Dictionary = entries[id]
	var index: int = entry.index
	var before: Transform3D = tile.get_node("trunk").multimesh.get_instance_transform(index)
	assert_almost_eq(before.origin.y, 3.0, .001)
	plants.apply_harvest({id: 2})
	assert_eq(tile.get_node("trunk").multimesh.get_instance_transform(index), before)
	plants.apply_harvest({id: 3})
	assert_eq(tile.get_node("trunk").multimesh.get_instance_transform(index).basis, Basis.IDENTITY.scaled(Vector3.ZERO))
	assert_true(tile.get_node("stump").multimesh.get_instance_transform(index).basis.is_equal_approx(entry.basis))
	assert_almost_eq(tile.get_node("stump").multimesh.get_instance_transform(index).origin.y, 3.0, .001)
	plants.center = Vector3(240, 3, 240)
	plants._update_tree_lod(tile)
	assert_true(tile.get_meta("tree_low"))
	assert_same(tile.get_node("crown").multimesh.mesh, Art.parts(tile.get_meta("tree_asset") + "_lod").crown)
	assert_eq(tile.get_node("trunk").multimesh.get_instance_transform(index).basis, Basis.IDENTITY.scaled(Vector3.ZERO))
	tile.free()
	tile = plants._tile(key)
	plants.tiles[key] = tile
	assert_true(tile.get_node("stump").multimesh.get_instance_transform(index).basis.is_equal_approx(entry.basis))
	plants.center = Vector3(60, 3, 60)
	plants._update_tree_lod(tile)
	assert_false(tile.get_meta("tree_low"))

func test_crop_lod_keeps_resource_ids_and_harvest_state():
	if DisplayServer.get_name() == "headless":
		pending("Run with a real renderer for MultiMesh transform readback")
		return
	var plants := Vegetation.new()
	var samples := FlatSamples.new()
	samples.cover = 40
	plants.samples = samples
	plants.center = Vector3(60, 3, 60)
	add_child_autofree(plants)
	plants.set_process(false)
	var key := Vector2i(2, 2)
	var tile := plants._tile(key)
	plants.tiles[key] = tile
	var entries: Dictionary = tile.get_meta("resources")
	var expected := Resources.tile(samples, key)
	assert_eq(entries.size(), expected.size())
	var crop_id := ""
	for id in expected:
		assert_eq(entries[id].position, expected[id].position)
		if entries[id].kind == "crop": crop_id = id
	var entry: Dictionary = entries[crop_id]
	plants.apply_harvest({crop_id: 1})
	plants.center = Vector3(240, 3, 240)
	plants._update_tree_lod(tile)
	assert_true(tile.get_meta("crop_low"))
	assert_same(tile.get_node("crop").multimesh.mesh, Art.parts("wheat_lod").crop)
	assert_eq(tile.get_node("crop").multimesh.get_instance_transform(entry.index).basis, Basis.IDENTITY.scaled(Vector3.ZERO))
