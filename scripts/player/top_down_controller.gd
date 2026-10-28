extends Node3D
## Sole normal-entry camera writer for first-person and shoulder third-person play.
## Consumes poses, emits only existing move/jump intent. Aim is always the
## crosshair ray, so the server's reach/angle contract is unchanged.
const ModeState = preload("res://scripts/player/play_mode_state.gd")
const ViewMode = preload("res://scripts/player/view_mode.gd")
const Picker = preload("res://scripts/player/world_picker.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
const BackpackHUD = preload("res://scripts/player/backpack_hud.gd")
## Placing a block goes through the same server channel as every other industry command, so
## the client only needs the catalogue (which block, and whether it is placeable) and the id
## grammar. Neither touches a scene.
const VoxelBlockCatalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const VoxelMine = preload("res://scripts/world/voxel/voxel_mine.gd")
## The pointer is process-global state shared with every other scene, so this controller
## claims it through the one authority rather than writing `Input.mouse_mode` itself.
const Pointer = preload("res://scripts/player/pointer_authority.gd")
const MouseLook = preload("res://scripts/player/mouse_look.gd")
const EquipmentVisual = preload("res://scripts/player/equipment_visual.gd")

## Where the free-look camera sits when neither a shooter mode nor the shoulder
## boom needs the pointer. All three play modes use this rig now.
const PAN_RADIUS := 24.0
const PAN_SPEED := 12.0
const CAMERA_CLEARANCE := 0.25
const MAX_PREVIEW_SLOPE := 20.0
const BUILD_REACH := 24.0
## Head bob is first-person only; the third-person boom never inherits it.
const BOB_AMPLITUDE := 0.045
const BOB_FREQUENCY := 1.9
## Held item as seen from the eye: lower right of the lens. Tools stand upright and lean
## forward; the rifle already points down -Z, so it only needs to sit lower and closer.
const HAND_TOOL_REST := Vector3(0.42, -0.52, -0.7)
const HAND_TOOL_TILT := Vector3(-0.35, 0.3, 0.15)
const HAND_GUN_REST := Vector3(0.32, -0.32, -0.55)
const HAND_GUN_TILT := Vector3(0.0, 0.08, 0.0)
const HAND_SWING_SECONDS := 0.25
const HEART := [" XX XX ", "XXXXXXX", "XXXXXXX", " XXXXX ", "  XXX  ", "   X   "]
const CROSSHAIR_ARMS := [Rect2(-8, -1, 17, 2), Rect2(-1, -8, 2, 17)]
const HEARTS := 10
const HEART_COLUMNS := 7
const HEART_SCALE := 3
const HEART_FULL := Color("e23b3b")
const HEART_EMPTY := Color(0.08, 0.08, 0.1, 0.65)

var state := ModeState.new()
var view: ViewMode = ViewMode.new()
var camera: Camera3D
var actor: ArenaActor
var yaw := 0.0
var pan := Vector3.ZERO
var rotating := false
var mouse := MouseLook.new()
## Esc, or leaving the window, hands the pointer back until the player clicks the game or
## presses Esc again. Without it every mode change and focus event would re-lock the cursor.
var paused := false
## Capturing warps the OS cursor, so the first motion event after it is not the player's.
var skip_motion := false
var attack_held := false
var place_held := false
var vitals: Control
var health := 100
var health_limit := 100
var held_item := ""
var hint_tween: Tween
var pause_label: Label
var place_label: Label
## The physics tick measures where the camera may sit (collision, bob); the render frame only
## turns it. These carry the measurement from one to the other.
var boom_ready := false
var boom_base := Vector3.ZERO
var boom_used := 0.0
var boom_floor := -INF
var eye_bob := 0.0
var hand: Node3D
var hand_model: Node3D
var hand_item := "?"
var hand_rest := HAND_TOOL_REST
var hand_tilt := HAND_TOOL_TILT
var hand_swing := 0.0
var last_hit: Dictionary = {}
var preview: MeshInstance3D
var preview_material: StandardMaterial3D
var preview_rotation := 0.0
var preview_reason := "未命中地形"
var silhouette: MeshInstance3D
var crosshair: Control
var view_hint: Label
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
## Terrain editing shares the build panel and the preview box. `terrain_kind`
## empty means building placement; otherwise the box shows the patch footprint.
var terrain_kind := ""
var terrain_radius := 2
var terrain_height := 0.0
var terrain_height_label: Label
## Build block the player will place with right click in ACTION mode, and its index in
## `VoxelBlockCatalog.PLACEABLE`. Cycled with Q, because every other digit and letter near the
## left hand is already taken by movement, slots, view and crouch.
var place_block := VoxelBlockCatalog.BLOCK_FLOOR
var place_due := 0
var terrain_buttons: Array[Button] = []
var building_picker: OptionButton
var list_revision := -1
var harvest_hint: Label
var backpack_hud: Control
var queued_slot := -1
var attack_due := 0
var bob_phase := 0.0
var bob_weight := 0.0
## Last stance the actor actually occupied, so the eye only moves on real change.
var standing := true
## Toggling the view must not fight the OS pointer while a panel owns it.
var captured := false
var pointer: Node

func _ready() -> void:
	pointer = Pointer.resolve(get_tree())
	state.changed.connect(_mode_changed)
	view.changed.connect(_view_changed)
	_release_capture()
	_create_preview()
	_create_hud()
	_create_hand()
	_mode_changed(state.mode)
	_view_changed(view.view, view.perspective)

func bind_player(value: ArenaActor, ready: bool) -> void:
	var was_available := state.available
	if actor != value:
		if is_instance_valid(actor):
			actor.controls.manual_source = Callable()
			actor.set_local_view(ViewMode.View.THIRD)
		actor = value
		state.clear()
		if actor != null:
			actor.controls.manual_source = sample_input
			if actor.visual != null: actor.visual.visible = true
			actor.set_local_view(view.view)
	state.set_available(ready and is_instance_valid(actor))
	if not state.available:
		preview.visible = false
		_release_capture()
		_restore_occluders()
	elif not was_available:
		# Spawning in takes the pointer straight away, as joining a Minecraft world does.
		paused = false
		_sync_capture()
	if state.available != was_available: _refresh_chrome()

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
	attack_held = false
	place_held = false
	preview.visible = false
	build_panel.visible = state.mode == ModeState.Mode.BUILD
	for index in range(mode_buttons.size()):
		mode_buttons[index].set_pressed_no_signal(index == state.mode)
	if management != null:
		management.observing = false
		management.set_mode_visible(state.mode == ModeState.Mode.MANAGE)
	# Choosing the action mode is a request to play, so it also ends a pause.
	if state.mode == ModeState.Mode.ACTION: paused = false
	_sync_capture()

func _view_changed(value: int, _perspective: int) -> void:
	if is_instance_valid(actor): actor.set_local_view(value)
	if is_instance_valid(camera):
		camera.near = view.near_plane()
		camera.fov = view.fov()
	# The stored boom belongs to the previous lens; the next physics tick measures a new one.
	boom_ready = false
	_refresh_chrome()

## The pointer belongs to the game only while the player is playing: action mode, window
## focused, no inventory open, and no pause asked for by Esc or by leaving the window.
func _wants_capture() -> bool:
	return state.available and state.focused and not paused and not _backpack_open() and state.mode == ModeState.Mode.ACTION

func _backpack_open() -> bool:
	return backpack_hud != null and backpack_hud.panel != null and backpack_hud.panel.visible

## Single place that reconciles what the player wants with what the OS pointer is doing.
## Mode changes, the inventory, Esc and focus changes all end here instead of each one
## deciding on its own whether to lock or free the cursor.
func _sync_capture() -> void:
	if _wants_capture():
		if not captured: _capture_pointer()
	elif captured or (pointer != null and pointer.held_by(self)):
		_release_capture()
	_refresh_chrome()

func _capture_pointer() -> void:
	if pointer == null: pointer = Pointer.resolve(get_tree())
	# The window has to hold focus for the claim to happen at all: capturing from a
	# background window is what swallowed clicks aimed at other applications.
	var granted: bool = state.available and state.focused and pointer.acquire(self)
	skip_motion = granted and not captured
	captured = granted
	_refresh_chrome()

func _release_capture() -> void:
	captured = false
	attack_held = false
	place_held = false
	if pointer != null: pointer.release(self)
	_refresh_chrome()

## A click on the game, F1, or Esc while paused. The only ways back into mouse look.
func _resume() -> void:
	paused = false
	_sync_capture()

## Esc peels one layer at a time: the inventory, then a non-action mode, then the pointer.
func _escape() -> void:
	if _backpack_open():
		backpack_hud.panel.hide()
	elif state.mode != ModeState.Mode.ACTION:
		state.set_mode(ModeState.Mode.ACTION)
	elif captured:
		paused = true
		_sync_capture()
	else:
		_resume()

func _toggle_view() -> void:
	view.toggle()
	_flash_hint("第一人称" if view.first_person() else "第三人称")

## Everything on screen that depends on who owns the pointer or which mode is active.
## The menu column only shows while the cursor is free, as the pause screen does in Minecraft.
func _refresh_chrome() -> void:
	var playing := state.available and state.mode == ModeState.Mode.ACTION and not _backpack_open()
	if crosshair != null: crosshair.visible = playing
	if place_label != null: place_label.visible = playing
	if pause_label != null: pause_label.visible = playing and state.focused and not captured
	if vitals != null: vitals.visible = state.available
	if toolbar != null: toolbar.visible = not captured

## Short message above the hotbar that fades by itself, like Minecraft's action bar.
func _flash_hint(text: String) -> void:
	if view_hint == null or not is_inside_tree(): return
	view_hint.text = text
	view_hint.modulate.a = 1.0
	if hint_tween != null and hint_tween.is_valid(): hint_tween.kill()
	hint_tween = create_tween()
	hint_tween.tween_interval(1.4)
	hint_tween.tween_property(view_hint, "modulate:a", 0.0, 0.5)

func _refresh_place_label() -> void:
	if place_label != null: place_label.text = "放置：%s（Q 切换）" % _block_name(place_block)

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
		elif state.available and not event.echo and (key == KEY_V or key == KEY_F5):
			_toggle_view()
			get_viewport().set_input_as_handled()
		elif state.available and not event.echo and key == KEY_C:
			view.set_crouch(standing)
			standing = not standing
			get_viewport().set_input_as_handled()
		elif state.focused and not event.echo and key >= KEY_0 and key <= KEY_9:
			_select_slot(key - KEY_0)
			get_viewport().set_input_as_handled()
		elif state.focused and not event.echo and (key == KEY_B or key == KEY_E):
			backpack_hud.toggle()
			get_viewport().set_input_as_handled()
		elif key == KEY_ESCAPE and captured and not event.echo:
			# A captured pointer has no GUI to offer Esc to, so it is taken here.
			_escape()
			get_viewport().set_input_as_handled()
	if event is InputEventMouseButton and not event.pressed:
		match event.button_index:
			MOUSE_BUTTON_LEFT: attack_held = false
			MOUSE_BUTTON_RIGHT: place_held = false
			MOUSE_BUTTON_MIDDLE: rotating = false
	elif event is InputEventMouseButton and _ui_blocks_pointer():
		rotating = false
	elif event is InputEventMouseMotion:
		if captured:
			# Captured motion has no meaningful position, so there is nothing to clip to the
			# window or to a hovered panel: every pixel the OS reports is the player's.
			if skip_motion: skip_motion = false
			elif state.available and state.focused: look(event.screen_relative)
		elif rotating:
			look(event.screen_relative)

## Physical mouse motion -> yaw/pitch. `screen_relative` is raw pixels, unaffected by the
## window's stretch scale. Kept separate so tests drive it directly.
func look(screen_relative: Vector2) -> void:
	var turn := mouse.step(screen_relative)
	yaw = wrapf(yaw + turn.x, -PI, PI)
	view.set_pitch(view.pitch + turn.y)

func _unhandled_input(event: InputEvent) -> void:
	if not state.available or not state.focused or _text_has_focus(): return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := _key(event)
		match key:
			KEY_F1:
				state.set_mode(ModeState.Mode.ACTION)
				_resume()
			KEY_F2: state.set_mode(ModeState.Mode.BUILD)
			KEY_F3: state.set_mode(ModeState.Mode.MANAGE)
			KEY_ESCAPE: _escape()
			KEY_HOME:
				pan = Vector3.ZERO
				if management != null: management.observing = false
			KEY_R:
				if state.mode == ModeState.Mode.BUILD: preview_rotation += PI / 2.0
			KEY_Q:
				# Cycle what right click places. Only in ACTION mode: BUILD mode's left click
				# already owns placement, and one key doing two things in one mode is how a
				# player deletes a wall they built.
				if state.mode == ModeState.Mode.ACTION:
					var options: Array = VoxelBlockCatalog.PLACEABLE
					var index := options.find(place_block)
					place_block = int(options[(index + 1) % options.size()])
					_refresh_place_label()
					_flash_hint("放置：%s" % _block_name(place_block))
			KEY_BRACKETLEFT:
				if state.mode == ModeState.Mode.BUILD and not terrain_kind.is_empty():
					terrain_height = maxf(-ConstructionAuthority.TERRAIN_HEIGHT_LIMIT, terrain_height - 0.5)
			KEY_BRACKETRIGHT:
				if state.mode == ModeState.Mode.BUILD and not terrain_kind.is_empty():
					terrain_height = minf(ConstructionAuthority.TERRAIN_HEIGHT_LIMIT, terrain_height + 0.5)
			_: state.key_event(key, true)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_MIDDLE: rotating = event.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed: _scroll(-1)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed: _scroll(1)
			MOUSE_BUTTON_LEFT:
				if not event.pressed or _ui_blocks_pointer(): return
				if state.mode == ModeState.Mode.ACTION:
					# The click that returns to the game is not also a swing.
					if not captured: _resume()
					else:
						attack_held = true
						_attack(event.position)
				elif state.mode == ModeState.Mode.BUILD and preview_valid and session != null:
					if terrain_kind.is_empty():
						session.request_construction("plan", preview_cell, posmod(int(round(preview_rotation / (PI / 2.0))), 4), "", building_type)
					else:
						session.request_terrain("edit", preview_cell, terrain_radius, terrain_height, terrain_kind)
			MOUSE_BUTTON_RIGHT:
				if not event.pressed: return
				if state.mode == ModeState.Mode.BUILD: state.set_mode(ModeState.Mode.ACTION)
				elif state.mode == ModeState.Mode.ACTION and captured:
					place_held = true
					_place(event.position)
		# Placement is routed only through unhandled world input.
		get_viewport().set_input_as_handled()

## Wheel: the hotbar while playing, as in Minecraft. The third-person boom keeps the wheel
## when the pointer is free, or with Ctrl held.
func _scroll(step: int) -> void:
	var boom_requested := Input.is_key_pressed(KEY_CTRL) and not view.first_person()
	if captured and state.mode == ModeState.Mode.ACTION and not boom_requested:
		_cycle_slot(step)
	else:
		zoom(float(step))

func _cycle_slot(step: int) -> void:
	var order: Array = Equipment.SLOT_ORDER
	var current := queued_slot if queued_slot >= 0 else int(_backpack().get("selected", 0))
	_select_slot(int(order[posmod(maxi(order.find(current), 0) + step, order.size())]))

## Put the selected build block into the empty metre in front of the crosshair.
##
## The target is the metre *before* the face that was hit, which is what `aim()` already
## returns as `previous`: placing into the hit block itself would erase it. Reach and
## emptiness are re-checked on the server, so a client that aims at a block somebody vacated
## in the meantime gets a refusal rather than a duplicate write.
func _place(screen_position: Vector2) -> void:
	if session == null or camera == null or not is_instance_valid(actor) or actor.combat_dead: return
	if not session.running or not session.industry_pending.is_empty() or session.solid == null: return
	if Time.get_ticks_msec() < place_due: return
	var at := _place_metre(screen_position)
	if at.x == VoxelMine.INVALID: return
	session.request_place(at, place_block)
	place_due = Time.get_ticks_msec() + 250

## The metre a placement would write, or the invalid sentinel when the crosshair misses.
## Shared with the ghost preview so what is drawn and what is written cannot differ.
func _place_metre(screen_position: Vector2) -> Vector3i:
	if session == null or session.surface == null or camera == null: return Vector3i(VoxelMine.INVALID, VoxelMine.INVALID, VoxelMine.INVALID)
	var point := _aim_screen() if captured or screen_position == Vector2.ZERO else screen_position
	var centre := get_viewport().get_visible_rect().size * 0.5
	if point == Vector2.ZERO: point = centre
	# A click delivered while the pointer was outside the window cannot name a block.
	if not _pointer_in_window(point): return Vector3i(VoxelMine.INVALID, VoxelMine.INVALID, VoxelMine.INVALID)
	var eye := camera.global_position
	var direction := camera.project_ray_normal(point)
	var hit: Dictionary = session.solid.aim(eye, direction, VoxelWorldNode.DIG_REACH)
	if hit.is_empty(): return Vector3i(VoxelMine.INVALID, VoxelMine.INVALID, VoxelMine.INVALID)
	var previous: Vector3i = hit.previous
	if not session.surface.covers(float(previous.x) + 0.5, float(previous.z) + 0.5): return Vector3i(VoxelMine.INVALID, VoxelMine.INVALID, VoxelMine.INVALID)
	if not VoxelWorldNode.open_for_placing(session.surface.block_at(previous)): return Vector3i(VoxelMine.INVALID, VoxelMine.INVALID, VoxelMine.INVALID)
	return previous

## Human-readable name for the block cycled by Q. Kept here rather than in the catalog because
## the catalog is shared with the server and the mesher, and neither displays anything.
func _block_name(block: int) -> String:
	match block:
		VoxelBlockCatalog.BLOCK_FLOOR: return "地板"
		VoxelBlockCatalog.BLOCK_WALL: return "墙"
		VoxelBlockCatalog.BLOCK_WINDOW: return "窗"
		VoxelBlockCatalog.BLOCK_DOOR: return "门"
		VoxelBlockCatalog.BLOCK_BEAM: return "梁"
	return "方块 %d" % block

func _profile() -> Dictionary:
	if session == null: return {}
	return session.resident_view.get("industry", {}).get("players", {}).get(session.own_id, {})

func _backpack() -> Dictionary:
	return Equipment.backpack(_profile())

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
	var aim := aim_point(screen_position)
	var item := Equipment.equipped(_backpack())
	# A crosshair that misses every surface still needs a reachable point, so the
	# ray is extended along the lens direction instead of falling back to a plane.
	session.request_industry("shoot" if item == "gun" else "melee", "", "", true, aim)
	attack_due = Time.get_ticks_msec() + 350
	hand_swing = HAND_SWING_SECONDS
	# Cosmetic feedback has no ownership over movement, jump or authoritative damage.
	if item == "gun": actor.present_shot(aim)
	else: actor.present_melee(aim, item)

## The crosshair is the aim point: a hit yields its surface, a miss the end of the
## lens ray. `screen_position` is only a fallback for the captured-pointer case.
func aim_point(screen_position: Vector2) -> Vector3:
	var point := _aim_screen() if captured or screen_position == Vector2.ZERO else screen_position
	var hit := Picker.screen(camera, point, [actor.get_rid()])
	if not hit.is_empty(): return hit.position
	# A ray that reaches nothing still needs a direction the server can resolve.
	var origin := camera.global_position
	if point == Vector2.ZERO: return origin + view.forward(yaw) * Equipment.CAMERA_FAR
	return origin + camera.project_ray_normal(point) * Equipment.CAMERA_FAR

## Melee keeps the server's sector rule, so the aim point must sit inside reach:
## the closest surface along the crosshair is used, ignoring the ground behind it.
func melee_aim(screen_position: Vector2) -> Vector3:
	var point := _aim_screen() if captured or screen_position == Vector2.ZERO else screen_position
	var hit := Picker.screen(camera, point, [actor.get_rid()])
	if hit.is_empty(): return aim_point(screen_position)
	return hit.position

func _key(event: InputEventKey) -> int:
	return event.physical_keycode if event.physical_keycode != 0 else event.keycode

func zoom(amount: float) -> void:
	# The wheel only means something to the shoulder boom; first person keeps a
	# fixed eye so wheel input never moves the shooter's own viewpoint.
	if view.first_person(): return
	view.zoom(amount)
	_clamp_boom()

## Equipment decides the far end of the boom, exactly as the recon head used to
## decide the far end of the retired orbit. The policy can grow the limit, so the
## stored distance is re-clamped even when the wheel was not the cause.
func _clamp_boom() -> void:
	var limit := Equipment.max_boom(_profile())
	view.zoom(clampf(view.distance, ViewMode.THIRD_MIN_DISTANCE, limit) - view.distance)

func pan_by(offset: Vector3) -> void:
	if state.mode == ModeState.Mode.ACTION: return
	pan = Vector3(pan.x + offset.x, 0, pan.z + offset.z).limit_length(PAN_RADIUS)

func _ui_blocks_pointer() -> bool:
	# A captured pointer has no hover: `gui_get_hovered_control()` keeps whatever it held at
	# the moment of capture, so consulting it here would let a panel that happened to be
	# under the cursor freeze aiming and placement for the whole session.
	if captured: return false
	return get_viewport().gui_get_hovered_control() != null

## Whether a screen point lies inside this window. Captured events are already clipped by
## the OS, but the shown state is not: a windowed game that spans less than the screen still
## receives motion whose position is outside its own rect, and projecting that point into
## the world aims at something the player never pointed at.
func _pointer_in_window(point: Vector2) -> bool:
	if DisplayServer.get_name() == "headless": return true
	return Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size).has_point(point)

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
	var profile := _profile()
	_clamp_boom()
	var pack := Equipment.backpack(profile)
	var waiting := session == null or not session.running or not session.industry_pending.is_empty()
	backpack_hud.refresh(pack, waiting)
	backpack_hud.armor_slots.refresh(profile, waiting)
	if session != null:
		var own_base: Dictionary = session.resident_view.get("campaign", {}).get("assets", {}).get(session.own_id, {})
		backpack_hud.refresh_stash(session.resident_view.get("inventory", {}), own_base.get("status") == "active", waiting)
	held_item = Equipment.equipped(pack)
	actor.set_equipment(held_item)
	var next_health := int(profile.get("health", 100))
	var next_limit := Equipment.max_health(profile)
	if next_health != health or next_limit != health_limit:
		health = next_health
		health_limit = next_limit
		vitals.queue_redraw()
	# Both shooters and builders act on the crosshair, so the readable hint cannot
	# depend on the top-down camera being overhead.
	if harvest_hint != null:
		harvest_hint.visible = state.mode == ModeState.Mode.ACTION
		if session != null:
			var inv: Dictionary = pack.items
			harvest_hint.text = "准星瞄准 · 左键攻击（持镐掘方块，可按住）· 右键放置%s · Q 切换方块\nWASD 移动 · Space 跳跃 · C 蹲伏 · V 切换视角 · 滚轮或 0–9 切换快捷栏 · B/E 背包\nEsc 释放鼠标，点击画面继续 · 左右脚齐备解锁 Shift 奔跑 · F3 工坊制作\n基地或仓台旁 B →「据点存取」\n随身木材 %d · 小麦 %d · 废料 %d · 加工材料 %d\n%s" % [_block_name(place_block), int(inv.get("wood", 0)), int(inv.get("wheat", 0)), int(inv.get("scrap", 0)), int(inv.get("alloy", 0)), session.industry_feedback]
	var direction := state.pan_direction()
	pan_by(Vector3(direction.x, 0, direction.y).rotated(Vector3.UP, yaw) * PAN_SPEED * delta)
	var focus := actor.global_position
	if actor.visual != null: focus = actor.visual.global_position
	if state.mode == ModeState.Mode.MANAGE and management != null:
		var resident_focus: Variant = management.focus_point()
		if resident_focus != null:
			# Lists cannot bypass the camera's distance budget from the player.
			pan = Vector3(resident_focus.x - focus.x, 0, resident_focus.z - focus.z).limit_length(PAN_RADIUS)
	# The view module measures eye and boom from the feet; the actor's origin is the capsule
	# centre, so using it directly put the eye 0.9m too high.
	var target := focus + Vector3.DOWN * ArenaActor.CAPSULE_HALF + pan
	var space := get_world_3d().direct_space_state
	var exclusions: Array[RID] = [actor.get_rid()]
	# On slopes, a panned focus tracks real collision height, not a fixed plane.
	if pan.length_squared() > 0.001:
		var floor_hit := Picker.ray(space, target + Vector3.UP * camera.far, target + Vector3.DOWN * camera.far, exclusions, 1)
		if not floor_hit.is_empty(): target.y = floor_hit.position.y
	if view.first_person():
		_place_eye(target, delta)
	else:
		_place_boom(target, space, exclusions)
	camera.global_transform = Transform3D(view.yaw_basis(yaw), camera.global_position)
	# The local marker exists only for the modes that cannot see the avatar.
	silhouette.visible = not view.first_person()
	silhouette.global_position = focus + Vector3.UP * 0.25
	silhouette.scale = Vector3.ONE * maxf(1.0, camera.global_position.distance_to(focus) / ViewMode.THIRD_MAX_DISTANCE)
	# The avatar's own occlusion fade would fight the first-person eye; the boom
	# still needs it, and the occluder set is cheap enough to keep for both.
	_update_occlusion(focus, exclusions)
	var point := _aim_screen()
	last_hit = {} if _ui_blocks_pointer() or not state.focused else Picker.screen(camera, point, exclusions)
	_update_preview(focus)

