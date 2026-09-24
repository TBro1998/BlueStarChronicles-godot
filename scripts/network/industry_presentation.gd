extends Node3D
## Replicated presentation only: no health arithmetic or production timers.
var session: LifecycleSession
var enemy: StaticBody3D
var enemy_label: Label3D
var hud: Label
var label: Label
var configure: Button
var pause: Button
var defense: Button
var building_picker: OptionButton
var building_ids: Array = []
var rows: VBoxContainer

func _ready() -> void:
	session = get_parent().get_parent() as LifecycleSession
	var presentation: Node3D = get_parent()
	rows = VBoxContainer.new()
	presentation.panel.get_child(0).get_child(0).add_child(rows)
	label = Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 300
	rows.add_child(label)
	building_picker = OptionButton.new()
	building_picker.custom_minimum_size.y = 36
	rows.add_child(building_picker)
	configure = presentation._button(rows, "所选居民连续加工 · 2 废料 → 1 材料", func():
		if building_picker.selected >= 0:
			session.request_industry("configure", str(building_picker.get_item_metadata(building_picker.selected)), presentation.selected_id))
	pause = presentation._button(rows, "停止加工（先交付当前批次）", func(): session.request_industry("configure", "", "", false))
	defense = presentation._button(rows, "启动一次防御 · 敌机 ×1", func(): session.request_industry("start"))
	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Label.new()
	hud.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	hud.position = Vector2(20, -92)
	hud.add_theme_font_override("font", presentation.display_font)
	hud.add_theme_font_size_override("font_size", 17)
	hud.add_theme_color_override("font_shadow_color", Color.BLACK)
	hud.add_theme_constant_override("shadow_offset_x", 2)
	hud.add_theme_constant_override("shadow_offset_y", 2)
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(hud)
	enemy = StaticBody3D.new()
	enemy.collision_layer = 2
	enemy.collision_mask = 0
	add_child(enemy)
	var shape := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = 0.8
	shape.shape = sphere
	enemy.add_child(shape)
	var mesh := SphereMesh.new()
	mesh.radius = 0.8
	mesh.height = 1.6
	presentation._mesh(enemy, mesh, Color("e85e50"), Vector3.ZERO)
	enemy_label = Label3D.new()
	enemy_label.font = presentation.display_font
	enemy_label.font_size = 40
	enemy_label.pixel_size = 0.008
	enemy_label.position.y = 1.3
	enemy.add_child(enemy_label)
	enemy.hide()

func _process(_delta: float) -> void:
	if session == null or session.resident_view.is_empty(): return
	var view := session.resident_view
	var data: Dictionary = view.get("industry", {"order": {}, "defense": {"status": "ready"}, "players": {}})
	var event: Dictionary = data.defense
	var active: bool = event.status == "active"
	enemy.visible = active
	enemy.collision_layer = 2 if active else 0
	if active:
		enemy.position = view.enemy_position
		enemy_label.text = "敌机 %d/100 · 剩余 %d 步" % [event.health, 90 - int(event.steps)]
	var ids: Array = []
	var buildings: Dictionary = view.get("construction", {}).get("buildings", {})
	for id in buildings:
		if buildings[id].status == "completed": ids.append(id)
	ids.sort()
	if ids != building_ids:
		building_ids = ids
		building_picker.clear()
		for id in ids:
			var cell: Array = buildings[id].cell
			building_picker.add_item("仓台 (%d, %d)" % [cell[0], cell[1]])
			building_picker.set_item_metadata(building_picker.item_count - 1, id)
	var enabled: bool = session.running and view.get("can_assign", false) and session.industry_pending.is_empty() and Time.get_ticks_msec() - int(get_parent().received_at) <= 3000
	configure.disabled = not enabled or ids.is_empty() or get_parent().selected_id.is_empty() or data.order.get("phase", "idle") != "idle"
	pause.disabled = not enabled or not data.order.get("enabled", false)
	defense.disabled = not enabled or event.status != "ready" or int(view.inventory.get("alloy", 0)) < 1
	label.text = "加工材料 %d/20 · %s\n%s" % [int(view.inventory.get("alloy", 0)), str(view.get("industry_status", "未配置加工")), session.industry_feedback]
	# Life belongs to the admitted identity, not a live ENet peer. The transport
	# can close one frame before this presentation is freed on disconnect.
	var life := int(data.players.get(session.own_id, {}).get("health", 100))
	var event_text: String = {"ready": "未触发", "active": "危险！居民避险", "won": "敌机已击毁 · 劳动恢复", "retreated": "敌机已撤退 · 劳动恢复"}.get(event.status, str(event.status))
	hud.text = "生命 %d/100 · 防御：%s\n行动模式左键射击 · 射程 24m · 每秒一发\n%s" % [life, event_text, "已死亡；本阶段无复活" if life <= 0 else session.industry_feedback]
