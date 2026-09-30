extends GutTest
const Modes = preload("res://scripts/player/play_mode_state.gd")
const Controller = preload("res://scripts/player/top_down_controller.gd")
const Picker = preload("res://scripts/player/world_picker.gd")

class LocalSession extends LifecycleSession:
	func _ready() -> void:
		set_process(false) # No identity, database, transport or background loading in this test.

func _state():
	var state = Modes.new()
	state.set_available(true)
	return state

func _controller():
	var rig = Controller.new()
	var camera := Camera3D.new()
	add_child_autofree(camera)
	rig.camera = camera
	add_child_autofree(rig)
	rig.set_physics_process(false)
	return rig

func _body(at: Vector3, size: Vector3, ground: bool = false) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = at
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	collision.shape = shape
	body.add_child(collision)
	if ground: body.add_to_group("planning_ground")
	add_child_autofree(body)
	return body

func test_movement_rotates_with_camera_and_caps_diagonal() -> void:
	var state = _state()
	state.key_event(KEY_W, true)
	assert_almost_eq(state.movement(0).direction, Vector2(0, -1), Vector2.ONE * 0.0001)
	assert_almost_eq(state.movement(PI / 2).direction, Vector2(-1, 0), Vector2.ONE * 0.0001)
	state.key_event(KEY_D, true)
	assert_almost_eq(state.movement(1.2).direction.length(), 1.0, 0.0001)

func test_switching_modes_clears_movement_jump_and_requires_release() -> void:
	var state = _state()
	state.key_event(KEY_W, true)
	state.key_event(KEY_SPACE, true)
	for mode in [Modes.Mode.BUILD, Modes.Mode.MANAGE, Modes.Mode.ACTION]:
		state.set_mode(mode)
		assert_eq(state.movement(0).direction, Vector2.ZERO)
		assert_false(state.movement(0).jump)
	state.key_event(KEY_W, true, true)
	state.key_event(KEY_W, true)
	assert_eq(state.movement(0).direction, Vector2.ZERO)
	state.key_event(KEY_W, false)
	state.key_event(KEY_W, true)
	assert_eq(state.movement(0).direction, Vector2(0, -1))

func test_focus_and_barrier_resume_do_not_restore_old_keys() -> void:
	var state = _state()
	state.key_event(KEY_D, true)
	state.set_focused(false)
	state.key_event(KEY_SPACE, true)
	assert_eq(state.movement(0).direction, Vector2.ZERO)
	state.set_focused(true)
	assert_false(state.movement(0).jump)
	state.key_event(KEY_D, false)
	state.key_event(KEY_D, true)
	state.set_available(false)
	state.set_available(true)
	assert_eq(state.movement(0).direction, Vector2.ZERO)

func test_mouse_click_preserves_movement_and_jump_before_gui_consumes_event() -> void:
	var rig = _controller()
	rig.state.set_available(true)
	rig.state.key_event(KEY_W, true)
	rig.state.key_event(KEY_SPACE, true)
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	rig._input(click)
	assert_eq(rig.sample_input().direction, Vector2(0, -1))
	assert_true(rig.sample_input().jump)
	for button in [MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE, MOUSE_BUTTON_WHEEL_UP]:
		click.button_index = button
		rig._input(click)
		assert_eq(rig.sample_input().direction, Vector2(0, -1))
		assert_true(rig.sample_input().jump)
	var release := InputEventKey.new()
	release.physical_keycode = KEY_W
	rig._input(release)
	rig.state.key_event(KEY_W, true)
	assert_eq(rig.state.movement(0).direction, Vector2(0, -1))