## Screen point every aim and placement query uses. Captured means the crosshair. A pointer
## that sits outside the window (the shown state is not clipped by the OS) aims nothing, so
## the centre is used rather than a point the player is not looking at.
## A zero-sized viewport (headless tests) has no mouse, so it aims dead centre.
func _aim_screen() -> Vector2:
	var centre := get_viewport().get_visible_rect().size * 0.5
	if captured or centre == Vector2.ZERO: return centre
	var point := get_viewport().get_mouse_position()
	return point if _pointer_in_window(point) else centre

func _place_eye(focus: Vector3, delta: float) -> void:
	var eye := focus + Vector3.UP * view.eye_height()
	# Head bob is driven by real planar speed, so it never plays while standing.
	var planar := Vector2(actor.velocity.x, actor.velocity.z).length()
	# Probe the ground instead of reading is_on_floor(), which is only valid for the
	# frame move_and_slide last ran in and is stale during a rollback replay.
	var grounded := actor.is_on_floor() or actor.test_move(actor.global_transform, Vector3.DOWN * 0.04)
	var moving := planar > 0.4 and grounded
	bob_weight = move_toward(bob_weight, 1.0 if moving else 0.0, delta * 4.0)
	if moving: bob_phase += delta * BOB_FREQUENCY * maxf(1.0, minf(planar / Equipment.BASE_MOVE_SPEED, 2.5))
	else: bob_phase = 0.0
	eye_bob = sin(bob_phase * TAU) * BOB_AMPLITUDE * bob_weight if bob_weight > 0.0 else 0.0
	eye.y += eye_bob
	camera.global_position = eye

