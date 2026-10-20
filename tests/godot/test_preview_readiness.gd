extends GutTest

func test_unloaded_preview_is_not_ready() -> void:
	var host := ShanghaiPreview.new()
	assert_false(host.local_mesh_ready(Vector3.ZERO))
	assert_true(host.inspect_target(Vector3.ZERO).has("error"))
	host.free()

func test_readiness_needs_streaming_and_a_known_column() -> void:
	# Neither half is enough on its own: outside the radius every read is air, and inside the
	# radius a block can still be awaiting generation. A host with no terrain fails both.
	var host := ShanghaiPreview.new()
	var state := PreviewReadiness.point_state(host, Vector3(1024, 0, 1024))
	assert_false(state.ready)
	assert_false(state.streamed)
	assert_false(state.column_known)
	host.free()

func test_neighborhood_is_bounded_and_deduplicated() -> void:
	var points := PreviewReadiness.neighborhood_positions(Vector3.ZERO, Vector2(100, 100))
	assert_gt(points.size(), 0)
	var seen := {}
	for point in points:
		assert_true(point.x >= 8 and point.y >= 8 and point.x <= 92 and point.y <= 92)
		assert_false(seen.has(point))
		seen[point] = true

func test_preview_extent_is_the_data_extent_not_a_render_extent() -> void:
	# The preview used to ask `GeographicTerrain.contains()`, which is a property of the
	# heightfield grid. The observer now asks the world data, and the answer must be the same
	# for the whole block: inside [0, extent) with a hard edge at the padded boundary.
	var samples := WorldSamples.new()
	samples.extent_m = Vector2(39, 31)
	var observer := PreviewObserver.new()
	observer.samples = samples
	assert_true(observer.inside(Vector3(32, 0, 24)))
	assert_false(observer.inside(Vector3(39, 0, 24)))
	assert_false(observer.inside(Vector3(-1, 0, 0)))
	observer.free()
