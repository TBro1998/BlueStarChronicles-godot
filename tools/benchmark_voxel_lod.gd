extends SceneTree
## Measures what an extra LOD level actually buys, so the choice is made on numbers.
##
## The plugin clamps `lod_distance` to 128 m regardless of `mesh_block_size` or `lod_count`
## (measured in `tools/probe_voxel_lod.gd`), so the working hypothesis is that more levels cannot
## increase the readable radius at all — they only move work out of LOD 0 into coarser blocks. This
## tool tests that against the real generator and stream rather than trusting the probe, and
## reports the three numbers that decide whether to ship it: readable radius, mesh block count at
## peak, and settle time.
##
## Run: godot --headless -s res://tools/benchmark_voxel_lod.gd
##
## Writes `user://voxel-lod-benchmark.json`.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

const LEVELS := [1, 2]
const SETTLE_CAP_SECONDS := 90.0
const QUIET_SECONDS := 2.5
const PROBE_STEP := 8
const VIEW_BLOCKS := 2

var samples: WorldSamples
var origin := Vector3.ZERO
var rows: Array[Dictionary] = []

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var loaded := BlockWorldData.prepare(selection, BlockWorldData.bundled_payload(selection))
	if loaded.has("error"):
		push_error(str(loaded.get("error")))
		quit(1)
		return
	samples = loaded.samples
	origin = Vector3(4758.0, 0.0, 5565.0)
	print("LODBENCH engine=", Engine.get_version_info().string, " origin=", origin)
	for levels: int in LEVELS:
		await _measure(levels)
	_report()
	quit(0)

## Furthest +X column that reads as ground, in metres. Same method as the radius benchmark: read
## the world, do not ask the terrain whether it thinks it is meshed.
func _readable_radius(terrain: VoxelWorldNode) -> int:
	var editor := terrain.tool()
	for distance in range(PROBE_STEP, 400, PROBE_STEP):
		var x := int(origin.x) + distance
		var hit: VoxelRaycastResult = editor.raycast(Vector3(x + 0.5, 96.0, origin.z + 0.5),
			Vector3.DOWN, 200.0, 0xFFFFFFFF)
		if hit == null:
			return distance - PROBE_STEP
	return 400 - PROBE_STEP

func _measure(levels: int) -> void:
	var terrain := WorldNode.new()
	root.add_child(terrain)
	var generator: VoxelGeneratorScript = Generator.new()
	if generator.configure(samples) != OK:
		push_error("generator rejected the block")
		return
	var stream: VoxelStreamScript = Stream.new()
	stream.configure("user://voxel-lod-bench/%d" % levels, "lodbench", generator)
	# One LOD level has always been the shipping setting; the extra level is what is being tested.
	if terrain.configure(stream, WorldNode.bounds_for(samples), generator, VIEW_BLOCKS, levels) != OK:
		push_error("terrain configuration failed")
		return
	var started := Time.get_ticks_msec()
	terrain.follow(origin)
	var quiet_since := -1.0
	var last_radius := -1
	var peak_mesh := 0
	var peak_data := 0

	while (Time.get_ticks_msec() - started) / 1000.0 < SETTLE_CAP_SECONDS:
		await process_frame
		var seconds := (Time.get_ticks_msec() - started) / 1000.0
		peak_mesh = maxi(peak_mesh, terrain.debug_get_mesh_block_count())
		peak_data = maxi(peak_data, terrain.debug_get_data_block_count())
		var radius := _readable_radius(terrain)
		if radius != last_radius:
			last_radius = radius
			quiet_since = seconds
		elif quiet_since >= 0.0 and seconds - quiet_since >= QUIET_SECONDS:
			break
	var settle := (Time.get_ticks_msec() - started) / 1000.0
	var memory := OS.get_static_memory_usage()
	# LOD 0 read cost: what navigation and the build preflight pay, which must not get worse.
	var surface := VoxelSurface.new()
	surface.bind(terrain, samples)
	var read_started := Time.get_ticks_usec()
	var read := 0
	for z in range(-33, 34, 2):
		for x in range(-33, 34, 2):
			if is_finite(surface.height_at(origin.x + x, origin.z + z)):
				read += 1
	var read_usec := Time.get_ticks_usec() - read_started
	# What the far field actually *is*, at four distances: whether a ray hits ground there, and
	# whether `covers()` claims metre-accurate data. The pair distinguishes "two levels see
	# further" from "two levels see the same ground coarser", which read distances alone cannot.
	var far_field: Array = []
	for distance_m: int in [40, 130, 200, 260]:
		var probe := Vector3(origin.x + float(distance_m), 0.0, origin.z)
		var hit: VoxelRaycastResult = terrain.tool().raycast(
			Vector3(probe.x + 0.5, 96.0, probe.z + 0.5), Vector3.DOWN, 200.0, 0xFFFFFFFF)
		far_field.append({"distance_m": distance_m, "hits_ground": hit != null,
			"lod0_covered": terrain.covers(Vector3(probe.x, 0.0, probe.z))})
	print("LODBENCH far field levels=%d %s" % [levels, far_field])
	var row := {
		"lod_levels": levels,
		"accepted_lod_count": terrain.get_lod_count(),
		"accepted_lod_distance": terrain.get_lod_distance(),
		"readable_m": last_radius,
		"settle_seconds": snappedf(settle, 0.01),
		"mesh_blocks_peak": peak_mesh,
		"data_blocks_peak": peak_data,
		"columns_read": read,
		"cold_read_usec": read_usec,
		"uncovered_columns": surface.uncovered,
		"static_engine_bytes": memory,
		"far_field": far_field,
	}
	rows.append(row)
	print("LODBENCH levels=%d accepted=%d lod_distance=%.0f readable=%dm settle=%.2fs mesh=%d data=%d columns=%d uncovered=%d engine=%.0fMiB read=%dus" % [
		levels, row.accepted_lod_count, row.accepted_lod_distance, last_radius, settle, peak_mesh,
		peak_data, read, surface.uncovered, memory / 1048576.0, read_usec])
	terrain.queue_free()
	await process_frame
	await process_frame

func _report() -> void:
	var file := FileAccess.open("user://voxel-lod-benchmark.json", FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"engine": Engine.get_version_info().string,
			"block": "grid-v1/3014/1212", "origin": [origin.x, origin.y, origin.z],
			"view_blocks": VIEW_BLOCKS, "results": rows}, "\t"))
		file.close()
		print("LODBENCH report user://voxel-lod-benchmark.json")
