extends Node3D
## Sole normal-entry camera writer. Consumes poses, emits only existing move/jump intent.
const ModeState = preload("res://scripts/player/play_mode_state.gd")
const Picker = preload("res://scripts/player/world_picker.gd")
const PITCH := -55.0
const MIN_DISTANCE := 16.0
const MAX_DISTANCE := 44.0
const PAN_RADIUS := 24.0
const PAN_SPEED := 12.0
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
	if _ui_blocks_pointer() or _text_has_focus(): state.clear()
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
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_MIDDLE and not event.pressed: rotating = false
		if event.pressed:
			state.clear()
			if _ui_blocks_pointer(): rotating = false

func _unhandled_input(event: InputEvent) -> void:
	if not state.available or not state.focused or _text_has_focus(): return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := _key(event)
		match key:
			KEY_1: state.set_mode(ModeState.Mode.ACTION)
			KEY_2: state.set_mode(ModeState.Mode.BUILD)
			KEY_3: state.set_mode(ModeState.Mode.MANAGE)
			KEY_ESCAPE:
				state.clear()
				state.set_mode(ModeState.Mode.ACTION)
			KEY_HOME:
				pan = Vector3.ZERO
				if management != null: management.observing = false
			KEY_Q: yaw += deg_to_rad(15)
			KEY_E: yaw -= deg_to_rad(15)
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
			MOUSE_BUTTON_RIGHT:
				if event.pressed and state.mode == ModeState.Mode.BUILD: state.set_mode(ModeState.Mode.ACTION)
		# Left click deliberately does not submit an attack or a construction command.
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion and rotating:
		yaw -= event.relative.x * 0.006
		get_viewport().set_input_as_handled()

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
	if _ui_blocks_pointer() or _text_has_focus():
		state.clear()
		rotating = false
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
		var floor_hit := Picker.ray(space, target + Vector3.UP * 128, target + Vector3.DOWN * 256, exclusions, 1)
		if not floor_hit.is_empty(): target.y = floor_hit.position.y + 1.0
	var orbit := Basis.from_euler(Vector3(deg_to_rad(PITCH), yaw, 0))
	var desired := target + orbit.z * distance
	# Keep the camera above nearby terrain/roofs; never shorten to a near-person view.
	var clearance := Picker.ray(space, desired + Vector3.UP * 128, desired + Vector3.DOWN * 256, exclusions, 1)
	if not clearance.is_empty(): desired.y = maxf(desired.y, clearance.position.y + 2.0)
	camera.global_position = desired
	camera.look_at(target)
	silhouette.global_position = focus + Vector3.UP * 0.25
	silhouette.visible = true
	_update_occlusion(focus, exclusions)
	last_hit = {} if _ui_blocks_pointer() or not state.focused else Picker.screen(camera, get_viewport().get_mouse_position(), exclusions)
	_update_preview(focus)

func _update_preview(focus: Vector3) -> void:
	preview.visible = state.mode == ModeState.Mode.BUILD and not last_hit.is_empty()
	if not preview.visible:
		preview_reason = "指向真实地形（界面上方不显示预览）"
	else:
		preview.global_position = last_hit.position + Vector3.UP * 1.0
		preview.rotation.y = preview_rotation
		if not Picker.is_ground(last_hit): preview_reason = "遮挡：命中实体而非地形"
		elif last_hit.normal.dot(Vector3.UP) < cos(deg_to_rad(MAX_PREVIEW_SLOPE)): preview_reason = "坡度过陡（超过 20°）"
		elif focus.distance_to(last_hit.position) > PAN_RADIUS: preview_reason = "超出本地规划预览范围（24m）"
		else: preview_reason = "仅几何预览；权限、占地与资源尚未校验"
		preview_material.albedo_color = Color(0.3, 0.85, 0.8, 0.45) if preview_reason.begins_with("仅几何") else Color(1, 0.35, 0.2, 0.45)
	build_status.text = preview_reason

func _update_occlusion(focus: Vector3, exclusions: Array[RID]) -> void:
	_restore_occluders()
	var ignored := exclusions.duplicate()
	for _index in range(8):
		var hit := Picker.ray(get_world_3d().direct_space_state, camera.global_position, focus, ignored, 1)
		if hit.is_empty(): break
		ignored.append(hit.rid)
		var collider: Node = hit.collider
		if not collider.is_in_group("camera_occluder"): continue
		for node in collider.find_children("*", "GeometryInstance3D", true, false):
			faded[node] = node.transparency
			node.transparency = 0.8

func _restore_occluders() -> void:
	for node in faded:
		if is_instance_valid(node): node.transparency = faded[node]
	faded.clear()

func _create_preview() -> void:
	preview = MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size = Vector3(4, 2, 3)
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
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	toolbar.add_child(row)
	for index in range(3):
		var button := Button.new()
		button.text = ["1 行动", "2 建造预览", "3 管理"][index]
		button.tooltip_text = ["移动与跳跃；攻击和交互尚未接入", "仅本地体块预览，不保存、不扣料", "查看现有居民和库存；沿用服务端任务权限"][index]
		button.toggle_mode = true
		button.custom_minimum_size = Vector2(110, 44)
		button.pressed.connect(func():
			state.clear()
			state.set_mode(index)
			button.release_focus()
			_mode_changed(state.mode))
		row.add_child(button)
		mode_buttons.append(button)
	build_panel = _panel(layer, Vector2(20, 232))
	build_panel.add_theme_font_override("font", font)
	var rows := VBoxContainer.new()
	build_panel.add_child(rows)
	var title := Label.new()
	title.text = "建筑体块 4×3m · 本地预览（不保存、不扣料）"
	rows.add_child(title)
	build_status = Label.new()
	build_status.custom_minimum_size.x = 340
	build_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(build_status)
	var submit := Button.new()
	submit.text = "提交施工：尚未实现"
	submit.disabled = true
	submit.custom_minimum_size.y = 44
	rows.add_child(submit)
	var hint := Label.new()
	hint.text = "R 旋转 · 右键 / Esc 取消 · 方向键平移"
	rows.add_child(hint)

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
