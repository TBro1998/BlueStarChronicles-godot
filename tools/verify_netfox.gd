extends Node
## Local-only smoke test: one server and two clients, no auth, input or physics.
class_name NetfoxSmokeVerification

class ReplicatedState extends Node:
	var counter: int = -1

class PredictedState extends Node:
	var value: float = 0.0
	var calls: int = 0
	func _rollback_tick(delta: float, _tick: int, _fresh: bool) -> void:
		value += delta * 3.0
		calls += 1

var role: String = ""
var peer: ENetMultiplayerPeer
var state: ReplicatedState
var predicted: PredictedState
var rollback: RollbackSynchronizer
var elapsed: float = 0.0
var reports: Dictionary = {}
var sent: bool = false
var injected: bool = false
var ticks_seen: int = 0
var last_counter: int = -1
var changes: int = 0
var finished: bool = false

func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 1 or args[0] not in ["server", "client"]:
		_fail("Usage: -- server|client [port]")
		return
	role = args[0]
	var port: int = int(args[1]) if args.size() > 1 else 17935
	for singleton in ["NetworkTime", "NetworkTimeSynchronizer", "NetworkRollback", "NetworkEvents", "NetworkPerformance"]:
		if not get_tree().root.has_node(singleton):
			_fail("Missing autoload: " + singleton)
			return
	for addon in ["netfox", "netfox.internals"]:
		var cfg := ConfigFile.new()
		if cfg.load("res://addons/%s/plugin.cfg" % addon) != OK:
			_fail("Missing manifest: " + addon)
			return
		print("NETFOX_MANIFEST ", addon, " ", cfg.get_value("plugin", "version"))
	state = ReplicatedState.new()
	state.name = "SmokeState"
	add_child(state)
	var sync := StateSynchronizer.new()
	sync.name = "Sync"
	sync.root = state
	sync.properties = [":counter"]
	state.add_child(sync)
	predicted = PredictedState.new()
	predicted.name = "SmokePredicted"
	add_child(predicted)
	rollback = RollbackSynchronizer.new()
	rollback.name = "Rollback"
	rollback.root = predicted
	rollback.state_properties = [":value"]
	rollback.enable_prediction = true
	rollback.enable_input_broadcast = false
	predicted.add_child(rollback)
	NetworkTime.on_tick.connect(_on_tick)
	peer = ENetMultiplayerPeer.new()
	var error: Error
	if role == "server":
		peer.set_bind_ip("127.0.0.1")
		error = peer.create_server(port, 2)
	else:
		error = peer.create_client("127.0.0.1", port)
	if error != OK:
		_fail("ENet creation failed: " + error_string(error))
		return
	multiplayer.multiplayer_peer = peer
	print("NETFOX_READY ", role)

func _on_tick(_delta: float, tick: int) -> void:
	ticks_seen += 1
	if role == "server":
		state.counter = tick

func _process(delta: float) -> void:
	if finished or state == null:
		return
	elapsed += delta
	if state.counter != last_counter:
		changes += 1
		last_counter = state.counter
	if role == "client" and ticks_seen > 45 and not injected:
		predicted.value += 1000.0
		injected = true
		print("NETFOX_INJECTED_CLIENT_ERROR")
	if role == "client" and ticks_seen > 150 and not sent:
		var ok := NetworkTime.is_initial_sync_done() and changes > 30 and state.counter > 0 and predicted.calls > 30 and rollback.get_last_known_state() > 0 and predicted.value > 0.0 and predicted.value < 100.0 and injected
		var report := {"ok": ok, "ticks": ticks_seen, "changes": changes, "counter": state.counter, "rollback_calls": predicted.calls, "last_known_state": rollback.get_last_known_state(), "value": predicted.value, "injected": injected}
		print("NETFOX_CLIENT_REPORT ", JSON.stringify(report))
		if not ok:
			_fail("Client checks failed")
			return
		sent = true
		submit.rpc_id(1, report)
	if role == "server" and reports.size() == 2 and not sent:
		sent = true
		print("NETFOX_SERVER_PASS ", JSON.stringify(reports))
		complete.rpc()
		_finish_later()
	if elapsed > 25.0:
		_fail("Timeout waiting for two validated clients/completion")

@rpc("any_peer", "call_remote", "reliable")
func submit(report: Dictionary) -> void:
	if multiplayer.is_server() and report.get("ok", false):
		reports[multiplayer.get_remote_sender_id()] = report

@rpc("authority", "call_remote", "reliable")
func complete() -> void:
	_finish_later()

func _finish_later() -> void:
	finished = true
	await get_tree().create_timer(0.5).timeout
	NetworkEvents.enabled = false
	NetworkTime.stop()
	peer.close()
	print("NETFOX_PASS ", role)
	get_tree().quit(0)

func _fail(message: String) -> void:
	finished = true
	push_error("NETFOX_FAIL " + message)
	get_tree().quit(1)
