extends "res://tests/godot/test_construction_parity.gd"
const Gameplay = preload("res://scripts/simulation/gameplay_authority.gd")
func _initialize() -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]))
	var failures := 0
	for i in data.vectors.size():
		var vector: Dictionary = data.vectors[i]
		var before: Dictionary = vector.state.duplicate(true)
		var command_before: Dictionary = vector.command.duplicate(true)
		var result := Gameplay.apply(vector.state, vector.command, data.rules)
		var valid := same(result.get("error"), vector.get("error")) if vector.has("error") else same(result.get("state"), vector.result)
		if not valid or not same(before, vector.state) or not same(command_before, vector.command):
			push_error("gameplay parity %d command=%s expected=%s actual=%s" % [i, vector.command, vector.get("error", vector.get("result")), result])
			failures += 1
	print("GAMEPLAY_PARITY cases=", data.vectors.size(), " failures=", failures)
	quit(0 if failures == 0 else 1)
