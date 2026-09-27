extends Control
## Normal gameplay entry. Godot owns rules; Go authenticates and persists snapshots.
const BASE := "http://127.0.0.1:8769"
var selection: Dictionary
var token := ""
var device := ""
var endpoint := ""
var payload_path := ""
var current: Dictionary = {}
var busy := false
var prepared := false
var message: Label
var summary: Label
var claim: Button
var outpost: Button
var register: Button
var enter: Button
var refresh: Button
var identities: OptionButton
var pending: Dictionary = {}
var return_ship: Button
var load_scrap: Button
var unload_scrap: Button
var map_button: Button

func _return_to_ship() -> void:
	var block := str(current.get("profile", {}).get("ship_block", ""))
	var parts := block.split("/")
	if parts.size() != 3: return
	WorldTravel.selection = MapCoordinates.block_at(float(parts[1]) / 20.0 - 180.0 + 0.025, float(parts[2]) / 20.0 - 90.0 + 0.025)
	get_tree().reload_current_scene()

func _ready() -> void:
	selection = WorldTravel.validate_selection(WorldTravel.selection)
	_build_ui()
	if selection.is_empty():
		message.text = "请返回地图选择有效区块。"
		return
	endpoint = BASE + "/b/" + str(selection.block_id)
	message.text = WorldTravel.notice
	_load_identity()
	_prepare()

func _button(rows: Node, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 44
	button.pressed.connect(action)
	rows.add_child(button)
	return button

func _build_ui() -> void:
	var background := ColorRect.new()
	background.color = Color("17211e")
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(background)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]: margin.add_theme_constant_override("margin_" + side, 32)
	add_child(margin)
	var scroll := ScrollContainer.new()
	margin.add_child(scroll)
	scroll.get_v_scroll_bar().value_changed.connect(func(_value: float):
		if OS.get_environment("BSC_PERFORMANCE_PROBE") == "1": _trace_layout.call_deferred())
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation", 14)
	scroll.add_child(rows)
	var title := Label.new()
	title.text = "蓝星纪 / 殖民地 · " + str(selection.get("block_id", "未选择"))
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	title.add_theme_font_size_override("font_size", 24)
	rows.add_child(title)
	var identity_label := Label.new()
	identity_label.text = "本机玩家身份（两个客户端请选择不同槽位；返回与重连保留身份）"
	identity_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(identity_label)
	identities = OptionButton.new()
	identities.add_item("玩家 1")
	identities.add_item("玩家 2")
	identities.select(WorldTravel.identity_slot - 1)
	identities.custom_minimum_size.y = 44
	identities.item_selected.connect(_identity_changed)
	rows.add_child(identities)
	summary = Label.new()
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	summary.add_theme_font_size_override("font_size", 18)
	summary.text = "等待验证身份与区块数据…"
	rows.add_child(summary)
	message = Label.new()
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(message)
	claim = _button(rows, "在此部署主星舰 · 首次／败退异区重建补给 12 废料、100 食物", func(): _command({"type": "deploy_ship"}))
	outpost = _button(rows, "在此建立据点 · 消耗 4 随身废料（无起步补给）", func(): _command({"type": "establish_outpost"}))
	load_scrap = _button(rows, "装载 4 废料 · 自有库存 → 随身（上限 20）", func(): _command({"type": "load_scrap"}))
	unload_scrap = _button(rows, "卸下 4 废料 · 随身 → 自有库存", func(): _command({"type": "unload_scrap"}))
	return_ship = _button(rows, "前往主星舰区块（死亡后在当地重生）", _return_to_ship)
	register = _button(rows, "登记一名居民（现场最多 3 名）", _register_resident)
	enter = _button(rows, "进入殖民地", _enter)
	refresh = _button(rows, "刷新 / 重试未确认操作", _refresh)
	_button(rows, "只读地形预览（非生产模式）", func(): get_tree().change_scene_to_file("res://scenes/world/block_world.tscn"))
	map_button = _button(rows, "返回地图", func(): get_tree().change_scene_to_file("res://scenes/map/map_selection.tscn"))
	_update_buttons()

func _identity_path() -> String:
	return "user://colony-player-%d.json" % WorldTravel.identity_slot

