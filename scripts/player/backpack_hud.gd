extends Control
## Server-owned backpack presentation; only drag/drop and selection emit intents.
signal equip_requested(slot: int)
signal assign_requested(slot: int, item: String)
signal wear_requested(part: String, enabled: bool)
signal stash_requested(action: String, items: Dictionary)
var armor_slots: VBoxContainer
var stash_hint: Label
var deposit_all: Button
var stash_rows := {} # material -> {label, amount, deposit, withdraw}
var tabs: TabContainer
const Equipment = preload("res://scripts/player/equipment.gd")
const Cell = preload("res://scripts/player/backpack_cell.gd")
var panel: PanelContainer
var quickbar: PanelContainer
var slots: Array[Button] = []
var inventory_cells: Array[Button] = []
var grid: GridContainer
var status: Label
var count_label: Label
var current_pack := Equipment.starter()
var pending := false
var last_signature := ""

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
		var button: Button = Cell.new()
		button.slot_index = slot
		button.custom_minimum_size = Vector2(58, 48)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.pressed.connect(func(): equip_requested.emit(slot))
		button.item_dropped.connect(_drop_item)
		row.add_child(button)
		slots.append(button)
	panel = _panel()
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	panel.anchor_bottom = 1.0
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 8)
	panel.add_child(rows)
	var heading := HBoxContainer.new()
	rows.add_child(heading)
	var title := Label.new()
	title.text = "随身背包"
	title.add_theme_font_size_override("font_size", 22)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_child(title)
	count_label = Label.new()
	count_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	heading.add_child(count_label)
	var close := Button.new()
	close.text = "关闭"
	close.tooltip_text = "关闭背包 (B)"
	close.focus_mode = Control.FOCUS_NONE
	close.pressed.connect(func(): panel.hide())
	heading.add_child(close)
	tabs = TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.get_tab_bar().focus_mode = Control.FOCUS_NONE
	rows.add_child(tabs)
	var scroll := ScrollContainer.new()
	scroll.name = "背包"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tabs.add_child(scroll)
	var armor_scroll := ScrollContainer.new()
	armor_scroll.name = "身体装备"
	armor_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tabs.add_child(armor_scroll)
	armor_slots = preload("res://scripts/player/armor_slots.gd").new()
	armor_slots.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	armor_scroll.add_child(armor_slots)
	armor_slots.wear_requested.connect(func(part: String, enabled: bool): wear_requested.emit(part, enabled))
	tabs.add_child(_stash_tab())
	grid = GridContainer.new()
	grid.columns = 10
	grid.add_theme_constant_override("h_separation", 4)
	grid.add_theme_constant_override("v_separation", 4)
	scroll.add_child(grid)
	for index in Equipment.CAPACITY:
		var cell: Button = Cell.new()
		cell.custom_minimum_size = Vector2(46, 46)
		cell.focus_mode = Control.FOCUS_NONE
		cell.tooltip_text = "空格 %d" % (index + 1)
		cell.item_dropped.connect(_drop_item)
		grid.add_child(cell)
		inventory_cells.append(cell)
	panel.hide()
	get_viewport().size_changed.connect(_layout)
	_layout()
	refresh(current_pack, false)

## Backpack ↔ base transfers. Reach is judged by the server; the tab only
## reflects confirmed stock and disables impossible requests.
func _stash_tab() -> ScrollContainer:
	var scroll := ScrollContainer.new()
	scroll.name = "据点存取"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation", 8)
	scroll.add_child(rows)
	stash_hint = Label.new()
	stash_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(stash_hint)
	deposit_all = Button.new()
	deposit_all.text = "全部存入据点"
	deposit_all.focus_mode = Control.FOCUS_NONE
	deposit_all.pressed.connect(func():
		var items := {}
		for material in Equipment.STASH_MATERIALS:
			var amount := mini(Equipment.stored_count(current_pack, material), Equipment.STASH_LIMIT)
			if amount > 0: items[material] = amount
		if not items.is_empty(): stash_requested.emit("deposit", items))
	rows.add_child(deposit_all)
	for material in Equipment.STASH_MATERIALS:
		var label := Label.new()
		rows.add_child(label)
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 6)
		rows.add_child(line)
		var amount := SpinBox.new()
		amount.min_value = 1
		amount.max_value = Equipment.STASH_LIMIT
		amount.rounded = true
		amount.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(amount)
		var deposit := Button.new()
		deposit.text = "存入"
		deposit.focus_mode = Control.FOCUS_NONE
		deposit.pressed.connect(func(): stash_requested.emit("deposit", {material: int(amount.value)}))
		line.add_child(deposit)
		var withdraw := Button.new()
		withdraw.text = "取出"
		withdraw.focus_mode = Control.FOCUS_NONE
		withdraw.pressed.connect(func(): stash_requested.emit("withdraw", {material: int(amount.value)}))
		line.add_child(withdraw)
		stash_rows[material] = {"label": label, "amount": amount, "deposit": deposit, "withdraw": withdraw}
	return scroll

