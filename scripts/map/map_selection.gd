class_name MapSelection
extends Control

signal selection_confirmed(block: Dictionary)

const MapView = preload("res://scripts/map/osm_map.gd")
## Two modes share one map, so the strategic picture never forks:
##   entry  — no world is running yet; confirming prepares the block and enters it.
##   travel — opened over a live session with M; confirming hands off to the target.
const MODE_ENTRY := "entry"
const MODE_TRAVEL := "travel"
signal travel_confirmed(target: Dictionary, selection: Dictionary)
signal travel_cancelled()
var mode := MODE_ENTRY
var current_block := ""
var map: OSMMap
var selected_block: Dictionary = {}
var _body: BoxContainer
var _sidebar: PanelContainer
var _heading: Label
var _coordinates: Label
var _bounds: Label
var _coverage: Label
var _message: Label
var _zoom: Label
var _confirm: Button
var _clear: Button
var _auto_entering := false

## The M-key overlay: the same map, restricted to picking a destination and
## confirming it a second time before the live session leaves.
static func travel_overlay(from_block: String) -> Control:
	var overlay: Control = load("res://scripts/map/map_selection.gd").new()
	overlay.mode = MODE_TRAVEL
	overlay.current_block = from_block
	return overlay

## "grid-v1/3014/1212" is the only block id format the map can centre on.
static func block_selection(id: String) -> Dictionary:
	var parts := id.split("/")
	if parts.size() != 3 or parts[0] != "grid-v1" or not parts[1].is_valid_int() or not parts[2].is_valid_int(): return {}
	return WorldTravel.validate_selection(MapCoordinates.block_center(int(parts[1]), int(parts[2])))

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_theme()
	_build_ui()
	resized.connect(_layout)
	_layout()
	if mode == MODE_TRAVEL:
		# The live block stays authoritative: centre on where the player stands,
		# never on a selection saved by an earlier run.
		var here := block_selection(current_block)
		if not here.is_empty():
			map.center = Vector2(here.longitude, here.latitude)
			map.selected = here.duplicate(true)
			_on_selected(map.selected)
		_message.text = "选择目的地区块 — 确认后才会出发"
		_trace_layout.call_deferred()
		return
	var previous := WorldTravel.validate_selection(WorldTravel.selection)
	if not previous.is_empty():
		map.center = WorldTravel.map_center
		map.set_zoom(WorldTravel.map_zoom)
		map.selected = previous
		_on_selected(previous)
		map.queue_redraw()
	_trace_layout.call_deferred()

## Read-only UI evidence for OS-input acceptance, mirroring COLONY_UI_READY. It
## reports control centres only and is never a gameplay command hook.
func _trace_layout() -> void:
	if OS.get_environment("BSC_PERFORMANCE_PROBE") != "1": return
	await get_tree().process_frame
	var controls := {}
	for entry in [["confirm", _confirm], ["clear", _clear]]:
		var button: Button = entry[1]
		if button == null: continue
		var rect := button.get_global_rect()
		controls[entry[0]] = {"x": rect.get_center().x, "y": rect.get_center().y, "disabled": button.disabled}
	print("MAP_UI_READY ", JSON.stringify({"unix_ms": Time.get_unix_time_from_system() * 1000.0,
		"viewport": [get_viewport_rect().size.x, get_viewport_rect().size.y], "mode": mode,
		"block": str(selected_block.get("block_id", "")), "buttons": controls}))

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
	attribution.text = "Esri · Maxar · Earthstar Geographics"
	attribution.uri = "https://server.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer"
	attribution.tooltip_text = "World Imagery — Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community"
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
		# Entry mode has no live session to hand off to, so a destination tap
		# goes straight through. Travel mode always waits for the confirm button.
		if mode == MODE_ENTRY:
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
	if mode == MODE_TRAVEL:
		var close := _button("继续留在本区块", _cancel_travel, "关闭地图，取消跨区出发")
		close.name = "CancelTravel"
		actions.add_child(close)

func _cancel_travel() -> void:
	travel_cancelled.emit()
	queue_free()

func _layout() -> void:
	if _body == null:
		return
	var narrow := size.x < 820
	_body.vertical = narrow
	_sidebar.custom_minimum_size = Vector2(0, 280) if narrow else Vector2(350, 0)
	_sidebar.size_flags_vertical = Control.SIZE_FILL if narrow else Control.SIZE_EXPAND_FILL

