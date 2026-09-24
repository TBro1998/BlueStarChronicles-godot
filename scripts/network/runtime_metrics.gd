extends Node
## Opt-in, bounded one-second diagnostic windows. Never modifies simulation state.
var owner_session: Node
var samples: Dictionary = {}
var counters: Dictionary = {}
var due := 0
var window_started := 0
var running_since := -1

static func resident_visibility(session: Node) -> Dictionary:
	var result := {"authorized": 0, "in_frustum": 0, "near": 0, "far": 0}
	if session.role != "client" or session.camera == null: return result
	# Count only the existing authorized view; zoom never asks for more entities.
	for unit: Dictionary in session.resident_view.get("units", {}).values():
		result.authorized += 1
		var at: Vector3 = unit.position + Vector3.UP
		if session.camera.is_position_in_frustum(at):
			result.in_frustum += 1
			if session.camera.global_position.distance_to(at) <= 36.0: result.near += 1
			else: result.far += 1
	return result

static func control_layout(control: Control) -> Dictionary:
	var rect := control.get_global_rect()
	return {"x": rect.get_center().x, "y": rect.get_center().y,
		"left": rect.position.x, "top": rect.position.y, "width": rect.size.x, "height": rect.size.y,
		"visible": control.is_visible_in_tree(), "disabled": control.disabled if control is BaseButton else false}

static func entry_layout(session: Node) -> Dictionary:
	var rig: Node = session.top_down
	if rig == null: return {}
	var viewport: Vector2 = rig.get_viewport().get_visible_rect().size
	var result := {"viewport": [viewport.x, viewport.y], "renderer": RenderingServer.get_current_rendering_method(),
		"mode": rig.state.mode, "toolbar": control_layout(rig.toolbar), "build": control_layout(rig.build_panel),
		"camera": [rig.camera.global_position.x, rig.camera.global_position.y, rig.camera.global_position.z],
		"faded_meshes": rig.faded.size()}
	if rig.get("building_picker") != null: result["building_type"] = control_layout(rig.building_picker)
	result["targets"] = []
	for index in session.actor_ids.size():
		var actor: Node3D = session.actors[index]
		var point: Vector2 = rig.camera.unproject_position(actor.position + Vector3.UP * 0.3)
		result.targets.append({"kind": "player", "id": session.actor_ids[index], "x": point.x, "y": point.y})
	if session.resident_view.get("industry", {}).get("defense", {}).get("status") == "active":
		var point: Vector2 = rig.camera.unproject_position(session.resident_view.enemy_position)
		result.targets.append({"kind": "enemy", "id": "", "x": point.x, "y": point.y})
	for id in session.resident_view.get("base_positions", {}):
		var point: Vector2 = rig.camera.unproject_position(session.resident_view.base_positions[id])
		result.targets.append({"kind": "base", "id": id, "x": point.x, "y": point.y})
	var residents: Node = session.resident_presentation
	if residents != null:
		result["management"] = control_layout(residents.panel)
		result["controls"] = {}
		for key in ["selector", "gather", "stop", "observe_button"]:
			result.controls[key] = control_layout(residents.get(key))
		for child in residents.get_children():
			if child.get_script() == load("res://scripts/network/industry_presentation.gd"):
				for key in ["configure", "pause", "defense", "repair", "farm_picker", "crop_picker", "plant", "take_medicine", "die", "respawn", "building_picker", "medical_picker", "heal", "revive"]:
					result.controls[key] = control_layout(child.get(key))
				result["medical_hint"] = child.medical_hint.text
				result["health_hud"] = child.hud.text
		result["selected"] = residents.selected_id
	return result

func record(metric: String, value: float) -> void:
	if not samples.has(metric): samples[metric] = []
	if samples[metric].size() < 10000: samples[metric].append(value)

func increment(metric: String, value: int) -> void:
	counters[metric] = int(counters.get(metric, 0)) + value

func _process(delta: float) -> void:
	record("frame_interval_ms", delta * 1000.0)
	record("engine_physics_ms", Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	var now := Time.get_ticks_msec()
	if not owner_session.running: running_since = -1
	elif running_since < 0: running_since = now
	if now < due: return
	due = now + 1000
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
		"uptime_ms": now, "unix_ms": Time.get_unix_time_from_system() * 1000.0,
		"window_ms": now - window_started, "role": owner_session.role,
		"running": owner_session.running, "steady": running_since >= 0 and now - running_since >= 10000,
		"players": owner_session.members.size(), "resident_visibility": resident_visibility(owner_session),
		"render": {"objects": Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
			"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
			"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
			"gpu_resource_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)},
		"camera_distance": owner_session.top_down.distance if owner_session.top_down != null else null,
		"phase": owner_session.phase, "rss_static_bytes": Performance.get_monitor(Performance.MEMORY_STATIC), "counters": counters.duplicate()}
	if owner_session.role == "client" and not owner_session.resident_view.is_empty():
		var view: Dictionary = owner_session.resident_view
		row["view"] = {"inventory": view.inventory, "checkpoint": view.checkpoint,
			"task_revision": view.get("task_revision"), "industry": view.get("industry", {}),
			"construction": view.get("construction", {}), "campaign": view.get("campaign", {}), "base_positions": view.get("base_positions", {})}
	if owner_session.role == "client": row["entry_layout"] = entry_layout(owner_session)
	window_started = now
	for key in samples:
		var values: Array = samples[key]
		values.sort()
		if values.is_empty(): continue
		row[key] = {"count": values.size(), "p50": values[int((values.size() - 1) * 0.5)],
			"p95": values[int((values.size() - 1) * 0.95)], "max": values[-1]}
	print("CAPACITY_SAMPLE ", JSON.stringify(row))
	samples.clear()
	counters.clear()
