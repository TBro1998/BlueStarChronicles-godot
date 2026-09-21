extends Node
## Opt-in, bounded one-second diagnostic windows. Never modifies simulation state.
var owner_session: Node
var samples: Dictionary = {}
var counters: Dictionary = {}
var due := 0

func record(metric: String, value: float) -> void:
	if not samples.has(metric): samples[metric] = []
	if samples[metric].size() < 10000: samples[metric].append(value)

func increment(metric: String, value: int) -> void:
	counters[metric] = int(counters.get(metric, 0)) + value

func _process(delta: float) -> void:
	record("frame_interval_ms", delta * 1000.0)
	record("engine_physics_ms", Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	if Time.get_ticks_msec() < due: return
	due = Time.get_ticks_msec() + 1000
	var visibility := {"owner_rollback_pairs": 0, "remote_pose_pairs": 0}
	var pose_estimate := 0
	for actor in owner_session.actors:
		if actor.sync == null: continue
		visibility.owner_rollback_pairs += actor.sync.visibility_filter.get_visible_peers().size()
		var remote: StateSynchronizer = actor.get_node_or_null("RemoteState")
		if remote != null:
			var peers := remote.visibility_filter.get_visible_peers().size()
			visibility.remote_pose_pairs += peers
			pose_estimate += peers * var_to_bytes([actor.remote_position, actor.remote_tick]).size()
	var row := {"visibility": visibility,
		"remote_pose_semantic_bytes_per_tick_estimate": pose_estimate,
		"traffic_scope": "resident Variant and HTTP body bytes; player pose is a semantic estimate, not ENet wire bytes",
		"uptime_ms": Time.get_ticks_msec(), "players": owner_session.members.size(),
		"phase": owner_session.phase, "rss_static_bytes": Performance.get_monitor(Performance.MEMORY_STATIC), "counters": counters.duplicate()}
	for key in samples:
		var values: Array = samples[key]
		values.sort()
		if values.is_empty(): continue
		row[key] = {"count": values.size(), "p50": values[int((values.size() - 1) * 0.5)],
			"p95": values[int((values.size() - 1) * 0.95)], "max": values[-1]}
	print("CAPACITY_SAMPLE ", JSON.stringify(row))
	samples.clear()
	counters.clear()
