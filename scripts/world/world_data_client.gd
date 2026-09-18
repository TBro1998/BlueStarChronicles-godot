class_name WorldDataClient
extends Node
## Internal server client. Never attach to an exported public player scene.
## Heightfield preparation never performs upstream geography requests.

var base_url := "http://127.0.0.1:8765"
var _token := ""

func _ready() -> void:
	_token = OS.get_environment("BSC_WORLD_TOKEN")
	var configured := OS.get_environment("BSC_WORLD_URL")
	if not configured.is_empty():
		base_url = configured.trim_suffix("/")

func request_block(longitude: float, latitude: float) -> Dictionary:
	return await _request("/v1/blocks", HTTPClient.METHOD_POST,
		JSON.stringify({"longitude": longitude, "latitude": latitude}))

func block_status(block_id: String) -> Dictionary:
	if not _valid_id(block_id):
		return {"ok": false, "error": "Invalid BlockId"}
	return await _request("/v1/blocks/" + block_id)

func snapshot(block_id: String) -> Dictionary:
	if not _valid_id(block_id):
		return {"ok": false, "error": "Invalid BlockId"}
	return await _request("/v1/blocks/" + block_id + "/snapshot")

func water_solution(derived_revision: String) -> Dictionary:
	var expression := RegEx.new()
	expression.compile("^[a-f0-9]{64}$")
	if expression.search(derived_revision) == null:
		return {"ok": false, "error": "Invalid water revision"}
	return await _request("/v1/water/" + derived_revision)

func _valid_id(block_id: String) -> bool:
	var expression := RegEx.new()
	expression.compile("^grid-v1/[0-9]{1,4}/[0-9]{1,4}$")
	return expression.search(block_id) != null

func _request(path: String, method: int = HTTPClient.METHOD_GET, body: String = "") -> Dictionary:
	if _token.length() < 24:
		return {"ok": false, "error": "Server BSC_WORLD_TOKEN is not configured"}
	var http := HTTPRequest.new()
	http.timeout = 30.0
	http.body_size_limit = 64 * 1024 * 1024
	add_child(http)
	var error := http.request(base_url + path,
		PackedStringArray(["Authorization: Bearer " + _token, "Content-Type: application/json"]),
		method, body)
	if error != OK:
		http.queue_free()
		return {"ok": false, "error": "Could not start data request: %s" % error}
	var result: Array = await http.request_completed
	http.queue_free()
	if int(result[0]) != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "error": "Data request transport failure: %s" % result[0]}
	var parsed: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	if not parsed is Dictionary:
		return {"ok": false, "error": "Invalid data service response"}
	return {"ok": int(result[1]) >= 200 and int(result[1]) < 300,
		"status": int(result[1]), "data": parsed}
