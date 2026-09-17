class_name TestPreviewReadiness
extends GutTest

func test_neighborhood_grid_covers_extended_area() -> void:
	var points := PreviewReadiness.neighborhood_positions(Vector3(500, 0, 500), Vector2(1000, 1000))
	assert_eq(points.size(), 81)
	assert_true(Vector2(372, 372) in points)
	assert_true(Vector2(628, 628) in points)
	assert_true(Vector2(500, 500) in points)

func test_neighborhood_clamps_and_deduplicates_at_corner() -> void:
	var points := PreviewReadiness.neighborhood_positions(Vector3(2, 0, 2), Vector2(1000, 1000))
	assert_eq(points.size(), 25)
	for point in points:
		assert_true(point.x >= 2 and point.y >= 2 and point.x <= 998 and point.y <= 998)

func test_loaded_but_hidden_mesh_is_not_ready() -> void:
	assert_false(PreviewReadiness.has_visible_mesh([{ "loaded": true, "meshed": true, "visual_active": false, "visible": false }]))

func test_active_empty_block_is_not_visible_water() -> void:
	assert_false(PreviewReadiness.has_visible_mesh([{ "loaded": true, "meshed": false, "visual_active": true, "visible": true }]))

func test_missing_fields_are_not_ready() -> void:
	assert_false(PreviewReadiness.has_visible_mesh([]))
	assert_false(PreviewReadiness.has_visible_mesh([{ "loaded": true }]))

func test_coarse_parent_cannot_satisfy_near_target() -> void:
	var coarse := [{ "lod": 5, "loaded": true, "meshed": true, "visual_active": true, "visible": true }]
	assert_false(PreviewReadiness.has_visible_mesh(coarse, 1))
	assert_false(PreviewReadiness.has_visible_mesh(coarse, 3))

func test_surface_near_y_boundary_checks_both_blocks() -> void:
	var terrain := VoxelLodTerrain.new()
	terrain.lod_count = 4
	var size := float(terrain.get_mesh_block_size())
	var state := PreviewReadiness.point_state(terrain, Vector3(2, size + 0.033, 2), 1)
	var y_blocks: Array[int] = []
	for block in state.lod_states:
		if block.lod == 0:
			y_blocks.append(int(block.block[1]))
	assert_eq(y_blocks, [0, 1])
	assert_false(state.ready)
	terrain.free()

func test_non_boundary_query_does_not_duplicate_blocks() -> void:
	var terrain := VoxelLodTerrain.new()
	terrain.lod_count = 4
	var state := PreviewReadiness.point_state(terrain, Vector3(2, 7, 2), 1)
	assert_eq(state.lod_states.size(), 4)
	terrain.free()

func test_visible_coarse_lod_is_accepted_without_lod_zero() -> void:
	assert_true(PreviewReadiness.has_visible_mesh([
		{ "lod": 0, "loaded": false },
		{ "lod": 3, "loaded": true, "meshed": true, "visual_active": true, "visible": true }
	]))
