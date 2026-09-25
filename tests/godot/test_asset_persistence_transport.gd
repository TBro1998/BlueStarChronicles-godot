extends SceneTree
## Standalone transport contract test: --headless --path . --script this_file
const Persistence = preload("res://scripts/network/asset_persistence.gd")
var responses: Array[Dictionary] = []
var requests: Array[Dictionary] = []
var failures := 0

func _initialize() -> void:
	_run.call_deferred()

func _send(action: String, request: Dictionary) -> Dictionary:
	requests.append({"action": action, "request": request})
	return responses.pop_front()

func check(value: bool, message: String) -> void:
	if not value:
		push_error(message)
		failures += 1

func _run() -> void:
	var client = Persistence.new()
	client.configure("alice", "source", "g1", {"revision": "world"}, _send)
	var snapshot := {"owner": "source", "generation": "g1", "status": "active", "revision": 1, "writer_epoch": 1}
	responses.append({"state": snapshot, "lease_remaining_seconds": 20})
	await client.read_current()
	check(client.active(), "valid owner should activate")
	responses.append({"error": "request_timeout"})
	await client.mutate("prepare", {"schema": 1, "snapshot": {}, "generation": "spoofed", "asset_id": "spoofed"})
	check(not client.active(), "ambiguous prepare must freeze local gameplay")
	var sent: Dictionary = requests.back().request
	check(sent.generation == "g1" and sent.asset_id == "alice", "payload must not override authority")
	var blocked: Dictionary = await client.read_current()
	check(blocked.get("error") == "asset_request_pending", "read must not bypass unresolved request")
	snapshot = snapshot.duplicate(true)
	snapshot.owner = "target"
	snapshot.generation = "g2"
	snapshot.revision = 3
	snapshot.writer_epoch = 2
	responses.append({"state": snapshot, "lease_remaining_seconds": 20, "replayed": true})
	await client.retry_pending()
	check(requests.back().request == sent, "retry must retain exact request and ID")
	check(not client.active(), "replayed prepare must not reactivate former owner")
	check(client.pending.is_empty(), "committed response should resolve ambiguity")
	responses.append({"state": {"owner": "source", "generation": "g1", "status": "frozen"}, "lease_remaining_seconds": 20})
	await client.read_current()
	check(not client.active(), "frozen snapshot is not activation authority")
	responses.append({"state": {"owner": "source", "generation": "g1", "status": "active"}, "lease_remaining_seconds": 0.5})
	await client.read_current()
	check(not client.active(), "expired lease must not activate")
	print("ASSET_PERSISTENCE_TEST failures=", failures)
	quit(0 if failures == 0 else 1)