func test_camera_budgets_modes_and_preview_have_no_collision() -> void:
	var rig = _controller()
	rig.zoom(-1000)
	assert_eq(rig.distance, Controller.MIN_DISTANCE)
	assert_eq(Controller.MIN_DISTANCE, 20.0)
	assert_eq(Controller.MAX_DISTANCE, 1000.0)
	rig.zoom(1000)
	assert_eq(rig.distance, Controller.MAX_DISTANCE)
	rig.pan_by(Vector3(100, 0, 0))
	assert_eq(rig.pan, Vector3.ZERO)
	rig.state.set_mode(Modes.Mode.BUILD)
	rig.pan_by(Vector3(100, 200, 100))
	assert_almost_eq(rig.pan.length(), Controller.PAN_RADIUS, 0.001)
	assert_eq(rig.pan.y, 0.0)
	rig.state.set_mode(Modes.Mode.ACTION)
	assert_eq(rig.pan, Vector3.ZERO)
	assert_false(rig.preview.visible)
	assert_eq(rig.preview.find_children("*", "CollisionObject3D").size(), 0)

func test_input_provider_is_local_only_and_preserves_wire_fields() -> void:
	var local := ArenaActor.new()
	local.setup(1, 0, false)
	add_child_autofree(local)
	local.controls.manual_source = func(): return {"direction": Vector2.LEFT, "jump": true}
	local.controls._gather(0.016, 100)
	assert_eq(local.controls.direction, Vector2.LEFT)
	assert_true(local.controls.jump)
	assert_eq(local.controls.command_tick, 100 + NetworkRollback.input_delay)
	var remote := ArenaActor.new()
	remote.setup(42, 1, false)
	add_child_autofree(remote)
	remote.controls.direction = Vector2.RIGHT
	remote.controls.manual_source = func(): return {"direction": Vector2.LEFT, "jump": true}
	remote.controls._gather(0.016, 101)
	assert_eq(remote.controls.direction, Vector2.RIGHT)
	assert_eq(remote.controls.command_tick, -1)

func test_rebind_after_barrier_detaches_old_actor_without_teleport() -> void:
	var rig = _controller()
	var first := ArenaActor.new()
	first.setup(1, 0, false)
	add_child_autofree(first)
	var next := ArenaActor.new()
	next.setup(1, 1, false)
	add_child_autofree(next)
	var original := first.position
	rig.bind_player(first, true)
	assert_true(first.controls.manual_source.is_valid())
	rig.state.set_mode(Modes.Mode.MANAGE)
	rig.pan_by(Vector3.ONE * 40)
	rig.bind_player(next, true)
	assert_false(first.controls.manual_source.is_valid())
	assert_true(next.controls.manual_source.is_valid())
	assert_eq(first.position, original)
	rig.bind_player(null, false)
	assert_false(next.controls.manual_source.is_valid())
	assert_false(rig.state.available)

func test_normal_session_routes_only_own_actor_and_disables_legacy_camera_writer() -> void:
	var session := LocalSession.new()
	session.config = {"normal_entry": true}
	session.role = "client"
	add_child_autofree(session)
	var rig = _controller()
	session.top_down = rig
	session.camera = rig.camera
	for index in range(2):
		var actor := BlockActor.new()
		actor.setup(1 if index == 0 else 42, index, false)
		session.add_child(actor)
		session.actors.append(actor)
	session.actor_ids.assign(["local", "remote"])
	session.own_id = "local"
	session.running = true
	var original := Vector3(80, 90, 100)
	session.camera.position = original
	session._process(0.016)
	assert_same(rig.actor, session.actors[0])
	assert_true(session.actors[0].controls.manual_source.is_valid())
	assert_false(session.actors[1].controls.manual_source.is_valid())
	assert_eq(session.camera.position, original, "Legacy first-person writer must not run")
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	session._input(click)
	assert_eq(Input.mouse_mode, Input.MOUSE_MODE_VISIBLE)
	session.running = false
	session._process(0.016)
	assert_false(rig.state.available)

