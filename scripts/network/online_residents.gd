extends Node3D
## Presentation only. No production clock, stock arithmetic, reservations or AI.
signal task_requested(resident: String, work: String)
const Budget = preload("res://scripts/world/presentation_budget.gd")
const Art = preload("res://scripts/art/batch_01.gd")
const INK := Color("172c3d")
const PAPER := Color("edf3ef")
const RESIDENT := Color("55c2d1")
const CARGO := Color("e4ae54")
var latest: Dictionary = {}
var visuals: Dictionary = {}
var selector: OptionButton
var inventory_label: Label
var detail: Label
var feedback: Label
var gather: Button
var stop: Button
var pending_id := ""
var pending_since := 0
var received_at := 0
var observing := false
var connected := true
var display_font: SystemFont
var observe_button: Button
var source_marker: Node3D
var depot_marker: Node3D
var panel: PanelContainer
var access_label: Label
var scroll: ScrollContainer
var selected_id := ""
var mode_visible := true
var pending_revision := -1
var awaiting_revision := -1
const FRESH_MSEC := 3000
const REQUEST_MSEC := 10000

func set_mode_visible(value: bool) -> void:
	mode_visible = value
	if panel != null: panel.visible = value
	if not value: observing = false
	_refresh()

func _ready() -> void:
	display_font = SystemFont.new()
	display_font.font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	var layer := CanvasLayer.new()
	add_child(layer)
	panel = PanelContainer.new()
	panel.visible = mode_visible
	var style := StyleBoxFlat.new()
	style.bg_color = INK
	style.content_margin_left = 18
	style.content_margin_right = 18
	style.content_margin_top = 16
	style.content_margin_bottom = 16
	style.border_width_left = 3
	style.border_color = RESIDENT
	panel.add_theme_stylebox_override("panel", style)
	panel.add_theme_font_override("font", display_font)
	panel.add_theme_color_override("font_color", PAPER)
	panel.add_theme_font_size_override("font_size", 16)
	layer.add_child(panel)
	scroll = ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation", 12)
	scroll.add_child(rows)
	var title := Label.new()
	title.text = "居民 · 现场生产"
	title.add_theme_font_size_override("font_size", 22)
	rows.add_child(title)
	access_label = Label.new()
	rows.add_child(access_label)
	inventory_label = Label.new()
	rows.add_child(inventory_label)
	selector = OptionButton.new()
	selector.custom_minimum_size.y = 44
	selector.fit_to_longest_item = false
	selector.clip_text = true
	selector.item_selected.connect(func(index: int): select_resident(str(selector.get_item_metadata(index))))
	rows.add_child(selector)
	detail = Label.new()
	rows.add_child(detail)
	gather = _button(rows, "分配采集废料", func(): _send("gather_scrap"))
	stop = _button(rows, "停止采集（先交付手中物资）", func(): _send("idle"))
	observe_button = _button(rows, "定位 / 观察居民", func():
		observing = not observing
		_refresh())
	feedback = Label.new()
	feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	feedback.custom_minimum_size.x = 292
	feedback.text = "选择居民可定位；自动劳动由服务器推进。"
	rows.add_child(feedback)
	for text_label in [access_label, inventory_label, detail]:
		text_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	get_viewport().size_changed.connect(_layout_panel)
	_layout_panel()
	if get_parent() is LifecycleSession:
		add_child(load("res://scripts/network/industry_presentation.gd").new())
	_refresh()

func _layout_panel() -> void:
	var viewport := get_viewport().get_visible_rect().size
	var width := minf(420, viewport.x - 48)
	panel.position = Vector2(viewport.x - width - 24, 24)
	panel.size = Vector2(width, maxf(180, viewport.y - 48))

