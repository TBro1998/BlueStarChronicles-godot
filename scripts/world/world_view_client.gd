class_name WorldViewClient
extends Node
## Player-facing development gateway. No internal deployment credentials.
signal progress_changed(message: String)
var base_url := "http://127.0.0.1:8766"
var poll_interval := 2.0
var deadline_seconds := 900.0

func _ready() -> void:
	var configured := OS.get_environment("BSC_WORLD_VIEW_URL")
	if not configured.is_empty():
		base_url = configured.trim_suffix("/")

func load_block(block: Dictionary) -> Dictionary:
	if WorldTravel.validate_selection(block).is_empty():
		return {"error": "选区无效，请返回地图重新选择"}
	progress_changed.emit("1 / 3 · 请求区块地理数据")
	var response := await _request("/v1/worlds", HTTPClient.METHOD_POST, JSON.stringify(block))
	var started := Time.get_ticks_msec()
	while not response.has("error"):
		if response.get("block_id") != block.block_id:
			return {"error": "服务返回的区块与选区不一致"}
		var state := str(response.get("state", ""))
		if state == "ready":
			var payload := await _request("/v1/worlds/" + block.block_id + "/data")
			if not payload.has("error") and payload.get("block_id") != block.block_id:
				return {"error": "世界数据与选区不一致"}
			return payload
		if state in ["failed", "deferred", "missing"]:
			return {"error": str(response.get("error", "区块尚未就绪，请稍后重试"))}
		if state not in ["queued", "fetching", "preparing"]:
			return {"error": "无法识别区块加载状态"}
		if Time.get_ticks_msec() - started > deadline_seconds * 1000.0:
			return {"error": "数据准备超时。可返回地图，稍后重试"}
		var phases := {"terrain": "获取高程", "landcover": "获取地表覆盖", "osm": "获取地理要素", "normalizing": "整理区块数据", "water": "生成水体"}
		var phase := str(response.get("phase", ""))
		var detail := str(phases.get(phase, "等待数据任务"))
		if response.has("total"):
			detail += " · %d / %d" % [response.get("completed", 0), response.total]
		if response.has("elapsed_seconds"):
			detail += " · 已用 %ds" % max(int(response.elapsed_seconds), int((Time.get_ticks_msec() - started) / 1000))
		progress_changed.emit("1 / 3 · " + detail)
		var timer := Timer.new()
		timer.one_shot = true
		add_child(timer)
		timer.start(poll_interval)
		await timer.timeout
		timer.queue_free()
		response = await _request("/v1/worlds/" + block.block_id)
	return response

func _request(path: String, method: int = HTTPClient.METHOD_GET, body: String = "") -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = 30.0
	http.body_size_limit = 64 * 1024 * 1024
	add_child(http)
	var error := http.request(base_url + path, PackedStringArray(["Content-Type: application/json"]), method, body)
	if error != OK:
		http.queue_free()
		return {"error": "无法发起区块请求：" + error_string(error)}
	var result: Array = await http.request_completed
	http.queue_free()
	if int(result[0]) != HTTPRequest.RESULT_SUCCESS:
		return {"error": "无法连接区块服务（%s）。请启动 world-data 服务后重试" % base_url}
	var parsed: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	if not parsed is Dictionary:
		return {"error": "区块服务返回了无效数据"}
	if int(result[1]) < 200 or int(result[1]) >= 300:
		return {"error": str(parsed.get("error", "区块请求失败（HTTP %s）" % result[1]))}
	return parsed
