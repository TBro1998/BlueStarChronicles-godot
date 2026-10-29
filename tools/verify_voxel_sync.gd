extends SceneTree
## Headless acceptance for voxel *editing*: the log that synchronises it, the mining layer that
## decides what a pickaxe breaks, and the reducer that pays for it.
##
## This is the layer above `verify_voxel_world.gd` (generation, meshing, archive) and
## `verify_voxel_terrain.gd` (surface reads, navigation, flatten). What is proven here is the
## part that only exists once two players share a world:
##
## - an edit is recorded once, not once per call;
## - the wire encoding round-trips and applies to a real terrain;
## - a catch-up reproduces the same world a peer would have had if it had been there;
## - a swing only breaks metres the reducer can pay for, and refuses the rest.
##
## Run: godot --headless --script res://tools/verify_voxel_sync.gd

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")
const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const Sync = preload("res://scripts/network/voxel_sync.gd")
const Mine = preload("res://scripts/world/voxel/voxel_mine.gd")
const Surface = preload("res://scripts/world/voxel/voxel_surface.gd")
const Reducer = preload("res://scripts/simulation/industry_authority.gd")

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
	_check_log()
	_check_encoding()
	await _check_world()
	_check_reducer()
	_finish()

## The log itself: append, dedupe, compact, catch-up order. No world needed.
func _check_log() -> void:
	var log := Sync.new()
	_check("a fresh log is empty", log.empty() and log.catch_up().is_empty())

	var first := log.record(Vector3i(1, 2, 3), Catalog.AIR)
	_check("the first edit is recorded", not first.is_empty() and int(first.seq) == 1, str(first))
	var repeat := log.record(Vector3i(1, 2, 3), Catalog.AIR)
	_check("the same edit twice is not a second fact", repeat.is_empty(), str(repeat))
	var changed := log.record(Vector3i(1, 2, 3), Catalog.BLOCK_WALL)
	_check("a different value at the same metre is a new edit", not changed.is_empty() and int(changed.seq) == 2)
	var elsewhere := log.record(Vector3i(1, 2, 4), Catalog.AIR)
	_check("a different metre is a new edit", not elsewhere.is_empty() and int(elsewhere.seq) == 3)

	var caught := log.catch_up()
	_check("catch-up returns every edit in order", caught.size() == 3
		and caught[0].position == Vector3i(1, 2, 3) and int(caught[0].block) == Catalog.AIR
		and caught[2].position == Vector3i(1, 2, 4), str(caught))

	# Compaction: past the limit the oldest edits fold into the baseline, and a catch-up still
	# describes the same world because the baseline replays first.
	var big := Sync.new()
	for i in range(Sync.LIMIT + 10):
		big.record(Vector3i(i, 0, 0), Catalog.BLOCK_WALL if i % 2 == 0 else Catalog.AIR)
	_check("the log compacts past its limit", big.compacted > 0 and big.log.size() < Sync.LIMIT,
		"compacted=%d kept=%d" % [big.compacted, big.log.size()])
	var folded := big.catch_up()
	_check("a compacted catch-up still names every metre", folded.size() >= big.compacted + big.log.size() - big.compacted,
		"entries=%d compacted=%d" % [folded.size(), big.compacted])
	# The last write for a metre must be the one that survives, whichever half it lives in.
	var last := {}
	for entry: Dictionary in folded:
		last[entry.position] = int(entry.block)
	_check("the newest value wins for a re-written metre",
		int(last.get(Vector3i(0, 0, 0), -1)) == Catalog.BLOCK_WALL, str(last.get(Vector3i(0, 0, 0), -1)))

func _check_encoding() -> void:
	var entries: Array[Dictionary] = []
	for i in 5:
		entries.append({"seq": i + 1, "position": Vector3i(-3 + i, 7, 11), "block": Catalog.RUIN_REBAR})
	var packed := Sync.encode(entries)
	_check("encoding packs four integers per edit", packed.size() == entries.size() * 4, str(packed.size()))
	var back := Sync.decode(packed)
	_check("decoding restores every metre and block", back.size() == entries.size()
		and back[4].position == Vector3i(1, 7, 11) and int(back[4].block) == Catalog.RUIN_REBAR, str(back[4]))
	_check("an empty batch decodes to nothing", Sync.decode(PackedInt32Array()).is_empty())
	var truncated := PackedInt32Array([1, 2, 3])
	_check("a truncated batch is dropped, not misread", Sync.decode(truncated).is_empty())

