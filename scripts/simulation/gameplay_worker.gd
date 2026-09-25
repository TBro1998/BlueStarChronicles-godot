extends SceneTree
## Private line-delimited IPC worker. It has no network listener or credentials.
## The Go host authenticates callers and supplies immutable rule inputs.
const Authority = preload("res://scripts/simulation/gameplay_authority.gd")

func _initialize() -> void:
	while true:
		var line := OS.read_string_from_stdin(16777216)
		if line.is_empty(): break
		var request: Variant = JSON.parse_string(line)
		if not request is Dictionary or not request.get("state") is Dictionary or not request.get("command") is Dictionary or not request.get("rules") is Dictionary:
			print("BSC_GAMEPLAY ", JSON.stringify({"error": "gameplay_input_invalid"}))
			continue
		var result := Authority.apply(request.state, request.command, request.rules)
		print("BSC_GAMEPLAY ", JSON.stringify(result))
	quit()
