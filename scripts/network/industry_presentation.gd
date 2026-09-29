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
var farm_picker: OptionButton
var crop_picker: OptionButton
var plant: Button
var repair: Button
var take_medicine: Button
var die: Button
var respawn: Button
var base_markers: Dictionary = {}
var farm_ids: Array = []
const Equipment = preload("res://scripts/player/equipment.gd")
var workshop_panel: VBoxContainer
var vehicle_panel: VBoxContainer
var vehicles: Node3D

func _ready() -> void:
	session = get_parent().get_parent() as LifecycleSession
	var presentation: Node3D = get_parent()
	rows = VBoxContainer.new()
	presentation.panel.get_child(0).get_child(0).add_child(rows)
	workshop_panel = preload("res://scripts/player/workshop_panel.gd").new()
	workshop_panel.session = session
	rows.add_child(workshop_panel)
	vehicle_panel = preload("res://scripts/player/vehicle_panel.gd").new()
	vehicle_panel.session = session
	vehicle_panel.host = self
	rows.add_child(vehicle_panel)
	vehicles = preload("res://scripts/network/vehicle_presentation.gd").new()
	vehicles.session = session
	vehicles.font = presentation.display_font
	add_child(vehicles)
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
	defense = presentation._button(rows, "发起据点防御 · 可重复", func(): session.request_industry("start"))
	repair = presentation._button(rows, "修复基地 · 2 加工材料", func(): session.request_industry("repair"))
	farm_picker = OptionButton.new()
	farm_picker.custom_minimum_size.y = 44
	rows.add_child(farm_picker)
	crop_picker = OptionButton.new()
	crop_picker.custom_minimum_size.y = 44
	for crop in ["小麦", "药材", "果子"]: crop_picker.add_item(crop)
	rows.add_child(crop_picker)
	plant = presentation._button(rows, "设定农田作物 · 10 秒产出 1", func():
		if farm_picker.selected >= 0:
			session.request_industry("crop", str(farm_picker.get_item_metadata(farm_picker.selected)), "", true, Vector3.ZERO, ["wheat", "herbs", "fruit"][crop_picker.selected]))
	medical_hint = Label.new()
	medical_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(medical_hint)
	medical_picker = OptionButton.new()
	medical_picker.custom_minimum_size.y = 44
	rows.add_child(medical_picker)
	take_medicine = presentation._button(rows, "携带 1 医药 · 从据点库存取出", func(): session.request_industry("take_medicine"))
	heal = presentation._button(rows, "使用医药 · 恢复 50 生命", func(): request_medical("heal"))
	revive = presentation._button(rows, "救治倒地角色 · 1 医药", func(): request_medical("revive"))
	die = presentation._button(rows, "放弃救治 · 死亡", func(): session.request_industry("die"))
	respawn = presentation._button(rows, "在主星舰处重生", func(): session.request_industry("respawn"))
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
	hud.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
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
	hud.position = Vector2(20, get_viewport().get_visible_rect().size.y - (176 if session.top_down != null else 92))
	hud.size.x = maxf(200, get_viewport().get_visible_rect().size.x - 40)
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
		if buildings[id].status == "completed" and buildings[id].get("type", "scrap_store") == "scrap_store" and buildings[id].get("owner", session.own_id) == session.own_id: ids.append(id)
	ids.sort()
	if ids != building_ids:
		building_ids = ids
		building_picker.clear()
		for id in ids:
			var cell: Array = buildings[id].cell
			building_picker.add_item("仓台 (%d, %d)" % [cell[0], cell[1]])
			building_picker.set_item_metadata(building_picker.item_count - 1, id)
	var enabled: bool = session.running and view.get("can_assign", false) and session.industry_pending.is_empty() and Time.get_ticks_msec() - int(get_parent().received_at) <= 3000
	workshop_panel.refresh(view, enabled)
	# Vehicles are campaign assets; legacy single-owner fields have none.
	vehicle_panel.visible = view.has("campaign")
	if vehicle_panel.visible: vehicle_panel.refresh(view, enabled)
	configure.disabled = not enabled or ids.is_empty() or get_parent().selected_id.is_empty() or data.order.get("phase", "idle") != "idle"
	pause.disabled = not enabled or not data.order.get("enabled", false)
	defense.disabled = not enabled or event.status == "active" or (event.status != "ready" and not view.has("campaign"))
	label.text = "加工材料 %d/20 · %s\n%s" % [int(view.inventory.get("alloy", 0)), str(view.get("industry_status", "未配置加工")), session.industry_feedback]
	# Life belongs to the admitted identity, not a live ENet peer. The transport
	# can close one frame before this presentation is freed on disconnect.
	var life := int(data.players.get(session.own_id, {}).get("health", 100))
	var event_text: String = {"ready": "未触发", "active": "危险！居民避险", "won": "敌机已击毁 · 劳动恢复", "retreated": "敌机已撤退 · 劳动恢复"}.get(event.status, str(event.status))
	update_medical(view, data, enabled, ids)
	if view.has("campaign"):
		update_campaign(view, data, enabled)
		return
	hud.text = "生命 %d/100 · 防御：%s\n左键近战 · 装备枪械后射击（24m）\n%s" % [life, event_text, ("已死亡；战斗结束后按 F3 打开管理，由所有者复苏" if active else "已死亡；按 F3 打开管理，由所有者消耗 1 材料复苏") if life <= 0 else session.industry_feedback]

