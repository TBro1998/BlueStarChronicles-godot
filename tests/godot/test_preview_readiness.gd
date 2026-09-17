class_name TestPreviewReadiness
extends GutTest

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

func test_visible_coarse_lod_is_accepted_without_lod_zero() -> void:
	assert_true(PreviewReadiness.has_visible_mesh([
		{ "lod": 0, "loaded": false },
		{ "lod": 3, "loaded": true, "meshed": true, "visual_active": true, "visible": true }
	]))
