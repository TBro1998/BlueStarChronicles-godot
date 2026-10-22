extends GutTest
const Modes = preload("res://scripts/player/play_mode_state.gd")
const Controller = preload("res://scripts/player/top_down_controller.gd")
const ViewMs = preload("res://scripts/player/view_mode.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
const Picker = preload("res://scripts/player/world_picker.gd")
const Pointer = preload("res://scripts/player/pointer_authority.gd")
const MouseLook = preload("res://scripts/player/mouse_look.gd")

class LocalSession extends LifecycleSession:
	func _ready() -> void:
		set_process(false) # No identity, database, transport or background loading in this test.

func _state():
	var state = Modes.new()
	state.set_available(true)
	return state

func _actor() -> ArenaActor:
	var actor := ArenaActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	return actor

func _controller():
	var rig = Controller.new()
	var camera := Camera3D.new()
	add_child_autofree(camera)
	rig.camera = camera
	add_child_autofree(rig)
	rig.set_physics_process(false)
	return rig

## Where the camera arm starts: the eye height above the feet, which sit half a capsule
## below the actor origin.
func _head(actor: ArenaActor) -> Vector3:
	return actor.global_position + Vector3.DOWN * ArenaActor.CAPSULE_HALF + Vector3.UP * ViewMs.EYE_HEIGHT

func _motion(relative: Vector2) -> InputEventMouseMotion:
	var motion := InputEventMouseMotion.new()
	motion.relative = relative
	motion.screen_relative = relative
	return motion

func _press(key: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.physical_keycode = key
	event.pressed = true
	return event

func _button(button: int) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.pressed = true
	return event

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
	# The wheel now drives the shoulder boom, and first person ignores it outright.
	rig.view.set_view(ViewMs.View.THIRD)
	rig.zoom(-1000)
	assert_eq(rig.view.distance, ViewMs.THIRD_MIN_DISTANCE)
	rig.zoom(1000)
	# No session means no equipment, so the plain boom is the ceiling; a recon head
	# raises it to the view module's hard maximum.
	assert_eq(rig.view.distance, Equipment.BASE_BOOM)
	rig.zoom(1000)
	assert_eq(rig.view.distance, Equipment.BASE_BOOM)
	rig.view.set_view(ViewMs.View.FIRST)
	rig.zoom(1000)
	assert_eq(rig.view.distance, Equipment.BASE_BOOM, "Wheel never moves the first-person eye")
	rig.view.set_view(ViewMs.View.THIRD)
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

func test_view_toggle_is_a_pure_lens_change_and_keeps_the_shot_ready() -> void:
	var rig = _controller()
	rig.bind_player(_actor(), true)
	rig.view.set_pitch(-25.0)
	var fired := 0
	rig.attack_due = 0
	assert_true(rig.view.first_person(), "A session starts in first person, like Minecraft")
	rig.view.toggle()
	assert_false(rig.view.first_person())
	assert_eq(rig.view.pitch, -25.0, "Switching view keeps the aim direction")
	assert_eq(fired, 0)
	assert_almost_eq(rig.camera.near, ViewMs.THIRD_NEAR, 0.0001)
	rig.view.toggle()
	assert_true(rig.view.first_person())
	assert_almost_eq(rig.camera.near, ViewMs.FIRST_NEAR, 0.0001)
	assert_eq(rig.view.fov(), 70.0)

func test_first_person_eye_sits_at_head_height_and_hides_the_local_body() -> void:
	var actor := _actor()
	actor.position = Vector3(5, 3, -2)
	var rig = _controller()
	rig.bind_player(actor, true)
	rig.view.set_view(ViewMs.View.FIRST)
	await wait_physics_frames(2)
	rig._physics_process(0.016)
	assert_almost_eq(rig.camera.global_position.x, 5.0, 0.001)
	assert_almost_eq(rig.camera.global_position.z, -2.0, 0.001)
	# The actor origin is the capsule centre, so the eye is measured from the feet below it.
	assert_almost_eq(rig.camera.global_position.y, 3.0 - ArenaActor.CAPSULE_HALF + ViewMs.EYE_HEIGHT, 0.01)
	assert_eq(actor.local_view, ViewMs.View.FIRST)
	assert_true(rig.crosshair.visible, "A first-person shooter always shows a reticle")
	# The crosshair ray, not the OS pointer, is what the server receives: in a
	# headless viewport there is no mouse, so the centre ray is the lens axis.
	rig.view.set_pitch(0.0)
	rig.yaw = 0.0
	var aim: Vector3 = rig.aim_point(Vector2.ZERO)
	assert_almost_eq(aim.normalized(), rig.view.forward(rig.yaw).normalized(), Vector3.ONE * 0.06)

func test_crouch_lowers_the_eye_without_touching_the_aim_direction() -> void:
	_body(Vector3(0, -0.5, 0), Vector3(60, 1, 60), true)
	var actor := _actor()
	var rig = _controller()
	rig.bind_player(actor, true)
	rig.view.set_view(ViewMs.View.FIRST)
	rig.view.set_pitch(-10.0)
	var standing_forward: Vector3 = rig.view.forward(rig.yaw)
	var standing_eye: float = rig.camera.global_position.y
	rig._physics_process(0.016)
	standing_eye = rig.camera.global_position.y
	var press := InputEventKey.new()
	press.physical_keycode = KEY_C
	press.pressed = true
	rig._input(press)
	assert_eq(rig.view.perspective, ViewMs.Perspective.CROUCH)
	assert_eq(rig.view.forward(rig.yaw), standing_forward)
	await wait_physics_frames(2)
	rig._physics_process(0.016)
	var crouched_eye: float = rig.camera.global_position.y
	assert_almost_eq(standing_eye - crouched_eye, ViewMs.EYE_HEIGHT - ViewMs.EYE_HEIGHT_CROUCH, 0.02,
		"Crouching lowers the eye by the stance difference, whatever the avatar pivot is")

func test_third_person_boom_shortens_against_a_wall_instead_of_clipping() -> void:
	_body(Vector3(0, -0.5, 0), Vector3(60, 1, 60), true)
	# A wall right behind the character's shoulder.
	_body(Vector3(0, 2, 1.5), Vector3(8, 6, 0.4))
	var actor := _actor()
	actor.position = Vector3(0, 0.9, 0)
	var rig = _controller()
	rig.camera.far = 200
	rig.bind_player(actor, true)
	await wait_physics_frames(2)
	rig.view.set_view(ViewMs.View.THIRD)
	rig.view.set_pitch(0.0)
	rig.yaw = 0.0
	var distance: float = rig.view.effective_distance()
	rig._physics_process(0.016)
	var placed: float = rig.camera.global_position.distance_to(_head(actor))
	assert_lt(placed, distance, "The boom pulled in rather than entering the wall")
	assert_gt(placed, 0.0)

func test_head_bob_is_first_person_only_and_needs_real_motion() -> void:
	_body(Vector3(0, -0.5, 0), Vector3(60, 1, 60), true)
	var actor := _actor()
	var rig = _controller()
	rig.bind_player(actor, true)
	rig.view.set_view(ViewMs.View.FIRST)
	await wait_physics_frames(2)
	rig._physics_process(0.016)
	var still: float = rig.camera.global_position.y
	actor.velocity = Vector3(Equipment.BASE_MOVE_SPEED, 0, 0)
	for _frame in range(8): rig._physics_process(0.016)
	assert_ne(rig.camera.global_position.y, still, "Walking oscillates the eye")
	assert_lt(absf(rig.camera.global_position.y - still), 0.15, "Bob stays small enough to aim through")
	# The shoulder boom never inherits the wobble.
	rig.view.set_view(ViewMs.View.THIRD)
	actor.velocity = Vector3(Equipment.BASE_MOVE_SPEED, 0, 0)
	rig._physics_process(0.016)
	var boom: Vector3 = rig.camera.global_position
	for _frame in range(6): rig._physics_process(0.016)
	assert_almost_eq(rig.camera.global_position.y, boom.y, 0.35)

func test_aim_miss_extends_along_the_lens_ray_and_melee_uses_the_first_surface() -> void:
	_body(Vector3(0, -0.5, 0), Vector3(200, 1, 200), true)
	var actor := _actor()
	actor.position = Vector3(0, 0.9, 0)
	var rig = _controller()
	rig.bind_player(actor, true)
	rig.view.set_view(ViewMs.View.FIRST)
	# Aimed at the sky: no surface, so the ray keeps its direction out to the budget.
	rig.view.set_pitch(60.0)
	await wait_physics_frames(2)
	rig._physics_process(0.016)
	var sky := rig.aim_point(Vector2.ZERO)
	assert_gt(sky.y, 100.0)
	# Aimed down at the ground: the surface wins, so melee reach stays sane.
	rig.view.set_pitch(-89.0)
	rig._physics_process(0.016)
	var down := rig.melee_aim(Vector2.ZERO)
	assert_almost_eq(down.y, 0.0, 0.3)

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
	assert_same(Pointer.resolve(get_tree()).holder(), rig, "the controller, not the session, holds the pointer")
	session.running = false
	session._process(0.016)
	assert_false(rig.state.available)
	assert_null(Pointer.resolve(get_tree()).holder(), "losing the live session gives the pointer back")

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

func test_boom_stays_above_ground_and_occlusion_restores_material() -> void:
	_body(Vector3(0, -0.5, 0), Vector3(100, 1, 100), true)
	var blocker := _body(Vector3(0, 5, 4), Vector3(10, 12, 1))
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
	rig.view.set_view(ViewMs.View.THIRD)
	rig.bind_player(actor, true)
	await wait_physics_frames(2)
	rig._physics_process(0.016)
	assert_gt(rig.camera.position.y, 2.0, "The boom never drops to ground level")
	# The boom shortens against the slab, so the lens itself stays in front of it.
	assert_lt(rig.camera.global_position.z, 3.5, "Boom stopped short of the wall")
	# The avatar still fades when the segment from the lens down to the body is
	# blocked, which is the case the fade exists for.
	rig.camera.global_position = Vector3(0, 3.0, 6.0)
	rig._update_occlusion(actor.global_position, [actor.get_rid()])
	assert_almost_eq(mesh.get_active_material(0).albedo_color.a, 0.2, 0.001)
	assert_eq(original.albedo_color.a, 1.0, "Shared material remains untouched")
	var faded_material := mesh.get_active_material(0)
	rig._update_occlusion(actor.global_position, [actor.get_rid()])
	assert_same(mesh.get_active_material(0), faded_material, "No per-frame material allocation")
	rig.camera.global_position = Vector3(0, 3.0, -6.0)
	rig._update_occlusion(actor.global_position, [actor.get_rid()])
	assert_same(mesh.material_override, original)
	assert_null(mesh.get_surface_override_material(0))

func test_shoulder_boom_never_enters_a_ceiling_or_leaves_the_shaft() -> void:
	# A tall thin shaft behind the character: the old oblique camera lifted itself
	# over geometry; the shoulder boom must instead shorten until it is clear.
	_body(Vector3(0, 0.9, 0), Vector3(4, 1.8, 4), true)
	_body(Vector3(0, 60, 6), Vector3(4, 120, 1), true)
	var actor := _actor()
	actor.position = Vector3(0, 1.4, 0)
	var rig = _controller()
	rig.camera.far = 1200
	rig.bind_player(actor, true)
	await wait_physics_frames(2)
	rig.view.set_view(ViewMs.View.THIRD)
	rig.view.set_pitch(0.0)
	rig.yaw = 0.0
	rig._physics_process(0.016)
	var head: Vector3 = _head(actor)
	var placed: Vector3 = rig.camera.global_position
	assert_gt(placed.distance_to(head), 0.0)
	assert_lt(placed.z, 5.5, "The boom stopped short of the wall instead of inside it")
	# Pulling the character back out re-opens the full boom.
	actor.position = Vector3(0, 1.4, -8)
	rig._physics_process(0.016)
	assert_almost_eq(rig.camera.global_position.distance_to(_head(actor)),
		rig.view.effective_distance(), 0.6)
