extends Control
## Non-modal loadout UI; all mutations are requests, never optimistic inventory writes.
signal equip_requested(slot: int)
signal assign_requested(slot: int, item: String)
const Equipment = preload("res://scripts/player/equipment.gd")
var panel: PanelContainer
var quickbar: PanelContainer
var slots: Array[Button] = []
var items_box: VBoxContainer
var status: Label
var slot_picker: OptionButton
var inventory_rows: VBoxContainer
var current_pack := Equipment.starter()
var last_items := {}
var pending := false

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	add_theme_font_override("font", font)
	quickbar = _panel()
	quickbar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	quickbar.offset_left = -340
	quickbar.offset_right = 340
	quickbar.offset_top = -100
	quickbar.offset_bottom = -16
	var bar_rows := VBoxContainer.new()
	quickbar.add_child(bar_rows)
	status = Label.new()
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_rows.add_child(status)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	bar_rows.add_child(row)
	for slot in Equipment.SLOT_ORDER:
		var button := Button.new()
		button.custom_minimum_size = Vector2(58, 48)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE # Space remains jump, never a latent button activation.
		button.pressed.connect(func(): equip_requested.emit(slot))
		row.add_child(button)
		slots.append(button)
	panel = _panel()
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	panel.offset_left = -380
	panel.offset_right = -20
	panel.offset_top = 112
	panel.offset_bottom = 560
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 10)
	panel.add_child(rows)
	var heading := HBoxContainer.new()
	rows.add_child(heading)
	var title := Label.new()
	title.text = "随身背包"
	title.add_theme_font_size_override("font_size", 22)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_child(title)
	var close := Button.new()
	close.text = "B / 关闭"
	close.custom_minimum_size.y = 44
	close.focus_mode = Control.FOCUS_NONE
	close.pressed.connect(func(): panel.hide())
	heading.add_child(close)
	var hint := Label.new()
	hint.text = "选择目标快捷槽，再点击物品装入。\n空槽 = 拳击；材料不可装备。"
	rows.add_child(hint)
	slot_picker = OptionButton.new()
	for slot in Equipment.SLOT_ORDER: slot_picker.add_item("快捷槽 %d" % slot, slot)
	slot_picker.custom_minimum_size.y = 44
	slot_picker.focus_mode = Control.FOCUS_NONE
	rows.add_child(slot_picker)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size.y = 180
	rows.add_child(scroll)
	inventory_rows = VBoxContainer.new()
	inventory_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(inventory_rows)
	var empty := Button.new()
	empty.text = "清空目标槽 · 物品保留在背包"
	empty.custom_minimum_size.y = 44
	empty.focus_mode = Control.FOCUS_NONE
	empty.pressed.connect(func():
		if not pending: assign_requested.emit(slot_picker.get_selected_id(), ""))
	rows.add_child(empty)
	panel.hide()
	refresh(current_pack, false)

func _panel() -> PanelContainer:
	var result := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color("172c3d")
	style.border_color = Color("78999e")
	style.set_border_width_all(1)
	style.set_content_margin_all(10)
	result.add_theme_stylebox_override("panel", style)
	add_child(result)
	return result

func toggle() -> void:
	panel.visible = not panel.visible

func refresh(pack: Dictionary, waiting: bool) -> void:
	current_pack = pack
	pending = waiting
	var item := Equipment.equipped(pack)
	status.text = "%s  |  %s  |  B 背包" % [Equipment.title(item), "同步中…" if waiting else "0–9 切换 · 左键攻击"]
	for index in slots.size():
		var slot: int = Equipment.SLOT_ORDER[index]
		var equipped: String = pack.slots[slot]
		slots[index].text = "%d\n%s" % [slot, "空手" if equipped.is_empty() else Equipment.title(equipped)]
		slots[index].set_pressed_no_signal(slot == int(pack.selected))
		slots[index].tooltip_text = "快捷槽 %d：%s" % [slot, Equipment.title(equipped)]
	if pack.items == last_items: return
	last_items = pack.items.duplicate(true)
	for node in inventory_rows.get_children():
		inventory_rows.remove_child(node)
		node.queue_free()
	for id: String in pack.items:
		if int(pack.items[id]) <= 0: continue
		if Equipment.equippable(id):
			var button := Button.new()
			button.text = "%s ×%d    装入目标槽" % [Equipment.title(id), pack.items[id]]
			button.custom_minimum_size.y = 44
			button.focus_mode = Control.FOCUS_NONE
			button.pressed.connect(func():
				if not pending: assign_requested.emit(slot_picker.get_selected_id(), id))
			inventory_rows.add_child(button)
		else:
			var label := Label.new()
			label.text = "%s ×%d    材料" % [Equipment.title(id), pack.items[id]]
			inventory_rows.add_child(label)
