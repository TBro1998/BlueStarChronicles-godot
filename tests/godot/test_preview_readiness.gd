extends GutTest

func test_unloaded_preview_is_not_ready() -> void:
	var host := ShanghaiPreview.new()
	assert_false(host.local_mesh_ready(Vector3.ZERO))
	assert_true(host.inspect_target(Vector3.ZERO).has("error"))
	host.free()

func test_neighborhood_is_bounded_and_deduplicated() -> void:
	var points := PreviewReadiness.neighborhood_positions(Vector3.ZERO, Vector2(100, 100))
	assert_gt(points.size(), 0)
	var seen := {}
	for point in points:
		assert_true(point.x >= 8 and point.y >= 8 and point.x <= 92 and point.y <= 92)
		assert_false(seen.has(point))
		seen[point] = true

func test_heightfield_boundary_does_not_expand_to_regions() -> void:
	var grid := GeographicTerrain.new()
	grid.size = Vector2i(10, 8)
	grid.extent = Vector2(39, 31)
	assert_true(grid.contains(Vector3(32, 0, 24)))
	assert_false(grid.contains(Vector3(36, 0, 24)))
	assert_false(grid.contains(Vector3(-1, 0, 0)))
