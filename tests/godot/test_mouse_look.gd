extends GutTest
const MouseLook = preload("res://scripts/player/mouse_look.gd")

func test_right_turns_right_and_down_looks_down() -> void:
	var look := MouseLook.new()
	var turn := look.step(Vector2(100, 0))
	assert_lt(turn.x, 0.0, "Positive yaw turns left, so moving right is negative")
	assert_eq(turn.y, 0.0, "Horizontal motion never tilts the view")
	turn = look.step(Vector2(0, 100))
	assert_eq(turn.x, 0.0, "Vertical motion never turns the view")
	assert_lt(turn.y, 0.0, "Moving the mouse down looks down")

func test_both_axes_share_one_scale() -> void:
	var turn := MouseLook.new().step(Vector2(10, 10))
	assert_almost_eq(rad_to_deg(absf(turn.x)), absf(turn.y), 0.0001)

func test_scale_is_minecrafts_default_sensitivity() -> void:
	assert_eq(MouseLook.DEGREES_PER_PIXEL, 0.15)
	assert_almost_eq(rad_to_deg(MouseLook.new().step(Vector2(-200, 0)).x), 200.0 * 0.15, 0.0001)

func test_sensitivity_scales_and_invert_flips_vertical_only() -> void:
	var look := MouseLook.new()
	look.sensitivity = 2.0
	assert_almost_eq(look.step(Vector2(0, -10)).y, 10.0 * 0.15 * 2.0, 0.0001)
	look.invert_y = true
	assert_lt(look.step(Vector2(0, -10)).y, 0.0)
	assert_lt(look.step(Vector2(10, 0)).x, 0.0, "Inverting never reverses the horizontal axis")

func test_garbage_motion_is_ignored_and_floods_are_bounded() -> void:
	var look := MouseLook.new()
	assert_eq(look.step(Vector2(INF, 0)), Vector2.ZERO)
	assert_eq(look.step(Vector2(NAN, 1)), Vector2.ZERO)
	var flood := look.step(Vector2(1e9, 0))
	assert_almost_eq(rad_to_deg(absf(flood.x)), MouseLook.MAX_PIXELS_PER_EVENT * MouseLook.DEGREES_PER_PIXEL, 0.001)
