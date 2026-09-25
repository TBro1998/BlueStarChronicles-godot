extends SceneTree
const Reducer = preload("res://scripts/simulation/construction_authority.gd")
func same(a: Variant, b: Variant) -> bool:
	if a is Dictionary and b is Dictionary:
		if a.size() != b.size(): return false
		for key in a:
			if not b.has(key) or not same(a[key], b[key]): return false
		return true
	if a is Array and b is Array:
		if a.size() != b.size(): return false
		for i in a.size():
			if not same(a[i], b[i]): return false
		return true
	return a == b
func _initialize() -> void:
	var vectors: Array = JSON.parse_string(FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]))
	var failures := 0
	for i in vectors.size():
		var vector: Dictionary = vectors[i]
		var before: Dictionary = vector.state.duplicate(true)
		var result: Dictionary = Reducer.apply(vector.state, vector.command)
		var valid := same(result.get("error"), vector.get("error")) if vector.has("error") else same(result.get("state"), vector.result)
		if not valid or not same(before, vector.state):
			push_error("construction parity %d expected=%s actual=%s" % [i, vector.get("error", vector.get("result")), result])
			failures += 1
	print("CONSTRUCTION_PARITY cases=", vectors.size(), " failures=", failures)
	quit(0 if failures == 0 else 1)
