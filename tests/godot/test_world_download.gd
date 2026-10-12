extends GutTest

class Lobby extends "res://scripts/world/colony_lobby.gd":
	var responses: Array = []
	var calls: Array = []
	var delays: Array = []
	var preparation_messages: Array = []
	func _ready() -> void: pass
	func _authenticate() -> bool:
		token = "test-session"
		return true
	func _post(url: String, body: Dictionary, timeout: float) -> Dictionary:
		calls.append({"url": url, "body": body.duplicate(true), "timeout": timeout})
		return responses.pop_front()
	func _download_retry_delay(seconds: float) -> void:
		delays.append(seconds)
	func _preparation_poll_delay() -> void:
		preparation_messages.append(message.text)

func lobby() -> Lobby:
	var node := Lobby.new()
	node.selection = {"block_id": "grid-v1/3193/1254"}
	node.device = "unchanged-device"
	node.token = "test-session"
	node._build_ui()
	add_child_autofree(node)
	return node

func test_world_download_receives_on_a_thread_with_bounded_size_and_timeout() -> void:
	var request := BlockHTTP._create_request("http://127.0.0.1:8769/v1/worlds/data", 20.0)
	autofree(request)
	assert_true(request.use_threads, "Large world reads must not be throttled by rendering FPS")
	assert_eq(request.body_size_limit, 64 * 1024 * 1024)
	assert_eq(request.timeout, 20.0)
	for url in ["http://127.0.0.1:8769/v1/worlds/prepare", "http://127.0.0.1:8769/b/grid-v1/3193/1254/v1/domain/read"]:
		var control := BlockHTTP._create_request(url, 8.0)
		autofree(control)
		assert_false(control.use_threads)
		assert_eq(control.body_size_limit, 65536)
	var internal := BlockHTTP._create_request("http://admission:8767/v1/internal/field/construction_snapshot", 8.0)
	autofree(internal)
	assert_eq(internal.body_size_limit, 2 * 1024 * 1024)

func test_transient_failure_retries_the_same_read_then_returns_payload() -> void:
	var node := lobby()
	var payload := {"block_id": node.selection.block_id, "terrain": {"revision": "test"}}
	node.responses = [{"error": "http_transport_failed", "transport_result": HTTPRequest.RESULT_CONNECTION_ERROR}, {"error": "world_download_busy", "http_status": 503}, payload]
	var stored: Dictionary = await node._download_world()
	assert_eq(stored.terrain, payload.terrain)
	assert_eq(stored.block_id, payload.block_id)
	# The stored file location travels with the payload: entry needs it to hand the
	# world to the session without re-deriving the path.
	assert_eq(stored.payload_path, BlockEntry.world_path(str(node.selection.block_id)))
	assert_eq(JSON.parse_string(FileAccess.get_file_as_string(stored.payload_path)), payload)
	DirAccess.remove_absolute(stored.payload_path)
	assert_eq(node.calls.size(), 3)
	assert_eq(node.delays, [1.0, 2.0])
	for call: Dictionary in node.calls:
		assert_eq(call.url, "http://127.0.0.1:8769/v1/worlds/data")
		assert_eq(call.body, {"block_id": node.selection.block_id})
		assert_eq(call.timeout, 20.0)
	assert_eq(node.device, "unchanged-device")

func test_download_failure_is_bounded_and_prepare_unlocks_retry() -> void:
	var node := lobby()
	var error := {"error": "http_transport_failed", "transport_result": HTTPRequest.RESULT_TIMEOUT,
		"downloaded_bytes": 1048576, "expected_bytes": 2 * 1048576}
	node.responses = [{"state": "ready"}, error, error, error]
	await node._prepare()
	assert_eq(node.calls.size(), 4, "One preparation and at most three downloads")
	assert_eq(node.delays, [1.0, 2.0])
	assert_false(node.busy)
	assert_false(node.prepared)
	assert_eq(node.payload_path, "", "Failed downloads must not create a world file")
	assert_true(node.enter.disabled)
	assert_false(node.refresh.disabled)
	assert_string_contains(node.message.text, "下载超时")
	assert_string_contains(node.message.text, "1.0 / 2.0 MiB")

func test_permanent_download_failures_are_not_retried() -> void:
	for error in [
		{"error": "http_transport_failed", "transport_result": HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED},
		{"error": "invalid_http_response"},
		{"error": "credentials_required", "http_status": 403},
		{"error": "identity_unavailable", "http_status": 503},
	]:
		var node := lobby()
		node.responses = [error]
		var result: Dictionary = await node._download_world()
		assert_eq(result.error, error.error)
		assert_false(result.has("payload_path"), "A failed download must not report a stored world")
		assert_eq(node.calls.size(), 1)
		assert_true(node.delays.is_empty())

func test_deferred_preparation_polls_until_ready_instead_of_aborting_on_error() -> void:
	var node := lobby()
	node.responses = [
		{"state": "deferred", "error": "The read operation timed out", "retry_at": Time.get_unix_time_from_system() + 60},
		{"state": "preparing", "phase": "terrain"},
		{"state": "ready"},
		{"error": "invalid_http_response"}, # Stop before saving a test world.
	]
	await node._prepare()
	assert_eq(node.calls.size(), 4)
	assert_eq(node.preparation_messages.size(), 2)
	assert_string_contains(node.preparation_messages[0], "自动重试")
	assert_string_contains(node.preparation_messages[0], "已完成的数据保留")
	assert_string_contains(node.preparation_messages[1], "获取高程")
	assert_string_contains(node.message.text, "下载区块失败")
	assert_false(node.busy)
	assert_false(node.prepared)

func test_permanent_preparation_failure_stops_without_download_or_poll() -> void:
	var node := lobby()
	node.responses = [{"state": "failed", "error": "Invalid or truncated COG range"}]
	await node._prepare()
	assert_eq(node.calls.size(), 1)
	assert_true(node.preparation_messages.is_empty())
	assert_string_contains(node.message.text, "地理数据准备失败")
	assert_false(node.refresh.disabled)
	assert_true(node.enter.disabled)

func test_error_detail_and_legacy_retry_compatibility() -> void:
	assert_true(BlockHTTP.retryable({"error": "http_transport_failed"}))
	assert_true(BlockHTTP.retryable({"error": "http_start_failed"}))
	assert_false(BlockHTTP.retryable({"error": "http_transport_failed", "transport_result": HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, "http_status": 503}))
	assert_string_contains(BlockHTTP.error_message({"error": "http_transport_failed", "transport_result": HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED}), "超出下载大小限制")
	assert_string_contains(BlockHTTP.error_message({"error": "http_transport_failed"}), "http_transport_failed")
	assert_eq(BlockHTTP.error_message({"error": "invalid_http_response"}), "invalid_http_response")
