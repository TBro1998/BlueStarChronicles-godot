extends GutTest
const Dialog = preload("res://scripts/world/travel_dialog.gd")

func test_destination_dialog_keeps_source_and_rejects_same_block() -> void:
	var session := LifecycleSession.new()
	session.world = {"block_id": "grid-v1/6029/2424"}
	var dialog := Dialog.new()
	dialog.session = session
	add_child(dialog)
	await get_tree().process_frame
	await get_tree().process_frame
	assert_lte(dialog.size.y, 500, "wrapping labels must not push confirmation off screen")
	assert_lte(dialog.get_ok_button().position.y + dialog.get_ok_button().size.y, float(dialog.size.y))
	dialog.longitude.value = 121.475
	dialog.latitude.value = 31.225
	dialog._prepare()
	assert_false(dialog.preparing)
	assert_false(dialog.get_ok_button().disabled)
	assert_true(dialog.status.text.contains("当前区块"))
	assert_false(session.leave_pending)
	assert_eq(session.world.block_id, "grid-v1/6029/2424")
	dialog.free()
	session.free()
