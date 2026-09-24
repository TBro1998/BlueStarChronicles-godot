extends GutTest

class LeaseProbe extends BlockSession:
	var failure := ""
	var calls := 0
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass
	func _fail(message: String) -> void:
		failure = message
		finished = true
	func _heartbeat() -> void:
		calls += 1
		heartbeat_busy = true

class MembershipProbe extends LifecycleSession:
	var events: Array[String] = []
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass
	func _trace(event: String, _details: Dictionary = {}) -> void:
		events.append(event)

func test_requested_departure_is_not_reported_as_transport_loss() -> void:
	var session := MembershipProbe.new()
	add_child_autofree(session)
	session.role = "server"
	# A direct RPC method call has sender 0; no transport is needed for this test.
	session.members = {0: {"player_id": "alice", "epoch": 3}}
	session.phase = "running"
	session.request_departure(2)
	assert_eq(session.requests.size(), 0, "Stale epoch cannot leave")
	session.request_departure(3)
	session.request_departure(3)
	assert_eq(session.requests.size(), 1, "Repeated request remains idempotent")
	assert_eq(session.events, ["departure_requested"])
	assert_eq(session.requests[0], {"kind": "leave", "peer": 0})

func test_transport_loss_records_signal_and_rebuilds_interrupted_barrier() -> void:
	var session := MembershipProbe.new()
	add_child_autofree(session)
	session.members = {42: {"player_id": "alice", "epoch": 1}}
	session.phase = "installing"
	session.membership_busy = true
	session.pending[42] = "queued"
	session._disconnected(42)
	assert_eq(session.events, ["transport_peer_disconnected"])
	assert_eq(session.requests[0], {"kind": "leave", "peer": 42})
	assert_false(session.pending.has(42))
	assert_false(session.membership_busy)
	assert_eq(session.phase, "running")

func test_disconnected_members_are_drained_before_a_new_barrier() -> void:
	var session := MembershipProbe.new()
	add_child_autofree(session)
	session.members = {42: {"player_id": "alice", "epoch": 1}, 43: {"player_id": "bob", "epoch": 1}}
	session.requests.append({"kind": "leave", "peer": 42})
	assert_true(session._queue_disconnected_members())
	assert_eq(session.requests.size(), 2)
	assert_true(session._queue_disconnected_members())
	assert_eq(session.requests.size(), 2, "Do not duplicate already queued disconnects")
	session.members.clear()
	assert_false(session._queue_disconnected_members())

func test_confirmation_uses_request_start_not_response_time() -> void:
	var session := LeaseProbe.new()
	add_child_autofree(session)
	session.admission_degraded = true
	session.heartbeat_backoff = 4000
	var started := Time.get_ticks_msec() - 2000
	session._confirm_lease(started)
	assert_eq(session.lease_deadline, started + 19000)
	assert_eq(session.heartbeat_due, started + 5000)
	assert_eq(session.heartbeat_backoff, 1000)
	assert_false(session.admission_degraded)

func test_expiry_closes_even_while_http_request_is_pending() -> void:
	var session := LeaseProbe.new()
	add_child_autofree(session)
	session.lease_deadline = Time.get_ticks_msec()
	session.heartbeat_busy = true
	session._poll_lease()
	assert_true(session.finished)
	assert_true(session.failure.begins_with("Admission lease lost"))
	assert_eq(session.calls, 0)

func test_heartbeat_is_single_flight_and_not_sent_early() -> void:
	var session := LeaseProbe.new()
	add_child_autofree(session)
	session._confirm_lease(Time.get_ticks_msec())
	session._poll_lease()
	assert_eq(session.calls, 0)
	session.heartbeat_due = 0
	session._poll_lease()
	session._poll_lease()
	assert_eq(session.calls, 1)
	assert_false(session.finished)

func test_only_transient_http_failures_are_retryable() -> void:
	for code in [408, 429, 500, 502, 503, 504]:
		assert_true(BlockHTTP.retryable({"error": "http_rejected", "http_status": code}))
	for code in [400, 401, 403, 404, 409]:
		assert_false(BlockHTTP.retryable({"error": "http_rejected", "http_status": code}))
	for error in ["http_start_failed", "http_transport_failed"]:
		assert_true(BlockHTTP.retryable({"error": error}))
	for error in ["generation_mismatch", "lease_expired", "invalid_http_response", "loopback_transport_required"]:
		assert_false(BlockHTTP.retryable({"error": error}))
