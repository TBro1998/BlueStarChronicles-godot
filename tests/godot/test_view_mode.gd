extends GutTest
const View = preload("res://scripts/player/view_mode.gd")

func _view() -> View:
	var v = View.new()
	v.set_view(View.View.THIRD)
	return v

func test_toggle_keeps_pitch_and_reports_changes_once() -> void:
	var v = _view()
	assert_eq(v.view, View.View.THIRD)
	assert_false(v.first_person())
	var seen: Array = []
	v.changed.connect(func(view: int, _perspective: int): seen.append(view))
	v.toggle()
	assert_true(v.first_person())
	assert_eq(seen.size(), 1)
	v.toggle()
	assert_eq(seen.size(), 2)
	v.set_view(View.View.THIRD)
	assert_eq(seen.size(), 2, "Setting the current view again is not a change")
	v.set_pitch(-30.0)
	v.toggle()
	assert_eq(v.pitch, -30.0, "Perspective switches never reset the look direction")

func test_pitch_is_clamped_upright_and_mouse_delta_is_directional() -> void:
	var v = _view()
	v.set_pitch(-1000.0)
	assert_eq(v.pitch, View.PITCH_MIN)
	v.set_pitch(1000.0)
	assert_eq(v.pitch, View.PITCH_MAX)
	v.set_pitch(0.0)
	v.look(Vector2(0, 100))
	assert_lt(v.pitch, 0.0, "Dragging the mouse down looks down")
	v.set_pitch(0.0)
	v.look(Vector2(0, 100), 0.0025, true)
	assert_gt(v.pitch, 0.0, "Inverted mode reverses vertical only")
	v.set_pitch(0.0)
	v.look(Vector2(100, 0))
	assert_eq(v.pitch, 0.0, "Horizontal motion never tilts the lens")

func test_forward_and_flat_forward_share_one_heading() -> void:
	var v = _view()
	v.set_pitch(0.0)
	assert_almost_eq(v.forward(0.0), Vector3.FORWARD, Vector3.ONE * 0.0001)
	assert_almost_eq(v.flat_forward(0.0), Vector3.FORWARD, Vector3.ONE * 0.0001)
	v.set_pitch(-60.0)
	assert_lt(v.forward(0.0).y, -0.5, "Negative pitch looks down, the same sign convention as the retired top-down rig")
	v.set_pitch(60.0)
	assert_gt(v.forward(0.0).y, 0.5, "Looking up raises the aim ray")
	v.set_pitch(-60.0)
	assert_almost_eq(v.flat_forward(0.0), Vector3.FORWARD, Vector3.ONE * 0.0001,
		"Ground walking stays level no matter where the crosshair points")
	v.set_pitch(-90.0)
	assert_almost_eq(v.flat_forward(0.0), Vector3.FORWARD, Vector3.ONE * 0.0001,
		"Straight down still yields a usable walking direction")

func test_eye_height_tracks_body_pose() -> void:
	var v = _view()
	assert_almost_eq(v.eye_position(Vector3(3, 10, 4), 0.0), Vector3(3, 10 + View.EYE_HEIGHT, 4), Vector3.ONE * 0.0001)
	v.set_crouch(true)
	assert_eq(v.perspective, View.Perspective.CROUCH)
	assert_almost_eq(v.eye_position(Vector3.ZERO, 0.0), Vector3.UP * View.EYE_HEIGHT_CROUCH, Vector3.ONE * 0.0001)
	v.set_crouch(false)
	assert_almost_eq(v.eye_position(Vector3.ZERO, 0.0), Vector3.UP * View.EYE_HEIGHT, Vector3.ONE * 0.0001)

func test_third_person_boom_clears_walls_by_shortening_not_clipping() -> void:
	var v = _view()
	assert_eq(View.shorten(5.0, 2.0), 2.0, "A near wall pulls the camera in")
	assert_eq(View.shorten(5.0, 40.0), 5.0, "Open space keeps the requested boom")
	assert_eq(View.shorten(5.0, -1.0), 5.0, "Float noise never inverts the boom")
	assert_eq(View.shorten(5.0, INF), 5.0)

func test_distance_is_bounded_to_the_shoulder_camera_budget() -> void:
	var v = _view()
	v.zoom(-1000.0)
	assert_eq(v.distance, View.THIRD_MIN_DISTANCE)
	v.zoom(1000.0)
	assert_eq(v.distance, View.THIRD_MAX_DISTANCE)
	assert_eq(View.THIRD_MAX_DISTANCE, 9.0)
	assert_eq(View.FIRST_NEAR, 0.05)

func test_snapshot_round_trips_without_leaking_out_of_range_values() -> void:
	var v = _view()
	v.set_pitch(-42.0)
	v.zoom(1.5)
	v.set_crouch(true)
	var saved := v.snapshot()
	var next = View.new()
	next.restore(saved)
	assert_eq(next.snapshot(), saved)
	next.restore({"pitch": 9999.0, "distance": -5.0})
	assert_eq(next.pitch, View.PITCH_MAX)
	assert_eq(next.distance, View.THIRD_MIN_DISTANCE)
