extends "res://tools/verify_top_down.gd"
## Isolated visual/input fixture. Uses real reducer, no network or production save.
class FixtureSession extends LifecycleSession:
	var fixture_state := {"owner": "fixture", "inventory": {"scrap": 4}, "resources": {"scrap": 0},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 9999999999},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {}}}
	var commands: Array[String] = []
	func _ready() -> void:
		own_id = "fixture"
		running = true
		resident_view = fixture_state.duplicate(true)
	func _process(_delta: float) -> void: pass
	func request_industry(action: String, _building: String = "", _resident: String = "", _enabled: bool = true, _aim: Vector3 = Vector3.ZERO, target: String = "", slot: int = -1) -> void:
		commands.append(action)
		var result := IndustryAuthority.apply(fixture_state, {"type": "field_industry_" + action, "actor": own_id,
			"slot": slot, "target": target, "melee_targets": [], "now": int(Time.get_unix_time_from_system()),
			"generation": "g", "writer": "w", "industry_revision": fixture_state.industry.revision})
		if result.has("state"):
			fixture_state = result.state
			resident_view = fixture_state.duplicate(true)
		industry_feedback = str(result.get("error", "夹具本地确认 · 非在线存档"))

func _ready() -> void:
	super._ready()
	var session := FixtureSession.new()
	add_child(session)
	rig.session = session
	session.top_down = rig
	rig.management.reparent(session)
	rig.management.add_child(preload("res://scripts/network/industry_presentation.gd").new())
	player.position = Vector3(12, 2, 6)
	DisplayServer.window_set_title("Equipment / isolated input + graphics fixture")
	if "--equipment-capture" in OS.get_cmdline_user_args(): _equipment_capture(session)

func _click(point: Vector2) -> void:
	Input.warp_mouse(point)
	await get_tree().process_frame
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.position = point
		event.global_position = point
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		Input.parse_input_event(event)
		await get_tree().process_frame

func _drag(from: Vector2, to: Vector2) -> void:
	Input.warp_mouse(from)
	await get_tree().process_frame
	var press := InputEventMouseButton.new()
	press.position = from
	press.global_position = from
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	Input.parse_input_event(press)
	await get_tree().process_frame
	for step in range(1, 5):
		var motion := InputEventMouseMotion.new()
		motion.position = from.lerp(to, float(step) / 4.0)
		motion.global_position = motion.position
		motion.button_mask = MOUSE_BUTTON_MASK_LEFT
		motion.relative = (to - from) / 4.0
		Input.parse_input_event(motion)
		await get_tree().process_frame
	var release := InputEventMouseButton.new()
	release.position = to
	release.global_position = to
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	Input.parse_input_event(release)
	await get_tree().create_timer(0.12).timeout

func _equipment_capture(session: FixtureSession) -> void:
	capture_directory = "res://.cache/equipment-preview"
	DirAccess.make_dir_recursive_absolute(capture_directory)
	await get_tree().create_timer(1.0).timeout
	rig.yaw = -PI / 4.0
	rig.distance = 17.0
	await _shot("00-fists")
	_key(KEY_W, true)
	_key(KEY_SPACE, true)
	await get_tree().create_timer(0.1).timeout
	var before := player.position
	await _click(Vector2(800, 500))
	_check(rig.sample_input().jump, "attack preserves held Space")
	_check(rig.sample_input().direction.length() > 0.9, "attack preserves held WASD")
	await get_tree().create_timer(0.15).timeout
	_check(Vector2(player.position.x, player.position.z).distance_to(Vector2(before.x, before.z)) > 0.3, "physics continues moving during punch")
	_check(session.commands.has("melee") and not session.commands.has("shoot"), "empty hand dispatches melee, never shoot")
	_key(KEY_1, true)
	_key(KEY_1, false)
	_key(KEY_B, true)
	_key(KEY_B, false)
	await get_tree().process_frame
	_check(rig.sample_input().direction.length() > 0.9 and rig.sample_input().jump, "equipment and backpack preserve held controls")
	await _click(rig.backpack_hud.slots[1].get_global_rect().get_center())
	_check(rig.sample_input().direction.length() > 0.9 and rig.sample_input().jump, "real GUI slot click does not interrupt movement")
	_key(KEY_W, false)
	_key(KEY_SPACE, false)
	await get_tree().create_timer(0.5).timeout
	_check(rig.sample_input().direction == Vector2.ZERO and not rig.sample_input().jump, "release reliably stops controls over UI")
	await _shot("01-backpack")
	for item in ["axe", "pickaxe", "sword", "gun"]:
		var cell: Button
		for candidate: Button in rig.backpack_hud.inventory_cells:
			if candidate.item_id == item:
				cell = candidate
				break
		_check(cell != null, "%s is available in the backpack" % item)
		if cell == null: continue
		var slot := ["axe", "pickaxe", "sword", "gun"].find(item) + 1
		await _drag(cell.get_global_rect().get_center(), rig.backpack_hud.slots[slot - 1].get_global_rect().get_center())
		_check(rig._backpack().slots[slot] == item, "%s dragged into quickbar" % item)
		_check(not rig.backpack_hud.inventory_cells.any(func(c: Button): return c.item_id == item), "%s no longer appears in backpack" % item)
	await _shot("02-equipped-backpack")
	await _drag(rig.backpack_hud.slots[3].get_global_rect().get_center(), rig.backpack_hud.inventory_cells[0].get_global_rect().get_center())
	_check(rig._backpack().slots[4] == "" and rig.backpack_hud.inventory_cells[0].item_id == "gun", "dragging back removes quickbar entry without losing gun")
	await _drag(rig.backpack_hud.inventory_cells[0].get_global_rect().get_center(), rig.backpack_hud.slots[3].get_global_rect().get_center())
	_check(rig._backpack().slots[4] == "gun", "gun can be dragged into quickbar again")
	_key(KEY_B, true)
	_key(KEY_B, false)
	for slot in [1, 2, 3, 4, 0]:
		_key(KEY_0 + slot, true)
		_key(KEY_0 + slot, false)
		await get_tree().create_timer(0.15).timeout
		_check(int(rig._backpack().selected) == slot, "digit %d selects authoritative slot" % slot)
		if slot in [1, 2, 3, 0]: player.present_melee(player.position + Vector3(1, 0, 1), rig.Equipment.equipped(rig._backpack()))
		await _shot("tool-%d" % slot)
	_key(KEY_4, true)
	_key(KEY_4, false)
	await get_tree().create_timer(0.5).timeout
	await _click(Vector2(800, 500))
	_check(session.commands.back() == "shoot", "equipped firearm dispatches shoot")
	var report := FileAccess.open(capture_directory + "/report.json", FileAccess.WRITE)
	report.store_string(JSON.stringify({"passed": failures.is_empty(), "checks": checks, "failures": failures,
		"scope": "isolated graphics/input/reducer fixture; not an online server acceptance test"}, "  "))
	report.close()
	get_tree().quit(0 if failures.is_empty() else 1)