func _place_boom(focus: Vector3, space: PhysicsDirectSpaceState3D, exclusions: Array[RID]) -> void:
	var boom := view.effective_distance()
	var head := focus + Vector3.UP * view.eye_height()
	var desired := view.orbit_position(focus, yaw, boom)
	# The boom is a camera arm, so its obstruction must be measured from the head
	# outwards along the arm. Probing the floor would otherwise shorten the boom
	# every time the player looks up, because the arm then points downwards.
	var clear := Picker.ray(space, head, head + (desired - head).normalized() * (boom + CAMERA_CLEARANCE), exclusions, 1)
	if not clear.is_empty():
		var room := head.distance_to(clear.position) - CAMERA_CLEARANCE
		boom = ViewMode.shorten(boom, room)
	var placed := view.orbit_position(focus, yaw, maxf(boom, 0.0))
	# The floor probe only lifts the camera; it never pulls it into the ground.
	var floor_hit := Picker.ray(space, placed + Vector3.UP * camera.far, placed + Vector3.DOWN * camera.far, exclusions, 1)
	boom_floor = -INF
	if not floor_hit.is_empty():
		boom_floor = floor_hit.position.y + CAMERA_CLEARANCE
		placed.y = maxf(placed.y, boom_floor)
	boom_base = focus
	boom_used = maxf(boom, 0.0)
	boom_ready = true
	camera.global_position = placed

