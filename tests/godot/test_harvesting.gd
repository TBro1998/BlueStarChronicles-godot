extends GutTest
## Harvest rules and the harvest/world contract.
##
## The reducer half (hit counters, credits, permissions) is pure and unchanged: the ids are
## still `kind:tile_x:tile_z:index`, so the dedicated server's validator and its tests apply
## word for word. The world half is new — a chop now edits blocks — so the last tests run a
## stub voxel surface and check that the world, not a counter, decides what can be harvested.

const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const VoxelHarvestScript = preload("res://scripts/world/voxel/voxel_harvest.gd")

class FlatSamples extends WorldSamples:
	var cover := 10
	var wet := false
	func _init() -> void:
		block_id = "harvest-test"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return cover
	func ground_at(_x: float, _z: float) -> float: return 2.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(-1 if wet else 100, 0, 2)

## A metre grid of blocks with no terrain behind it: the harvest layer only ever asks
## `covers`, `block_at` and the ground height, so this is enough to prove the id arithmetic and
## the felling without meshing a world.
class BlockGrid extends VoxelSurface:
	var blocks := {} # Vector3i -> block id
	var region := AABB(Vector3(0, 0, 0), Vector3(256, 96, 256))
	## What a felling wrote, in order, so a test can assert a stump was left behind.
	var writes: Array[Vector3i] = []

	func _init(block: WorldSamples) -> void:
		samples = block

	func covers(x: float, z: float) -> bool:
		return region.has_point(Vector3(x, 2, z))

	func block_at(at: Vector3i) -> int:
		return int(blocks.get(at, VoxelBlockCatalog.AIR))

	func stand_height(x: float, z: float) -> float:
		var top := samples.ground_at(x, z)
		for y in range(VoxelWorldGenerator.SCAN_CEILING, VoxelWorldGenerator.MIN_Y, -1):
			if int(blocks.get(Vector3i(floori(x), y, floori(z)), 0)) != 0:
				top = float(y + 1)
				break
		return top

	func column_top(x: float, z: float) -> int:
		return floori(stand_height(x, z))

	## The one thing `fell()` needs from a tool. Recording the write keeps the assertion about
	## the stump honest: it checks what was written, not a flag on the layer.
	func tool() -> VoxelTool:
		return null

	func set_block(at: Vector3i, block: int) -> void:
		writes.append(at)
		if block == VoxelBlockCatalog.AIR:
			blocks.erase(at)
		else:
			blocks[at] = block

## `fell()` writes through a `VoxelTool`; over a stub grid it writes through `BlockGrid`. The
## two seams the layer exposes for exactly this (`clear_block`, `stump`) are the only things
## replaced, so everything else — which id is which column, what the canopy is, when a target
## counts as felled — runs unchanged.
class GridHarvest extends "res://scripts/world/voxel/voxel_harvest.gd":
	func clear_block(_editor: VoxelTool, at: Vector3i) -> bool:
		var grid: BlockGrid = surface
		var block := grid.block_at(at)
		if block == VoxelBlockCatalog.AIR or not VoxelBlockCatalog.is_mineable(block):
			return false
		grid.set_block(at, VoxelBlockCatalog.AIR)
		return true

	func stump(_editor: VoxelTool, at: Vector3i) -> void:
		(surface as BlockGrid).set_block(at, VoxelBlockCatalog.STUMP)

	## `fell()` asks for a tool only to hand it back to the two seams above.
	func _tool() -> VoxelTool:
		return null

func state() -> Dictionary:
	return {"owner": "alice", "inventory": {"scrap": 4}, "resources": {"scrap": 50},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {}}}

func command(s: Dictionary, action: String, target: String, at: int, actor: String = "alice") -> Dictionary:
	return Reducer.apply(s, {"type": "field_industry_" + action, "actor": actor, "target": target,
		"now": at, "generation": "g", "writer": "w", "industry_revision": s.industry.revision})

func test_tree_three_hits_credit_once_and_preserve_input():
	var s := state()
	for i in 3:
		var before := s.duplicate(true)
		var result := command(s, "chop", "tree:2:2:0", 10 + i)
		assert_false(result.has("error"))
		assert_eq(s, before)
		s = result.state
		assert_eq(int(s.inventory.get("wood", 0)), 3 if i == 2 else 0)
	assert_eq(command(s, "chop", "tree:2:2:0", 20).error, "resource_exhausted")
	assert_eq(s.resources.scrap, 50)
	assert_eq(s.inventory.scrap, 4)

func test_harvest_cooldown_ownership_and_kind():
	var s := command(state(), "harvest", "crop:2:2:7", 10).state as Dictionary
	assert_eq(s.inventory.wheat, 1)
	assert_eq(command(s, "harvest", "crop:2:2:7", 11).error, "resource_exhausted")
	assert_eq(command(s, "chop", "tree:2:2:0", 10).error, "harvest_cooldown")
	assert_eq(command(s, "chop", "crop:2:2:8", 11).error, "resource_missing")
	assert_eq(command(s, "harvest", "crop:2:2:8", 11, "bob").error, "owner_required")

func test_campaign_inventory_and_life_permissions():
	var s := state()
	s.erase("owner")
	s.campaign = {"assets": {"alice": {"status": "active", "inventory": {"wood": 5}}, "bob": {"status": "active", "inventory": {"wheat": 8}}}}
	var result := command(s, "harvest", "crop:2:2:7", 10)
	assert_eq(result.state.campaign.assets.alice.inventory.wheat, 1)
	assert_eq(result.state.campaign.assets.bob.inventory.wheat, 8)
	assert_eq(result.state.inventory, s.inventory)
	s.industry.players.alice = {"health": 0, "life": "downed"}
	assert_eq(command(s, "harvest", "crop:2:2:7", 10).error, "player_incapacitated")
	s.industry.players.clear()
	s.campaign.assets.alice.status = "destroyed"
	assert_eq(command(s, "harvest", "crop:2:2:7", 10).error, "asset_required")

