extends GutTest
const Resources = preload("res://scripts/world/harvest_resources.gd")
const Vegetation = preload("res://scripts/world/land_cover_vegetation.gd")
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
# Keep the plugin material cached; its upstream stale UID warns on first load.
const GrassMaterial = preload("res://addons/simplegrasstextured/materials/grass.tres")

class FlatSamples extends WorldSamples:
	var cover := 10
	var wet := false
	func _init() -> void:
		block_id = "harvest-test"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return cover
	func ground_at(_x: float, _z: float) -> float: return 2.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(-1 if wet else 100, 0, 2)

class HarvestExecutor extends "res://scripts/simulation/industry_executor.gd":
	var unobstructed := true
	func clear_line(_from: Vector3, _to: Vector3, _target_building: String = "") -> bool: return unobstructed

func test_server_rejects_distance_wrong_kind_and_obstruction():
	var executor := HarvestExecutor.new()
	var resource := {"kind": "tree", "position": Vector3.ZERO}
	assert_eq(executor.harvest_error(Vector3(3, 0.6, 0), resource, "chop"), "")
	assert_eq(executor.harvest_error(Vector3(5, 0.6, 0), resource, "chop"), "harvest_out_of_range")
	assert_eq(executor.harvest_error(Vector3.ZERO, resource, "harvest"), "resource_missing")
	assert_eq(executor.harvest_error(Vector3.ZERO, {}, "chop"), "resource_missing")
	executor.unobstructed = false
	assert_eq(executor.harvest_error(Vector3(3, 0.6, 0), resource, "chop"), "shot_blocked")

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

func test_authority_matches_rendered_resources_and_reloaded_stumps():
	var samples := FlatSamples.new()
	var vegetation := Vegetation.new()
	vegetation.samples = samples
	add_child_autofree(vegetation)
	vegetation.set_process(false)
	var key := Vector2i(2, 2)
	var tile: Node3D = vegetation._tile(key)
	vegetation.tiles[key] = tile
	var generated := Resources.tile(samples, key)
	assert_gt(generated.size(), 0)
	var entries: Dictionary = tile.get_meta("resources")
	assert_eq(entries.size(), generated.size())
	for id in generated:
		assert_eq(entries[id].position, generated[id].position)
		assert_false(Resources.resolve(samples, id, generated[id].position).is_empty())
	var id: String = generated.keys()[0]
	vegetation.apply_harvest({id: 3})
	var index: int = entries[id].index
	assert_eq(tile.get_node("crown").multimesh.get_instance_transform(index).basis, Basis.IDENTITY.scaled(Vector3.ZERO))
	tile.free()
	tile = vegetation._tile(key)
	vegetation.tiles[key] = tile
	assert_eq(tile.get_node("crown").multimesh.get_instance_transform(index).basis, Basis.IDENTITY.scaled(Vector3.ZERO))
	assert_true(Resources.resolve(samples, id, Vector3(240, 2, 240)).is_empty())
	samples.wet = true
	assert_true(Resources.tile(samples, key).is_empty())

func test_crops_disappear_and_are_not_targeted_again():
	var samples := FlatSamples.new()
	samples.cover = 40
	var vegetation := Vegetation.new()
	vegetation.samples = samples
	add_child_autofree(vegetation)
	vegetation.set_process(false)
	var key := Vector2i(2, 2)
	var tile: Node3D = vegetation._tile(key)
	vegetation.tiles[key] = tile
	var all := Resources.tile(samples, key)
	var consumed := {}
	var crop_id := ""
	for id in all:
		consumed[id] = Resources.limit(all[id].kind)
		if all[id].kind == "crop": crop_id = id
	assert_false(crop_id.is_empty())
	vegetation.apply_harvest(consumed)
	assert_true(vegetation.nearest_resource(all[crop_id].position, "crop").is_empty())
	var index: int = tile.get_meta("resources")[crop_id].index
	assert_eq(tile.get_node("crop").multimesh.get_instance_transform(index).basis, Basis.IDENTITY.scaled(Vector3.ZERO))