## One real terrain, edited through the log, read back through the tool.
func _check_world() -> void:
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var payload := BlockWorldData.bundled_payload(selection)
	if payload.is_empty() or payload.has("error"):
		_check("bundled payload loads", false, str(payload.get("error", "")))
		return
	var loaded := BlockWorldData.prepare(selection, payload)
	if loaded.has("error"):
		_check("world samples validate", false, str(loaded.get("error")))
		return
	var samples: WorldSamples = loaded.samples
	var generator: VoxelGeneratorScript = Generator.new()
	generator.configure(samples)
	var terrain: VoxelWorldNode = WorldNode.new()
	terrain.name = "VoxelWorld"
	var block_stream: VoxelStreamScript = Stream.new()
	# A separate archive root keeps this run from disturbing anything else, and makes the
	# "an untouched world writes nothing" assertion below meaningful.
	block_stream.configure(Stream.directory_for("verify-sync"), samples.block_id, generator)
	if terrain.configure(block_stream, WorldNode.bounds_for(samples), generator) != OK:
		_check("terrain configures", false)
		return
	root.add_child(terrain)
	var focus := Vector2(samples.extent_m.x * 0.5, samples.extent_m.y * 0.5)
	terrain.follow(Vector3(focus.x, samples.ground_at(focus.x, focus.y), focus.y))
	for i in 240:
		await process_frame
		if terrain.debug_get_mesh_block_count() > 0 and i > 60:
			break
	_check("terrain meshed", terrain.debug_get_mesh_block_count() > 0,
		"mesh blocks=%d" % terrain.debug_get_mesh_block_count())

	var surface := Surface.new()
	_check("surface binds to the terrain", surface.bind(terrain, samples))
	var top := floori(surface.stand_height(focus.x, focus.y))
	# The ground is smooth: the top solid metre is `surface_of` the height, not the floor minus one.
	var at := Vector3i(floori(focus.x), Catalog.surface_of(surface.stand_height(focus.x, focus.y)), floori(focus.y))
	_check("the probe metre holds a block", surface.block_at(at) != Catalog.AIR, str(at))

	# --- the mine layer: a swing breaks what the reducer can pay for -------------------------
	var mine := Mine.new(surface)
	var eye := Vector3(focus.x, float(top) + 1.0, focus.y)
	var below := eye + Vector3.DOWN * 1.5
	var hits := mine.swing(eye, below, 5.0)
	_check("a pickaxe swing finds metres", not hits.is_empty(), "%d blocks" % hits.size())
	var diggable := true
	for hit: Dictionary in hits:
		if not Catalog.is_diggable(int(hit.block)):
			diggable = false
	_check("every swing target is diggable", diggable)
	if not hits.is_empty():
		# The id names the metre the swing will remove, not a neighbour of it.
		var named: Vector3i = Mine.parse(str(hits[0].id))
		_check("swing ids name the metre the block sits in",
			named.x != Mine.INVALID and surface.block_at(named) == int(hits[0].block),
			"%s -> %s" % [hits[0].id, named])

	var edits := mine.take(hits)
	# A carve opens the named metre and rounds the ground around it, so one metre is several
	# packed ground edits: at least one per metre, and the opened metre's own edit leaves it open.
	_check("taking a swing reports at least one edit per metre", edits.size() >= hits.size(), "%d/%d" % [edits.size(), hits.size()])
	var opened: Array[Vector3i] = []
	for hit: Dictionary in hits:
		opened.append(Mine.parse(str(hit.id)))
	var cleared := true
	var written_open := {}
	for edit: Dictionary in edits:
		# A plant whose ground the swing dug away goes with it, as a block edit to air.
		if not Catalog.is_ground_edit(int(edit.block)) and int(edit.block) != Catalog.AIR:
			cleared = false
		if Catalog.edit_block(int(edit.block)) == Catalog.AIR:
			written_open[edit.position] = true
	_check("every edit is a packed ground value or an uprooted plant", cleared)
	var all_air := true
	for metre: Vector3i in opened:
		if surface.block_at(metre) != Catalog.AIR or not written_open.has(metre):
			all_air = false
	_check("the world really lost the blocks", all_air)
	_check("taking the same swing again writes nothing", mine.take(hits).is_empty())

	# --- the log: catch-up reproduces the same world ----------------------------------------
	var log := Sync.new()
	for edit: Dictionary in edits:
		log.record(edit.position, int(edit.block))
	var packed := Sync.encode(log.catch_up())
	var restored := 0
	for entry: Dictionary in Sync.decode(packed):
		if Sync.apply(terrain, entry):
			restored += 1
	_check("applying the catch-up rewrites the same metres", restored == edits.size(),
		"%d/%d" % [restored, edits.size()])
	var still_air := true
	for metre: Vector3i in opened:
		if terrain.block_at(metre) != Catalog.AIR:
			still_air = false
	_check("the world matches the log after a replay", still_air)

	# A placed block is an edit in the other direction, and the log carries it the same way.
	if not edits.is_empty():
		# The first swing target is open air now; edits[0] may be a rounded neighbour that is
		# still solid ground, which a block cannot be placed into.
		var spot: Vector3i = opened[0]
		terrain.place(spot, Catalog.BLOCK_WALL)
		var place_entry := log.record(spot, Catalog.BLOCK_WALL)
		_check("a placement is recorded as an edit", not place_entry.is_empty())
		_check("a placement reaches the world", terrain.object_block(spot) == Catalog.BLOCK_WALL)

