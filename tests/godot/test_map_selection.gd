class_name TestMapSelection
extends GutTest

const Geo = preload("res://scripts/map/map_coordinates.gd")
const Selection = preload("res://scripts/map/map_selection.gd")
const MapCanvas = preload("res://scripts/map/osm_map.gd")

func test_imagery_provider_uses_row_column_order_and_separate_cache() -> void:
	var map := MapCanvas.new()
	map._offline = true
	add_child_autofree(map)
	assert_eq(map._tile_url(Vector3i(3, 6, 3)), "https://server.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/3/3/6")
	assert_eq(MapCanvas.CACHE, "user://imagery_tiles/")
	assert_eq(map.zoom, 3)

func test_imagery_overzoom_uses_parent_tiles_and_wraps_longitude() -> void:
	var map := MapCanvas.new()
	map._offline = true
	add_child_autofree(map)
	map.set_zoom(0)
	assert_eq(map._source_tile(-1, 0), Vector3i(0, 0, 0))
	map.set_zoom(8)
	assert_eq(map._source_tile(6, 3), Vector3i(8, 6, 3))
	map.set_zoom(9)
	assert_eq(map._source_tile(12, 6), Vector3i(8, 6, 3))
	assert_eq(map._tile_key(12, 6), map._tile_key(13, 7))
	assert_eq(map._source_tile(-1, 0), Vector3i(8, 255, 0))
	assert_eq(map._source_tile(1 << 9, 0), Vector3i(8, 0, 0))

func test_zoom_eviction_keeps_neighbor_levels_as_placeholders() -> void:
	var map := MapCanvas.new()
	map._offline = true
	add_child_autofree(map)
	map.size = Vector2(512, 512)
	map.set_zoom(4)
	var cell := Vector2i(Geo.project(map.center, 4) / 256.0)
	var texture := ImageTexture.create_from_image(Image.create(1, 1, false, Image.FORMAT_RGB8))
	var parent: String = map._key(Vector3i(3, cell.x >> 1, cell.y >> 1))
	var grandchild: String = map._key(Vector3i(6, cell.x * 4 + 3, cell.y * 4 + 1))
	var unrelated: String = map._key(Vector3i(7, 0, 0))
	for key in [parent, grandchild, unrelated]:
		map._textures[key] = texture
	for i in 200:
		map._textures["filler_%d" % i] = texture
	map._refresh_tiles()
	assert_true(map._textures.has(parent))
	assert_true(map._textures.has(grandchild))
	assert_false(map._textures.has(unrelated))
	assert_false(map._textures.has("filler_0"))

func test_loading_radar_delays_then_fades_out_after_arrival() -> void:
	var map := MapCanvas.new()
	map._offline = true
	add_child_autofree(map)
	var image := Image.create(1, 1, false, Image.FORMAT_RGB8)
	# 缓存命中：延迟内到位，不出现也不残留扫描。
	map._radar_onset["3_1_1"] = Time.get_ticks_msec()
	map._store_texture("3_1_1", image)
	assert_eq(map._radar_progress("3_1_1", Time.get_ticks_msec()), 0.0)
	# 真正在下载：过了延迟后扫描完全显现，到达后从当前强度淡出。
	var now := Time.get_ticks_msec()
	map._radar_onset["4_2_2"] = now - 2000
	assert_eq(map._radar_progress("4_2_2", now), 1.0)
	assert_eq(map._radar_progress("4_9_9", now), 0.0)
	map._store_texture("4_2_2", image)
	var leave: Array = map._radar_leave["4_2_2"]
	assert_almost_eq(map._radar_progress("4_2_2", int(leave[0]) + 160), 0.5, 0.01)
	assert_eq(map._radar_progress("4_2_2", int(leave[0]) + 400), 0.0)
	assert_false(map._radar_leave.has("4_2_2"))

func test_shanghai_matches_server_grid() -> void:
	var block := Geo.block_at(121.475, 31.225)
	assert_eq(block.block_id, "grid-v1/3014/1212")
	assert_almost_eq(block.bbox[0], 121.4, 0.000001)
	assert_almost_eq(block.bbox[3], 31.3, 0.000001)
	assert_true(block.covered)

func test_exact_boundaries_and_longitude_wrapping() -> void:
	assert_eq(Geo.block_at(121.4, 31.2).block_id, "grid-v1/3014/1212")
	assert_eq(Geo.block_at(121.399999, 31.199999).block_id, "grid-v1/3013/1211")
	assert_eq(Geo.block_at(180, 0).block_id, "grid-v1/0/900")
	assert_eq(Geo.block_at(-540, 0).block_id, "grid-v1/0/900")
	assert_eq(Geo.block_at(540, 0).block_id, "grid-v1/0/900")

func test_coverage_and_invalid_coordinates() -> void:
	assert_true(Geo.block_at(0, -60).covered)
	assert_false(Geo.block_at(0, -60.001).covered)
	assert_true(Geo.block_at(0, 82.699).covered)
	assert_false(Geo.block_at(0, 82.7).covered)
	assert_true(Geo.block_at(0, 90).is_empty())
	assert_true(Geo.block_at(INF, 0).is_empty())

func test_mercator_round_trip() -> void:
	for level in [3, 12, 17]:
		for point in [Vector2(121.475, 31.225), Vector2(-179.9, -59.99), Vector2(0, 82.7)]:
			var result := Geo.unproject(Geo.project(point, level), level)
			assert_almost_eq(result.x, point.x, 0.0001)
			assert_almost_eq(result.y, point.y, 0.0001)

func test_zoom_keeps_anchor_location_and_clamps() -> void:
	var map := MapCanvas.new()
	map._offline = true
	add_child_autofree(map)
	map.size = Vector2(800, 600)
	var anchor := Vector2(610, 170)
	var before := Geo.unproject(Geo.project(map.center, map.zoom) + anchor - map.size / 2, map.zoom)
	map.set_zoom(9, anchor)
	var after := Geo.unproject(Geo.project(map.center, map.zoom) + anchor - map.size / 2, map.zoom)
	assert_almost_eq(before.x, after.x, 0.0001)
	assert_almost_eq(before.y, after.y, 0.0001)
	map.set_zoom(99)
	assert_eq(map.zoom, MapCanvas.MAX_ZOOM)
	map.set_zoom(-10)
	assert_eq(map.zoom, 0)

func test_selection_controls_and_responsive_layout() -> void:
	var ui := Selection.new()
	add_child_autofree(ui)
	ui.map._offline = true
	assert_true(ui._confirm.disabled)
	ui.map.select_at(Vector2(121.475, 31.225))
	assert_eq(ui.selected_block.block_id, "grid-v1/3014/1212")
	assert_false(ui._confirm.disabled)
	ui.map.select_at(Vector2(0, 84))
	assert_true(ui._confirm.disabled)
	ui._clear_selection()
	assert_true(ui.selected_block.is_empty())
	assert_true(ui.map.selected.is_empty())
	assert_true(ui._confirm.disabled)
	ui.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	ui.size = Vector2(390, 844)
	ui._layout()
	assert_true(ui._body.vertical)
	ui.size = Vector2(1280, 720)
	ui._layout()
	assert_false(ui._body.vertical)
