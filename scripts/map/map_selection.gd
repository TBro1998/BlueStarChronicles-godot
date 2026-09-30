class_name MapSelection
extends Control

signal selection_confirmed(block: Dictionary)

const MapView = preload("res://scripts/map/osm_map.gd")
var map: OSMMap
var selected_block: Dictionary = {}
var _body: BoxContainer
var _sidebar: PanelContainer
var _heading: Label
var _coordinates: Label
var _bounds: Label
var _coverage: Label
var _message: Label
var _status: Label
var _zoom: Label
var _confirm: Button
var _clear: Button
var _auto_entering := false

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_theme()
	_build_ui()
	resized.connect(_layout)
	_layout()
	var previous := WorldTravel.validate_selection(WorldTravel.selection)
	if not previous.is_empty():
		map.center = WorldTravel.map_center
		map.set_zoom(WorldTravel.map_zoom)
		map.selected = previous
		_on_selected(previous)
		map.queue_redraw()

func _build_theme() -> void:
	var ui_theme := Theme.new()
	ui_theme.default_font_size = 16
	ui_theme.set_color("font_color", "Label", Color("e8eeec"))
	for state in ["normal", "hover", "pressed", "focus", "disabled"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color("34443f") if state == "hover" else Color("24332e")
		if state == "pressed":
			style.bg_color = Color("176651")
		style.border_color = Color("6ad5af") if state == "focus" else Color("50635a")
		style.set_border_width_all(2 if state == "focus" else 1)
		style.set_corner_radius_all(4)
		style.content_margin_left = 14
		style.content_margin_right = 14
		style.content_margin_top = 10
		style.content_margin_bottom = 10
		ui_theme.set_stylebox(state, "Button", style)
	ui_theme.set_color("font_color", "Button", Color("eef5f1"))
	ui_theme.set_color("font_disabled_color", "Button", Color("8d9a94"))
	ui_theme.set_constant("separation", "VBoxContainer", 14)
	ui_theme.set_constant("separation", "HBoxContainer", 12)
	theme = ui_theme

func _label(text: String, font_size: int = 16, color: Color = Color("e8eeec")) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return label

func _button(text: String, callback: Callable, tooltip: String = "") -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tooltip
	button.custom_minimum_size = Vector2(44, 44)
	button.pressed.connect(callback)
	return button

func _margin(amount: int) -> MarginContainer:
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, amount)
	return margin

func _build_ui() -> void:
	var background := ColorRect.new()
	background.color = Color("17211e")
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(background)
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 0)
	add_child(root)
	var header := _margin(20)
	root.add_child(header)
	var header_row := HBoxContainer.new()
	header.add_child(header_row)
	var title := _label("蓝星纪 / 地图选取", 24)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_row.add_child(title)
	var era := _label("2177 · 降临纪元", 14, Color("a7bcb1"))
	era.custom_minimum_size.x = 130
	header_row.add_child(era)
	_body = BoxContainer.new()
	_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 0)
	root.add_child(_body)
	var map_area := Control.new()
	map_area.name = "MapArea"
	map_area.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_area.size_flags_vertical = Control.SIZE_EXPAND_FILL
	map_area.custom_minimum_size.y = 220
	_body.add_child(map_area)
	map = MapView.new()
	map.name = "Map"
	map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	map_area.add_child(map)
	map.block_selected.connect(_on_selected)
	map.tile_status_changed.connect(func(text: String): _status.text = text)
	var tools := BoxContainer.new()
	tools.vertical = true
	tools.position = Vector2(16, 16)
	map_area.add_child(tools)
	map_area.resized.connect(func(): tools.vertical = map_area.size.x >= 500)
	tools.add_child(_button("+", func(): map.set_zoom(map.zoom + 1), "放大"))
	tools.add_child(_button("−", func(): map.set_zoom(map.zoom - 1), "缩小"))
	tools.add_child(_button("⌖", map.recenter, "定位到所选区块"))
	tools.add_child(_button("↻", map.retry, "重试底图连接"))
	_zoom = _label("Z %d" % map.zoom, 14, Color("123b38"))
	_zoom.add_theme_color_override("font_shadow_color", Color.WHITE)
	_zoom.add_theme_constant_override("shadow_offset_x", 1)
	_zoom.add_theme_constant_override("shadow_offset_y", 1)
	_zoom.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	tools.add_child(_zoom)
	map.zoom_changed.connect(func(level: int): _zoom.text = "Z %d" % level)
	var attribution := LinkButton.new()
	attribution.text = "Esri · US National Park Service"
	attribution.uri = "https://server.arcgisonline.com/ArcGIS/rest/services/World_Physical_Map/MapServer"
	attribution.tooltip_text = "World Physical Map — Source: US National Park Service"
	attribution.add_theme_color_override("font_color", Color("143d35"))
	attribution.add_theme_color_override("font_hover_color", Color("007e68"))
	attribution.add_theme_font_size_override("font_size", 14)
	var attribution_background := PanelContainer.new()
	var attribution_style := StyleBoxFlat.new()
	attribution_style.bg_color = Color("f3f6f2")
	attribution_style.content_margin_left = 8
	attribution_style.content_margin_right = 8
	attribution_background.add_theme_stylebox_override("panel", attribution_style)
	map_area.add_child(attribution_background)
	attribution_background.add_child(attribution)
	attribution_background.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	attribution_background.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	attribution_background.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_sidebar = PanelContainer.new()
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color("1d2924")
	_sidebar.add_theme_stylebox_override("panel", panel_style)
	_body.add_child(_sidebar)
	var sidebar_rows := VBoxContainer.new()
	_sidebar.add_child(sidebar_rows)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sidebar_rows.add_child(scroll)
	var padding := _margin(24)
	padding.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(padding)
	var details := VBoxContainer.new()
	details.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	padding.add_child(details)
	details.add_child(_label("地表区块 / SURFACE SECTOR", 13, Color("8dd7b9")))
	_heading = _label("尚未选定区块", 22)
	details.add_child(_heading)
	_coordinates = _label("经纬度  —", 16, Color("adbbb4"))
	details.add_child(_coordinates)
	details.add_child(HSeparator.new())
	details.add_child(_label("地理边界", 14, Color("adbbb4")))
	_bounds = _label("—", 16)
	details.add_child(_bounds)
	details.add_child(_label("网格规格    %s° × %s°" % [MapCoordinates.STEP, MapCoordinates.STEP], 16))
	_coverage = _label("数据覆盖    待选择", 16, Color("e5c981"))
	details.add_child(_coverage)
	details.add_child(HSeparator.new())
	details.add_child(_label("我的远征 / 星舰与据点", 14, Color("adbbb4")))
	var navigation := preload("res://scripts/map/expedition_navigation.gd").new()
	navigation.destinations_loaded.connect(func(places: Array):
		map.destinations = places
		map.queue_redraw())
	navigation.current_location_loaded.connect(_enter_current_location)
	navigation.travel_requested.connect(func(block: Dictionary):
		_on_selected(block)
		_confirm_selection())
	details.add_child(navigation)
	_message = _label("入场状态：未验证", 14, Color("e5c981"))
	var actions_margin := _margin(16)
	sidebar_rows.add_child(actions_margin)
	var action_rows := VBoxContainer.new()
	actions_margin.add_child(action_rows)
	action_rows.add_child(_message)
	var actions := HBoxContainer.new()
	action_rows.add_child(actions)
	_confirm = _button("进入区块世界", _confirm_selection)
	_confirm.name = "ConfirmSelection"
	_confirm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_confirm.disabled = true
	actions.add_child(_confirm)
	_clear = _button("清除选择", _clear_selection)
	_clear.disabled = true
	actions.add_child(_clear)
	var footer := _margin(12)
	root.add_child(footer)
	_status = _label("底图加载中", 14, Color("b4c7bb"))
	footer.add_child(_status)