func _pending_path() -> String:
	return "user://colony-pending-%d-%s.json" % [WorldTravel.identity_slot, str(selection.block_id).replace("/", "-")]

func _load_identity() -> void:
	var path := _identity_path()
	var record: Variant = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	if record is Dictionary and record.get("device_id") is String:
		device = record.device_id
	else:
		device = "game-" + Crypto.new().generate_random_bytes(16).hex_encode()
		var file := FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			device = ""
			message.text = "无法保存玩家身份，禁止临时身份入场。"
			return
		file.store_string(JSON.stringify({"device_id": device}))
	pending = {}
	if FileAccess.file_exists(_pending_path()):
		var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(_pending_path()))
		if saved is Dictionary: pending = saved

func _identity_changed(index: int) -> void:
	if busy: return
	WorldTravel.identity_slot = index + 1
	token = ""
	prepared = false
	current = {}
	_load_identity()
	_prepare()

func _authenticate() -> bool:
	# Reuse the saved device: recovery must never create another local identity.
	var client = Nakama.create_client("defaultkey", "127.0.0.1", 7352, "http", 8, NakamaLogger.LOG_LEVEL.WARNING)
	var auth = await client.authenticate_device_async(device, null, true)
	if auth == null or not auth.valid:
		token = ""
		return false
	token = auth.token
	return true

func _post(url: String, body: Dictionary, timeout: float) -> Dictionary:
	return await BlockHTTP.post(self, url, token, body, timeout)

func _authenticated_post(url: String, body: Dictionary, timeout: float = 8.0) -> Dictionary:
	if token.is_empty() and not await _authenticate():
		return {"error": "identity_unavailable", "http_status": 503}
	var result := await _post(url, body, timeout)
	if _identity_rejected(result):
		message.text = "身份已过期，正在恢复原玩家身份…"
		token = ""
		if not await _authenticate():
			return {"error": "identity_unavailable", "http_status": 503}
		# One retry only, with the exact same command ID and payload.
		result = await _post(url, body, timeout)
		if _identity_rejected(result): token = ""
		if OS.get_environment("BSC_PERFORMANCE_PROBE") == "1":
			print("MENU_IDENTITY_RECOVERY ", JSON.stringify({"unix_ms": Time.get_unix_time_from_system() * 1000.0, "recovered": not _identity_rejected(result), "error": result.get("error", "")}))
	return result

func _identity_rejected(result: Dictionary) -> bool:
	return result.get("error", "") == "identity_rejected" or int(result.get("http_status", 0)) == 401

func _prepare() -> void:
	if busy or device.is_empty(): return
	busy = true
	_update_buttons()
	message.text = "验证身份并准备真实区块数据…"
	if not await _authenticate():
		_done("身份服务不可用，请重试；不会使用离线身份。")
		return
	var ready := false
	var started := Time.get_ticks_msec()
	for attempt in range(900):
		var result := await _authenticated_post(BASE + "/v1/worlds/prepare", {"block_id": selection.block_id}, 10.0)
		if _identity_rejected(result) or result.get("error") == "identity_unavailable":
			_done("身份恢复失败，请刷新重试；原玩家身份与未确认操作已保留。")
			return
		if result.has("error") and not BlockHTTP.retryable(result):
			_done("区块准备失败：" + str(result.error))
			return
		if result.get("state") == "ready":
			ready = true
			break
		if result.get("state") in ["failed", "deferred"]:
			_done("地理数据尚不可用：" + str(result.get("error", result.state)))
			return
		message.text = _preparation_message(result, int((Time.get_ticks_msec() - started) / 1000))
		await get_tree().create_timer(2).timeout
	if not ready:
		_done("区块准备超时，请稍后重试。")
		return
	var payload := await _authenticated_post(BASE + "/v1/worlds/data", {"block_id": selection.block_id}, 20.0)
	if payload.has("error"):
		_done("下载区块失败：" + str(payload.error))
		return
	payload_path = "user://colony-world-%s.json" % str(selection.block_id).replace("/", "-")
	var file := FileAccess.open(payload_path, FileAccess.WRITE)
	if file == null:
		_done("无法保存区块数据。")
		return
	file.store_string(JSON.stringify(payload))
	file.close()
	prepared = true
	busy = false
	message.text = "区块已准备好。"
	await _refresh()