func _update_preview(focus: Vector3) -> void:
	preview_valid = false
	preview.visible = state.mode == ModeState.Mode.BUILD and not last_hit.is_empty()
	if not preview.visible:
		preview_reason = "准星指向真实地形（界面覆盖处不显示预览）"
	else:
		preview.global_position = last_hit.position + Vector3.UP * 0.5
		preview.rotation.y = preview_rotation
		if not Picker.is_ground(last_hit): preview_reason = "遮挡：命中实体而非地形"
		elif last_hit.normal.dot(Vector3.UP) < cos(deg_to_rad(MAX_PREVIEW_SLOPE)): preview_reason = "坡度过陡（超过 20°）"
		elif focus.distance_to(last_hit.position) > BUILD_REACH: preview_reason = "超出建造范围（24m）"
		elif session == null or session.resident_view.is_empty(): preview_reason = "等待现场状态；暂不能提交"
		elif not session.construction_pending.is_empty(): preview_reason = "请求处理中，请等待确认"
		elif not _build_access_error().is_empty(): preview_reason = _build_access_error()
		else:
			var origin: Array = session.resident_view.construction_origin
			preview_cell = Vector2i(((Vector2(last_hit.position.x, last_hit.position.z) - Vector2(origin[0], origin[1])) / 2.0).round())
			preview.global_position.x = float(origin[0]) + preview_cell.x * 2.0
			preview.global_position.z = float(origin[1]) + preview_cell.y * 2.0
			# Anywhere in the block, buildings and terrain edits alike, except the types whose
			# purpose runs on the field grid (`ConstructionAuthority.cell_allowed`).
			var reach := 1.0 if terrain_kind.is_empty() else float(terrain_radius) * 2.0
			var in_block := _inside_block(Vector2(preview.global_position.x, preview.global_position.z), reach)
			var on_grid := not terrain_kind.is_empty() or ConstructionAuthority.cell_allowed(building_type, preview_cell)
			preview_valid = in_block and on_grid
			var refused := "超出本区块边界" if not in_block else "据点核心与载具工厂须建在现场施工网格内"
			if not terrain_kind.is_empty():
				preview_reason = ("左键%s · 半径 %d 格 · 目标 %.1fm · 扣除 %d 废料；[ ] 调高度，服务器拒绝水域、建筑与断路" % ["铲平" if terrain_kind == "flatten" else "填土", terrain_radius, terrain_height, ConstructionAuthority.TERRAIN_COST]) if preview_valid else refused
			else:
				preview_reason = ("左键规划据点核心 · 背包扣除 4 废料\n施工完成后激活据点；取消退回背包" if building_type == "outpost_core" else "左键规划 · 库存扣除 %d 废料\n服务器将检查单格占地、实体与居民通路" % ConstructionAuthority.cost_of(building_type)) if preview_valid else refused
		# A flattened pad reads as warm ochre, a fill as cool blue, so the two
		# edits are told apart before the click.
		if terrain_kind.is_empty():
			preview_material.albedo_color = Color(0.3, 0.85, 0.8, 0.45) if preview_valid else Color(1, 0.35, 0.2, 0.45)
		else:
			preview_material.albedo_color = (Color(0.85, 0.7, 0.3, 0.35) if terrain_kind == "flatten" else Color(0.3, 0.6, 0.95, 0.35)) if preview_valid else Color(1, 0.35, 0.2, 0.45)
	_terrain_label_sync()
	build_status.text = preview_reason
	if session != null:
		build_status.text += "\n" + session.construction_feedback
		_update_build_list()

