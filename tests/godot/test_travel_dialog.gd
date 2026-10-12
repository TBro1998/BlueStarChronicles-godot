extends GutTest
const Selection = preload("res://scripts/map/map_selection.gd")

## The M-key overlay replaced the coordinate dialog: travel is now chosen on the
## same strategic map, and it must never treat the current block as a destination.
func test_travel_overlay_centres_on_the_live_block_and_rejects_it() -> void:
	var overlay := Selection.travel_overlay("grid-v1/3014/1212")
	add_child_autofree(overlay)
	await get_tree().process_frame
	overlay.map._offline = true
	assert_eq(overlay.mode, Selection.MODE_TRAVEL)
	assert_eq(overlay.selected_block.block_id, "grid-v1/3014/1212")
	assert_true(overlay._confirm.disabled, "The block you already stand in is not a destination")
	assert_string_contains(overlay._confirm.text, "选择其他区块")

func test_travel_overlay_accepts_a_different_covered_block() -> void:
	var overlay := Selection.travel_overlay("grid-v1/3014/1212")
	add_child_autofree(overlay)
	await get_tree().process_frame
	overlay.map._offline = true
	overlay.map.select_at(Vector2(121.075, 31.225))
	assert_eq(overlay.selected_block.block_id, "grid-v1/3010/1212")
	assert_false(overlay._confirm.disabled)
	assert_string_contains(overlay._confirm.text, "前往")

## One click only selects; departure needs the explicit confirmation, so a stray
## tap can never move a player between blocks.
func test_travel_overlay_requires_a_second_confirmation() -> void:
	var overlay := Selection.travel_overlay("grid-v1/3014/1212")
	add_child_autofree(overlay)
	await get_tree().process_frame
	overlay.map._offline = true
	var confirmed: Array = []
	overlay.travel_confirmed.connect(func(target: Dictionary, _selection: Dictionary): confirmed.append(target))
	overlay.map.select_at(Vector2(121.075, 31.225))
	assert_true(confirmed.is_empty(), "Selecting a block must not begin travel")
	overlay._confirm_selection()
	assert_eq(confirmed.size(), 1)
	assert_eq(confirmed[0].block_id, "grid-v1/3010/1212")

func test_travel_overlay_cancel_reports_without_a_destination() -> void:
	var overlay := Selection.travel_overlay("grid-v1/3014/1212")
	add_child_autofree(overlay)
	await get_tree().process_frame
	var cancelled: Array = []
	overlay.travel_cancelled.connect(func(): cancelled.append(true))
	overlay._cancel_travel()
	assert_eq(cancelled.size(), 1)

func test_block_selection_parses_only_project_block_ids() -> void:
	assert_eq(Selection.block_selection("grid-v1/3014/1212").block_id, "grid-v1/3014/1212")
	assert_eq(Selection.block_selection("grid-v1/3008/1214").block_id, "grid-v1/3008/1214")
	assert_true(Selection.block_selection("invalid").is_empty())
	assert_true(Selection.block_selection("grid-v2/3014/1212").is_empty())
	assert_true(Selection.block_selection("grid-v1/a/b").is_empty())