func _preparation_message(result: Dictionary, elapsed_seconds: int) -> String:
	if result.has("error"):
		return "区块服务暂时不可用，正在重试（%ds）：%s" % [elapsed_seconds, str(result.error)]
	var phases := {"terrain": "获取高程", "landcover": "获取地表覆盖", "osm": "获取地理要素", "normalizing": "整理区块数据", "water": "生成水体"}
	var detail := str(phases.get(str(result.get("phase", "")), "等待区块数据任务"))
	if result.has("total"):
		detail += " · %d / %d" % [result.get("completed", 0), result.total]
	var elapsed := elapsed_seconds
	return "%s（%ds）" % [detail, elapsed]

func _refresh() -> void:
	if busy: return
	if not prepared:
		_prepare()
		return
	busy = true
	_update_buttons()
	message.text = "已读取最新殖民地状态。"
	if not pending.is_empty():
		var receipt := await _authenticated_post(endpoint + "/v1/domain/command", pending)
		if receipt.has("error") and (BlockHTTP.retryable(receipt) or _identity_rejected(receipt) or receipt.get("error") == "invalid_http_response"):
			_done("操作尚未确认（%s）；刷新将恢复身份并重试同一请求，不会重复登记或领取补给。" % str(receipt.error))
			return
		pending = {}
		DirAccess.remove_absolute(_pending_path())
		message.text = "操作已确认。" if not receipt.has("error") else "操作未执行或状态已变化：" + str(receipt.error)
	var result := await _authenticated_post(endpoint + "/v1/domain/read", {})
	if result.has("error"):
		current = {}
		_done("读取殖民地失败：" + str(result.error))
		return
	current = result
	var state: Dictionary = result.state
	var profile: Dictionary = result.get("profile", {})
	var asset: Dictionary = result.get("asset", {})
	var access := "地图区块不设归属；可进入、部署星舰或建立据点。"
	if asset.get("status") == "active": access = "你的主星舰所在区块" if asset.get("kind") == "ship" else "你的据点区块"
	access += "\n角色所在区块：%s · 星舰区块：%s" % [profile.get("current_block", "尚未入场"), profile.get("ship_block", "未部署")]
	if result.has("player_handoff"):
		access += "\n跨区交接待确认：%s → %s。进入目标继续交接，或返回源区块取消并恢复。" % [result.player_handoff.source, result.player_handoff.target]
	access += "\n角色状态：%s · 生命 %d / 100" % [{"alive": "存活", "downed": "倒地（需要救治或选择死亡）", "dead": "死亡（进入有效主星舰区块后重生）"}.get(str(profile.get("life", "alive")), "未知"), profile.get("health", 100)]
	access += "\n随身：废料 %d / 20 · 医药 %d / 20。新据点不发补给；进入本区块后可装卸，离开前请在现场选择目的地跨区出发。" % [profile.get("items", {}).get("scrap", 0), profile.get("items", {}).get("medicine", 0)]
	if profile.get("ship_status") == "escaping": access += "\n星舰逃亡中：请选择新的区块重新部署（12 废料、100 食物；不恢复角色生命）。"
	var ships := 0
	for base: Dictionary in state.get("campaign", {}).get("assets", {}).values():
		if base.get("kind") == "ship" and base.get("status") == "active": ships += 1
	if ships > 0: access += "\n本区块已有 %d 艘星舰；不同玩家互为敌对，多舰共区意味着决战。" % ships
	var residents: Dictionary = state.residents
	var stock: Dictionary = asset.get("inventory", {})
	summary.text = "%s\n区块居民 %d / 3 · 自有库存：废料 %d · 加工材料 %d · 医药 %d\n区块废料余量 %d · 执行器 %s · %s" % [access, residents.size(), stock.get("scrap", 0), stock.get("alloy", 0), stock.get("medicine", 0), state.resources.scrap, result.executor, result.mode]
	if result.executor == "field":
		message.text += "\n现场正在托管：居民登记暂锁定；所有玩家离开并休眠后可继续登记。"
	_done(message.text)

