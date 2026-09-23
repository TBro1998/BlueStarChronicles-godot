extends GutTest

var demo: Node3D

func before_each() -> void:
	demo = load("res://scenes/simulation/field_simulation.tscn").instantiate()
	add_child_autofree(demo)
	await wait_physics_frames(10)
	demo.player.set_physics_process(false)

func test_first_person_camera_is_attached_at_eye_level() -> void:
	var player = demo.player
	assert_eq(player.camera.projection, Camera3D.PROJECTION_PERSPECTIVE)
	assert_eq(player.camera.position, Vector3(0, 1.55, 0))
	assert_same(player.camera.get_parent(), player)
	assert_almost_eq(player.camera.global_position.y, player.global_position.y + 1.55, 0.001)
	# The actor's torso is directly below this eye-level camera, not in front.
	# Validate the actual view direction rather than a third-person assumption.
	assert_false(player.camera.is_position_in_frustum(player.global_position + Vector3.UP))
	assert_true(player.camera.is_position_in_frustum(player.camera.global_position - player.camera.global_basis.z * 5.0))

func test_camera_relative_movement_uses_player_yaw() -> void:
	var player = demo.player
	player.orbit_rotation.y = 0
	assert_almost_eq(player.movement_direction(Vector2(0, -1)), Vector3.FORWARD, Vector3.ONE * 0.001)
	assert_almost_eq(player.movement_direction(Vector2.ONE).length(), 1.0, 0.001)
	player.orbit_rotation.y = PI / 2
	assert_almost_eq(player.movement_direction(Vector2(0, -1)), Vector3.LEFT, Vector3.ONE * 0.001)

func test_player_lands_and_cannot_walk_through_wall() -> void:
	var player = demo.player
	player.position = Vector3(10, 2, 8)
	for tick in range(90):
		player.velocity = Vector3(3, -5, 0)
		player.move_and_slide()
		await wait_physics_frames(1)
	assert_true(player.is_on_floor())
	assert_lt(player.position.x, 11.3)
	assert_gt(player.position.y, -0.1)

func test_camera_follows_player_without_third_person_spring() -> void:
	var player = demo.player
	player.position = Vector3(10, 2, 8)
	await wait_physics_frames(2)
	assert_almost_eq(player.camera.global_position, player.global_position + Vector3(0, 1.55, 0), Vector3.ONE * 0.01)
	player.position = Vector3(5, 0, 8)
	await wait_physics_frames(2)
	assert_almost_eq(player.camera.global_position, player.global_position + Vector3(0, 1.55, 0), Vector3.ONE * 0.01)

func test_fall_recovers_and_simulation_keeps_running() -> void:
	var player = demo.player
	player.position.y = -10
	player._physics_process(0.016)
	assert_eq(player.position, player.spawn_position)
	assert_eq(player.velocity, Vector3.ZERO)
	for tick in range(1600):
		demo.simulation.step(0.05)
	assert_gt(demo.simulation.delivered, 0)
	assert_eq(demo.simulation.accounted_stock(), 12)
