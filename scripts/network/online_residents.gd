extends Node3D
## Presentation only. No production clock, stock arithmetic, reservations or AI.
signal task_requested(resident: String, work: String)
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

func set_mode_visible(value: bool) -> void:
	if panel != null: panel.visible = value
	if not value: observing = false

func _ready() -> void:
	display_font = SystemFont.new()
	display_font.font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	if DisplayServer.get_name() == "headless": return
	var layer := CanvasLayer.new()
	add_child(layer)
	panel = PanelContainer.new()
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	panel.position = Vector2(-356, 24)
	panel.custom_minimum_size = Vector2(332, 0)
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
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 12)
	panel.add_child(rows)
	var title := Label.new()
	title.text = "居民 · 现场生产"
	title.add_theme_font_size_override("font_size", 22)
	rows.add_child(title)
	inventory_label = Label.new()
	rows.add_child(inventory_label)
	selector = OptionButton.new()
	selector.custom_minimum_size.y = 44
	selector.item_selected.connect(func(_index: int): _refresh())
	rows.add_child(selector)
	detail = Label.new()
	rows.add_child(detail)
	gather = _button(rows, "分配采集废料", func(): _send("gather_scrap"))
	stop = _button(rows, "停止采集（先交付手中物资）", func(): _send("idle"))
	observe_button = _button(rows, "观察居民", func(): observing = not observing)
	feedback = Label.new()
	feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	feedback.custom_minimum_size.x = 292
	feedback.text = "只有殖民地所有者可以分配任务。"
	rows.add_child(feedback)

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
	var box := BoxMesh.new()
	box.size = Vector3(1.8, 0.4, 1.8)
	_mesh(root, box, color, Vector3(0, 0.2, 0))
	var caption := Label3D.new()
	caption.text = text
	caption.position.y = 2.3
	caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	caption.font_size = 56
	caption.font = display_font
	caption.no_depth_test = true
	caption.outline_size = 12
	caption.pixel_size = 0.008
	root.add_child(caption)
	return root

func update_view(view: Dictionary) -> void:
	latest = view
	received_at = Time.get_ticks_msec()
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
			_mesh(root, capsule, RESIDENT, Vector3(0, 0.9, 0))
			var box := BoxMesh.new()
			box.size = Vector3(0.65, 0.55, 0.65)
			var cargo := _mesh(root, box, CARGO, Vector3(0, 1.1, 0.6))
			var caption := Label3D.new()
			caption.position.y = 2.3
			caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			caption.font_size = 48
			caption.font = display_font
			caption.no_depth_test = true
			caption.outline_size = 10
			caption.pixel_size = 0.008
			root.add_child(caption)
			visuals[id] = {"root": root, "cargo": cargo, "caption": caption}
			if selector != null: selector.add_item(str(id))
		visuals[id].cargo.visible = int(state.cargo) > 0
		visuals[id].caption.text = str(id) + " · " + _activity(state.activity)
	_refresh()

func _activity(value: String) -> String:
	return {"idle": "已暂停 / 待命", "waiting_batch": "本批已完 · 等待补充", "resource_exhausted": "区块废料资源已耗尽", "carrying": "搬运 → 仓库", "gathering": "前往采集", "exhausted": "本批物资已采完"}.get(value, value)

func _refresh() -> void:
	if selector == null or latest.is_empty(): return
	inventory_label.text = "已入库废料  %d\n已确认交付  %d  ·  存档 #%d" % [latest.inventory.scrap, latest.delivered, latest.checkpoint]
	if latest.has("resources"):
		inventory_label.text += "\n本批待领取 %d · 区块余量 %d" % [latest.batch_stock, latest.resources.scrap]
	var id := selector.get_item_text(selector.selected)
	var unit: Dictionary = latest.units[id]
	detail.text = "%s\n携带 %d  ·  %s" % [_activity(unit.activity), unit.cargo, "采集废料" if unit.work == "gather_scrap" else "停止领取"]
	observe_button.text = "跟随玩家" if observing else "观察居民"
	var unavailable: bool = not connected or not latest.can_assign or not pending_id.is_empty() or Time.get_ticks_msec() - received_at > 3000
	gather.text = "采集中" if unit.work == "gather_scrap" else "分配 / 恢复采集废料"
	gather.disabled = unavailable or unit.work == "gather_scrap"
	stop.disabled = unavailable or unit.work == null

func _send(work: String) -> void:
	if selector != null and pending_id.is_empty(): task_requested.emit(selector.get_item_text(selector.selected), work)

func pending(id: String) -> void:
	pending_id = id
	pending_since = Time.get_ticks_msec()
	if feedback != null: feedback.text = "正在等待服务端确认…"
	_refresh()

func result(id: String, error: String) -> void:
	if id != pending_id: return
	pending_id = ""
	if feedback != null:
		var messages := {"owner_required": "只有殖民地所有者可以分配任务。", "task_revision_conflict": "任务已被修改，请查看最新状态后重试。", "rate_limited": "操作过快，请稍后重试。", "busy_or_unavailable": "现场正忙，请稍后重试。", "active_session_required": "会话已失效，请重新连接。"}
		feedback.text = "任务已保存，等待现场状态更新。" if error.is_empty() else str(messages.get(error, "任务未确认：" + error))
	_refresh()

func focus_point() -> Variant:
	if not observing or latest.is_empty() or selector == null: return null
	return latest.units[selector.get_item_text(selector.selected)].position

func _process(delta: float) -> void:
	# Interpolation only; these poses can never be submitted as authoritative state.
	for id in visuals:
		if latest.units.has(id):
			visuals[id].root.position = visuals[id].root.position.lerp(latest.units[id].position, minf(1.0, delta * 12.0))
	if not pending_id.is_empty() and Time.get_ticks_msec() - pending_since > 10000:
		pending_id = ""
		if feedback != null: feedback.text = "确认超时，请查看最新任务状态后再操作。"
	if received_at > 0 and Time.get_ticks_msec() - received_at > 3000:
		if feedback != null: feedback.text = "现场同步已中断，暂不可分配任务。"
	_refresh()