func request_medical(action: String) -> void:
	if medical_picker.selected < 0: return
	var station := "" if building_picker.selected < 0 else str(building_picker.get_item_metadata(building_picker.selected))
	session.request_industry(action, station, "", true, Vector3.ZERO, str(medical_picker.get_item_metadata(medical_picker.selected)))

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
		medical_picker.set_item_text(index, "%s · %d/%d%s" % ["自己" if id == session.own_id else id.left(12), life, Equipment.max_health(data.players.get(id, {})), " · 已死亡" if life == 0 else ""])
	var target := "" if medical_picker.selected < 0 else str(medical_picker.get_item_metadata(medical_picker.selected))
	var health := int(data.players.get(target, {}).get("health", 100))
	var maximum := Equipment.max_health(data.players.get(target, {}))
	var reason := "选择医疗对象与上方完工仓台；远程医疗，角色留在原地"
	var available: bool = enabled and not ids.is_empty() and not target.is_empty() and data.defense.status != "active" and int(view.inventory.get("alloy", 0)) >= 1
	if not view.get("can_assign", false): reason = "医疗仅由殖民地所有者发起，可为在线旁观者治疗"
	elif not enabled: reason = "正在同步或等待操作结果，请稍候"
	elif data.defense.status == "active": reason = "战斗中无法医疗；等待敌机击毁或撤退"
	elif ids.is_empty(): reason = "医疗需要一个完工仓台"
	elif target.is_empty(): reason = "没有在线医疗对象"
	elif int(view.inventory.get("alloy", 0)) < 1: reason = "医疗需要 1 加工材料；请安排居民继续加工"
	elif health >= maximum: reason = "所选角色生命已满，无需治疗"
	heal.disabled = not available or health <= 0 or health >= maximum
	revive.disabled = not available or health > 0
	medical_hint.text = "医疗与复苏 · 累计消耗 %d 材料\n%s" % [int(data.get("medical_alloy_spent", 0)), reason]

