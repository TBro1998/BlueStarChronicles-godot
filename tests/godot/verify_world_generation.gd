extends SceneTree

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	for path in ["scripts/network/lifecycle_session.gd", "scripts/player/top_down_controller.gd", "scripts/world/colony_lobby.gd", "scripts/world/land_cover_vegetation.gd", "scripts/world/ruin_presentation.gd"]:
		assert(load("res://" + path).can_instantiate(), path)
	var rules = load("res://scripts/simulation/industry_authority.gd")
	var resources = load("res://scripts/world/ruin_resources.gd")
	var vegetation = load("res://scripts/world/land_cover_vegetation.gd")
	assert(vegetation.density(10).y > vegetation.density(30).y)
	assert(vegetation.density(40).z > vegetation.density(10).z)
	var state := {"owner": "owner", "field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000}, "resources": {"scrap": 5, "grain": 0}, "inventory": {"scrap": 0}}
	var command := {"type": "field_industry_seed_ruins", "now": 10, "generation": "g", "writer": "w", "industry_revision": 0, "ruin_ids": ["way/2", "way/1"]}
	var result: Dictionary = rules.apply(state, command)
	assert(not result.has("error"), str(result))
	state = result.state
	assert(resources.available(state.resources) == 1)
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
	assert(resources.available(state.resources) == 1)
	var samples := WorldSamples.new()
	var envelope := {"revision": "a".repeat(64), "snapshot": {"schema_version": 1, "block_id": "test", "bbox": [0,0,0.001,0.001], "terrain": {"layout": "north_to_south_row_major_nodes", "width": 2,"height": 2,"values_m": [0,0,0,0]}, "landcover": {"layout": "north_to_south_row_major_cells", "width": 1,"height": 1,"classes": [10]}}}
	assert(samples.configure(envelope) == OK)
	var plants = vegetation.new()
	plants.samples = samples
	root.add_child(plants)
	plants.set_process(false)
	var tile: Node3D = plants._tile(Vector2i(1,1))
	await process_frame
	await process_frame
	assert(tile.get_node("SimpleGrassTextured").multimesh.instance_count > 0)
	assert(tile.get_node("trunk").multimesh.instance_count > 0)
	plants.queue_free()
	await process_frame
	print("WORLD_GENERATION_CHECK_OK")
	quit()