func _button(parent: Node, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 44
	button.pressed.connect(action)
	parent.add_child(button)
	return button

func _mesh(parent: Node3D, shape: Mesh, color: Color, at: Vector3) -> MeshInstance3D:
	var mesh := MeshInstance3D.new()
	mesh.mesh = shape
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	mesh.material_override = material
	mesh.position = at
	parent.add_child(mesh)
	return mesh

func _marker(text: String, color: Color) -> Node3D:
	var root := Node3D.new()
	add_child(root)
	Art.prop("scrap_medium" if color == CARGO else "delivery_point", root)
	var caption := Label3D.new()
	caption.text = text
	caption.position.y = 2.3
	caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	caption.font_size = 56
	caption.font = display_font
	caption.no_depth_test = true
	caption.outline_size = 12
	caption.pixel_size = 0.008
	Budget.detail(caption, Budget.LABEL_END)
	root.add_child(caption)
	return root

func update_view(view: Dictionary) -> void:
	latest = view.duplicate(true)
	received_at = Time.get_ticks_msec()
	if int(latest.get("task_revision", -1)) >= awaiting_revision: awaiting_revision = -1
	for id in visuals.keys():
		if not view.units.has(id):
			visuals[id].root.queue_free()
			visuals.erase(id)
	var ids: Array = view.units.keys()
	ids.sort()
	if not view.units.has(selected_id):
		selected_id = str(ids[0]) if not ids.is_empty() else ""
		observing = false
	if selector != null:
		var listed: Array = []
		for index in selector.item_count: listed.append(selector.get_item_metadata(index))
		if listed != ids:
			selector.clear()
			for id in ids:
				selector.add_item(str(id))
				selector.set_item_metadata(selector.item_count - 1, id)
		for index in ids.size():
			var id: String = str(ids[index])
			selector.set_item_text(index, "%s · %s" % [id, _activity(view.units[id].activity)])
			if id == selected_id: selector.select(index)
	if source_marker == null:
		source_marker = _marker("废料采集点", CARGO)
		depot_marker = _marker("交付仓库", RESIDENT)
	source_marker.position = view.source
	depot_marker.position = view.depot
	for id in view.units:
		var state: Dictionary = view.units[id]
		if not visuals.has(id):
			var root := Node3D.new()
			add_child(root)
			root.position = state.position
			var capsule := CapsuleMesh.new()
			capsule.radius = 0.38
			capsule.height = 1.8
			var near := _mesh(root, capsule, RESIDENT, Vector3(0, 0.9, 0))
			Budget.resident(root, near)
			# Retain the existing cheap far silhouette, replace only near presentation.
			near.visible = false
			var model := Art.actor(Art.resident_id(str(id)), root)
			model.set_detail_distance(36.0)
			var cargo := Art.prop("crate_raw", model, Vector3(0, 0.85, -0.48))
			cargo.scale = Vector3.ONE * 0.8
			Budget.detail(cargo)
			var caption := Label3D.new()
			caption.position.y = 2.3
			caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			caption.font_size = 48
			caption.font = display_font
			caption.no_depth_test = true
			caption.outline_size = 10
			caption.pixel_size = 0.008
			Budget.detail(caption, Budget.LABEL_END)
			root.add_child(caption)
			var ring := TorusMesh.new()
			ring.inner_radius = 0.65
			ring.outer_radius = 0.78
			var selection := _mesh(root, ring, PAPER, Vector3(0, 0.12, 0))
			visuals[id] = {"root": root, "cargo": cargo, "caption": caption, "selection": selection, "model": model, "cargo_count": int(state.cargo)}
		var previous_cargo := int(visuals[id].cargo_count)
		if previous_cargo == 0 and int(state.cargo) > 0: visuals[id].model.one_shot("pickup")
		elif previous_cargo > 0 and int(state.cargo) == 0: visuals[id].model.one_shot("putdown")
		visuals[id].cargo_count = int(state.cargo)
		visuals[id].cargo.visible = int(state.cargo) > 0
		# Keep full stable IDs in the management details, not overlapping world labels.
		visuals[id].caption.text = "居民 %d · %s" % [ids.find(id) + 1, _activity(state.activity)]
	_refresh()

func _activity(value: String) -> String:
	return {"processing": "加工与搬运", "danger_paused": "危险 · 原地避险", "idle": "已暂停 / 待命", "waiting_batch": "本批已完 · 等待补充", "resource_exhausted": "区块废料资源已耗尽", "carrying": "搬运 → 仓库", "gathering": "前往采集", "exhausted": "本批物资已采完", "driving": "驾驶载具"}.get(value, value)

func select_resident(id: String) -> void:
	if not latest.get("units", {}).has(id): return
	selected_id = id
	_refresh()

func access_status() -> String:
	if not connected: return "连接已中断 · 暂不可操作"
	if latest.is_empty(): return "等待居民状态…"
	if Time.get_ticks_msec() - received_at > FRESH_MSEC: return "状态已过期 · 等待重新同步"
	if not latest.get("can_assign", false): return "当前无可管理据点 · 只读（可选择与定位）"
	if not pending_id.is_empty(): return "请求中…"
	if awaiting_revision >= 0: return "已确认，等待任务状态同步"
	return "可管理自己的居民"

func can_request(work: String) -> bool:
	if not connected or latest.is_empty() or not pending_id.is_empty() or awaiting_revision >= 0: return false
	if Time.get_ticks_msec() - received_at > FRESH_MSEC or not latest.get("can_assign", false): return false
	if latest.has("campaign") and latest.get("resident_owners", {}).get(selected_id) != latest.get("actor"): return false
	var unit: Dictionary = latest.get("units", {}).get(selected_id, {})
	if unit.is_empty(): return false
	return (work == "gather_scrap" and unit.work != "gather_scrap") or (work == "idle" and unit.work != null)

func batch_status() -> String:
	if latest.is_empty(): return "等待批次"
	if int(latest.get("batch_stock", 0)) > 0: return "本批可领取"
	for unit: Dictionary in latest.units.values():
		if int(unit.cargo) > 0 or unit.activity == "gathering": return "本批交付中"
	if int(latest.get("resources", {}).get("loose_scrap", latest.get("resources", {}).get("scrap", 0))) <= 0:
		return "剩余废料位于废墟中，请靠近按 F 挖掘" if int(latest.get("resources", {}).get("scrap", 0)) > 0 else "区块资源已耗尽"
	for unit: Dictionary in latest.units.values():
		if unit.work == "gather_scrap": return "等待权威补充下一批"
	return "已暂停 · 恢复采集后补充下一批"

func _refresh() -> void:
	for id in visuals:
		visuals[id].selection.visible = mode_visible and id == selected_id
		visuals[id].caption.visible = mode_visible and id == selected_id
	if selector == null: return
	access_label.text = access_status()
	selector.disabled = latest.get("units", {}).is_empty()
	observe_button.disabled = selected_id.is_empty() or not connected
	observe_button.text = "取消观察 · 跟随玩家" if observing else "定位 / 观察居民"
	gather.disabled = not can_request("gather_scrap")
	stop.disabled = not can_request("idle")
	if latest.is_empty(): return
	inventory_label.text = "已入库废料  %d\n已确认交付  %d  ·  存档 #%d" % [latest.inventory.scrap, latest.delivered, latest.checkpoint]
	if latest.has("resources"):
		inventory_label.text += "\n本批待领取 %d · 区块余量 %d\n批次：%s" % [latest.batch_stock, latest.resources.scrap, batch_status()]
	var unit: Dictionary = latest.units.get(selected_id, {})
	if unit.is_empty():
		detail.text = "当前没有现场居民"
		return
	for index in selector.item_count:
		if selector.get_item_metadata(index) == selected_id: selector.select(index)
	detail.text = "%s · %s\n携带废料 %d  ·  %s" % [selected_id, _activity(unit.activity), unit.cargo, "持续采集" if unit.work == "gather_scrap" else "停止领取，携物仍会交付"]
	gather.text = "正在持续采集" if unit.work == "gather_scrap" else "分配 / 恢复采集废料"

func _send(work: String) -> void:
	# Guard the signal path too: disabled buttons alone are not a request gate.
	if can_request(work): task_requested.emit(selected_id, work)

func pending(id: String, task_revision: int = -1) -> void:
	pending_id = id
	pending_revision = task_revision
	pending_since = Time.get_ticks_msec()
	if feedback != null: feedback.text = "正在等待服务端确认…"
	_refresh()

func result(id: String, error: String) -> void:
	if id != pending_id: return
	pending_id = ""
	if error.is_empty() and pending_revision >= 0 and int(latest.get("task_revision", -1)) <= pending_revision:
		awaiting_revision = pending_revision + 1
	if feedback != null:
		var messages := {"owner_required": "只能分配自己的居民。", "asset_owner_required": "只能分配自己的居民。", "task_revision_conflict": "任务已被修改，请查看最新状态后重试。", "rate_limited": "操作过快，请稍后重试。", "busy_or_unavailable": "现场正忙，请稍后重试。", "active_session_required": "会话已失效，请重新连接。"}
		feedback.text = "任务已保存；携带物继续交付，不会丢弃。" if error.is_empty() else str(messages.get(error, "任务未确认：" + error))
	_refresh()

func focus_point() -> Variant:
	if not observing or not connected or latest.is_empty(): return null
	if Time.get_ticks_msec() - received_at > FRESH_MSEC: return null
	return latest.units.get(selected_id, {}).get("position")

func _process(delta: float) -> void:
	# Interpolation only; these poses can never be submitted as authoritative state.
	for id in visuals:
		if latest.units.has(id):
			var before: Vector3 = visuals[id].root.position
			visuals[id].root.position = before.lerp(latest.units[id].position, minf(1.0, delta * 12.0))
			visuals[id].model.present(delta, visuals[id].root.position - before, str(latest.units[id].activity), int(latest.units[id].cargo) > 0)
	if not pending_id.is_empty() and Time.get_ticks_msec() - pending_since > REQUEST_MSEC:
		pending_id = ""
		if feedback != null: feedback.text = "确认超时，结果未知；核对最新任务后再操作。"
	_refresh()
