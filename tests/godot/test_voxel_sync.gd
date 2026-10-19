extends GutTest
## The voxel edit log: what the server keeps, what a joining peer receives, and what makes a
## replay safe. The world-facing half is covered headlessly by `tools/verify_voxel_sync.gd`;
## this keeps the arithmetic in the unit suite so a regression fails in seconds.

const Sync = preload("res://scripts/network/voxel_sync.gd")
const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

func test_an_edit_is_recorded_once_with_the_next_sequence():
	var log := Sync.new()
	var first := log.record(Vector3i(4, 5, 6), Catalog.AIR)
	assert_eq(int(first.seq), 1)
	assert_eq(int(first.block), Catalog.AIR)
	# The same value at the same metre is the same fact: a flatten re-covering a pad must not
	# advance the sequence every frame.
	assert_true(log.record(Vector3i(4, 5, 6), Catalog.AIR).is_empty())
	var changed := log.record(Vector3i(4, 5, 6), Catalog.BLOCK_WALL)
	assert_eq(int(changed.seq), 2, "a different value at the same metre is a new fact")

func test_the_log_is_empty_until_something_is_edited():
	var log := Sync.new()
	assert_true(log.empty())
	assert_eq(log.catch_up().size(), 0)

func test_catch_up_keeps_write_order():
	var log := Sync.new()
	log.record(Vector3i(0, 0, 0), Catalog.AIR)
	log.record(Vector3i(1, 0, 0), Catalog.BLOCK_WALL)
	log.record(Vector3i(0, 0, 0), Catalog.BLOCK_FLOOR)
	var entries := log.catch_up()
	assert_eq(entries.size(), 3)
	assert_eq(entries[0].position, Vector3i(0, 0, 0))
	assert_eq(int(entries[0].block), Catalog.AIR)
	assert_eq(int(entries[2].block), Catalog.BLOCK_FLOOR, "the last write is replayed last")

func test_a_long_session_compacts_without_losing_a_metre():
	var log := Sync.new()
	for i in range(Sync.LIMIT + 5):
		log.record(Vector3i(i, 0, 0), Catalog.BLOCK_WALL)
	assert_gt(log.compacted, 0)
	assert_lt(log.log.size(), Sync.LIMIT)
	# Every metre still appears exactly once after the fold, because the baseline replays first.
	var seen := {}
	for entry: Dictionary in log.catch_up():
		seen[entry.position] = int(entry.block)
	assert_eq(seen.size(), Sync.LIMIT + 5)

func test_encoding_round_trips():
	var entries: Array[Dictionary] = []
	for i in 3:
		entries.append({"seq": i + 1, "position": Vector3i(i - 1, 12, 40), "block": Catalog.RUIN_REBAR})
	var packed := Sync.encode(entries)
	assert_eq(packed.size(), 12)
	var back := Sync.decode(packed)
	assert_eq(back.size(), 3)
	assert_eq(back[2].position, Vector3i(1, 12, 40))
	assert_eq(int(back[2].block), Catalog.RUIN_REBAR)

func test_a_truncated_batch_is_dropped_rather_than_misread():
	assert_eq(Sync.decode(PackedInt32Array()).size(), 0)
	# Three ints cannot make a metre: nothing is written instead of half of one.
	assert_eq(Sync.decode(PackedInt32Array([1, 2, 3])).size(), 0)

func test_applying_a_batch_needs_a_terrain():
	var packed := Sync.encode([{"seq": 1, "position": Vector3i(0, 0, 0), "block": Catalog.AIR}])
	assert_eq(Sync.apply_batch(null, packed), 0, "no world, no write")
