extends GutTest
class_name ArenaInputTests

func _actor() -> ArenaActor:
	var actor := ArenaActor.new()
	actor.setup(42, 0, false)
	add_child_autofree(actor)
	actor.controls.command_tick = 100
	return actor

func test_authority_split_and_static_collision_mask() -> void:
	var actor := _actor()
	assert_eq(actor.get_multiplayer_authority(), 1)
	assert_eq(actor.controls.get_multiplayer_authority(), 42)
	assert_eq(actor.collision_mask, 1)
	assert_eq(actor.collision_layer, 2)

func test_valid_input_and_bounded_prediction_window() -> void:
	var actor := _actor()
	actor.controls.direction = Vector2.ONE.normalized()
	assert_eq(actor.invalid_reason(100), "")
	assert_eq(actor.invalid_reason(112), "")
	assert_eq(actor.invalid_reason(113), "stale")
	assert_eq(actor.invalid_reason(97), "future")

func test_non_finite_and_oversized_input_rejected() -> void:
	var actor := _actor()
	actor.controls.direction = Vector2(INF, 0)
	assert_eq(actor.invalid_reason(100), "non_finite")
	actor.controls.direction = Vector2(NAN, 0)
	assert_eq(actor.invalid_reason(100), "non_finite")
	actor.controls.direction = Vector2(1.1, 0)
	assert_eq(actor.invalid_reason(100), "magnitude")

func test_sequence_is_relative_to_restored_state_not_global_replay_counter() -> void:
	var actor := _actor()
	actor.last_command_tick = 101
	assert_eq(actor.invalid_reason(102), "stale")
	actor.last_command_tick = 99
	assert_eq(actor.invalid_reason(102), "")
