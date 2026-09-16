@tool
extends SceneTree

## Nakama 联机连通性自检（真实连接，不是模拟）。
##
## 用法（先起服务：docker compose -f server/nakama/docker-compose.yml up -d）：
##   godot --headless --path . --script res://tools/verify_nakama_live.gd
##
## 流程：创建客户端 → 设备账号认证 → 打开 WebSocket → 建 storage 写入 → 全部回读校验
## 退出码：0 = 全通过；1 = 失败

const NAKAMA_SDK := "res://addons/com.heroiclabs.nakama/Nakama.gd"

const SERVER_KEY := "defaultkey"
const HOST := "127.0.0.1"
const PORT := 7350

const COLLECTION := "bsc_probe"

var _failed := false
var _started := false
var _finished := false
const _deadline_sec := 20.0


func _initialize() -> void:
	# root 在 _initialize 阶段还没进入场景树，且 Nakama 的 HTTP 适配器内部要用
	# HTTPRequest.get_tree()，所以推迟到第一帧之后才开始。
	pass


func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		_start_deadline()
		_run()
	return false


## 防止任何一步卡住导致脚本永远不退出
func _start_deadline() -> void:
	var timer := root.get_tree().create_timer(_deadline_sec)
	timer.timeout.connect(func() -> void:
		if not _finished:
			print("[FAIL] 超时  -> 超过 %d 秒未完成" % int(_deadline_sec))
			quit(1))


func _finish() -> void:
	_finished = true
	print("")
	if _failed:
		print("结果: 失败")
		quit(1)
	else:
		print("结果: Nakama 链路全通")
		quit(0)


func _run() -> void:
	print("=== Nakama 连通性自检 -> %s:%d ===" % [HOST, PORT])

	var nakama_script: Script = load(NAKAMA_SDK)
	if nakama_script == null:
		_fail("加载 Nakama.gd", "脚本不存在")
		return _finish()
	var nakama: Node = nakama_script.new()
	nakama.name = "NakamaProbe"
	root.add_child(nakama)

	var client = nakama.create_client(SERVER_KEY, HOST, PORT, "http", 8, NakamaLogger.LOG_LEVEL.WARNING)
	_ok("创建客户端", "%s:%d key=%s" % [HOST, PORT, SERVER_KEY])

	# --- 1. 设备账号认证 ---
	var device_id: String = nakama.get_device_id()
	_ok("本机设备 ID", device_id)

	var session = await client.authenticate_device_async(device_id, null, true)
	if session == null or not session.valid:
		_fail("设备认证", "认证失败，服务端是否已启动？")
		return _finish()
	_ok("设备认证", "user_id=%s username=%s" % [session.user_id, session.username])

	# --- 2. WebSocket ---
	var socket = nakama.create_socket_from(client)
	var connected = await socket.connect_async(session, false)
	if not connected:
		_fail("WebSocket 连接", "connect_async 返回 false")
		return _finish()
	_ok("WebSocket 连接", "已建立实时连接")
	socket.close()

	# --- 3. Storage 往返（区块注册表以后就走这里）---
	# version 传空字符串表示不做版本校验，可反复跑本脚本（传 "*" 会被 Nakama 拒绝）
	var write = NakamaWriteStorageObject.new(COLLECTION, "block_registry", 1, 1,
		JSON.stringify({"block_id": "probe", "players": 0}), "")
	var ack = await client.write_storage_objects_async(session, [write])
	if ack == null or not ack.is_exception():
		_ok("Storage 写入", "collection=%s key=block_registry" % COLLECTION)
	else:
		_fail("Storage 写入", str(ack))
		return _finish()

	var objects = await client.read_storage_objects_async(session,
		[NakamaStorageObjectId.new(COLLECTION, "block_registry", session.user_id)])
	# 返回的是 ApiStorageObjects 包装对象，数据在 .objects 里
	if objects != null and not objects.is_exception() and objects.objects.size() > 0:
		_ok("Storage 回读", objects.objects[0].value)
	else:
		_fail("Storage 回读", "读不到刚写入的对象")

	_finish()


func _ok(label: String, detail: String = "") -> void:
	print("[ OK ] ", label, "" if detail.is_empty() else "  -> " + detail)


func _fail(label: String, detail: String) -> void:
	_failed = true
	print("[FAIL] ", label, "  -> ", detail)
