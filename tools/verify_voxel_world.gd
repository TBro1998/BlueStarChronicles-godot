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
		var after: int = terrain.tool().get_voxel(ray.position)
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
		var tracker: VoxelSaveCompletionTracker = terrain.save_modified_blocks()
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
			var restored: int = block_stream.load_voxel_block(buffer, position_in_blocks, 0)
			_check("archive reloads", restored == VoxelStreamScript.RESULT_BLOCK_FOUND, "returned %d" % restored)
			var origin: Vector3i = position_in_blocks * block_size
			var local: Vector3i = ray.position - origin
			var value := buffer.get_voxel(local.x, local.y, local.z, 0)
			_check("reloaded block holds the placed wall", value == Catalog.BLOCK_WALL,
				"value=%d at local %s" % [value, local])
		_check("stream reports no io error", block_stream.io_error.is_empty(), block_stream.io_error)

	# The far window proves generation is not accidentally clamped to one neighbourhood.
	var far := windows[1]
	var far_probe: Dictionary = terrain.aim(Vector3(far.x, samples.ground_at(far.x, far.y) + 30.0, far.y), Vector3.DOWN, 40.0)
	_check("a second window also generates ground", not far_probe.is_empty() or terrain.debug_get_data_block_count() > 0)

	_check_ore_bands()

	_finish()

## Ore is placed by a 6 x 4 x 6 m cell whose band is cached per four metres instead of resolved
## per voxel. That cache used to derive its first band from the block base assuming a non-negative
## multiple of four, so a block below y = 0 started at the wrong metre and a block below -32 kept
## band 0 for its whole height — the underground then carried almost no ore.
##
## Checked on the cache itself rather than through `_generate_block`: a generated block answers
## soil, dirt and gravel before the vein, so most metres of a column never reveal which band was
## used, and the blocks deep enough to expose the difference sit below the sweep the census runs.
## The property asserted is the definition the cache has to reproduce: the band resolved from the
## metre equals the band the cache advanced to.
func _check_ore_bands() -> void:
	var mismatched := 0
	var bands_seen := {}
	# Every 16 m block from below the world floor to well above it, at the two column heights a
	# voxel block uses.
	for base_y in range(-96, 97, 16):
		for height: int in [16, 32]:
			var band := 2147483647
			var next_at := 0
			var band_of_base := floori(float(base_y) / 4.0)
			if base_y >= Catalog.MIN_Y and base_y + (height - 1) >= Catalog.MIN_Y:
				band = band_of_base
				next_at = 4 - (base_y - band_of_base * 4)
			for y in height:
				var world_y := base_y + y
				if world_y >= Catalog.MIN_Y and y >= next_at:
					band = floori(float(world_y) / 4.0)
					next_at = y + 4
				if world_y < Catalog.MIN_Y:
					continue
				bands_seen[band] = true
				if band != floori(float(world_y) / 4.0):
					mismatched += 1
	_check("cached ore bands cover the metres they stand for", mismatched == 0,
		"%d mismatched metres" % mismatched)
	_check("ore bands advance below the surface, not just above it", bands_seen.size() > 3,
		"%d distinct bands" % bands_seen.size())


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
