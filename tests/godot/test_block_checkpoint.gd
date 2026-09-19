extends GutTest

func test_checkpoint_round_trip_excludes_old_transport_history() -> void:
	var states := {"alice": {"position": Vector3(10, 7, 12), "velocity": Vector3(1, 0, 0), "jump_held": true, "last_command_tick": 999}}
	var encoded := BlockCheckpoint.encode(states)
	assert_false(encoded.alice.has("last_command_tick"))
	var decoded := BlockCheckpoint.decode({"schema": 1, "revision": 4, "players": encoded})
	assert_eq(decoded.players.alice.position, states.alice.position)
	assert_eq(decoded.players.alice.velocity, states.alice.velocity)
	assert_eq(decoded.players.alice.last_command_tick, -1)
	assert_eq(decoded.revision, 4)

func test_invalid_or_nonfinite_state_is_rejected() -> void:
	for value in [NAN, INF, "bad", true, 100001]:
		var result := BlockCheckpoint.decode({"schema": 1, "revision": 0, "players": {"alice": {"position": [value, 0, 0], "velocity": [0, 0, 0], "jump_held": false}}})
		assert_true(result.has("error"))
	assert_true(BlockCheckpoint.decode({"schema": 2, "revision": 0, "players": {}}).has("error"))
	assert_true(BlockCheckpoint.decode({"schema": 1, "revision": -1, "players": {}}).has("error"))
	assert_true(BlockCheckpoint.decode({"schema": 1, "revision": 1.5, "players": {}}).has("error"))
