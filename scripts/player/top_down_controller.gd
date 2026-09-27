extends Node3D
## Sole normal-entry camera writer. Consumes poses, emits only existing move/jump intent.
const ModeState = preload("res://scripts/player/play_mode_state.gd")
const Picker = preload("res://scripts/player/world_picker.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
const BackpackHUD = preload("res://scripts/player/backpack_hud.gd")
var backpack_hud: Control
var queued_slot := -1
var attack_due := 0
const PITCH := -55.0
const MIN_DISTANCE := 16.0
const MAX_DISTANCE := 44.0
const PAN_RADIUS := 24.0
const PAN_SPEED := 12.0
const CAMERA_CLEARANCE := 2.0
const CAMERA_FOOTPRINT := 1.0
const MAX_PREVIEW_SLOPE := 20.0
var state := ModeState.new()
var camera: Camera3D
var actor: ArenaActor
var yaw := 0.0
var distance := 28.0
var pan := Vector3.ZERO
var rotating := false
var last_hit: Dictionary = {}
var preview: MeshInstance3D
var preview_material: StandardMaterial3D
var preview_rotation := 0.0
var preview_reason := "未命中地形"
var silhouette: MeshInstance3D
var toolbar: PanelContainer
var build_panel: PanelContainer
var build_status: Label
var mode_buttons: Array[Button] = []
var faded: Dictionary = {}
var management: Node3D
var session: LifecycleSession
var preview_cell := Vector2i.ZERO
var preview_valid := false
var build_list: VBoxContainer
var building_type := "scrap_store"
var building_picker: OptionButton
var list_revision := -1
var harvest_hint: Label
var harvest_target := ""

func _ready() -> void:
	state.changed.connect(_mode_changed)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_create_preview()
	_create_hud()
	_mode_changed(state.mode)

func bind_player(value: ArenaActor, ready: bool) -> void:
	if actor != value:
		if is_instance_valid(actor): actor.controls.manual_source = Callable()
		actor = value
		state.clear()
		if actor != null:
			actor.controls.manual_source = sample_input
			if actor.visual != null: actor.visual.visible = true
	state.set_available(ready and is_instance_valid(actor))
	if not state.available:
		preview.visible = false
		_restore_occluders()

func sample_input() -> Dictionary:
	# Sample-time guard also handles GUI opening between render frames/network ticks.
	if _text_has_focus(): state.clear()
	return state.movement(yaw)

func attach_management(value: Node3D) -> void:
	management = value
	management.set_mode_visible(state.mode == ModeState.Mode.MANAGE)

func _mode_changed(_value: int) -> void:
	rotating = false
	pan = Vector3.ZERO
	last_hit = {}
	preview.visible = false
	build_panel.visible = state.mode == ModeState.Mode.BUILD
	for index in range(mode_buttons.size()):
		mode_buttons[index].set_pressed_no_signal(index == state.mode)
	if management != null:
		management.observing = false
		management.set_mode_visible(state.mode == ModeState.Mode.MANAGE)

func _input(event: InputEvent) -> void:
	# Releases must reach us even when a GUI Control consumes the event.
	if event is InputEventKey and not event.pressed:
		state.key_event(_key(event), false)
	if event is InputEventKey and event.pressed and not _text_has_focus():
		var key := _key(event)
		# Movement is captured before GUI handling; hovering/clicking UI cannot cancel it.
		if key in ModeState.MOVEMENT_KEYS:
			state.key_event(key, true, event.echo)
			get_viewport().set_input_as_handled()
		elif state.available and state.focused and not event.echo and key >= KEY_0 and key <= KEY_9:
			_select_slot(key - KEY_0)
			get_viewport().set_input_as_handled()
		elif state.available and state.focused and not event.echo and key == KEY_B:
			backpack_hud.toggle()
			get_viewport().set_input_as_handled()
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_MIDDLE and not event.pressed: rotating = false
		if event.pressed and _ui_blocks_pointer(): rotating = false

func _unhandled_input(event: InputEvent) -> void:
	if not state.available or not state.focused or _text_has_focus(): return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := _key(event)
		match key:
			KEY_F1: state.set_mode(ModeState.Mode.ACTION)
			KEY_F2: state.set_mode(ModeState.Mode.BUILD)
			KEY_F3: state.set_mode(ModeState.Mode.MANAGE)
			KEY_ESCAPE:
				if backpack_hud.panel.visible: backpack_hud.panel.hide()
				else: state.set_mode(ModeState.Mode.ACTION)
			KEY_HOME:
				pan = Vector3.ZERO
				if management != null: management.observing = false
			KEY_Q: yaw += deg_to_rad(15)
			KEY_E: yaw -= deg_to_rad(15)
			KEY_F:
				if state.mode == ModeState.Mode.ACTION: _dig_nearest()
			KEY_G:
				if state.mode == ModeState.Mode.ACTION: _harvest_nearest("tree")
			KEY_H:
				if state.mode == ModeState.Mode.ACTION: _harvest_nearest("crop")
			KEY_R:
				if state.mode == ModeState.Mode.BUILD: preview_rotation += PI / 2.0
			_: state.key_event(key, true)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_MIDDLE: rotating = event.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed: zoom(-2)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed: zoom(2)
			MOUSE_BUTTON_LEFT:
				if event.pressed and state.mode == ModeState.Mode.ACTION: _attack(event.position)
				if event.pressed and state.mode == ModeState.Mode.BUILD and preview_valid and session != null:
					session.request_construction("plan", preview_cell, posmod(int(round(preview_rotation / (PI / 2.0))), 4), "", building_type)
			MOUSE_BUTTON_RIGHT:
				if event.pressed and state.mode == ModeState.Mode.BUILD: state.set_mode(ModeState.Mode.ACTION)
		# Placement is routed only through unhandled world input.
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion and rotating:
		yaw -= event.relative.x * 0.006
		get_viewport().set_input_as_handled()

func _backpack() -> Dictionary:
	if session == null: return Equipment.starter()
	return Equipment.backpack(session.resident_view.get("industry", {}).get("players", {}).get(session.own_id, {}))

func _select_slot(slot: int) -> void:
	queued_slot = slot # Latest intent wins while a reliable request is in flight.
	_flush_slot()

func _flush_slot() -> void:
	if queued_slot < 0 or session == null or not session.running or session.resident_view.is_empty() or not session.industry_pending.is_empty(): return
	session.request_industry("equip", "", "", true, Vector3.ZERO, "", queued_slot)
	queued_slot = -1

func _assign_slot(slot: int, item: String) -> void:
	if session == null: return
	queued_slot = -1
	session.request_industry("assign", "", "", true, Vector3.ZERO, item, slot)

func _attack(screen_position: Vector2) -> void:
	if session == null or camera == null or not is_instance_valid(actor) or actor.combat_dead: return
	if not session.running or not session.industry_pending.is_empty() or queued_slot >= 0 or Time.get_ticks_msec() < attack_due: return
	var hit := Picker.screen(camera, screen_position, [actor.get_rid()])
	var aim: Vector3
	if hit.is_empty():
		var plane := Plane(Vector3.UP, actor.position.y)
		var point: Variant = plane.intersects_ray(camera.project_ray_origin(screen_position), camera.project_ray_normal(screen_position))
		if point == null: return
		aim = point
	else: aim = hit.position
	var item := Equipment.equipped(_backpack())
	session.request_industry("shoot" if item == "gun" else "melee", "", "", true, aim)
	attack_due = Time.get_ticks_msec() + 350
	# Cosmetic feedback has no ownership over movement, jump or authoritative damage.
	if item == "gun": actor.present_shot(aim)
	else: actor.present_melee(aim, item)

func _harvest_nearest(kind: String) -> void:
	if session == null or not is_instance_valid(actor) or actor.combat_dead or not session.industry_pending.is_empty(): return
	var nearest := {}
	var distance := INF
	for vegetation in get_tree().get_nodes_in_group("harvest_vegetation"):
		var candidate: Dictionary = vegetation.nearest_resource(actor.position + Vector3.UP * 0.3, kind)
		if candidate.is_empty(): continue
		var d := actor.position.distance_squared_to(candidate.position)
		if d < distance:
			distance = d
			nearest = candidate
	if nearest.is_empty():
		session.industry_feedback = "4m 内没有可砍伐的树木" if kind == "tree" else "4m 内没有可收割的作物"
		return
	harvest_target = nearest.id
	session.industry_feedback = "砍伐中（已完成 %d/3 次）" % int(nearest.hits) if kind == "tree" else "正在收割小麦"
	session.request_industry("chop" if kind == "tree" else "harvest", "", "", true, Vector3.ZERO, nearest.id)

func _dig_nearest() -> void:
	if session == null or not is_instance_valid(actor): return
	var nearest := ""
	var distance := 4.0
	for id in session.resident_view.get("ruins", {}):
		if int(session.resident_view.ruins[id]) <= 0: continue
		var ruin: Dictionary = session.loaded.samples.ruins.get(id, {})
		if ruin.is_empty(): continue
		var p: Array = ruin.position
		var candidate := Vector2(actor.position.x, actor.position.z).distance_to(Vector2(p[0], p[1]))
		if candidate <= distance:
			distance = candidate
			nearest = id
	if nearest.is_empty():
		session.industry_feedback = "4m 内没有可挖掘的废墟"
		return
	session.request_industry("dig", "", "", true, Vector3.ZERO, nearest)

func _key(event: InputEventKey) -> int:
	return event.physical_keycode if event.physical_keycode != 0 else event.keycode

func zoom(amount: float) -> void:
	distance = clampf(distance + amount, MIN_DISTANCE, MAX_DISTANCE)

func pan_by(offset: Vector3) -> void:
	if state.mode == ModeState.Mode.ACTION: return
	pan = Vector3(pan.x + offset.x, 0, pan.z + offset.z).limit_length(PAN_RADIUS)

func _ui_blocks_pointer() -> bool:
	return get_viewport().gui_get_hovered_control() != null

func _text_has_focus() -> bool:
	var focus := get_viewport().gui_get_focus_owner()
	return focus is LineEdit or focus is TextEdit

func _physics_process(delta: float) -> void:
	state.reconcile_released_keys()
	if not is_instance_valid(actor) or camera == null or not state.available: return
	if _text_has_focus():
		state.clear()
		rotating = false
	_flush_slot()
	var pack := _backpack()
	backpack_hud.refresh(pack, session != null and not session.industry_pending.is_empty())
	actor.set_equipment(Equipment.equipped(pack))
	if harvest_hint != null:
		harvest_hint.visible = state.mode == ModeState.Mode.ACTION
		if session != null:
			var inv: Dictionary = session.resident_view.get("inventory", {})
			var progress := ""
			if not harvest_target.is_empty():
				var hits := int(session.resident_view.get("harvested", {}).get(harvest_target, 0))
				if harvest_target.begins_with("tree:"):
					progress = " · 已砍倒" if hits >= 3 else " · 砍伐 %d/3" % hits
				elif hits > 0: progress = " · 已收割"
			harvest_hint.text = "左键：朝鼠标攻击 · 斧头砍树更快、产量更高\nWASD 移动 · Space 跳跃 · B 背包\n据点木材 %d · 小麦 %d%s\n%s" % [int(inv.get("wood", 0)), int(inv.get("wheat", 0)), progress, session.industry_feedback]
	var direction := state.pan_direction()
	pan_by(Vector3(direction.x, 0, direction.y).rotated(Vector3.UP, yaw) * PAN_SPEED * delta)
	var focus := actor.global_position
	if actor.visual != null: focus = actor.visual.global_position
	if state.mode == ModeState.Mode.MANAGE and management != null:
		var resident_focus: Variant = management.focus_point()
		if resident_focus != null:
			# Lists cannot bypass the camera's distance budget from the player.
			pan = Vector3(resident_focus.x - focus.x, 0, resident_focus.z - focus.z).limit_length(PAN_RADIUS)
	var target := focus + pan
	var space := get_world_3d().direct_space_state
	var exclusions: Array[RID] = [actor.get_rid()]
	# On slopes, a panned focus tracks real collision height, not a fixed plane.
	if pan.length_squared() > 0.001:
		var floor_hit := Picker.ray(space, target + Vector3.UP * camera.far, target + Vector3.DOWN * camera.far, exclusions, 1)
		if not floor_hit.is_empty(): target.y = floor_hit.position.y + 1.0
	var orbit := Basis.from_euler(Vector3(deg_to_rad(PITCH), yaw, 0))
	var desired := target + orbit.z * distance
	# Probe the near-plane footprint as well as the optical centre. The query
	# starts above the render budget, so a tall cliff cannot enclose its origin.
	desired = _clear_camera(space, desired, exclusions)
	camera.global_position = desired
	camera.look_at(target)
	silhouette.global_position = focus + Vector3.UP * 0.25
	# Maintain a readable local marker when exceptional terrain lifts the camera.
	silhouette.scale = Vector3.ONE * maxf(1.0, camera.global_position.distance_to(focus) / 28.0)
	silhouette.visible = true
	_update_occlusion(focus, exclusions)
	last_hit = {} if _ui_blocks_pointer() or not state.focused else Picker.screen(camera, get_viewport().get_mouse_position(), exclusions)
	_update_preview(focus)

func _clear_camera(space: PhysicsDirectSpaceState3D, desired: Vector3, exclusions: Array[RID]) -> Vector3:
	var height := desired.y
	for x in [-1.0, 0.0, 1.0]:
		for z in [-1.0, 0.0, 1.0]:
			var point := desired + Vector3(x, 0, z) * CAMERA_FOOTPRINT
			var hit := Picker.ray(space, point + Vector3.UP * camera.far, point + Vector3.DOWN * camera.far, exclusions, 1)
			if not hit.is_empty(): height = maxf(height, hit.position.y + CAMERA_CLEARANCE)
	return Vector3(desired.x, height, desired.z)

func _update_preview(focus: Vector3) -> void:
	preview_valid = false
	preview.visible = state.mode == ModeState.Mode.BUILD and not last_hit.is_empty()
	if not preview.visible:
		preview_reason = "指向真实地形（界面上方不显示预览）"
	else:
		preview.global_position = last_hit.position + Vector3.UP
		preview.rotation.y = preview_rotation
		if not Picker.is_ground(last_hit): preview_reason = "遮挡：命中实体而非地形"
		elif last_hit.normal.dot(Vector3.UP) < cos(deg_to_rad(MAX_PREVIEW_SLOPE)): preview_reason = "坡度过陡（超过 20°）"
		elif focus.distance_to(last_hit.position) > PAN_RADIUS: preview_reason = "超出建造范围（24m）"
		elif session == null or session.resident_view.is_empty(): preview_reason = "等待现场状态；暂不能提交"
		elif not session.construction_pending.is_empty(): preview_reason = "请求处理中，请等待确认"
		elif not session.resident_view.get("can_assign", false): preview_reason = "请先在此区块部署星舰或建立自己的据点"
		elif int(session.resident_view.inventory.scrap) < 4: preview_reason = "材料不足：需要 4 废料；请先安排居民回收"
		else:
			var origin: Array = session.resident_view.construction_origin
			preview_cell = Vector2i(((Vector2(last_hit.position.x, last_hit.position.z) - Vector2(origin[0], origin[1])) / 2.0).round())
			preview.global_position.x = float(origin[0]) + preview_cell.x * 2.0
			preview.global_position.z = float(origin[1]) + preview_cell.y * 2.0
			preview_valid = preview_cell.x >= 2 and preview_cell.y >= 2 and preview_cell.x <= 30 and preview_cell.y <= 30
			preview_reason = "左键规划 · 扣除 4 废料\n服务器将检查整块占地、实体与居民通路" if preview_valid else "超出现场施工网格"
		preview_material.albedo_color = Color(0.3, 0.85, 0.8, 0.45) if preview_valid else Color(1, 0.35, 0.2, 0.45)
	build_status.text = preview_reason
	if session != null:
		build_status.text += "\n" + session.construction_feedback
		_update_build_list()

func _update_build_list() -> void:
	var data: Dictionary = session.resident_view.get("construction", {})
	var revision_number := int(data.get("revision", -1))
	# Permission/pending changes must refresh cancellation affordances too.
	for button: Node in build_list.get_children():
		if button is Button:
			button.disabled = not session.running or not session.construction_pending.is_empty() or not session.resident_view.get("can_assign", false)
	if revision_number == list_revision: return
	list_revision = revision_number
	for child in build_list.get_children():
		build_list.remove_child(child)
		child.queue_free()
	var buildings: Dictionary = data.get("buildings", {})
	var ids: Array = buildings.keys()
	ids.sort_custom(func(a: String, b: String):
		if buildings[a].status != buildings[b].status:
			return buildings[a].status == "constructing"
		return a < b)
	for id: String in ids:
		var building: Dictionary = buildings[id]
		if building.status == "cancelled": continue
		var row := Label.new()
		row.text = "%s (%d, %d) · %s" % [{"scrap_store": "仓台", "farm": "农田", "hospital": "医院"}.get(building.get("type", "scrap_store"), "建筑"), building.cell[0], building.cell[1], "已完成" if building.status == "completed" else "设备施工 %d/5" % building.progress]
		build_list.add_child(row)
		if building.status == "constructing" and building.get("owner", session.own_id) == session.own_id:
			var cancel := Button.new()
			cancel.text = "取消施工 · 退回 4 废料"
			cancel.custom_minimum_size.y = 44
			cancel.disabled = not session.running or not session.construction_pending.is_empty() or not session.resident_view.get("can_assign", false)
			cancel.pressed.connect(func(): session.request_construction("cancel", Vector2i.ZERO, 0, id))
			build_list.add_child(cancel)

func _update_occlusion(focus: Vector3, exclusions: Array[RID]) -> void:
	var visible_occluders: Dictionary = {}
	var ignored := exclusions.duplicate()
	for _index in range(8):
		var hit := Picker.ray(get_world_3d().direct_space_state, camera.global_position, focus, ignored, 1)
		if hit.is_empty(): break
		ignored.append(hit.rid)
		var collider: Node = hit.collider
		if not collider.is_in_group("camera_occluder"): continue
		for node in collider.find_children("*", "MeshInstance3D", true, false):
			visible_occluders[node] = true
			if faded.has(node) or node.mesh == null: continue
			# Material alpha works on both Forward+ and Compatibility. Never mutate
			# shared resources, and retain each surface's original material.
			var originals: Array = []
			var override: Material = node.material_override
			for surface in node.mesh.get_surface_count():
				originals.append(node.get_surface_override_material(surface))
				var source: Material = node.get_active_material(surface)
				if source != null and not source is BaseMaterial3D:
					node.set_surface_override_material(surface, source)
					continue # Preserve custom shader appearance; local marker remains visible.
				var material: BaseMaterial3D = source.duplicate() if source is BaseMaterial3D else StandardMaterial3D.new()
				material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				material.albedo_color.a *= 0.2
				node.set_surface_override_material(surface, material)
			node.material_override = null
			faded[node] = {"override": override, "surfaces": originals}
	for node in faded.keys():
		if not visible_occluders.has(node): _restore_occluder(node)

func _restore_occluder(node) -> void:
	if is_instance_valid(node):
		node.material_override = faded[node].override
		for surface in faded[node].surfaces.size():
			node.set_surface_override_material(surface, faded[node].surfaces[surface])
	faded.erase(node)

func _restore_occluders() -> void:
	for node in faded.keys(): _restore_occluder(node)

func _create_preview() -> void:
	preview = MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size = Vector3(4, 2, 2)
	preview.mesh = shape
	preview_material = StandardMaterial3D.new()
	preview_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	preview.material_override = preview_material
	preview.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(preview)
	preview.visible = false
	silhouette = MeshInstance3D.new()
	var marker := SphereMesh.new()
	marker.radius = 0.45
	marker.height = 0.9
	silhouette.mesh = marker
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.4, 1, 0.85, 0.5)
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.no_depth_test = true
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	silhouette.material_override = material
	silhouette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(silhouette)
	silhouette.visible = false