func _layout() -> void:
	if _body == null:
		return
	var narrow := size.x < 820
	_body.vertical = narrow
	_sidebar.custom_minimum_size = Vector2(0, 280) if narrow else Vector2(350, 0)
	_sidebar.size_flags_vertical = Control.SIZE_FILL if narrow else Control.SIZE_EXPAND_FILL

func _enter_current_location(block: Dictionary) -> void:
	if _auto_entering or WorldTravel.auto_resume_checked:
		return
	_auto_entering = true
	WorldTravel.auto_resume_checked = true
	map.center = Vector2(block.longitude, block.latitude)
	map.selected = block.duplicate(true)
	_on_selected(map.selected)
	WorldTravel.auto_enter_current_block = true
	_confirm_selection()

func _on_selected(block: Dictionary) -> void:
	selected_block = block
	if block.is_empty():
		return
	_heading.text = block.block_id
	_coordinates.text = "中心经度  %.5f°\n中心纬度  %.5f°" % [block.longitude, block.latitude]
	var bounds: Array = block.bbox
	_bounds.text = "西  %.2f°    东  %.2f°\n南  %.2f°    北  %.2f°" % [bounds[0], bounds[2], bounds[1], bounds[3]]
	_coverage.text = "数据覆盖    范围内 · 待校验" if block.covered else "数据覆盖    超出支持纬度"
	_message.text = "进入后加载该区块的地形与水体" if block.covered else "当前区域不开放地面区块"
	_confirm.disabled = not block.covered
	_confirm.text = "进入区块世界"
	_clear.disabled = false

func _confirm_selection() -> void:
	if _confirm.disabled:
		return
	var record := WorldTravel.validate_selection(selected_block)
	if record.is_empty():
		_message.text = "选区无效，请重新选择"
		return
	record["schema_version"] = 1
	record["playable_admission"] = false
	var file := FileAccess.open("user://map-selection.json", FileAccess.WRITE)
	if file == null:
		_message.text = "选区保存失败：" + error_string(FileAccess.get_open_error())
		return
	file.store_string(JSON.stringify(record, "\t"))
	file.close()
	_confirm.text = "正在进入…"
	_confirm.disabled = true
	_clear.disabled = true
	WorldTravel.selection = record.duplicate(true)
	WorldTravel.map_center = map.center
	WorldTravel.map_zoom = map.zoom
	_message.text = "正在打开所选区块世界"
	selection_confirmed.emit(record.duplicate(true))
	_enter_world.call_deferred()

func _enter_world() -> void:
	var error := get_tree().change_scene_to_file("res://scenes/world/colony_lobby.tscn")
	if error != OK:
		_confirm.disabled = false
		_clear.disabled = false
		_confirm.text = "进入区块世界"
		_message.text = "打开区块世界失败：" + error_string(error)

func _clear_selection() -> void:
	selected_block = {}
	map.selected = {}
	map.queue_redraw()
	_heading.text = "尚未选定区块"
	_coordinates.text = "经纬度  —"
	_bounds.text = "—"
	_coverage.text = "数据覆盖    待选择"
	_message.text = "入场状态：未验证"
	_confirm.text = "进入区块世界"
	_confirm.disabled = true
	_clear.disabled = true
