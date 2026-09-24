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
var medical_picker: OptionButton
var medical_hint: Label
var heal: Button
var revive: Button
var medical_ids: Array = []
var building_picker: OptionButton
var building_ids: Array = []
var rows: VBoxContainer
const Art = preload("res://scripts/art/batch_01.gd")
var enemy_model: Node3D
var wreck: MeshInstance3D
var last_enemy_health := 100
var last_defense_status := "ready"
var destruction_remaining := 0.0
var presented_health: Dictionary = {}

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
	medical_hint = Label.new()
	medical_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(medical_hint)
	medical_picker = OptionButton.new()
	medical_picker.custom_minimum_size.y = 44
	rows.add_child(medical_picker)
	heal = presentation._button(rows, "治疗 +50 生命 · 1 加工材料", func(): request_medical("heal"))
	revive = presentation._button(rows, "复苏至 50 生命 · 1 加工材料", func(): request_medical("revive"))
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
	enemy_model = Art.actor("enemy_melee", enemy, Vector3(0, -0.8, 0))
	wreck = Art.prop("enemy_wreck", self)
	wreck.hide()
	enemy_label = Label3D.new()
	enemy_label.font = presentation.display_font
	enemy_label.font_size = 40
	enemy_label.pixel_size = 0.008
	enemy_label.position.y = 1.3
	enemy.add_child(enemy_label)
	enemy.hide()

func _process(delta: float) -> void:
	if session == null or session.resident_view.is_empty(): return
	var view := session.resident_view
	var data: Dictionary = view.get("industry", {"order": {}, "defense": {"status": "ready"}, "players": {}})
	var event: Dictionary = data.defense
	var active: bool = event.status == "active"
	enemy.visible = active
	enemy.collision_layer = 2 if active else 0
	if active:
		var movement: Vector3 = view.enemy_position - enemy.position
		enemy.position = view.enemy_position
		if int(event.health) < last_enemy_health: enemy_model.one_shot("hit")
		enemy_model.present(delta, movement)
		last_enemy_health = int(event.health)
		enemy_label.text = "敌机 %d/100 · 剩余 %d 步" % [event.health, 90 - int(event.steps)]
	if event.status == "won" and last_defense_status != "won":
		wreck.position = Vector3(view.get("enemy_position", enemy.position)) + Vector3(0, -0.8, 0)
		wreck.rotation.y = enemy_model.rotation.y
		if last_defense_status == "active":
			destruction_remaining = 1.0
			enemy_model.one_shot("destroy")
	if event.status == "won":
		destruction_remaining = maxf(0.0, destruction_remaining - delta)
		enemy.visible = destruction_remaining > 0.0
	else: destruction_remaining = 0.0
	enemy_label.visible = active
	wreck.visible = event.status == "won" and destruction_remaining <= 0.0
	last_defense_status = event.status
	# Pose reactions follow confirmed health changes; they never predict damage.
	for index in mini(session.actor_ids.size(), session.actors.size()):
		var id: String = session.actor_ids[index]
		var health := int(data.players.get(id, {}).get("health", 100))
		if presented_health.has(id) and health < int(presented_health[id]):
			var actor: ArenaActor = session.actors[index]
			if actor.art_model != null and health > 0: actor.art_model.one_shot("hit")
			if active: enemy_model.one_shot("attack")
		presented_health[id] = health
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
	update_medical(view, data, enabled, ids)
	hud.text = "生命 %d/100 · 防御：%s\n行动模式左键射击 · 射程 24m · 每秒一发\n%s" % [life, event_text, ("已死亡；战斗结束后按 3 打开管理，由所有者复苏" if active else "已死亡；按 3 打开管理，由所有者消耗 1 材料复苏") if life <= 0 else session.industry_feedback]

func request_medical(action: String) -> void:
	if building_picker.selected < 0 or medical_picker.selected < 0: return
	session.request_industry(action, str(building_picker.get_item_metadata(building_picker.selected)), "", true, Vector3.ZERO, str(medical_picker.get_item_metadata(medical_picker.selected)))

func update_medical(view: Dictionary, data: Dictionary, enabled: bool, ids: Array) -> void:
	var targets: Array = session.actor_ids.duplicate()
	targets.sort()
	if targets != medical_ids:
		var selected := session.own_id
		if medical_picker.selected >= 0:
			selected = str(medical_picker.get_item_metadata(medical_picker.selected))
		medical_ids = targets
		medical_picker.clear()
		for id in targets:
			medical_picker.add_item("")
			medical_picker.set_item_metadata(medical_picker.item_count - 1, id)
		var index := targets.find(selected)
		if index >= 0: medical_picker.select(index)
	for index in targets.size():
		var id: String = str(targets[index])
		var life := int(data.players.get(id, {}).get("health", 100))
		medical_picker.set_item_text(index, "%s · %d/100%s" % ["自己" if id == session.own_id else id.left(12), life, " · 已死亡" if life == 0 else ""])
	var target := "" if medical_picker.selected < 0 else str(medical_picker.get_item_metadata(medical_picker.selected))
	var health := int(data.players.get(target, {}).get("health", 100))
	var reason := "选择医疗对象与上方完工仓台；远程医疗，角色留在原地"
	var available: bool = enabled and not ids.is_empty() and not target.is_empty() and data.defense.status != "active" and int(view.inventory.get("alloy", 0)) >= 1
	if not view.get("can_assign", false): reason = "医疗仅由殖民地所有者发起，可为在线旁观者治疗"
	elif not enabled: reason = "正在同步或等待操作结果，请稍候"
	elif data.defense.status == "active": reason = "战斗中无法医疗；等待敌机击毁或撤退"
	elif ids.is_empty(): reason = "医疗需要一个完工仓台"
	elif target.is_empty(): reason = "没有在线医疗对象"
	elif int(view.inventory.get("alloy", 0)) < 1: reason = "医疗需要 1 加工材料；请安排居民继续加工"
	elif health >= 100: reason = "所选角色生命已满，无需治疗"
	heal.disabled = not available or health <= 0 or health >= 100
	revive.disabled = not available or health > 0
	medical_hint.text = "医疗与复苏 · 累计消耗 %d 材料\n%s" % [int(data.get("medical_alloy_spent", 0)), reason]
