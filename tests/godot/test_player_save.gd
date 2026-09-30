extends GutTest

func _record(state: Variant = null) -> Dictionary:
	return {"schema": 1, "revision": 5, "writer_epoch": 3, "current_block_id": "grid-v1/3014/1212", "character": {}, "state": state}

func test_player_restore_and_cross_block_spawn() -> void:
	var block := "grid-v1/3014/1212"
	var fresh := PlayerSave.decode(_record(), block)
	assert_null(fresh.state)
	assert_eq(fresh.writer_epoch, 3)
	var record := _record({"position": [10, 2, 3], "velocity": [0, 0, 0], "jump_held": false})
	var restored := PlayerSave.decode(record, block)
	assert_eq(restored.state.position, Vector3(10, 2, 3))
	assert_eq(restored.state.last_command_tick, -1)
	assert_true(PlayerSave.decode(record, "grid-v1/3015/1212").has("error"))

func test_reject_invalid_global_fences_and_motion() -> void:
	for value in [0, -1, 1.5, NAN, INF, true, "1"]:
		var record := _record()
		record.writer_epoch = value
		assert_true(PlayerSave.decode(record, "grid-v1/3014/1212").has("error"))
	var malformed := _record({"position": [INF, 0, 0], "velocity": [0, 0, 0], "jump_held": false})
	assert_true(PlayerSave.decode(malformed, "grid-v1/3014/1212").has("error"))

func test_batch_confirmation_is_all_or_nothing() -> void:
	var states := {"alice": {"position": Vector3.ONE, "velocity": Vector3.ZERO, "jump_held": false}, "bob": {"position": Vector3.ZERO, "velocity": Vector3.ZERO, "jump_held": false}}
	var fences := {"alice": {"revision": 3, "writer_epoch": 1}, "bob": {"revision": 8, "writer_epoch": 7}}
	var submitted := PlayerSave.encode(states, fences)
	assert_eq(submitted.alice.writer_epoch, 1)
	assert_false(submitted.alice.has("character"), "Motion writes cannot overwrite character data")
	assert_false(PlayerSave.confirm({"saved": true, "revisions": {"alice": 4, "bob": 8}}, submitted, fences))
	assert_eq(fences.alice.revision, 3)
	assert_true(PlayerSave.confirm({"saved": true, "revisions": {"alice": 4, "bob": 9}}, submitted, fences))
	assert_eq(fences.alice.revision, 4)
	assert_eq(fences.bob.revision, 9)

class CacheProbe extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

func test_departed_actor_cannot_repopulate_save_cache() -> void:
	var session := CacheProbe.new()
	add_child_autofree(session)
	var actor := BlockActor.new()
	session.add_child(actor)
	session.actors.append(actor)
	session.actor_ids.append("departed")
	session._remember(false)
	assert_false(session.saved.has("departed"))
