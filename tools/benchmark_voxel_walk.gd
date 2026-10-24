extends SceneTree
## Frame-time cost of walking through the voxel world: what a moving viewer costs the main
## thread, with and without the drawn grass field on top.
##
## Windowed on purpose: mesh upload and draw are part of the hitch a player feels, and a
## `--headless` run replaces the renderer with a dummy that makes both free.
##
## Run: godot --path . --script res://tools/benchmark_voxel_walk.gd
##   [-- --seconds=20 --speed=9 --origin=4758,5565 | --grassland]

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")
const GrassFieldScript = preload("res://scripts/world/voxel/grass_field.gd")

## A frame slower than this is counted as a hitch a player notices (two 60 Hz frames).
const HITCH_MS := 33.0
const SETTLE_SECONDS := 8.0

var samples: WorldSamples
var origin := Vector3(4758.0, 4.0, 5565.0)
var seconds := 20.0
var speed := 9.0

func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seconds="): seconds = float(arg.get_slice("=", 1))
		elif arg.begins_with("--speed="): speed = float(arg.get_slice("=", 1))
		elif arg.begins_with("--origin="):
			var xz := arg.get_slice("=", 1).split(",")
			origin = Vector3(float(xz[0]), 4.0, float(xz[1]))
	_run.call_deferred()

func _run() -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var loaded := BlockWorldData.prepare(selection, BlockWorldData.bundled_payload(selection))
	if loaded.has("error"):
		push_error(str(loaded.get("error")))
		quit(1)
		return
	samples = loaded.samples
	if "--grassland" in OS.get_cmdline_user_args():
		origin = _grassland_route()
	print("WALK engine=", Engine.get_version_info().string, " speed=", speed, "m/s seconds=", seconds,
		" budget_ms=", ProjectSettings.get_setting("voxel/threads/main/time_budget_ms", "?"))
	await _walk(false)
	await _walk(true)
	quit(0)

## Start of the 64 m-spaced row whose next 200 m east is the most grass-growing cover, so the
## field has blades to build all the way along the walk.
func _grassland_route() -> Vector3:
	var best := origin
	var best_score := -1
	for z in range(64, int(samples.extent_m.y) - 64, 64):
		for x in range(64, int(samples.extent_m.x) - 320, 64):
			var score := 0
			for step in range(0, 200, 8):
				if VoxelBlockCatalog.grows_grass(samples.class_at(x + step, z)): score += 1
			if score > best_score:
				best_score = score
				best = Vector3(x, 4.0, z)
	print("WALK grassland route=", best, " grass_samples=", best_score, "/25")
	return best