func _panel(parent: Node, at: Vector2) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.position = at
	var style := StyleBoxFlat.new()
	style.bg_color = Color("172c3d")
	style.content_margin_left = 12
	style.content_margin_right = 12
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	panel.add_theme_stylebox_override("panel", style)
	parent.add_child(panel)
	return panel

func _create_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	toolbar = _panel(layer, Vector2(20, 112))
	toolbar.add_theme_font_override("font", font)
	var toolbar_rows := VBoxContainer.new()
	toolbar.add_child(toolbar_rows)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	toolbar_rows.add_child(row)
	for index in range(3):
		var button := Button.new()
		button.text = ["F1 行动", "F2 建造", "F3 管理"][index]
		button.tooltip_text = ["WASD 移动 · Space 跳跃 · B 背包 · 0–9 装备 · 左键攻击；装备枪械后射击", "规划废料仓台；获批扣料，设备自动施工", "查看现有居民和库存；沿用服务端任务权限"][index]
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(110, 44)
		button.pressed.connect(func():
			state.clear()
			state.set_mode(index)
			button.release_focus()
			_mode_changed(state.mode))
		row.add_child(button)
		mode_buttons.append(button)
	harvest_hint = Label.new()
	harvest_hint.custom_minimum_size.x = 340
	harvest_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	harvest_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	toolbar_rows.add_child(harvest_hint)
	build_panel = _panel(layer, Vector2(20, 232))
	build_panel.add_theme_font_override("font", font)
	var content_scroll := ScrollContainer.new()
	content_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	build_panel.add_child(content_scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_scroll.add_child(rows)
	var title := Label.new()
	title.text = "规划建筑 4×2m · 成本 4 废料"
	var types := OptionButton.new()
	building_picker = types
	types.custom_minimum_size.y = 44
	for text in ["仓台 · 加工材料", "农田 · 小麦／药材／果子", "医院 · 2 药材 → 1 医药"]: types.add_item(text)
	types.item_selected.connect(func(index: int): building_type = ["scrap_store", "farm", "hospital"][index])
	rows.add_child(types)
	rows.add_child(title)
	build_status = Label.new()
	build_status.custom_minimum_size = Vector2(340, 110)
	build_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(build_status)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(340, 160)
	rows.add_child(scroll)
	build_list = VBoxContainer.new()
	scroll.add_child(build_list)
	var hint := Label.new()
	hint.text = "R 旋转 · 右键 / Esc 取消 · 方向键平移"
	rows.add_child(hint)
	backpack_hud = BackpackHUD.new()
	layer.add_child(backpack_hud)
	backpack_hud.equip_requested.connect(_select_slot)
	backpack_hud.assign_requested.connect(_assign_slot)
	get_viewport().size_changed.connect(_layout_hud)
	_layout_hud()

func _layout_hud() -> void:
	var viewport := get_viewport().get_visible_rect().size
	build_panel.size = Vector2(380, maxf(140, viewport.y - 340))

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		state.set_focused(false)
		rotating = false
		if preview != null: preview.visible = false
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		state.set_focused(true)

func _exit_tree() -> void:
	_restore_occluders()
	if is_instance_valid(actor): actor.controls.manual_source = Callable()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
