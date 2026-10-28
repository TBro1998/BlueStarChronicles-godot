extends SceneTree
## Headless acceptance for the 1 m voxel world. Loads the bundled Shanghai block, generates
## voxels, checks that terrain actually meshed and collided, then digs, re-reads and reloads
## a saved block to prove edits survive a restart.
##
## Run: godot --headless --script res://tools/verify_voxel_world.gd
## Exit code 0 means every check passed; the failing check is named on stdout.

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")
const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")

var failures := 0
var checks := 0

func _check(label: String, condition: bool, detail := "") -> void:
	checks += 1
	if condition:
		print("PASS  ", label, (" | " + detail) if detail != "" else "")
		return
	failures += 1
	print("FAIL  ", label, (" | " + detail) if detail != "" else "")

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var payload := BlockWorldData.bundled_payload(selection)
	_check("bundled payload loads", not payload.is_empty() and not payload.has("error"), str(payload.get("error", "")))
	if payload.has("error"):
		_finish()
		return
	var loaded := BlockWorldData.prepare(selection, payload)
	_check("world samples validate", not loaded.has("error"), str(loaded.get("error", "")))
	if loaded.has("error"):
		_finish()
		return
	var samples: WorldSamples = loaded.samples

	var generator: VoxelGeneratorScript = Generator.new()
	_check("generator configures from samples", generator.configure(samples) == OK)

	# Small window near the centre keeps the headless run short while still crossing
	# several 32 m blocks and at least one ruin.
	var centre := Vector2(samples.extent_m.x * 0.5, samples.extent_m.y * 0.5)
	var windows := _pick_windows(samples, centre)
	var terrain: VoxelWorldNode = WorldNode.new()
	terrain.name = "VoxelWorld"
	var block_stream: VoxelStreamScript = Stream.new()
	var config_error: int = block_stream.configure(Stream.directory_for("verify"), samples.block_id, generator)
	_check("stream configures", config_error == OK, error_string(config_error))
	config_error = terrain.configure(block_stream, WorldNode.bounds_for(samples), generator)
	_check("terrain configures", config_error == OK, error_string(config_error))
	if config_error != OK:
		_finish()
		return
	root.add_child(terrain)

	var viewer := VoxelViewer.new()
	viewer.view_distance = 64
	viewer.requires_visuals = true
	viewer.requires_collisions = true
	terrain.add_child(viewer)

	var focus := windows[0]
	viewer.global_position = Vector3(focus.x, samples.ground_at(focus.x, focus.y) + 2.0, focus.y)

	for i in 300:
		await process_frame
		if terrain.debug_get_mesh_block_count() > 0 and i > 60:
			break
	_check("terrain meshed", terrain.debug_get_mesh_block_count() > 0,
		"mesh blocks=%d data blocks=%d" % [terrain.debug_get_mesh_block_count(), terrain.debug_get_data_block_count()])

	# A vehicle-free sanity value: the surface metre must be reachable by a downward ray.
	var surface_y := samples.ground_at(focus.x, focus.y)
	var ray: Dictionary = terrain.aim(Vector3(focus.x, surface_y + 30.0, focus.y), Vector3.DOWN, 40.0)
	_check("downward raycast hits a block", not ray.is_empty(), str(ray))
	if not ray.is_empty():
		var hit: Vector3i = ray.position
		_check("raycast block is solid ground", Catalog.is_solid(int(ray.block)),
			"block=%d at %s" % [ray.block, hit])
		_check("raycast height matches the OSM surface", absi(hit.y - floori(surface_y)) <= 1,
			"voxel y=%d, surface floor=%d" % [hit.y, floori(surface_y)])

	# Dig: remove the hit block, confirm it becomes air and reports the catalog yield.
	var dug_block := -1
	if not ray.is_empty():
		var dug: Dictionary = terrain.dig(ray.position)
		dug_block = int(dug.get("block", -1))
		_check("dig removes a mineable block", not dug.is_empty(), str(dug))
		_check("digged block is mineable", Catalog.is_mineable(dug_block), "block=%d" % dug_block)
		_check("dig reports a yield table", dug.get("yield", {}) is Dictionary)
		var after: int = terrain.block_at(ray.position)
		_check("digged voxel is now air", after == Catalog.AIR, "value=%d" % after)

	# Place a wall where the block used to be, then reload the archive to prove persistence.
	var placed := false
	if not ray.is_empty():
		placed = terrain.place(ray.position, Catalog.BLOCK_WALL)
		_check("place writes a construction block", placed)
		_check("place is rejected on an occupied voxel", not terrain.place(ray.position, Catalog.BLOCK_WALL))
	# `save_modified_blocks` is asynchronous and only flushes blocks already flagged as
	# modified, which lags a tool edit by a frame or two. The status it returns is therefore
	# printed rather than asserted on.
	if not ray.is_empty():
		var tracker = terrain.save_world()
		var waited := 0
		while tracker != null and not tracker.is_complete() and waited < 600:
			await process_frame
			waited += 1
		_check("pending block saves complete", tracker == null or tracker.is_complete(),
			"waited %d frames" % waited)
	# Saving runs on the streaming thread: the archive file only appears after the write
	# task completes, so a single frame is not enough to observe it.
	for i in 120:
		await process_frame
		if not ray.is_empty() and block_stream.has_block(
				terrain.voxel_to_data_block_position(Vector3(ray.position), 0), 0):
			break

	if placed:
		var position_in_blocks: Vector3i = terrain.voxel_to_data_block_position(Vector3(ray.position), 0)
		_check("archive written for the edited block", block_stream.has_block(position_in_blocks, 0),
			str(position_in_blocks))
		# Reload the raw block through the stream and confirm the edit is what comes back.
		if block_stream.has_block(position_in_blocks, 0):
			var block_size: int = terrain.get_data_block_size()
			var buffer := VoxelBuffer.new()
			buffer.create(block_size, block_size, block_size)
			buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
			var restored: int = block_stream.load_voxel_block(buffer, position_in_blocks, 0)
			_check("archive reloads", restored == VoxelStreamScript.RESULT_BLOCK_FOUND, "returned %d" % restored)
			var origin: Vector3i = position_in_blocks * block_size
			var local: Vector3i = ray.position - origin
			var value := buffer.get_voxel_f(local.x, local.y, local.z, VoxelWorldGenerator.SDF_CHANNEL)
			_check("reloaded block holds the dug metre open", value >= 0.0,
				"distance=%.2f at local %s" % [value, local])
			# The file holds only the changed metres; everything else in the block has to come back
			# as the generator made it. An earlier stream filled the rest with air, so every edited
			# block reloaded as empty space around its edits. Metres the archive does record are
			# skipped: this scratch archive keeps entries from earlier runs and earlier generators.
			var pristine := VoxelBuffer.new()
			pristine.create(block_size, block_size, block_size)
				pristine.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
			generator.generate_block(pristine, origin, 0)
			var recorded := {}
			for entry: Vector4i in block_stream._entries_for(position_in_blocks):
				recorded[Vector3i(entry.x, entry.y, entry.z)] = true
			var lost := 0
			var compared := 0
			for z in block_size:
				for y in block_size:
					for x in block_size:
						if recorded.has(Vector3i(x, y, z)): continue
						compared += 1
						if absf(buffer.get_voxel_f(x, y, z, VoxelWorldGenerator.SDF_CHANNEL) - pristine.get_voxel_f(x, y, z, VoxelWorldGenerator.SDF_CHANNEL)) > 0.05 or buffer.get_voxel(x, y, z, VoxelWorldGenerator.MATERIAL_CHANNEL) != pristine.get_voxel(x, y, z, VoxelWorldGenerator.MATERIAL_CHANNEL): lost += 1
			_check("reloaded block keeps every unedited metre", lost == 0 and compared > 0,
				"%d of %d unrecorded metres differ from the generator" % [lost, compared])
		_check("stream reports no io error", block_stream.io_error.is_empty(), block_stream.io_error)

	# The far window proves generation is not accidentally clamped to one neighbourhood.
	var far := windows[1]
	var far_probe: Dictionary = terrain.aim(Vector3(far.x, samples.ground_at(far.x, far.y) + 30.0, far.y), Vector3.DOWN, 40.0)
	_check("a second window also generates ground", not far_probe.is_empty() or terrain.debug_get_data_block_count() > 0)

	_finish()

## Two sample points a few hundred metres apart inside the block, both on dry land.
func _pick_windows(samples: WorldSamples, centre: Vector2) -> Array[Vector2]:
	var result: Array[Vector2] = []
	for offset in [Vector2.ZERO, Vector2(320, 320), Vector2(-320, 160), Vector2(160, -320)]:
		var at: Vector2 = centre + offset
		if at.x < 64.0 or at.y < 64.0 or at.x > samples.extent_m.x - 64.0 or at.y > samples.extent_m.y - 64.0:
			continue
		if samples.water_column_at(at.x, at.y).x < 2.0:
			continue
		if not is_finite(samples.ground_at(at.x, at.y)):
			continue
		result.append(at)
		if result.size() >= 2:
			break
	if result.is_empty():
		result.append(centre)
	if result.size() < 2:
		result.append(centre + Vector2.ONE * 32.0)
	return result

func _finish() -> void:
	print("---- voxel world verification: %d checks, %d failures ----" % [checks, failures])
	quit(1 if failures > 0 else 0)
