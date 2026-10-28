extends SceneTree
## Reachability and world-data check for the entry points a block needs before anything is
## drawn: the session scripts still parse, the OSM ruin catalog still answers, the reducers
## still seed and dig a wreck, and the voxel generator still writes what the surface reads.
##
## This used to end by instantiating the MultiMesh vegetation layer. Trees and crops are
## blocks now, so the last section boots a real `VoxelWorldNode` and asks it for the ground
## instead: the same envelope, the same block, and a read that can only succeed if the
## generator, the block library and the mesher all agree.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")
const Ledger = preload("res://scripts/simulation/resource_ledger.gd")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	for path in ["scripts/network/lifecycle_session.gd", "scripts/player/top_down_controller.gd", "scripts/world/colony_lobby.gd", "scripts/world/voxel/voxel_harvest.gd"]:
		assert(load("res://" + path).can_instantiate(), path)
	var rules = load("res://scripts/simulation/industry_authority.gd")
	var resources = load("res://scripts/world/ruin_catalog.gd")
	var state := {"owner": "owner", "field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000}, "resources": {"scrap": 5, "grain": 0}, "inventory": {"scrap": 0}}
	var command := {"type": "field_industry_seed_ruins", "now": 10, "generation": "g", "writer": "w", "industry_revision": 0, "ruin_ids": ["way/2", "way/1"]}
	var result: Dictionary = rules.apply(state, command)
	assert(not result.has("error"), str(result))
	state = result.state
	assert(Ledger.loose_scrap(state.resources) == 1)
	command.merge({"type": "field_industry_dig", "actor": "owner", "target": "way/1", "industry_revision": 1}, true)
	result = rules.apply(state, command)
	assert(not result.has("error"), str(result))
	assert(result.state.resources.scrap == 4 and result.state.inventory.scrap == 1)
	assert(result.state.resources.ruins["way/1"] == 1)
	assert(state.resources.ruins["way/1"] == 2, "Reducer must not mutate committed state")
	state = result.state
	command.industry_revision = 2
	assert(rules.apply(state, command).error == "dig_cooldown")
	command.now = 11
	result = rules.apply(state, command)
	assert(not result.has("error"))
	state = result.state
	command.industry_revision = 3
	command.now = 12
	assert(rules.apply(state, command).error == "ruin_exhausted")
	assert(Ledger.loose_scrap(state.resources) == 1)
	var samples := WorldSamples.new()
	var envelope := {"revision": "a".repeat(64), "snapshot": {"schema_version": 1, "block_id": "test", "bbox": [0,0,0.001,0.001], "terrain": {"layout": "north_to_south_row_major_nodes", "width": 2,"height": 2,"values_m": [0,0,0,0]}, "landcover": {"layout": "north_to_south_row_major_cells", "width": 1,"height": 1,"classes": [10]}}}
	assert(samples.configure(envelope) == OK)
	assert(resources.catalog({"bbox": [0,0,0.001,0.001], "osm": {"features": []}}, samples.extent_m).is_empty())
	# The block world itself: generate, mesh and read one column, which is what the old tile
	# assertion stood in for. A throwaway archive keeps a played session's edits out of this run.
	var generator: VoxelGeneratorScript = Generator.new()
	assert(generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	assert(stream.configure(Stream.directory_for("verify-generation"), "verify-generation", generator) == OK)
	var terrain: VoxelWorldNode = WorldNode.new()
	assert(terrain.configure(stream, WorldNode.bounds_for(samples), generator) == OK)
	root.add_child(terrain)
	terrain.follow(Vector3(2, 0, 2))
	var ready := false
	for _attempt in 240:
		await process_frame
		if terrain.covers(Vector3(2, 0, 2)) and terrain.column_top(2, 2) > VoxelWorldGenerator.MIN_Y:
			ready = true
			break
	assert(ready, "voxel world streams a column where the generator says there is ground")
	assert(absf(terrain.column_top(2, 2) - VoxelWorldGenerator.column_height(samples, 2, 2)) < 0.1, "column top is the OSM surface")
	terrain.queue_free()
	await process_frame
	print("WORLD_GENERATION_CHECK_OK")
	quit()