func update_campaign(view: Dictionary, data: Dictionary, enabled: bool) -> void:
	var own: Dictionary = data.players.get(session.own_id, {})
	var life := str(own.get("life", "alive"))
	var inv: Dictionary = view.inventory
	var target := "" if medical_picker.selected < 0 else str(medical_picker.get_item_metadata(medical_picker.selected))
	var patient: Dictionary = data.players.get(target, {})
	var medicine := int(own.get("items", {}).get("medicine", 0))
	take_medicine.disabled = not enabled or life != "alive" or int(inv.get("medicine", 0)) <= 0 or medicine >= 20
	var usable := session.running and session.industry_pending.is_empty() and life == "alive" and medicine > 0 and not target.is_empty()
	heal.disabled = not usable or patient.get("life", "alive") != "alive" or int(patient.get("health", 100)) >= Equipment.max_health(patient)
	revive.disabled = not usable or patient.get("life") != "downed"
	for index in medical_picker.item_count:
		var id := str(medical_picker.get_item_metadata(index))
		var p: Dictionary = data.players.get(id, {})
		medical_picker.set_item_text(index, "%s · %d/%d · %s" % ["自己" if id == session.own_id else id.left(8), p.get("health", 100), Equipment.max_health(p), {"alive": "存活", "downed": "倒地", "dead": "死亡"}.get(p.get("life", "alive"), "存活")])
	medical_hint.text = "随身医药 %d · 据点库存 %d\n4m 内使用医药治疗或救起倒地角色。\n医院每 10 秒消耗 2 药材，生产 1 医药。\n倒地不能自救；死亡后请进入星舰区块重生。" % [medicine, inv.get("medicine", 0)]
	die.disabled = not session.running or not session.industry_pending.is_empty() or life != "downed"
	respawn.disabled = not session.running or not session.industry_pending.is_empty() or life != "dead" or own.get("ship_status") != "active" or own.get("ship_block") != view.campaign.block
	var base: Dictionary = view.campaign.assets.get(session.own_id, {})
	repair.disabled = not enabled or life != "alive" or data.defense.status == "active" or int(inv.get("alloy", 0)) < 2 or (int(base.get("health", 200)) >= 200 and int(base.get("shield", 100)) >= 100)
	defense.disabled = not enabled or life != "alive" or data.defense.status == "active" or int(base.get("shield", 0)) <= 0 or Time.get_unix_time_from_system() < float(data.defense.get("ended_at", 0)) + 10
	var farms: Array = []
	for id in view.construction.buildings:
		var b: Dictionary = view.construction.buildings[id]
		if b.get("owner") == session.own_id and b.type == "farm" and b.status == "completed": farms.append(id)
	farms.sort()
	if farms != farm_ids:
		farm_ids = farms
		farm_picker.clear()
		for id in farms:
			farm_picker.add_item("农田 (%d,%d)" % [view.construction.buildings[id].cell[0], view.construction.buildings[id].cell[1]])
			farm_picker.set_item_metadata(farm_picker.item_count - 1, id)
	plant.disabled = not enabled or life != "alive" or farms.is_empty()
	label.text = "自有库存 · 材料 %d · 木材 %d · 小麦 %d · 药材 %d · 果子 %d\n防御第 %d 轮 · %s\n%s" % [inv.get("alloy", 0), inv.get("wood", 0), inv.get("wheat", 0), inv.get("herbs", 0), inv.get("fruit", 0), data.defense.get("round", 0), {"ready": "可发起", "active": "战斗中", "won": "胜利，奖励 2 材料", "lost": "基地失守", "retreated": "敌机撤退"}.get(data.defense.status, data.defense.status), session.industry_feedback]
	var guidance := "左键朝鼠标近战 · 装备枪械后射击（24m）· B 背包 · 0–9 换装"
	if life == "downed": guidance = "已倒地：等待他人用医药救治，或在管理面板选择死亡"
	elif life == "dead": guidance = "已死亡：到星舰区块 %s 重生" % own.get("ship_block", "未部署")
	if own.get("ship_status") == "escaping": guidance = "星舰逃亡中：返回地图，选择新的星舰区块重新发展"
	hud.text = "生命 %d/%d · 个人护盾 %d/100 · 基地防线 %d/100 · 基地生命 %d/200\n%s" % [own.get("health", 100), Equipment.max_health(own), Equipment.shield_points(own), base.get("shield", 0), base.get("health", 0), guidance]
	present_bases(view)

func present_bases(view: Dictionary) -> void:
	for id in view.campaign.assets:
		var base: Dictionary = view.campaign.assets[id]
		if not base_markers.has(id):
			var marker := MeshInstance3D.new()
			var mesh := CylinderMesh.new()
			mesh.top_radius = 1.5 if base.kind == "ship" else 0.8
			mesh.bottom_radius = 2.0 if base.kind == "ship" else 1.0
			mesh.height = 1.8
			marker.mesh = mesh
			var material := StandardMaterial3D.new()
			material.albedo_color = Color("60c3b3") if id == session.own_id else Color("d36d60")
			marker.material_override = material
			var caption := Label3D.new()
			caption.name = "Caption"
			caption.font = get_parent().display_font
			caption.font_size = 32
			caption.pixel_size = 0.01
			caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			caption.position.y = 2
			marker.add_child(caption)
			var target := StaticBody3D.new()
			target.collision_layer = 2
			target.collision_mask = 0
			var collision := CollisionShape3D.new()
			var shape := SphereShape3D.new()
			shape.radius = 0.7
			collision.shape = shape
			target.add_child(collision)
			marker.add_child(target)
			marker.set_meta("target_body", target)
			add_child(marker)
			base_markers[id] = marker
		var node: MeshInstance3D = base_markers[id]
		if base.has("building"):
			# The replicated ConstructionSite is the actual core body/art.
			# Keep only its affiliation/health target, not a second cylinder.
			node.mesh = null
			node.get_node("Caption").position.y = 3.5
		elif node.mesh == null:
			var mesh := CylinderMesh.new()
			mesh.top_radius = 1.5 if base.kind == "ship" else 0.8
			mesh.bottom_radius = 2.0 if base.kind == "ship" else 1.0
			mesh.height = 1.8
			node.mesh = mesh
			node.get_node("Caption").position.y = 2
		node.visible = base.status == "active"
		node.get_meta("target_body").collision_layer = 2 if node.visible else 0
		node.position = view.get("base_positions", {}).get(id, Vector3.ZERO)
		node.get_node("Caption").text = "%s %s\n防线 %d · 生命 %d" % ["自己" if id == session.own_id else "敌方", "星舰" if base.kind == "ship" else "据点", base.shield, base.health]
