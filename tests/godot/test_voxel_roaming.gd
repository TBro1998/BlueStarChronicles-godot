extends GutTest
## A player anywhere in the block, not only near the field centre. The server streams the ground
## under each body (`attach_viewer`), so `covers()` has to answer for it; a client streams only
## its own surroundings, so an edit made elsewhere has to wait for its block instead of vanishing.

const ID := "test-voxel-roaming"
## Far from the centre viewer at (8, 0, 8): ~550 m, well past the ~144 m it streams.
const FAR := Vector3(400.5, 0.0, 400.5)
## A metre in the air over the 5 m ground, so writing a block there is a visible change.
const METRE := Vector3i(400, 20, 400)

var samples: WorldSamples
var terrain: VoxelWorldNode

func before_each() -> void:
	samples = WorldSamples.new()
	var envelope := {"revision": "r".repeat(64), "snapshot": {"schema_version": 1, "block_id": ID,
		"bbox": [0, 0, 0.004, 0.004], "terrain": {"layout": "north_to_south_row_major_nodes",
		"width": 2, "height": 2, "values_m": [5, 5, 5, 5]}, "landcover": {
		"layout": "north_to_south_row_major_cells", "width": 1, "height": 1, "classes": [10]}}}
	assert_eq(samples.configure(envelope), OK)
	var generator: VoxelGeneratorScript = VoxelWorldGenerator.new()
	assert_eq(generator.configure(samples), OK)
	var directory := VoxelWorldStream.directory_for(ID)
	_clear(directory)
	var stream: VoxelStreamScript = VoxelWorldStream.new()
	assert_eq(stream.configure(directory, ID, generator), OK)
	terrain = VoxelWorldNode.new()
	assert_eq(terrain.configure(stream, VoxelWorldNode.bounds_for(samples), generator), OK)
	add_child_autofree(terrain)
	terrain.follow(Vector3(8, 0, 8))

func _clear(directory: String) -> void:
	for path: String in [directory]:
		var dir := DirAccess.open(path)
		if dir == null: continue
		for sub: String in dir.get_directories():
			_clear(path.path_join(sub))
		for file: String in dir.get_files():
			dir.remove(file)

func _body_at(at: Vector3) -> Node3D:
	var body := Node3D.new()
	add_child(body)
	body.position = at
	terrain.attach_viewer(body)
	return body

func _until(check: Callable, frames := 600) -> bool:
	for _attempt in frames:
		if check.call(): return true
		await wait_process_frames(1)
	return check.call()

func _read(at: Vector3i) -> int:
	return terrain.tool().get_voxel(at)

func test_covers_answers_for_the_ground_under_a_body() -> void:
	assert_false(terrain.covers(FAR), "nothing streams there yet")
	var body := _body_at(Vector3(FAR.x, 6.0, FAR.z))
	assert_true(await _until(func() -> bool: return terrain.covers(Vector3(FAR.x, 5.0, FAR.z))),
		"the body's viewer streamed the ground, and covers() says so")
	body.free()
	assert_false(terrain.covers(Vector3(FAR.x, 5.0, FAR.z)), "a freed body takes its claim with it")

func test_an_edit_for_an_unloaded_block_lands_when_the_block_does() -> void:
	var entry := {"position": METRE, "block": VoxelBlockCatalog.BLOCK_FLOOR}
	assert_false(VoxelSync.apply_or_defer(terrain, entry), "the block is not here to write into")
	assert_eq(terrain.deferred_count(), 1, "so the edit is held")
	var body := _body_at(Vector3(FAR.x, 6.0, FAR.z))
	var landed: Array[Vector3i] = []
	await _until(func() -> bool:
		landed.append_array(terrain.flush_deferred())
		return not landed.is_empty())
	assert_eq(landed, [METRE] as Array[Vector3i], "the held edit was written once its block loaded")
	assert_eq(_read(METRE), VoxelBlockCatalog.BLOCK_FLOOR)
	assert_eq(terrain.deferred_count(), 0)
	body.free()

func test_a_newer_edit_replaces_a_held_one() -> void:
	VoxelSync.apply_or_defer(terrain, {"position": METRE, "block": VoxelBlockCatalog.BLOCK_FLOOR})
	var body := _body_at(Vector3(FAR.x, 6.0, FAR.z))
	assert_true(await _until(func() -> bool: return terrain.loaded(Vector3(METRE))))
	# The block arrived before the flush looked: a live edit lands directly and must win.
	assert_true(VoxelSync.apply_or_defer(terrain, {"position": METRE, "block": VoxelBlockCatalog.AIR}))
	assert_eq(terrain.deferred_count(), 0, "the older value is no longer waiting")
	await wait_process_frames(1)
	terrain._deferred_due = 0
	assert_eq(terrain.flush_deferred(), [] as Array[Vector3i])
	assert_eq(_read(METRE), VoxelBlockCatalog.AIR)
	body.free()

func test_an_edit_survives_walking_away_and_back() -> void:
	var body := _body_at(Vector3(FAR.x, 6.0, FAR.z))
	assert_true(await _until(func() -> bool: return terrain.loaded(Vector3(METRE))))
	assert_true(terrain.write(METRE, VoxelBlockCatalog.BLOCK_FLOOR))
	body.free()
	assert_true(await _until(func() -> bool: return not terrain.loaded(Vector3(METRE))),
		"with nobody there the block unloads")
	var back := _body_at(Vector3(FAR.x, 6.0, FAR.z))
	assert_true(await _until(func() -> bool: return terrain.loaded(Vector3(METRE))))
	assert_eq(_read(METRE), VoxelBlockCatalog.BLOCK_FLOOR, "the archive brought the edit back")
	back.free()