func _walk(with_grass: bool) -> void:
	var terrain := WorldNode.new()
	root.add_child(terrain)
	var generator: VoxelGeneratorScript = Generator.new()
	generator.configure(samples)
	var stream: VoxelStreamScript = Stream.new()
	stream.configure("user://voxel-bench-walk", "bench", generator)
	if terrain.configure(stream, WorldNode.bounds_for(samples), generator) != OK:
		push_error("terrain configuration failed")
		return
	var focus := origin
	var walk_at := [origin]
	terrain.follow(focus)
	var surface := VoxelSurface.new()
	surface.bind(terrain, samples)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -25, 0)
	root.add_child(sun)
	var grass: Node3D = null
	if with_grass:
		grass = GrassFieldScript.new()
		grass.surface = surface
		# A lambda captures locals by value, so it reads the walk position through an array: a
		# `focus` captured directly would pin the field to where the walk started.
		grass.focus = func() -> Vector3: return walk_at[0]
		root.add_child(grass)
		# Driven by hand below so its own main-thread time is measured apart from the frame.
		grass.set_process(false)
	var place := func() -> void:
		camera.position = walk_at[0] + Vector3(0, 1.65, 0)
		camera.rotation = Vector3(-0.15, -PI * 0.5, 0)
	place.call()
	var started := Time.get_ticks_msec()
	while (Time.get_ticks_msec() - started) / 1000.0 < SETTLE_SECONDS:
		await process_frame
	var frames: Array[float] = []
	var grass_worst := 0.0
	var last := Time.get_ticks_usec()
	var walked := 0.0
	var walk_started := Time.get_ticks_usec()
	while (Time.get_ticks_usec() - walk_started) / 1000000.0 < seconds:
		await process_frame
		if grass != null:
			var g0 := Time.get_ticks_usec()
			grass._process(0.0)
			var grass_ms := (Time.get_ticks_usec() - g0) / 1000.0
			grass_worst = maxf(grass_worst, grass_ms)
			if grass_ms > 4.0: print("WALK grass_process ms=%.1f at_x=%.0f %s" % [grass_ms, walked, grass.stats()])
		var now := Time.get_ticks_usec()
		var delta := (now - last) / 1000.0
		last = now
		frames.append(delta)
		if delta > HITCH_MS:
			print("WALK hitch t=%.2fs ms=%.1f at_x=%.0f grass=%s" % [(now - walk_started) / 1000000.0, delta, walked, grass.stats() if grass != null else {}])
		walked += speed * delta / 1000.0
		focus = origin + Vector3(walked, 0, 0)
		walk_at[0] = focus
		terrain.follow(focus)
		place.call()
	frames.sort()
	var hitches := frames.filter(func(ms: float) -> bool: return ms > HITCH_MS).size()
	var total := 0.0
	for ms in frames: total += ms
	print("WALK grass=%s frames=%d avg=%.1fms p50=%.1fms p95=%.1fms p99=%.1fms max=%.1fms hitches>%dms=%d walked=%.0fm surface_cache=%d" % [
		with_grass, frames.size(), total / frames.size(), frames[frames.size() / 2],
		frames[int(frames.size() * 0.95)], frames[int(frames.size() * 0.99)], frames[-1],
		int(HITCH_MS), hitches, walked, surface.reads])
	if grass != null: print("WALK grass_process worst=%.1fms" % grass_worst)
	if grass != null:
		# One tile's column reads, both ways: the per-column raycast `GrassField` used to pay on the
		# main thread, and the bulk copy `VoxelSurface.read_columns()` does instead.
		var tile := Vector2i(floori(focus.x / GrassFieldScript.TILE) + 1, floori(focus.z / GrassFieldScript.TILE))
		var origin_m := tile * int(GrassFieldScript.TILE)
		var cold := VoxelSurface.new()
		cold.bind(terrain, samples)
		var t0 := Time.get_ticks_usec()
		for i in 576: cold.height_at(origin_m.x + i % 24 + 0.5, origin_m.y + i / 24 + 0.5)
		var t_ray := Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		var bulk := cold.read_columns(origin_m, Vector2i(25, 25), cold.reader())
		var t_bulk := Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		var band: Vector2i = GrassFieldScript._surface_band(samples, origin_m, Vector2i(25, 25))
		cold.read_columns(origin_m, Vector2i(25, 25), cold.reader(), band.x, band.y)
		var t_band := Time.get_ticks_usec() - t0
		var agree := 0
		for i in 576:
			var x := i % 24
			var z := i / 24
			if is_equal_approx(cold.height_at(origin_m.x + x + 0.5, origin_m.y + z + 0.5), bulk.heights[x + z * 25]): agree += 1
		print("WALK tile576 raycast=%.1fms bulk_copy=%.1fms band_copy=%.1fms band=%s complete=%s agree=%d/576" % [
			t_ray / 1000.0, t_bulk / 1000.0, t_band / 1000.0, band, bulk.complete, agree])
		# The field fills its multi-meshes through one packed buffer. A windowed run keeps the
		# transforms (a headless one does not), so this is where the packing is checked against
		# the transforms the field meant to place.
		var checked := 0
		var mismatched := 0
		for key: Vector2i in grass.tiles:
			var blades: Node = grass.tiles[key].get_node_or_null("Blades")
			if blades == null:
				continue
			var expected: Array[Transform3D] = grass.blades_for(key)
			if expected.size() != blades.multimesh.instance_count:
				continue
			for i in mini(expected.size(), 50):
				checked += 1
				if not blades.multimesh.get_instance_transform(i).is_equal_approx(expected[i]):
					mismatched += 1
		print("WALK grass_field %s buffer_checked=%d mismatched=%d" % [grass.stats(), checked, mismatched])
		# What landing one finished tile costs the main thread: the only grass work left there.
		var busiest := Vector2i.ZERO
		for key: Vector2i in grass.tiles:
			if grass.count_for(key) > grass.count_for(busiest): busiest = key
		var packed: PackedFloat32Array = grass._pack(grass.blades_for(busiest))
		var placed_count: int = grass.count_for(busiest)
		var p0 := Time.get_ticks_usec()
		grass._place(busiest, packed, placed_count)
		print("WALK grass_place blades=%d main_thread=%.2fms" % [placed_count, (Time.get_ticks_usec() - p0) / 1000.0])
		grass.queue_free()
	camera.queue_free()
	sun.queue_free()
	terrain.queue_free()
	await process_frame
	await process_frame
