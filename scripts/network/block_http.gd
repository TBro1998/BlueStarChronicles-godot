extends RefCounted
class_name BlockHTTP

static func post(parent: Node, url: String, bearer: String, body: Dictionary) -> Dictionary:
	if not url.begins_with("http://127.0.0.1:"):
		return {"error": "loopback_transport_required"}
	var request := HTTPRequest.new()
	request.timeout = 8.0
	request.body_size_limit = 32768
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
	if not parsed is Dictionary:
		return {"error": "invalid_http_response"}
	if result[1] != 200 and not parsed.has("error"):
		return {"error": "http_rejected"}
	return parsed