## The two terrain buttons are exclusive, and picking a building clears them.
func _terrain_buttons_sync() -> void:
	for button: Button in terrain_buttons:
		button.set_pressed_no_signal(not terrain_kind.is_empty() and str(button.get_meta("terrain_kind", "")) == terrain_kind)

func _terrain_label_sync() -> void:
	if terrain_height_label == null: return
	terrain_height_label.text = "地形改造已关闭 · 选铲平／填土后用 [ ] 调目标高度" if terrain_kind.is_empty() else "%s · 半径 %d 格 · 目标高度 %.1fm · [ ] 调整" % ["铲平" if terrain_kind == "flatten" else "填土", terrain_radius, terrain_height]

## Whether a footprint `reach` metres around `at` lies inside the block, the same bound the
## server's preflight applies. True when the block extent is not known yet: the server still
## decides, and a cursor that refuses everything before the world loads helps no one.
func _inside_block(at: Vector2, reach: float) -> bool:
	var samples: WorldSamples = session.loaded.get("samples")
	if samples == null or samples.extent_m == Vector2.ZERO: return true
	return at.x - reach >= 0.0 and at.y - reach >= 0.0 and at.x + reach < samples.extent_m.x and at.y + reach < samples.extent_m.y

func _build_access_error() -> String:
	var view_state: Dictionary = session.resident_view
	if building_type == "outpost_core":
		var error := ConstructionAuthority.outpost_error(view_state, str(view_state.get("actor", session.own_id)))
		return "" if error.is_empty() else session.construction_error_text(error)
	if not view_state.get("can_assign", false): return "请先在 F2 选择据点核心并完成施工，或部署主星舰"
	var needed := ConstructionAuthority.TERRAIN_COST if not terrain_kind.is_empty() else ConstructionAuthority.cost_of(building_type)
	if int(view_state.get("inventory", {}).get("scrap", 0)) < needed: return "材料不足：库存需要 %d 废料；请安排居民回收" % needed
	return ""