## Returning from the field lands here with the character's block known, so the
## map resumes them straight into it. Travelling deliberately does not auto-enter:
## the player picks a destination and confirms it themselves.
func _enter_current_location(block: Dictionary) -> void:
	if mode != MODE_ENTRY or _auto_entering or WorldTravel.auto_resume_checked:
		return
	_auto_entering = true
	WorldTravel.auto_resume_checked = true
	map.center = Vector2(block.longitude, block.latitude)
	map.selected = block.duplicate(true)
	_on_selected(map.selected)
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
	if mode == MODE_TRAVEL:
		var is_here: bool = str(block.block_id) == current_block
		if not block.covered:
			_message.text = "当前区域不开放地面区块"
		elif is_here:
			_message.text = "这是你当前所在的区块"
		else:
			_confirm.text = "前往 %s" % block.block_id
			_message.text = "确认后准备目的地并出发；当前区块保持运行直到交接完成"
		_confirm.disabled = not block.covered or is_here
		if _confirm.disabled:
			_confirm.text = "选择其他区块"
		_clear.disabled = false
		return
	# Arriving is what grants entry: the only prerequisite is geography, and
	# even that is fetched automatically once the player confirms.
	_message.text = "到达该区块后直接进入" if block.covered else "当前区域不开放地面区块"
	_confirm.disabled = not block.covered
	_confirm.text = "进入区块世界"
	_clear.disabled = false
	_trace_layout.call_deferred()

func _confirm_selection() -> void:
	if _confirm.disabled:
		return
	var record := WorldTravel.validate_selection(selected_block)
	if record.is_empty():
		_message.text = "选区无效，请重新选择"
		return
	if mode == MODE_TRAVEL:
		_confirm_travel(record)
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
	selection_confirmed.emit(record.duplicate(true))
	_message.text = "正在准备区块地理数据…"
	_enter_world.call_deferred(record)

## The second click of the M-key flow. This only reports the choice back to the
## live session, which owns departure, handoff and rollback on failure.
func _confirm_travel(record: Dictionary) -> void:
	_confirm.text = "正在确认前往…"
	_confirm.disabled = true
	_clear.disabled = true
	travel_confirmed.emit(record.duplicate(true), record.duplicate(true))
	queue_free()

func _enter_world(record: Dictionary) -> void:
	var identity := _identity_device()
	if identity.is_empty():
		_fail_entry("无法保存本机玩家身份，进入已取消")
		return
	_enter_block.call_deferred(identity, record)

## Fetching geography is the entire prerequisite for entering a block. There is
## no registration, claim or admission step here or anywhere upstream of it.
func _enter_block(identity: String, record: Dictionary) -> void:
	var progress := func(text: String): _message.text = text
	var acquired := await BlockEntry.acquire(self, identity, str(record.block_id), progress)
	if acquired.has("error"):
		_fail_entry("进入区块失败：" + BlockHTTP.error_message(acquired) + "。可点击重试。")
		return
	var payload_path := str(acquired.get("payload_path", BlockEntry.world_path(str(record.block_id))))
	WorldTravel.client_config = {"entry_notice": "已抵达 %s。F2 建造、F3 管理，B 背包、0–9 换装。" % record.block_id,
		"role": "client", "admission_url": BlockEntry.BASE + "/b/" + str(record.block_id), "nakama_port": 7352,
		"device_id": identity, "auto": false, "normal_entry": true, "block_id": record.block_id,
		"world_payload": ProjectSettings.globalize_path(payload_path)}
	var error := get_tree().change_scene_to_file("res://scenes/network/lifecycle_session.tscn")
	if error != OK:
		_fail_entry("打开区块世界失败：" + error_string(error))

func _identity_device() -> String:
	var path := "user://colony-player-%d.json" % WorldTravel.identity_slot
	var record: Variant = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	if record is Dictionary and record.get("device_id") is String:
		return record.device_id
	var device := "game-" + Crypto.new().generate_random_bytes(16).hex_encode()
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_string(JSON.stringify({"device_id": device}))
	file.close()
	return device

func _fail_entry(text: String) -> void:
	_message.text = text
	_confirm.disabled = false
	_clear.disabled = false
	_confirm.text = "进入区块世界"

func _clear_selection() -> void:
	selected_block = {}
	map.selected = {}
	map.queue_redraw()
	_heading.text = "尚未选定区块"
	_coordinates.text = "经纬度  —"
	_bounds.text = "—"
	_coverage.text = "数据覆盖    待选择"
	_message.text = "选择目的地区块" if mode == MODE_TRAVEL else "入场状态：未验证"
	_confirm.text = "进入区块世界"
	_confirm.disabled = true
	_clear.disabled = true