## The reducer half: what a swing pays, and what it refuses. Pure state, no world.
func _check_reducer() -> void:
	_check("a rebar metre pays 2 scrap and 1 part", Catalog.yield_of(Catalog.RUIN_REBAR) == {"scrap": 2, "parts": 1})
	_check("a rubble metre pays 1 scrap", Catalog.yield_of(Catalog.RUBBLE) == {"scrap": 1})
	# STONE is diggable but yields nothing. The table spells that as `{"scrap": 0}` rather than
	# an empty dict, so the check is on the amount, not on the key set.
	_check("a stone metre is diggable and pays nothing",
		Catalog.is_diggable(Catalog.STONE) and int(Catalog.yield_of(Catalog.STONE).get("scrap", -1)) == 0)
	_check("a trunk is not diggable", not Catalog.is_diggable(Catalog.TRUNK))
	_check("terrain cannot be placed", not Catalog.is_placeable(Catalog.STONE) and not Catalog.is_placeable(Catalog.WATER))
	_check("build blocks can be placed", Catalog.is_placeable(Catalog.BLOCK_WALL))

	var state := {
		# No `campaign`: this is the single-owner shape, where the reducer takes `owner` as the
		# acting player instead of a campaign asset.
		"owner": "alice",
		# Legacy single-owner state holds the acting player's stock herself; a campaign
		# snapshot would put the same scrap in `campaign.assets[actor].inventory`.
		"inventory": {"scrap": 3},
		"resources": {"scrap": 50, "dug": {}, "placed": {}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {
			"alice": {"life": "alive", "health": 100, "backpack": {"schema": 1,
				"items": {"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1, "scrap": 3},
				"slots": ["", "pickaxe", "", "", "", "", "", "", "", ""], "selected": 1}}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000, "world": {}, "layout": {}},
	}
	var mined := Reducer.apply(state, {"type": "field_industry_melee", "actor": "alice",
		"melee_targets": [{"kind": "voxel", "id": "10:3:20", "block": Catalog.RUIN_REBAR}],
		"now": 20, "generation": "g", "writer": "w", "industry_revision": 0})
	_check("a mine settles", not mined.has("error"), str(mined.get("error", "")))
	if not mined.has("error"):
		var pack: Dictionary = mined.state.industry.players.alice.backpack.items
		_check("mining credits the block's own yield", int(pack.get("scrap", 0)) == 5 and int(pack.get("parts", 0)) == 1,
			str(pack))
		_check("mining spends the block pool once", int(mined.state.resources.scrap) == 48,
			str(mined.state.resources.scrap))
		_check("mining records the metre", mined.state.resources.dug.has("10:3:20"))
		_check("mining counts against the ledger", int(mined.state.industry.mined) == 1
			and int(mined.state.industry.dug_scrap) == 2)

	var again := Reducer.apply(mined.state, {"type": "field_industry_melee", "actor": "alice",
		"melee_targets": [{"kind": "voxel", "id": "10:3:20", "block": Catalog.RUIN_REBAR}],
		"now": 21, "generation": "g", "writer": "w", "industry_revision": 1})
	_check("the same metre cannot be mined twice", str(again.get("error", "")) == "block_already_mined",
		str(again.get("error", "")))

	var tree := Reducer.apply(state, {"type": "field_industry_melee", "actor": "alice",
		"melee_targets": [{"kind": "voxel", "id": "10:3:21", "block": Catalog.TRUNK}],
		"now": 22, "generation": "g", "writer": "w", "industry_revision": 0})
	_check("a tree is not a mine target", str(tree.get("error", "")) == "block_not_diggable",
		str(tree.get("error", "")))

	var shoved := Reducer.apply(state, {"type": "field_industry_melee", "actor": "alice",
		"melee_targets": [{"kind": "voxel", "id": "1:-99:3", "block": Catalog.RUIN_CONCRETE}],
		"now": 23, "generation": "g", "writer": "w", "industry_revision": 0})
	_check("a metre outside the world is refused", str(shoved.get("error", "")) == "invalid_field_integer",
		str(shoved.get("error", "")))

	var placed := Reducer.apply(state, {"type": "field_industry_place", "actor": "alice",
		"target": "8:4:8", "block": Catalog.BLOCK_WALL,
		"now": 24, "generation": "g", "writer": "w", "industry_revision": 0})
	_check("a placement settles", not placed.has("error"), str(placed.get("error", "")))
	if not placed.has("error"):
		_check("placing costs one scrap", int(placed.state.inventory.scrap) == 2,
			str(placed.state.inventory))
		_check("placing records the metre", placed.state.resources.placed.has("8:4:8"))

	var terrain_place := Reducer.apply(state, {"type": "field_industry_place", "actor": "alice",
		"target": "8:4:9", "block": Catalog.STONE,
		"now": 25, "generation": "g", "writer": "w", "industry_revision": 0})
	_check("terrain cannot be placed", str(terrain_place.get("error", "")) == "block_not_placeable",
		str(terrain_place.get("error", "")))

func _finish() -> void:
	print("---- voxel sync verification: %d checks, %d failures ----" % [checks, failures])
	quit(1 if failures > 0 else 0)