func _can_cancel_building(id: String) -> bool:
	if not session.running or not session.construction_pending.is_empty(): return false
	var b: Dictionary = session.resident_view.get("construction", {}).get("buildings", {}).get(id, {})
	return b.get("owner", session.own_id) == session.own_id and (b.get("type") == "outpost_core" or session.resident_view.get("can_assign", false))

func _update_build_list() -> void:
	var data: Dictionary = session.resident_view.get("construction", {})
	var revision_number := int(data.get("revision", -1))
	# Permission/pending changes must refresh cancellation affordances too.
	for button: Node in build_list.get_children():
		if button is Button:
			button.disabled = not _can_cancel_building(str(button.get_meta("building_id", "")))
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
		row.text = "%s (%d, %d) · %s" % [{"scrap_store": "仓台", "farm": "农田", "hospital": "医院", "outpost_core": "据点核心", "equipment_workshop": "装备工坊", "vehicle_factory": "载具工厂", "turret": "炮塔", "wall": "围墙", "barricade": "路障", "bunker": "掩体", "sentry": "警戒设施"}.get(building.get("type", "scrap_store"), "建筑"), building.cell[0], building.cell[1], "已完成" if building.status == "completed" else "设备施工 %d/5" % building.progress]
		build_list.add_child(row)
		if building.status == "constructing" and building.get("owner", session.own_id) == session.own_id:
			var cancel := Button.new()
			cancel.text = "取消施工 · 退回背包 %d 废料" % int(building.get("cost", 4)) if building.get("type") == "outpost_core" else "取消施工 · 退回库存 %d 废料" % int(building.get("cost", 4))
			cancel.set_meta("building_id", id)
			cancel.custom_minimum_size.y = 44
			cancel.disabled = not _can_cancel_building(id)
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
	shape.size = Vector3(2, 2, 2)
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
		button.tooltip_text = ["准星瞄准 · 左键攻击；V 切换第一/第三人称，C 蹲伏", "准星指向地面规划建筑；WSAD 移动，滚轮调肩镜头距离", "查看现有居民和库存；沿用服务端任务权限"][index]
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
	_create_reticle(layer, font)
	build_panel = _panel(layer, Vector2(20, 232))
	build_panel.add_theme_font_override("font", font)
	var content_scroll := ScrollContainer.new()
	content_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	build_panel.add_child(content_scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_scroll.add_child(rows)
	var title := Label.new()
	title.text = "规划建筑 2×2m · 成本 4 废料"
	var types := OptionButton.new()
	building_picker = types
	types.custom_minimum_size.y = 44
	for text in ["仓台 · 加工材料", "农田 · 小麦／药材／果子", "医院 · 2 药材 → 1 医药"]: types.add_item(text)
	types.add_item("据点核心 · 背包 4 废料")
	types.add_item("装备工坊 · 躯体／头／左右手脚／护盾")
	types.add_item("载具工厂 · 设计／生产载具")
	types.add_item("炮塔 · 自动射击来敌")
	types.add_item("围墙 · 阻挡来敌")
	types.add_item("路障 · 2 废料 · 挡人不挡枪")
	types.add_item("掩体 · 6 废料 · 靠近减伤 50%")
	types.add_item("警戒设施 · 4 废料 · 炮塔射程 +6m")
	types.item_selected.connect(func(index: int):
		terrain_kind = ""
		_terrain_buttons_sync()
		building_type = ["scrap_store", "farm", "hospital", "outpost_core", Equipment.WORKSHOP, "vehicle_factory", "turret", "wall", "barricade", "bunker", "sentry"][index])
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
	# Terrain editing sits beside placement: same crosshair, same grid, a
	# different command. Arming either button turns placement mode off.
	var terrain_row := HBoxContainer.new()
	terrain_row.add_theme_constant_override("separation", 6)
	for entry in [["铲平", "flatten"], ["填土", "fill"]]:
		var button := Button.new()
		button.text = str(entry[0])
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(0, 44)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.set_meta("terrain_kind", entry[1])
		button.pressed.connect(func():
			terrain_kind = "" if terrain_kind == str(entry[1]) else str(entry[1])
			_terrain_buttons_sync()
			button.release_focus())
		terrain_buttons.append(button)
		terrain_row.add_child(button)
	rows.add_child(terrain_row)
	terrain_height_label = Label.new()
	terrain_height_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(terrain_height_label)
	_terrain_buttons_sync()
	var hint := Label.new()
	hint.text = "R 旋转 · [ ] 地形高度 · 右键 / Esc 取消 · 方向键平移镜头"
	rows.add_child(hint)
	backpack_hud = BackpackHUD.new()
	layer.add_child(backpack_hud)
	backpack_hud.equip_requested.connect(_select_slot)
	# Opening or closing the inventory is what hands the pointer over or takes it back.
	backpack_hud.panel.visibility_changed.connect(_sync_capture)
	backpack_hud.assign_requested.connect(_assign_slot)
	backpack_hud.wear_requested.connect(func(part: String, enabled: bool):
		if session != null: session.request_industry("wear_armor", "", "", enabled, Vector3.ZERO, part))
	backpack_hud.stash_requested.connect(func(action: String, items: Dictionary):
		if session != null: session.request_stash(action, items))
	get_viewport().size_changed.connect(_layout_hud)
	_layout_hud()

## Crosshair, hearts and the short messages around the hotbar. Drawn as Controls to keep
## them out of the 3D presentation budget.
func _create_reticle(layer: CanvasLayer, font: Font) -> void:
	crosshair = Control.new()
	crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crosshair.draw.connect(_draw_crosshair)
	layer.add_child(crosshair)
	vitals = Control.new()
	vitals.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vitals.draw.connect(_draw_vitals)
	layer.add_child(vitals)
	view_hint = _hud_label(layer, font, 16, HORIZONTAL_ALIGNMENT_CENTER)
	view_hint.modulate.a = 0.0
	pause_label = _hud_label(layer, font, 18, HORIZONTAL_ALIGNMENT_CENTER)
	pause_label.text = "点击画面继续 · Esc 暂停／继续"
	place_label = _hud_label(layer, font, 14, HORIZONTAL_ALIGNMENT_RIGHT)
	_refresh_place_label()

func _hud_label(layer: CanvasLayer, font: Font, size: int, alignment: HorizontalAlignment) -> Label:
	var label := Label.new()
	label.add_theme_font_override("font", font)
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", Color("edf3ef"))
	label.add_theme_color_override("font_outline_color", Color("172c3d"))
	label.add_theme_constant_override("outline_size", 4)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.horizontal_alignment = alignment
	layer.add_child(label)
	return label

func _draw_crosshair() -> void:
	var centre := (crosshair.size * 0.5).floor()
	for arm: Rect2 in CROSSHAIR_ARMS:
		crosshair.draw_rect(Rect2(centre + arm.position - Vector2.ONE, arm.size + Vector2.ONE * 2.0), Color(0, 0, 0, 0.45))
	for arm: Rect2 in CROSSHAIR_ARMS:
		crosshair.draw_rect(Rect2(centre + arm.position, arm.size), Color(1, 1, 1, 0.9))

## Ten hearts whatever the health ceiling is: a torso doubles the ceiling, not the row.
func _draw_vitals() -> void:
	var per_heart := float(maxi(health_limit, 1)) / float(HEARTS)
	for index in HEARTS:
		# Rounded up to half a heart so any health left still shows something.
		var fill := ceilf(clampf((float(health) - per_heart * index) / per_heart, 0.0, 1.0) * 2.0) / 2.0
		_draw_heart(Vector2(index * (HEART_COLUMNS * HEART_SCALE + 3), 0), fill)

func _draw_heart(origin: Vector2, fill: float) -> void:
	var lit := int(round(HEART_COLUMNS * fill))
	for row in HEART.size():
		var line: String = HEART[row]
		for column in HEART_COLUMNS:
			if line[column] != "X": continue
			var cell := Rect2(origin + Vector2(column, row) * HEART_SCALE, Vector2.ONE * HEART_SCALE)
			vitals.draw_rect(cell, HEART_FULL if column < lit else HEART_EMPTY)

func _layout_hud() -> void:
	var viewport := get_viewport().get_visible_rect().size
	build_panel.size = Vector2(380, maxf(140, viewport.y - 340))
	if crosshair != null: crosshair.size = viewport
	# The hotbar is anchored bottom-centre by the backpack HUD; everything here hangs off it.
	var bar_half := minf(340.0, (viewport.x - 16.0) * 0.5)
	var bar_top := viewport.y - 100.0
	if vitals != null:
		vitals.size = Vector2(HEARTS * (HEART_COLUMNS * HEART_SCALE + 3), HEART.size() * HEART_SCALE)
		vitals.position = Vector2(viewport.x * 0.5 - bar_half, bar_top - vitals.size.y - 6.0)
	if view_hint != null:
		view_hint.size = Vector2(640, 24)
		view_hint.position = Vector2((viewport.x - 640.0) * 0.5, bar_top - 64.0)
	if pause_label != null:
		pause_label.size = Vector2(480, 28)
		pause_label.position = Vector2((viewport.x - 480.0) * 0.5, viewport.y * 0.5 + 36.0)
	if place_label != null:
		place_label.size = Vector2(300, 24)
		place_label.position = Vector2(viewport.x - 316.0, viewport.y - 40.0)

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		state.set_focused(false)
		rotating = false
		# Leaving the window pauses, as in Minecraft. Nothing re-locks the cursor until the
		# player clicks back into the game; recapturing on focus gain is what used to grab
		# the click meant for another application's window.
		paused = true
		_release_capture()
		if preview != null: preview.visible = false
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		state.set_focused(true)
		_refresh_chrome()

func _exit_tree() -> void:
	_restore_occluders()
	if is_instance_valid(actor): actor.controls.manual_source = Callable()
	_release_capture()
	if is_instance_valid(hand): hand.queue_free()

## Render-rate work: turning, held-button repeats and the first-person hand. Physics ticks
## still own where the camera sits (collision, bob), but the mouse must be applied every
## displayed frame or look stutters at the physics rate.
func _process(delta: float) -> void:
	if camera == null: return
	_create_hand()
	if captured and state.available:
		if attack_held: _attack(Vector2.ZERO)
		if place_held: _place(Vector2.ZERO)
	_apply_view()
	_update_hand(delta)

func _apply_view() -> void:
	if not state.available or not is_instance_valid(actor): return
	var placed := camera.global_position
	if view.first_person():
		# Follow the interpolated body each displayed frame so walking is not stepped at the
		# physics rate. A panned free camera keeps the position the physics tick gave it.
		if pan.length_squared() < 0.001:
			placed = _feet() + Vector3.UP * (view.eye_height() + eye_bob)
	elif boom_ready:
		# The boom length was measured against geometry on the last physics tick; only its
		# direction follows the mouse in between.
		placed = view.orbit_position(boom_base, yaw, boom_used)
		placed.y = maxf(placed.y, boom_floor)
	# Set the basis directly instead of look_at: a level basis stays well-defined at
	# the ±90° pitch limits, where look_at's up-vector solution degenerates.
	camera.global_transform = Transform3D(view.yaw_basis(yaw), placed)

func _feet() -> Vector3:
	var centre := actor.global_position
	if actor.visual != null: centre = actor.visual.global_position
	return centre + Vector3.DOWN * ArenaActor.CAPSULE_HALF

func _create_hand() -> void:
	if is_instance_valid(hand) or camera == null: return
	hand = Node3D.new()
	hand.name = "HandView"
	hand.visible = false
	camera.add_child(hand)

func _set_hand_item(item: String) -> void:
	hand_item = item
	if is_instance_valid(hand_model):
		hand.remove_child(hand_model)
		hand_model.queue_free()
	hand_model = null
	# An empty hand draws nothing: the fists have no model of their own.
	if item.is_empty(): return
	var gun := item == "gun"
	hand_rest = HAND_GUN_REST if gun else HAND_TOOL_REST
	hand_tilt = HAND_GUN_TILT if gun else HAND_TOOL_TILT
	hand_model = EquipmentVisual.held(item)
	hand_model.scale = Vector3.ONE * (0.8 if gun else 0.9)
	for mesh: MeshInstance3D in hand_model.find_children("*", "MeshInstance3D", true, false):
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	hand.add_child(hand_model)

func _update_hand(delta: float) -> void:
	if not is_instance_valid(hand): return
	var shown := state.available and view.first_person() and is_instance_valid(actor) and not actor.combat_dead
	hand.visible = shown
	if not shown: return
	if hand_item != held_item: _set_hand_item(held_item)
	hand_swing = maxf(0.0, hand_swing - delta)
	var swing := sin((1.0 - hand_swing / HAND_SWING_SECONDS) * PI) if hand_swing > 0.0 else 0.0
	if held_item == "gun":
		hand.position = hand_rest + Vector3(0.0, 0.0, 0.08) * swing
		hand.rotation = hand_tilt + Vector3(0.12, 0.0, 0.0) * swing
	else:
		hand.position = hand_rest + Vector3(-0.12, 0.05, -0.08) * swing
		hand.rotation = hand_tilt + Vector3(-0.9, -0.3, 0.0) * swing