func test_pick_uses_slope_height_wall_and_elevated_target_not_plane() -> void:
	var slope := _body(Vector3(0, 2, 0), Vector3(10, 0.5, 10), true)
	slope.rotation.z = deg_to_rad(15)
	var wall := _body(Vector3(0, 5, 8), Vector3(10, 10, 1))
	var raised := _body(Vector3(15, 6, 0), Vector3(2, 2, 2))
	await wait_physics_frames(2)
	var space := slope.get_world_3d().direct_space_state
	var low := Picker.ray(space, Vector3(-3, 20, 0), Vector3(-3, -10, 0))
	var high := Picker.ray(space, Vector3(3, 20, 0), Vector3(3, -10, 0))
	assert_true(Picker.is_ground(low))
	assert_gt(high.position.y, low.position.y + 1.0)
	assert_almost_eq(high.normal.dot(Vector3.UP), cos(deg_to_rad(15)), 0.001)
	var blocked := Picker.ray(space, Vector3(0, 5, 15), Vector3(0, 2, 0))
	assert_eq(blocked.collider, wall)
	assert_false(Picker.is_ground(blocked))
	var target := Picker.ray(space, Vector3(15, 20, 0), Vector3(15, -10, 0))
	assert_eq(target.collider, raised)
	assert_almost_eq(target.position.y, 7.0, 0.01)
	assert_true(Picker.ray(space, Vector3(40, 20, 0), Vector3(40, -10, 0)).is_empty())

func test_camera_stays_above_ground_and_occlusion_restores_material() -> void:
	_body(Vector3(0, -0.5, 0), Vector3(100, 1, 100), true)
	var blocker := _body(Vector3(0, 5, 4), Vector3(10, 10, 2))
	blocker.add_to_group("camera_occluder")
	var mesh := MeshInstance3D.new()
	mesh.mesh = BoxMesh.new()
	var original := StandardMaterial3D.new()
	original.albedo_color = Color(0.7, 0.3, 0.1, 1.0)
	mesh.material_override = original
	blocker.add_child(mesh)
	var actor := ArenaActor.new()
	actor.setup(1, 0, false)
	actor.position = Vector3(0, 1, 0)
	add_child_autofree(actor)
	var rig = _controller()
	rig.bind_player(actor, true)
	await wait_physics_frames(2)
	rig._physics_process(0.016)
	assert_gt(rig.camera.position.y, 2.0)
	assert_almost_eq(rad_to_deg(rig.camera.rotation.x), Controller.PITCH, 0.01)
	assert_almost_eq(mesh.get_active_material(0).albedo_color.a, 0.2, 0.001)
	assert_eq(original.albedo_color.a, 1.0, "Shared material remains untouched")
	var faded_material := mesh.get_active_material(0)
	rig._physics_process(0.016)
	assert_same(mesh.get_active_material(0), faded_material, "No per-frame material allocation")
	rig.yaw = PI
	rig._physics_process(0.016)
	assert_same(mesh.material_override, original)
	assert_null(mesh.get_surface_override_material(0))
	assert_true(rig.camera.is_position_in_frustum(actor.global_position))

func test_camera_footprint_clears_tall_cliff_even_when_center_misses() -> void:
	var rig = _controller()
	rig.camera.far = 1200
	# 300m roof: old desired+128 ray begins inside this collider. The narrow
	# lip is beside the camera centre and covers the edge of its near plane.
	_body(Vector3(0.9, 150, 0), Vector3(0.4, 300, 4), true)
	await wait_physics_frames(2)
	var desired := Vector3(0, 20, 0)
	var corrected: Vector3 = rig._clear_camera(rig.get_world_3d().direct_space_state, desired, [])
	assert_almost_eq(corrected.y, 302.0, 0.01)
	assert_eq(corrected.x, desired.x)
	assert_eq(corrected.z, desired.z)
	assert_eq(rig.distance, 28.0)
	var clear: Vector3 = rig._clear_camera(rig.get_world_3d().direct_space_state, Vector3(20, 30, 20), [])
	assert_eq(clear, Vector3(20, 30, 20), "No hit preserves orbit instead of using an invented ground plane")
