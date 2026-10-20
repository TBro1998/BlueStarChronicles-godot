extends SceneTree
## Streaming cost measurement for the voxel world: how much world actually becomes readable
## around a viewer, how long that takes, and what a column read and a dig cost on top.
##
## Headless, so these are generation + meshing + archive numbers, not draw calls. Rendered
## frame time belongs to the preview scene, which needs a real device.
##
## Run: godot --headless --script res://tools/benchmark_voxel_world.gd
##
## The readable radius is measured by *reading*: a ray down each probe column until it hits a
## block. `VoxelLodTerrain.is_area_meshed()` cannot answer this — it returns true for a block
## the terrain has never loaded — and the earlier version of this tool trusted it, which is why
## it reported the same footprint for every radius.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

## `view_distance` is in 32 m mesh blocks. 2 is the session default and what the preview uses.
const RADII := [2, 3, 4]
const SETTLE_CAP_SECONDS := 60.0
const QUIET_SECONDS := 2.0
## Probe distance for "did this column stream", in metres.
const PROBE_STEP := 16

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
	# A dry, built-up metre: ruin body under compacted street, the heaviest column in this
	# block, so the numbers are not flattered by an open stretch of water.
	origin = Vector3(4758.0, 0.0, 5565.0)
	print("BENCH engine=", Engine.get_version_info().string, " block=grid-v1/3014/1212 origin=", origin)
	for radius: int in RADII:
		await _measure(radius)
	_report()
	quit(0)

## Distance along +X where the world stops being readable, in metres. Reads a column per
## PROBE_STEP and stops at the first one with no block top.
func _readable_radius(terrain: VoxelWorldNode) -> int:
	var editor := terrain.tool()
	for distance in range(PROBE_STEP, 512, PROBE_STEP):
		var x := int(origin.x) + distance
		var hit: VoxelRaycastResult = editor.raycast(Vector3(x + 0.5, 96.0, origin.z + 0.5), Vector3.DOWN, 200.0, 0xFFFFFFFF)
		if hit == null:
			return distance - PROBE_STEP
	return 512 - PROBE_STEP

func _measure(view_blocks: int) -> void:
	var terrain := WorldNode.new()
	root.add_child(terrain)
	var generator: VoxelGeneratorScript = Generator.new()
	if generator.configure(samples) != OK:
		push_error("generator rejected the block")
		return
	var stream: VoxelStreamScript = Stream.new()
	stream.configure("user://voxel-bench/%d" % view_blocks, "bench", generator)
	if terrain.configure(stream, WorldNode.bounds_for(samples), generator, view_blocks) != OK:
		push_error("terrain configuration failed")
		return
	var started := Time.get_ticks_msec()
	terrain.follow(origin)
	var quiet_since := -1.0
	var last_radius := -1
	var peak_mesh := 0
	var peak_data := 0
	var full_radius_at := -1.0
	# Settle on the *readable radius* rather than a frame count: streaming finishes in bursts,
	# and the radius is the thing callers actually depend on.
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
			full_radius_at = seconds if full_radius_at < 0.0 else full_radius_at
			break
	var settle_seconds := (Time.get_ticks_msec() - started) / 1000.0
	# Read cost is what navigation and the build preflight pay: a 66 m field grid at 2 m
	# spacing, the size the authority actually builds.
	var surface := VoxelSurface.new()
	surface.bind(terrain, samples)
	var read_started := Time.get_ticks_usec()
	var read := 0
	for z in range(-33, 34, 2):
		for x in range(-33, 34, 2):
			if is_finite(surface.height_at(origin.x + x, origin.z + z)): read += 1
	var read_usec := Time.get_ticks_usec() - read_started
	var cached_started := Time.get_ticks_usec()
	for z in range(-33, 34, 2):
		for x in range(-33, 34, 2):
			surface.height_at(origin.x + x, origin.z + z)
	var cached_usec := Time.get_ticks_usec() - cached_started
	# A dig pays for the edit plus the remesh of one mesh block. Digging 32 metres in a row
	# keeps the archive write in the measurement without 32 separate block generations.
	var edit_started := Time.get_ticks_usec()
	var digs := 0
	for index in 32:
		if not terrain.dig(Vector3i(int(origin.x) + index, 0, int(origin.z))).is_empty(): digs += 1
	var edit_usec := Time.get_ticks_usec() - edit_started
	var row := {
		"view_blocks": view_blocks,
		"requested_m": view_blocks * terrain.get_mesh_block_size(),
		"readable_m": last_radius,
		"covers_claims_m": int(float(view_blocks * terrain.get_mesh_block_size()) - float(terrain.get_mesh_block_size()) * 0.5),
		"settle_seconds": snappedf(settle_seconds, 0.01),
		"mesh_blocks_peak": peak_mesh,
		"data_blocks_peak": peak_data,
		"columns_read": read,
		"cold_read_usec": read_usec,
		"cached_read_usec": cached_usec,
		"digs": digs,
		"dig_usec": edit_usec,
		"static_engine_bytes": OS.get_static_memory_usage(),
	}
	rows.append(row)
	print("BENCH view_blocks=%d requested=%dm readable=%dm covers=%dm settle=%.2fs mesh_blocks=%d data_blocks=%d engine=%.0fMiB columns=%d cold=%dus cached=%dus dig_total=%dus digs=%d" % [
		view_blocks, row.requested_m, last_radius, row.covers_claims_m, row.settle_seconds, peak_mesh,
		peak_data, row.static_engine_bytes / 1048576.0, read, read_usec, cached_usec, edit_usec, digs])
	terrain.queue_free()
	await process_frame
	await process_frame

func _report() -> void:
	var file := FileAccess.open("user://voxel-benchmark.json", FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"engine": Engine.get_version_info().string,
			"block": "grid-v1/3014/1212", "origin": [origin.x, origin.y, origin.z],
			"mesh_block_size_m": 32, "results": rows}, "\t"))
		file.close()
		print("BENCH report user://voxel-benchmark.json")
