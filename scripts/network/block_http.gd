extends RefCounted
class_name BlockHTTP

static func retryable(result: Dictionary) -> bool:
	return result.get("error", "") in ["http_start_failed", "http_transport_failed"] or int(result.get("http_status", 0)) in [408, 429, 500, 502, 503, 504]

static func post(parent: Node, url: String, bearer: String, body: Dictionary, timeout: float = 8.0) -> Dictionary:
	# Cross-container HTTP is an explicit, fixed private deployment, not a public bypass.
	var docker_internal: bool = parent.get_meta("docker_private_admission", false) == true and url.begins_with("http://admission:8767/")
	if not url.begins_with("http://127.0.0.1:") and not docker_internal:
		return {"error": "loopback_transport_required"}
	var request := HTTPRequest.new()
	request.timeout = timeout
	request.body_size_limit = 65536
	parent.add_child(request)
	var headers := PackedStringArray(["Content-Type: application/json", "Authorization: Bearer " + bearer])
	var error := request.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if error != OK:
		request.queue_free()
		return {"error": "http_start_failed"}
	var result: Array = await request.request_completed
	request.queue_free()
	if result[0] != HTTPRequest.RESULT_SUCCESS:
		return {"error": "http_transport_failed"}
	var parsed: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	if result[1] != 200:
		if not parsed is Dictionary: parsed = {}
		if not parsed.has("error"): parsed["error"] = "http_rejected"
		parsed["http_status"] = result[1]
		return parsed
	if not parsed is Dictionary:
		return {"error": "invalid_http_response"}
	return parsed
