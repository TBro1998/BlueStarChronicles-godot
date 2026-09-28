extends VBoxContainer
## Authenticated, read-only strategic navigation for the selected local identity.
signal destinations_loaded(destinations: Array)
signal current_location_loaded(block: Dictionary)
signal travel_requested(block: Dictionary)
var status: Label
var entries: VBoxContainer
var refresh: Button
var busy := false

static func block_selection(id: String) -> Dictionary:
	var parts := id.split("/")
	if parts.size() != 3 or parts[0] != "grid-v1" or not parts[1].is_valid_int() or not parts[2].is_valid_int(): return {}
	return WorldTravel.validate_selection(MapCoordinates.block_at(float(parts[1]) / 20.0 - 180.0 + 0.025, float(parts[2]) / 20.0 - 90.0 + 0.025))

static func current_location(data: Dictionary) -> Dictionary:
	return block_selection(str(data.get("profile", {}).get("current_block", "")))

static func destinations(data: Dictionary) -> Array:
	var result: Array = []
	var profile: Dictionary = data.get("profile", {})
	var ship := str(profile.get("ship_block", ""))
	var current := str(profile.get("current_block", ""))
	if not block_selection(ship).is_empty():
		result.append({"block": ship, "label": "主星舰 · " + ("逃亡 / 原驻地" if profile.get("ship_status") == "escaping" else "正常"), "color": Color("74d9b1")})
	if not block_selection(current).is_empty():
		result.append({"block": current, "label": "角色当前位置", "color": Color("f3d57c")})
	for asset: Dictionary in data.get("assets", []):
		if asset.get("kind") == "ship" and asset.get("block") == ship: continue
		if block_selection(str(asset.get("block", ""))).is_empty(): continue
		result.append({"block": asset.block, "label": ("旧星舰" if asset.get("kind") == "ship" else "据点") + " · " + ("活动" if asset.get("status") == "active" else "失守"), "color": Color("eaa38e") if asset.get("status") != "active" else Color("8bc8ec")})
	return result

func _ready() -> void:
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(status)
	refresh = Button.new()
	refresh.text = "刷新我的星舰与据点"
	refresh.custom_minimum_size.y = 44
	refresh.pressed.connect(reload)
	add_child(refresh)
	entries = VBoxContainer.new()
	add_child(entries)
	reload()

func reload() -> void:
	if busy: return
	busy = true
	refresh.disabled = true
	for child in entries.get_children():
		entries.remove_child(child)
		child.queue_free()
	destinations_loaded.emit([])
	status.text = "正在读取玩家 %d 的远征状态…" % WorldTravel.identity_slot
	var path := "user://colony-player-%d.json" % WorldTravel.identity_slot
	var record: Variant = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	if not record is Dictionary or not record.get("device_id") is String:
		_finish("尚无本机身份；先选择区块进入殖民地菜单。")
		return
	var client = Nakama.create_client("defaultkey", "127.0.0.1", 7352, "http", 8, NakamaLogger.LOG_LEVEL.WARNING)
	var auth = await client.authenticate_device_async(record.device_id, null, true)
	if auth == null or not auth.valid:
		_finish("身份服务不可用；刷新重试。")
		return
	var data := await BlockHTTP.post(self, "http://127.0.0.1:8769/v1/campaign/overview", auth.token, {}, 8.0)
	if data.has("error"):
		_finish("战略状态读取失败：" + str(data.error))
		return
	var places := destinations(data)
	var current := current_location(data)
	for place: Dictionary in places:
		var button := Button.new()
		button.text = place.label + "\n" + place.block + " · 前往"
		button.custom_minimum_size.y = 54
		button.pressed.connect(func(): travel_requested.emit(block_selection(place.block)))
		entries.add_child(button)
	destinations_loaded.emit(places)
	if not current.is_empty():
		current_location_loaded.emit(current)
	_finish("玩家 %d · 点击目的地直接前往；失守资产仍保留记录。" % WorldTravel.identity_slot if not places.is_empty() else "尚未部署星舰。选择地表区块开始发展。")

func _finish(text: String) -> void:
	status.text = text
	busy = false
	refresh.disabled = false
