extends RefCounted
class_name BlockHTTP

static func retryable(result: Dictionary) -> bool:
	if result.get("error", "") == "http_transport_failed" and int(result.get("transport_result", -1)) in [HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR, HTTPRequest.RESULT_REQUEST_FAILED, HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN, HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR]:
		return false
	return result.get("error", "") in ["http_start_failed", "http_transport_failed"] or int(result.get("http_status", 0)) in [408, 429, 500, 502, 503, 504]

static func error_message(result: Dictionary) -> String:
	var error := str(result.get("error", "unknown_error"))
	if error != "http_transport_failed":
		return error
	var reasons := {
		HTTPRequest.RESULT_CANT_RESOLVE: "无法解析服务地址",
		HTTPRequest.RESULT_CANT_CONNECT: "无法连接区块服务",
		HTTPRequest.RESULT_CONNECTION_ERROR: "连接中断",
		HTTPRequest.RESULT_NO_RESPONSE: "服务未响应",
		HTTPRequest.RESULT_TIMEOUT: "下载超时",
		HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH: "响应数据不完整",
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED: "区块数据超出下载大小限制",
		HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED: "响应解压失败",
	}
	var code := int(result.get("transport_result", -1))
	var detail := str(reasons.get(code, "HTTP 传输失败"))
	if code >= 0: detail += "（传输码 %d）" % code
	var received := int(result.get("downloaded_bytes", 0))
	var expected := int(result.get("expected_bytes", -1))
	if expected > 0:
		detail += "，已接收 %.1f / %.1f MiB" % [received / 1048576.0, expected / 1048576.0]
	return detail + " [" + error + "]"

static func _create_request(url: String, timeout: float) -> HTTPRequest:
	var request := HTTPRequest.new()
	request.timeout = timeout
	var world_download := url == "http://127.0.0.1:8769/v1/worlds/data"
	# A 60 MiB world must not be read one chunk per rendered frame. Low FPS or
	# an unfocused game otherwise stalls the upstream socket and truncates it.
	request.use_threads = world_download
	request.body_size_limit = 64 * 1024 * 1024 if world_download else 65536
	if url.contains("/v1/internal/assets/") or url.contains("/v1/internal/player-transfer/") or url.ends_with("/v1/internal/field/construction_snapshot") or url.ends_with("/v1/internal/field/industry_snapshot") or url.ends_with("/v1/internal/field/industry_inputs") or url.ends_with("/v1/internal/field/snapshot_receipt"):
		request.body_size_limit = 2 * 1024 * 1024
	return request

static func post(parent: Node, url: String, bearer: String, body: Dictionary, timeout: float = 8.0) -> Dictionary:
	# Cross-container HTTP is an explicit, fixed private deployment, not a public bypass.
	var docker_internal: bool = parent.get_meta("docker_private_admission", false) == true and url.begins_with("http://admission:8767/")
	if not url.begins_with("http://127.0.0.1:") and not docker_internal:
		return {"error": "loopback_transport_required"}
	var request := _create_request(url, timeout)
	parent.add_child(request)
	var headers := PackedStringArray(["Content-Type: application/json", "Authorization: Bearer " + bearer])
	var encoded := JSON.stringify(body)
	var metrics: Node = null
	# Keep the HTTP transport independent of the lifecycle class/autoload graph;
	# it is also used by standalone rule and real HTTP verification scripts.
	for property: Dictionary in parent.get_property_list():
		if property.name == "runtime_metrics":
			metrics = parent.get("runtime_metrics")
			break
	var category := "http_control"
	if url.contains("/field/"): category = "http_field"
	elif url.contains("/checkpoint/"): category = "http_player_checkpoint"
	if metrics != null:
		metrics.increment(category + "_requests", 1)
		metrics.increment(category + "_request_body_bytes", encoded.to_utf8_buffer().size())
	var error := request.request(url, headers, HTTPClient.METHOD_POST, encoded)
	if error != OK:
		request.queue_free()
		return {"error": "http_start_failed", "request_error": error}
	var result: Array = await request.request_completed
	var downloaded_bytes := request.get_downloaded_bytes()
	var expected_bytes := request.get_body_size()
	request.queue_free()
	if result[0] != HTTPRequest.RESULT_SUCCESS:
		return {"error": "http_transport_failed", "transport_result": int(result[0]),
			"http_status": int(result[1]), "downloaded_bytes": downloaded_bytes, "expected_bytes": expected_bytes}
	if metrics != null: metrics.increment(category + "_response_body_bytes", (result[3] as PackedByteArray).size())
	var parsed: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	if result[1] != 200:
		if not parsed is Dictionary: parsed = {}
		if not parsed.has("error"): parsed["error"] = "http_rejected"
		parsed["http_status"] = result[1]
		return parsed
	if not parsed is Dictionary:
		return {"error": "invalid_http_response"}
	return parsed
