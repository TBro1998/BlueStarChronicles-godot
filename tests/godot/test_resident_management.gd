extends GutTest
const Presentation = preload("res://scripts/network/online_residents.gd")
const Modes = preload("res://scripts/player/play_mode_state.gd")
const Controller = preload("res://scripts/player/top_down_controller.gd")

func _view() -> Dictionary:
	return {"sequence": 1, "checkpoint": 8, "task_revision": 2, "can_assign": true,
		"inventory": {"scrap": 4}, "delivered": 4, "resources": {"scrap": 20}, "batch_stock": 6,
		"source": Vector3.ZERO, "depot": Vector3(10, 0, 0), "units": {
			"a": {"position": Vector3(2, 0, 0), "cargo": 1, "activity": "carrying", "work": "gather_scrap"},
			"b": {"position": Vector3(4, 0, 0), "cargo": 0, "activity": "idle", "work": null},
			"c": {"position": Vector3(6, 0, 0), "cargo": 0, "activity": "idle", "work": null}}}

func _panel():
	var panel = Presentation.new()
	add_child_autofree(panel)
	panel.set_process(false)
	panel.update_view(_view())
	return panel

func test_world_labels_only_show_selected_resident_and_keep_full_id_in_details() -> void:
	var panel = _panel()
	assert_true(panel.visuals.a.caption.visible)
	assert_false(panel.visuals.b.caption.visible)
	assert_string_contains(panel.visuals.a.caption.text, "居民 1")
	panel.select_resident("b")
	assert_false(panel.visuals.a.caption.visible)
	assert_true(panel.visuals.b.caption.visible)
	assert_string_contains(panel.detail.text, "b ·")
	panel.set_mode_visible(false)
	for id in panel.visuals: assert_false(panel.visuals[id].caption.visible)

func test_selection_survives_reordered_snapshots_and_removal() -> void:
	var panel = _panel()
	panel.select_resident("b")
	panel.observing = true
	var view := _view()
	var b: Dictionary = view.units.b
	view.units.erase("b")
	view.units.b = b
	panel.update_view(view)
	assert_eq(panel.selected_id, "b")
	assert_eq(panel.focus_point(), Vector3(4, 0, 0))
	assert_true(panel.visuals.b.selection.visible)
	view.units.erase("b")
	panel.update_view(view)
	assert_eq(panel.selected_id, "a")
	assert_false(panel.observing)
	assert_false(panel.visuals.has("b"))
	view.units.clear()
	panel.update_view(view)
	assert_eq(panel.selected_id, "")
	assert_true(panel.selector.disabled)
	assert_true(panel.gather.disabled)
	assert_null(panel.focus_point())

func test_readonly_stale_and_disconnect_guard_actual_signal_path() -> void:
	var panel = _panel()
	watch_signals(panel)
	var view := _view()
	view.can_assign = false
	panel.update_view(view)
	panel._send("idle")
	assert_string_contains(panel.access_status(), "只读")
	assert_signal_not_emitted(panel, "task_requested")
	view.can_assign = true
	panel.update_view(view)
	panel.received_at -= 3001
	panel._send("idle")
	assert_string_contains(panel.access_status(), "过期")
	assert_signal_not_emitted(panel, "task_requested")
	panel.update_view(view)
	panel.connected = false
	panel._send("idle")
	assert_signal_not_emitted(panel, "task_requested")
	panel.connected = true
	panel._send("idle")
	assert_signal_emitted_with_parameters(panel, "task_requested", ["a", "idle"])

func test_pending_and_ack_wait_for_authoritative_task_revision() -> void:
	var panel = _panel()
	panel.pending("one", 2)
	assert_false(panel.can_request("idle"))
	panel.result("old", "")
	assert_eq(panel.pending_id, "one")
	panel.result("one", "")
	assert_false(panel.can_request("idle"), "Reliable ack may precede unreliable view")
	panel.update_view(_view())
	assert_false(panel.can_request("idle"))
	var view := _view()
	view.task_revision = 3
	view.units.a.work = null
	panel.update_view(view)
	assert_true(panel.can_request("gather_scrap"))
	assert_false(panel.can_request("idle"))
	assert_eq(panel.latest.units.a.cargo, 1, "UI cannot discard carried goods")

func test_new_view_before_ack_and_error_and_timeout() -> void:
	var panel = _panel()
	panel.pending("one", 2)
	var view := _view()
	view.task_revision = 3
	view.units.a.work = null
	panel.update_view(view)
	panel.result("one", "")
	assert_true(panel.can_request("gather_scrap"))
	panel.pending("two", 3)
	panel.result("two", "task_revision_conflict")
	assert_string_contains(panel.feedback.text, "已被修改")
	assert_true(panel.can_request("gather_scrap"))
	panel.pending("three", 3)
	panel.pending_since -= 10001
	panel._process(0)
	assert_string_contains(panel.feedback.text, "结果未知")
	assert_eq(panel.pending_id, "")
	panel.result("three", "")
	assert_string_contains(panel.feedback.text, "结果未知")

func test_modes_preserve_selection_pending_and_do_not_submit_or_mutate() -> void:
	var panel = _panel()
	var rig = Controller.new()
	var camera := Camera3D.new()
	add_child_autofree(camera)
	rig.camera = camera
	add_child_autofree(rig)
	rig.set_physics_process(false)
	rig.attach_management(panel)
	panel.select_resident("b")
	panel.pending("one", 2)
	var original: Dictionary = panel.latest.duplicate(true)
	watch_signals(panel)
	for mode in [Modes.Mode.MANAGE, Modes.Mode.BUILD, Modes.Mode.ACTION, Modes.Mode.MANAGE]:
		rig.state.set_mode(mode)
	assert_eq(panel.pending_id, "one")
	assert_eq(panel.selected_id, "b")
	assert_eq(panel.latest, original)
	assert_signal_not_emitted(panel, "task_requested")
	assert_true(panel.panel.visible)

func test_batch_status_and_view_are_readonly() -> void:
	var panel = _panel()
	assert_eq(panel.batch_status(), "本批可领取")
	var view := _view()
	view.batch_stock = 0
	panel.update_view(view)
	assert_eq(panel.batch_status(), "本批交付中")
	view.units.a.cargo = 0
	view.units.a.activity = "waiting_batch"
	panel.update_view(view)
	assert_eq(panel.batch_status(), "等待权威补充下一批")
	view.units.a.work = null
	panel.update_view(view)
	assert_string_contains(panel.batch_status(), "已暂停")
	view.resources.scrap = 0
	panel.update_view(view)
	assert_eq(panel.batch_status(), "区块资源已耗尽")
	panel.latest.inventory.scrap = 999
	assert_eq(view.inventory.scrap, 4, "Presentation owns a copy, never the session snapshot")
