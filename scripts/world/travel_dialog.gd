extends AcceptDialog
## Prepare a destination while the source session stays alive. No travel request
## is sent until geography and the target dedicated server are both ready.
signal destination_ready(target: Dictionary, client_settings: Dictionary, selection: Dictionary)
var session: LifecycleSession
var longitude: SpinBox
var latitude: SpinBox
var status: Label
var preparing := false
var cancelled := false
var token := ""

func _ready() -> void:
	title = "选择目的区块"
	min_size = Vector2i(480, 300)
	ok_button_text = "准备目的地并出发"
	dialog_hide_on_ok = false
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 12)
	add_child(rows)
	var instruction := Label.new()
	instruction.text = "输入目的地经纬度。准备期间仍留在当前区块。"
	instruction.custom_minimum_size.x = 480
	instruction.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(instruction)
	longitude = _coordinate(rows, "经度", -180, 179.999, WorldTravel.map_center.x)
	latitude = _coordinate(rows, "纬度", -90, 89.999, WorldTravel.map_center.y)
	status = Label.new()
	status.custom_minimum_size.x = 480
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(status)
	get_ok_button().custom_minimum_size.y = 44
	add_cancel_button("留在当前区块").custom_minimum_size.y = 44
	confirmed.connect(_prepare)
	canceled.connect(func(): cancelled = true)
	close_requested.connect(func(): cancelled = true)
	popup_centered(Vector2i(560, 360))
	longitude.get_line_edit().grab_focus()

func _coordinate(rows: Node, caption: String, low: float, high: float, value: float) -> SpinBox:
	var label := Label.new()
	label.text = caption
	rows.add_child(label)
	var input := SpinBox.new()
	input.min_value = low
	input.max_value = high
	input.step = 0.001
	input.value = value
	input.custom_minimum_size.y = 44
	rows.add_child(input)
	return input

func _post(url: String, body: Dictionary, timeout: float = 8.0) -> Dictionary:
	return await BlockHTTP.post(self, url, token, body, timeout)

func _error(text: String) -> void:
	preparing = false
	get_ok_button().disabled = false
	status.text = text

func _prepare() -> void:
	if preparing: return
	var selection := MapCoordinates.block_at(longitude.value, latitude.value)
	if selection.is_empty() or not selection.get("covered", false):
		_error("该位置不在可用地图范围内。")
		return
	if selection.block_id == session.world.block_id:
		_error("请选择当前区块之外的目的地。")
		return
	preparing = true
	cancelled = false
	get_ok_button().disabled = true
	status.text = "正在验证身份并准备目的地…"
	var client = Nakama.create_client(session.config.get("nakama_key", "defaultkey"), "127.0.0.1", int(session.config.get("nakama_port", 7352)), "http", 8, NakamaLogger.LOG_LEVEL.WARNING)
	var auth = await client.authenticate_device_async(str(session.config.device_id), null, true)
	if auth == null or not auth.valid:
		_error("身份服务不可用。你仍在当前区块，可以重试。")
		return
	token = auth.token
	var base := str(session.config.admission_url).split("/b/")[0]
	var endpoint := base + "/b/" + str(selection.block_id)
	var ready := false
	for attempt in range(450):
		if cancelled or session.finished: return
		var result := await _post(base + "/v1/worlds/prepare", {"block_id": selection.block_id}, 10.0)
		if result.get("state") == "ready":
			ready = true
			break
		if result.get("state") in ["failed", "deferred"] or (result.has("error") and not BlockHTTP.retryable(result)):
			_error("目的地数据准备失败：" + str(result.get("error", result.get("state"))))
			return
		status.text = "正在准备 %s 的地理数据（%d 秒）…可取消并留在原区块。" % [selection.block_id, attempt * 2]
		await get_tree().create_timer(2.0).timeout
	if not ready:
		_error("目的地数据准备超时。你仍在当前区块。")
		return
	var payload := await _post(base + "/v1/worlds/data", {"block_id": selection.block_id}, 20.0)
	if payload.has("error"):
		_error("目的地下载失败：" + str(payload.error))
		return
	var path := "user://colony-world-%s.json" % str(selection.block_id).replace("/", "-")
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_error("无法保存目的地区块数据。")
		return
	file.store_string(JSON.stringify(payload))
	file.close()
	var target := {}
	for attempt in range(120):
		if cancelled or session.finished: return
		var result := await _post(endpoint + "/v1/transfers/target", {"block_id": selection.block_id})
		if not result.has("error"):
			target = result
			break
		if result.error != "world_not_ready" and not BlockHTTP.retryable(result):
			_error("目的地启动失败：" + str(result.error))
			return
		status.text = "正在启动目的地区块（%d 秒）…尚未离开当前区块。" % attempt
		await get_tree().create_timer(1.0).timeout
	if cancelled or session.finished: return
	if target.is_empty():
		_error("目的地启动超时。你仍在当前区块，可以重试。")
		return
	var settings: Dictionary = session.config.duplicate(true)
	settings.merge({"admission_url": endpoint, "block_id": selection.block_id, "world_payload": ProjectSettings.globalize_path(path)}, true)
	hide()
	destination_ready.emit(target, settings, selection)
