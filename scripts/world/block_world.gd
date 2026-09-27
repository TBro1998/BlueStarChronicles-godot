class_name BlockWorld
extends Node3D

var selected_block: Dictionary = {}
var samples: WorldSamples
var ground: GeographicTerrain
var solid: Terrain3D
var observer: PreviewObserver
var client: WorldViewClient
var worker := Thread.new()
var status: Label
var details: Label
var retry: Button
var walk: Button
var fly: Button
var progress: ProgressBar
var ready_for_world := false
var error_message := ""
var _return_pending := false
var _source := "在线区块数据"
var _uploaded_ms := 0
var _loading := false
var field_site: FieldTerrainSite
var field_status: Label
var field_start: Button
var field_raid: Button
var _field_requested := false
var _raid_requested := false
var _focus_requested := false
var _field_notice := ""

func _ready() -> void:
	selected_block = WorldTravel.validate_selection(WorldTravel.selection)
	_build_ui()
	_build_light()
	if selected_block.is_empty():
		_fail("尚未选择有效区块，请返回地图选区")
		retry.disabled = true
		return
	details.text = "%s · %.5f°, %.5f°" % [selected_block.block_id, selected_block.longitude, selected_block.latitude]
	_start_loading()

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	panel.offset_left = 16
	panel.offset_right = -16
	panel.offset_top = 16
	var style := StyleBoxFlat.new()
	style.bg_color = Color("1d2924")
	style.set_content_margin_all(16)
	style.set_corner_radius_all(6)
	panel.add_theme_stylebox_override("panel", style)
	layer.add_child(panel)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 10)
	panel.add_child(rows)
	details = Label.new()
	details.text = "蓝星纪 / 区块世界"
	details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	details.add_theme_font_size_override("font_size", 20)
	rows.add_child(details)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.add_theme_font_size_override("font_size", 16)
	rows.add_child(status)
	progress = ProgressBar.new()
	progress.show_percentage = false
	progress.max_value = 3
	progress.custom_minimum_size.y = 6
	rows.add_child(progress)
	var actions := HFlowContainer.new()
	actions.add_theme_constant_override("h_separation", 10)
	rows.add_child(actions)
	_button(actions, "返回地图", return_to_map)
	retry = _button(actions, "重试加载", _start_loading)
	retry.visible = false
	walk = _button(actions, "步行", _try_walk)
	fly = _button(actions, "飞行", _fly)
	walk.disabled = true
	fly.disabled = true
	field_start = _button(actions, "在附近启动居民实验", func(): _field_requested = true)
	field_start.disabled = true
	field_raid = _button(actions, "居民实验：生成袭击者", func(): _raid_requested = true)
	field_raid.disabled = true
	_button(actions, "观察居民", func(): _focus_requested = true)
	_button(actions, "停止居民实验", _stop_field)
	field_status = Label.new()
	field_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(field_status)
	var help := Label.new()
	help.text = "点击场景捕获鼠标 · 鼠标控制第一人称视角 · WASD 移动 · Q/E 升降 · Shift 加速 · 空格跳跃 · Esc 释放鼠标"
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.add_theme_font_size_override("font_size", 14)
	rows.add_child(help)

