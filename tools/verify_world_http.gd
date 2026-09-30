extends SceneTree
## Real client transport: -- <block-id> <expected-water-revision>
## BSC_HTTP_VERIFY_TOKEN supplies a short-lived test session (never logged).

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var token := OS.get_environment("BSC_HTTP_VERIFY_TOKEN")
	if args.size() != 2 or token.is_empty():
		push_error("Expected block, water revision and BSC_HTTP_VERIFY_TOKEN")
		quit(2)
		return
	var host := Node.new()
	root.add_child(host)
	var started := Time.get_ticks_msec()
	var prepared := await BlockHTTP.post(host, "http://127.0.0.1:8769/v1/worlds/prepare", token, {"block_id":args[0]}, 10.0)
	var prepare_ms := Time.get_ticks_msec() - started
	if prepared.get("state") != "ready":
		push_error("World preparation failed: " + str(prepared.get("error", "not_ready")))
		quit(1)
		return
	started = Time.get_ticks_msec()
	var payload := await BlockHTTP.post(host, "http://127.0.0.1:8769/v1/worlds/data", token, {"block_id":args[0]}, 20.0)
	var download_ms := Time.get_ticks_msec() - started
	if payload.has("error"):
		push_error("World download failed: " + BlockHTTP.error_message(payload))
		quit(1)
		return
	var valid: bool = payload.get("block_id") == args[0] and payload.get("terrain", {}).get("snapshot", {}).get("block_id") == args[0] and payload.get("water", {}).get("revision") == args[1] and payload.get("water", {}).get("solution", {}).get("ready", false)
	print("WORLD_HTTP_PROOF ", JSON.stringify({"passed":valid,"block_id":args[0],
		"prepare_ms":prepare_ms,"download_and_parse_ms":download_ms,"water_revision":args[1]}))
	# The coroutine resumes inside request_completed; do not free its emitter.
	host.queue_free()
	await process_frame
	quit(0 if valid else 1)