## A tree id names the trunk column the generator wrote, and the generator's own jitter and
## height functions are what decode it: nothing here is stored twice.
func test_tree_id_resolves_the_generated_trunk_column():
	var samples := FlatSamples.new()
	var grid := BlockGrid.new(samples)
	var harvest = GridHarvest.new(grid)
	# Cell (0, 0) is the 8 m cell centred on (4, 4); the generator's jitter moves the trunk
	# inside it, so read the column back from the layer instead of hard-coding one.
	var cell := Vector2i(1, 1)
	var base := Vector2(cell) * VoxelWorldGenerator.TREE_CELL + Vector2.ONE * (VoxelWorldGenerator.TREE_CELL * 0.5)
	var at := base + Vector2(float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 11)) % 5) - 2.0, float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 23)) % 5) - 2.0)
	var x := floori(at.x)
	var z := floori(at.y)
	var trunk := VoxelBlockCatalog.trunk_height(Vector2i(x, z))
	for dy in trunk:
		grid.set_block(Vector3i(x, 2 + dy, z), VoxelBlockCatalog.TRUNK)
	for dy in range(trunk - 2, trunk + 1):
		grid.set_block(Vector3i(x + 1, 2 + dy, z), VoxelBlockCatalog.LEAVES)
	# A 24 m tile holds a 3x3 grid of cells; this cell is slot 4 of tile (0, 0).
	var id := "tree:0:0:4"
	var entry := harvest.resolve(id)
	assert_false(entry.is_empty(), "the id names the trunk the generator wrote")
	assert_eq(entry.kind, "tree")
	assert_eq(entry.blocks.size(), trunk, "every trunk metre is a harvest block")
	assert_true(entry.position.is_equal_approx(Vector3(x + 0.5, 2.0, z + 0.5)))
	# The canopy is collected, and only leaves: a neighbouring trunk is never in it.
	for leaf: Vector3i in entry.canopy:
		assert_eq(grid.block_at(leaf), VoxelBlockCatalog.LEAVES)
	assert_gt(entry.canopy.size(), 0)
	# An id whose slot belongs to a different cell must not resolve, or two trees would share
	# one counter.
	assert_true(harvest.resolve("tree:0:0:0").is_empty())

func test_harvested_counters_hide_a_target_and_felling_leaves_a_stump():
	var samples := FlatSamples.new()
	var grid := BlockGrid.new(samples)
	var harvest = GridHarvest.new(grid)
	var cell := Vector2i(1, 1)
	var base := Vector2(cell) * VoxelWorldGenerator.TREE_CELL + Vector2.ONE * (VoxelWorldGenerator.TREE_CELL * 0.5)
	var at := base + Vector2(float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 11)) % 5) - 2.0, float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 23)) % 5) - 2.0)
	var x := floori(at.x)
	var z := floori(at.y)
	var trunk := VoxelBlockCatalog.trunk_height(Vector2i(x, z))
	for dy in trunk:
		grid.set_block(Vector3i(x, 2 + dy, z), VoxelBlockCatalog.TRUNK)
	var id := "tree:0:0:4"
	assert_false(harvest.resolve(id).is_empty())
	# Two hits leave the tree standing: the counter has not reached its limit and nothing in
	# the world has changed, which is what "three chops" means visually.
	assert_false(harvest.resolve(id, {id: 2}).is_empty())
	assert_true(harvest.resolve(id, {id: 3}).is_empty())
	var changed := harvest.fell(id)
	assert_eq(changed, trunk, "every trunk metre came out")
	assert_eq(grid.block_at(Vector3i(x, 2 + trunk - 1, z)), VoxelBlockCatalog.STUMP, "a stump stays")
	for dy in range(0, trunk - 1):
		assert_eq(grid.block_at(Vector3i(x, 2 + dy, z)), VoxelBlockCatalog.AIR)
	# A stump is not a tree: the id resolves to nothing, so a fourth chop cannot pay twice.
	assert_true(harvest.resolve(id).is_empty())

func test_crop_id_names_one_metre_and_clears_in_a_single_read():
	var samples := FlatSamples.new()
	samples.cover = 40
	var grid := BlockGrid.new(samples)
	var harvest = GridHarvest.new(grid)
	# A crop stands on the first empty metre above the smooth surface (`surface_of(2.0) + 1`),
	# which is metre 2 on this flat block.
	grid.set_block(Vector3i(50, 2, 50), VoxelBlockCatalog.CROP_WHEAT)
	# Tile (2, 2) starts at metre 48, so column (50, 50) is slot (2 * 24) + 2 = 50.
	var id := "crop:2:2:50"
	var entry := harvest.resolve(id)
	assert_false(entry.is_empty())
	assert_eq(entry.blocks, [Vector3i(50, 2, 50)] as Array[Vector3i])
	assert_eq(entry.id, id)
	assert_true(harvest.resolve("crop:2:2:51").is_empty(), "a different metre is not the crop")
	# Water and out-of-range tiles are refused by coverage, not by a guess about air.
	assert_true(harvest.resolve("crop:99:99:0").is_empty())
	assert_eq(int(grid.block_at(Vector3i(50, 2, 50))), VoxelBlockCatalog.CROP_WHEAT)