func _button(parent: Node, text: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(100, 44)
	button.pressed.connect(callback)
	parent.add_child(button)
	return button

func _build_light() -> void:
	var world_environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("b9d2dd")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color("dce7ec")
	settings.ambient_light_energy = 0.65
	world_environment.environment = settings
	add_child(world_environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, -30, 0)
	sun.light_energy = 1.4
	sun.shadow_enabled = true
	add_child(sun)

func _start_loading() -> void:
	if _loading or selected_block.is_empty() or _return_pending:
		return
	_loading = true
	error_message = ""
	retry.visible = false
	progress.visible = true
	progress.value = 0
	status.text = "1 / 3 · 加载区块地理数据"
	# Only the exact bundled block can use the existing offline preview input.
	var payload := BlockWorldData.bundled_payload(selected_block)
	if payload.is_empty():
		if is_instance_valid(client):
			client.queue_free()
		client = WorldViewClient.new()
		add_child(client)
		client.progress_changed.connect(func(message: String): status.text = message)
		payload = await client.load_block(selected_block)
	if payload.has("error"):
		_fail(str(payload.error))
		return
	_source = str(payload.get("source", "在线区块数据"))
	status.text = "2 / 3 · 生成所选区块的地形与水面"
	progress.value = 1
	var error := worker.start(BlockWorldData.prepare.bind(selected_block.duplicate(true), payload))
	if error != OK:
		_fail("无法启动地形生成：" + error_string(error))

func _process(_delta: float) -> void:
	if worker.is_started() and not worker.is_alive():
		var loaded: Dictionary = worker.wait_to_finish()
		if _return_pending:
			_change_to_map()
			return
		if loaded.has("error"):
			_fail(str(loaded.error))
		else:
			_attach_world(loaded)
	if observer == null or ready_for_world or not error_message.is_empty():
		return
	if not observer.floor_hit(observer.position).is_empty():
		ready_for_world = true
		_loading = false
		progress.value = 3
		progress.visible = false
		walk.disabled = false
		fly.disabled = false
		field_start.disabled = false
		observer.set_physics_process(true)
		observer.set_process_unhandled_input(true)
		status.text = "已进入区块 · %s · 飞行模式" % _source
	elif Time.get_ticks_msec() - _uploaded_ms > 30000:
		_fail("地形碰撞准备超时，请重试加载")

func _attach_world(loaded: Dictionary) -> void:
	samples = loaded.samples
	ground = loaded.ground
	solid = ground.create_terrain()
	add_child(solid)
	var result := ground.upload(solid)
	if result != OK:
		_fail("地形加载失败：" + error_string(result))
		return
	if loaded.water != null:
		var surface: MeshInstance3D = loaded.water.create_instance()
		surface.name = "WaterSurface"
		add_child(surface)
	add_child(preload("res://scripts/world/presentation_budget.gd").vegetation(samples, Vector3.ZERO))
	var ruins := preload("res://scripts/world/ruin_presentation.gd").new()
	ruins.samples = samples
	add_child(ruins)
	observer = PreviewObserver.new()
	observer.name = "Observer"
	observer.samples = samples
	observer.ground = ground
	add_child(observer)
	observer.set_physics_process(false)
	observer.set_process_unhandled_input(false)
	var center := samples.extent_m * 0.5
	var ground_y := samples.ground_at(center.x, center.y)
	var column := samples.water_column_at(center.x, center.y)
	if is_nan(ground_y) or is_inf(ground_y):
		ground_y = column.y if not is_nan(column.y) and not is_inf(column.y) else 0.0
	# Enter the selected block at eye height. The previous +160m spawn and
	# -35 degree pitch made this route start as a detached top-down camera.
	observer.position = Vector3(center.x, ground_y + 1.65, center.y)
	observer.rotation = Vector3.ZERO
	observer.camera.rotation = Vector3.ZERO
	solid.set_camera(observer.camera)
	_uploaded_ms = Time.get_ticks_msec()
	status.text = "3 / 3 · 准备地形碰撞"
	progress.value = 2

func _physics_process(_delta: float) -> void:
	if _field_requested:
		_field_requested = false
		_start_field()
	if _raid_requested:
		_raid_requested = false
		if is_instance_valid(field_site):
			_field_notice = "" if field_site.spawn_raider() else " · 袭击者生成失败：仓库碰撞尚未就绪"
	if _focus_requested:
		_focus_requested = false
		if is_instance_valid(field_site):
			field_site.focus_resident()
			status.text = "已进入区块 · 飞行模式"
	if is_instance_valid(field_site):
		field_status.text = field_site.summary() + _field_notice

func _start_field() -> void:
	if not ready_for_world or is_instance_valid(field_site):
		return
	_field_notice = ""
	var navigation := FieldTerrainNavigation.new()
	if not navigation.configure(samples, ground, Vector2(observer.position.x, observer.position.z)):
		field_status.text = navigation.error
		return
	field_site = FieldTerrainSite.new()
	field_site.navigation = navigation
	field_site.observer = observer
	add_child(field_site)
	if field_site.simulation.units.is_empty():
		_stop_field()
		field_status.text = "附近碰撞尚未就绪，请靠近地面后重试"
		return
	field_start.disabled = true
	field_raid.disabled = false

func _stop_field() -> void:
	_field_requested = false
	_raid_requested = false
	_focus_requested = false
	_field_notice = ""
	if is_instance_valid(field_site):
		remove_child(field_site)
		field_site.queue_free()
	field_site = null
	if field_start != null:
		field_start.disabled = not ready_for_world
		field_raid.disabled = true
		field_status.text = "居民实验已停止；本地实验库存已丢弃"

func _try_walk() -> void:
	if ready_for_world:
		status.text = "已进入区块 · 步行模式" if observer.try_walk() else "当前位置无法落地，请飞到干燥地面并等待碰撞就绪"

func _fly() -> void:
	if ready_for_world:
		observer.set_flying()
		status.text = "已进入区块 · 飞行模式"

func _fail(message: String) -> void:
	error_message = message
	_loading = false
	ready_for_world = false
	_stop_field()
	status.text = "加载失败 · " + message
	progress.visible = false
	retry.visible = true
	walk.disabled = true
	fly.disabled = true
	# Dispose partial uploads before retry, never leave a stale observer/terrain.
	for node in [observer, solid, get_node_or_null("WaterSurface")]:
		if is_instance_valid(node):
			remove_child(node)
			node.queue_free()
	observer = null
	solid = null
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func return_to_map() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if worker.is_started():
		_return_pending = true
		status.text = "正在结束地形生成，随后返回地图…"
		return
	_change_to_map()

func _change_to_map() -> void:
	var error := get_tree().change_scene_to_file("res://scenes/map/map_selection.tscn")
	if error != OK:
		_return_pending = false
		_fail("返回地图失败：" + error_string(error))

func _exit_tree() -> void:
	if worker.is_started():
		worker.wait_to_finish()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