func refresh_stash(base: Dictionary, base_active: bool, waiting: bool) -> void:
	var carried := 0
	for material in Equipment.STASH_MATERIALS:
		var row: Dictionary = stash_rows[material]
		var held := Equipment.stored_count(current_pack, material)
		var stored := int(base.get(material, 0))
		carried += held
		row.label.text = "%s · 背包 %d · 据点 %d" % [Equipment.title(material), held, stored]
		row.deposit.disabled = waiting or not base_active or held < int(row.amount.value)
		row.withdraw.disabled = waiting or not base_active or stored < int(row.amount.value)
	deposit_all.disabled = waiting or not base_active or carried == 0
	stash_hint.text = ("本区块没有你的活动星舰或据点；先部署星舰或建成据点核心" if not base_active
		else "靠近自己的星舰、据点核心或完工仓台 8m 内存取；物资随背包跨区，据点库存留在本区块")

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

func _layout() -> void:
	var size := get_viewport_rect().size
	grid.columns = 10 if size.x >= 760 else 5
	var width := 552 if grid.columns == 10 else 310
	panel.offset_left = -width - 16
	panel.offset_right = -16
	panel.offset_top = 108 if size.y >= 540 else 16
	panel.offset_bottom = -110 if size.y >= 540 else -100
	quickbar.offset_left = -minf(340, (size.x - 16) / 2.0)
	quickbar.offset_right = minf(340, (size.x - 16) / 2.0)

func toggle() -> void:
	panel.visible = not panel.visible

func _drop_item(source_slot: int, item: String, target_slot: int) -> void:
	if pending: return
	if target_slot < 0:
		if source_slot >= 0: assign_requested.emit(source_slot, "")
	elif source_slot != target_slot:
		assign_requested.emit(target_slot, item)

func refresh(pack: Dictionary, waiting: bool) -> void:
	current_pack = pack
	pending = waiting
	var selected := int(pack.get("selected", 0))
	var item := Equipment.equipped(pack)
	status.text = "%s  |  %s  |  B/E 背包" % [Equipment.title(item), "同步中…" if waiting else "滚轮／0–9 切换 · 左键攻击"]
	var hot_slots: Array = pack.get("slots", [])
	for index in slots.size():
		var slot: int = Equipment.SLOT_ORDER[index]
		var button: Button = slots[index]
		var equipped: String = str(hot_slots[slot]) if slot < hot_slots.size() else ""
		button.text = "%d\n%s" % [slot, "空手" if equipped.is_empty() else Equipment.title(equipped)]
		button.item_id = equipped
		button.draggable = not equipped.is_empty()
		button.locked = waiting
		button.set_pressed_no_signal(slot == selected)
		button.tooltip_text = "快捷槽 %d：%s；拖回背包可卸下" % [slot, Equipment.title(equipped)]
	var signature := str(pack.get("items", {})) + str(hot_slots)
	if signature == last_signature:
		for cell in inventory_cells: cell.locked = waiting
		return
	last_signature = signature
	var entries: Array[Dictionary] = []
	var items: Dictionary = pack.get("items", {})
	var ids: Array = items.keys()
	ids.sort()
	for id: String in ids:
		var remaining := Equipment.stored_count(pack, id)
		while remaining > 0 and entries.size() < Equipment.CAPACITY:
			var amount := mini(remaining, Equipment.STACK_SIZE) if Equipment.material(id) else 1
			entries.append({"id": id, "amount": amount})
			remaining -= amount
	count_label.text = "%d / %d" % [Equipment.occupied(pack), Equipment.CAPACITY]
	for index in inventory_cells.size():
		var cell: Button = inventory_cells[index]
		cell.locked = waiting
		cell.item_id = ""
		cell.draggable = false
		cell.text = ""
		cell.tooltip_text = "空格 %d" % (index + 1)
		if index >= entries.size(): continue
		var entry: Dictionary = entries[index]
		var id: String = entry.id
		cell.item_id = id
		cell.draggable = Equipment.equippable(id)
		cell.text = "%s\n×%d" % [Equipment.title(id), entry.amount] if Equipment.material(id) else Equipment.title(id)
		cell.tooltip_text = "%s ×%d%s" % [Equipment.title(id), entry.amount, " · 拖到快捷栏" if cell.draggable else ""]
