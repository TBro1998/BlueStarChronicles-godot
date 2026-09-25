extends SceneTree
const Persistence = preload("res://scripts/network/asset_persistence.gd")
const Inventory = preload("res://scripts/simulation/inventory_authority.gd")
const HTTP = preload("res://scripts/network/block_http.gd")
var config: Dictionary
var failures := 0
var drop_prepare := true

func _initialize() -> void:
	config = JSON.parse_string(FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]))
	_run.call_deferred()

func check(condition: bool, message: String) -> void:
	if not condition:
		push_error(message)
		failures += 1

func transport(action: String, request: Dictionary, endpoint: Dictionary) -> Dictionary:
	var response: Dictionary = await HTTP.post(root, endpoint.url + "/v1/internal/assets/" + action, endpoint.secret, request)
	if action == "prepare" and drop_prepare and not response.has("error"):
		drop_prepare = false
		return {"error": "http_transport_failed"}
	return response

func executor(id: String, endpoint: Dictionary) -> RefCounted:
	var client = Persistence.new()
	client.configure(id, endpoint.world.block_id, endpoint.generation, endpoint.world, transport.bind(endpoint))
	return client

func _run() -> void:
	var source = executor("source_colony", config.source)
	var carrier = executor("trip_cargo", config.source)
	var receiver = executor("trip_cargo", config.target)
	var target = executor("target_colony", config.target)
	var initial := {"schema": 1, "revision": 0, "inventories": {
		"backpack": {"owner": "alice", "capacity": 20, "items": {"scrap": 4}},
		"warehouse": {"owner": "alice", "capacity": 100, "items": {"scrap": 8}}}}
	initial["opaque_extension"] = "x".repeat(80000)
	var result: Dictionary = await source.mutate("create", {"schema": 1, "snapshot": initial})
	check(not result.has("error") and source.active(), "create must grant source ownership: " + str(result))
	var moved: Dictionary = Inventory.transfer(source.state.snapshot, "alice", "warehouse", "backpack", "scrap", 4, 0)
	check(not moved.has("error"), "Godot must execute inventory rule")
	result = await source.mutate("save", {"schema": 1, "snapshot": moved.get("snapshot", {})})
	check(not result.has("error"), "consistent inventory snapshot save failed")
	var extracted: Dictionary = Inventory.extract(source.state.snapshot, "alice", "backpack", 1)
	result = await source.mutate("split", {"schema": 1, "snapshot": extracted.snapshot, "other_asset_id": "trip_cargo", "other_schema": 1, "other_snapshot": extracted.other_snapshot})
	check(not result.has("error"), "atomic extraction failed: " + str(result))
	check(not source.state.snapshot.inventories.has("backpack") and source.state.snapshot.inventories.warehouse.items.scrap == 4, "warehouse must remain in source block")
	check(source.state.snapshot.get("opaque_extension", "").length() == 80000, "large opaque snapshot truncated")
	await carrier.read_current()
	result = await carrier.mutate("prepare", {"schema": 1, "snapshot": carrier.state.snapshot, "transfer_id": "trip", "target": config.target.world.block_id, "target_generation": config.target.generation})
	check(result.has("error") and not carrier.active(), "lost prepare response must keep source carrier inactive")
	result = await carrier.retry_pending()
	check(result.get("replayed", false) and carrier.state.get("status") == "frozen", "prepare retry must recover durable seal")
	result = await receiver.read_current()
	check(not result.has("error") and not receiver.active(), "receiving snapshot alone must not activate target")
	result = await receiver.mutate("accept", {"transfer_id": "trip"})
	check(not result.has("error") and receiver.active(), "accepted target should activate: " + str(result))
	check(receiver.state.snapshot.inventories.backpack.items.scrap == 8, "backpack lost during transfer")
	check(not receiver.state.snapshot.inventories.has("warehouse"), "warehouse incorrectly transferred")
	result = await target.mutate("create", {"schema": 1, "snapshot": {"schema": 1, "revision": 0, "inventories": {}}})
	check(not result.has("error"), "target creation failed")
	var attached: Dictionary = Inventory.attach(target.state.snapshot, receiver.state.snapshot, "alice", 0)
	receiver.suspend()
	result = await target.mutate("merge", {"schema": 1, "snapshot": attached.snapshot, "other_asset_id": "trip_cargo", "other_revision": int(receiver.state.revision), "other_writer_epoch": int(receiver.state.writer_epoch)})
	check(not result.has("error"), "atomic destination merge failed: " + str(result))
	await receiver.read_current()
	check(not receiver.active() and receiver.state.status == "consumed", "merged cargo must not remain usable")
	await carrier.read_current()
	check(not carrier.active(), "source reconciliation must not reactivate old cargo")
	await source.read_current()
	check(source.state.snapshot.inventories.warehouse.items.scrap + target.state.snapshot.inventories.backpack.items.scrap == 12, "cross-block conservation failed")
	print("ASSET_HTTP_TEST failures=", failures)
	quit(0 if failures == 0 else 1)