func _register_resident() -> void:
	_command({"type": "register", "resident": "resident-" + Crypto.new().generate_random_bytes(6).hex_encode()})

func _command(command: Dictionary) -> void:
	if busy or current.is_empty() or not pending.is_empty(): return
	pending = {"command_id": Crypto.new().generate_random_bytes(16).hex_encode(), "command": command}
	var file := FileAccess.open(_pending_path(), FileAccess.WRITE)
	if file == null:
		pending = {}
		message.text = "无法保存重试记录，操作未发送。"
		return
	file.store_string(JSON.stringify(pending))
	file.close()
	_refresh()

func _done(text: String) -> void:
	busy = false
	message.text = (WorldTravel.notice + "\n" if not WorldTravel.notice.is_empty() else "") + text
	WorldTravel.notice = ""
	_update_buttons()
	if OS.get_environment("BSC_PERFORMANCE_PROBE") == "1": _trace_layout.call_deferred()

func _trace_layout() -> void:
	# Read-only UI evidence for OS-input acceptance; never a gameplay command hook.
	await get_tree().process_frame
	if busy or current.is_empty(): return
	var controls := {}
	for entry in [["claim", claim], ["outpost", outpost], ["load_scrap", load_scrap], ["unload_scrap", unload_scrap], ["return_ship", return_ship], ["register", register], ["enter", enter], ["map", map_button], ["refresh", refresh]]:
		var button: Button = entry[1]
		var rect := button.get_global_rect()
		controls[entry[0]] = {"x": rect.get_center().x, "y": rect.get_center().y, "disabled": button.disabled}
	print("COLONY_UI_READY ", JSON.stringify({"unix_ms": Time.get_unix_time_from_system() * 1000.0,
		"viewport": [get_viewport_rect().size.x, get_viewport_rect().size.y],
		"block": selection.block_id, "can_manage": current.get("can_manage", false),
		"residents": current.state.residents.size(), "buttons": controls}))

func _update_buttons() -> void:
	if claim == null: return
	var available := not busy and not current.is_empty() and pending.is_empty()
	claim.disabled = not available or not current.get("can_deploy_ship", false)
	outpost.disabled = not available or not current.get("can_establish_outpost", false)
	return_ship.disabled = not available or current.get("profile", {}).get("ship_status") != "active" or current.get("profile", {}).get("ship_block") == selection.get("block_id")
	var profile: Dictionary = current.get("profile", {})
	var cargo := int(profile.get("items", {}).get("scrap", 0))
	var stock := int(current.get("asset", {}).get("inventory", {}).get("scrap", 0))
	var transfer: bool = available and current.get("can_manage", false) and profile.get("life") == "alive" and profile.get("current_block") == selection.get("block_id")
	load_scrap.disabled = not transfer or stock < 4 or cargo > 16
	unload_scrap.disabled = not transfer or cargo < 4
	register.disabled = not available or profile.get("life", "alive") != "alive" or not current.get("can_manage", false) or current.get("executor") == "field" or current.get("state", {}).get("residents", {}).size() >= 3
	enter.disabled = not available or not prepared
	var incoming_transfer: bool = current.get("player_handoff", {}).get("target") == selection.get("block_id")
	if available and not incoming_transfer and not str(profile.get("current_block", "")).is_empty() and profile.get("current_block") != selection.get("block_id"):
		enter.disabled = true
		enter.text = "请先返回角色所在区块，再从现场选择目的地"
	else:
		enter.text = "进入殖民地"
	refresh.disabled = busy
	identities.disabled = busy

func _enter() -> void:
	if enter.disabled: return
	var notice := "区块内不同玩家互为敌对；F2 建造、F3 管理，B 背包、0–9 换装。"
	if not current.get("can_manage", false): notice = "可探索此区块；返回区块菜单建立据点后可以建造。"
	WorldTravel.client_config = {"entry_notice": notice, "role": "client", "admission_url": endpoint, "nakama_port": 7352, "device_id": device, "auto": false, "normal_entry": true, "block_id": selection.block_id, "world_payload": ProjectSettings.globalize_path(payload_path)}
	get_tree().change_scene_to_file("res://scenes/network/lifecycle_session.tscn")
