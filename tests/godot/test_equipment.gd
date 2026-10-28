extends GutTest
const Equipment = preload("res://scripts/player/equipment.gd")
const VoxelBlockCatalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const Controller = preload("res://scripts/player/top_down_controller.gd")
const Transfer = preload("res://scripts/network/player_transfer.gd")

class FlatSamples extends WorldSamples:
	func _init() -> void:
		block_id = "equipment-test"
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return 40
	func ground_at(_x: float, _z: float) -> float: return 2.0
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(100, 0, 2)

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

## Cropland as blocks: one metre of wheat on every metre column, which is what the melee sweep
## now finds. The heightfield path has no vegetation in the world, so a session without this
## surface would legitimately find nothing to swing at.
class CropSurface extends VoxelSurface:
	var rows := AABB(Vector3(40, 0, 40), Vector3(40, 96, 40))

	func _init(block: WorldSamples) -> void:
		samples = block

	func covers(x: float, z: float) -> bool:
		return rows.has_point(Vector3(x, 2, z))

	func block_at(at: Vector3i) -> int:
		if not covers(float(at.x) + 0.5, float(at.z) + 0.5): return VoxelBlockCatalog.AIR
		if at.y == VoxelBlockCatalog.surface_of(samples.ground_at(float(at.x), float(at.z))) + 1: return VoxelBlockCatalog.CROP_WHEAT
		return VoxelBlockCatalog.AIR

	func stand_height(x: float, z: float) -> float:
		return samples.ground_at(x, z)

class MeleeExecutor extends "res://scripts/simulation/industry_executor.gd":
	var unobstructed := true
	func clear_line(_from: Vector3, _to: Vector3, _target_building: String = "") -> bool: return unobstructed

## Solid ground as blocks, at the flat test height, so a pickaxe sweep finds real metres. Used by
## the regression test for the "my own face blocks my swing" bug: it must not stub the
## obstruction test, because that stub is what let the bug through.
class GroundSurface extends VoxelSurface:
	var block: WorldSamples
	var solid := {}

	func _init(source: WorldSamples, metres: Dictionary) -> void:
		block = source
		solid = metres
		samples = source

	func covers(x: float, z: float) -> bool:
		return block.class_at(x, z) == 40

	func block_at(at: Vector3i) -> int:
		return VoxelBlockCatalog.STONE if solid.has(at) else VoxelBlockCatalog.AIR

	func stand_height(x: float, z: float) -> float:
		return block.ground_at(x, z)

const MeleeMin = preload("res://scripts/world/voxel/voxel_mine.gd")

## Records which obstruction predicate the voxel branch consulted, and supplies a metre without
## needing a physics world.
class RoutingExecutor extends MeleeExecutor:
	var asked_metre := false
	var asked_line := false

	func clear_line(_from: Vector3, _to: Vector3, _target_building: String = "") -> bool:
		asked_line = true
		return true

	func clear_to_metre(_from: Vector3, _metre: Vector3i) -> bool:
		asked_metre = true
		return true

	func mining() -> RefCounted:
		return StubMine.new(null)

class StubMine extends "res://scripts/world/voxel/voxel_mine.gd":
	func swing(_eye: Vector3, _aim: Vector3, _reach: float) -> Array[Dictionary]:
		var found: Array[Dictionary] = [{"kind": "voxel", "id": "60:2:60", "block": VoxelBlockCatalog.STONE,
			"position": Vector3(60.5, 2.5, 60.5)}]
		return found

func state() -> Dictionary:
	return {"owner": "alice", "inventory": {"scrap": 4}, "resources": {"scrap": 5, "ruins": {"ruin": 2}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "active", "health": 100}, "players": {}}}

func command(s: Dictionary, action: String, extra: Dictionary = {}, at: int = 10) -> Dictionary:
	var cmd := {"type": "field_industry_" + action, "actor": "alice", "now": at,
		"generation": "g", "writer": "w", "industry_revision": s.industry.revision}
	cmd.merge(extra, true)
	return Reducer.apply(s, cmd)

func equipped(s: Dictionary, slot: int) -> Dictionary:
	return command(command(s, "assign", {"slot": slot, "target": {1: "axe", 2: "pickaxe", 3: "sword", 4: "gun"}.get(slot, "")}).state, "equip", {"slot": slot}).state

func test_starter_is_empty_hand_and_only_four_tool_types_can_equip():
	var pack := Equipment.starter()
	assert_eq(Equipment.equipped(pack), "")
	assert_eq(pack.slots.size(), 10)
	assert_eq(pack.slots.count(""), 10)
	assert_eq(Equipment.occupied(pack), 4)
	for id in ["axe", "pickaxe", "sword", "gun"]: assert_true(Equipment.equippable(id))
	for id in ["wood", "wheat", "medicine", "", "unknown"]: assert_false(Equipment.equippable(id))
	pack.items.axe = 0
	pack.selected = 1
	assert_eq(Equipment.equipped(pack), "", "Unowned slot cannot become a weapon")
	assert_eq(Equipment.starter().items.axe, 1, "Independent starter dictionaries")

func test_assign_move_clear_and_all_ten_slots_persist_without_changing_stock():
	var s := state()
	for slot in 10:
		s = command(s, "assign", {"slot": slot, "target": "sword"}).state
		var pack: Dictionary = s.industry.players.alice.backpack
		assert_eq(pack.selected, slot)
		assert_eq(pack.slots.count("sword"), 1)
		assert_eq(Equipment.equipped(pack), "sword")
	assert_eq(command(s, "assign", {"slot": 0, "target": "wheat"}).error, "item_not_owned")
	assert_eq(command(s, "equip", {"slot": 10}).error, "invalid_slot")
	s = command(s, "assign", {"slot": 9, "target": ""}).state
	assert_eq(Equipment.equipped(s.industry.players.alice.backpack), "")
	assert_eq(s.industry.players.alice.backpack.items.sword, 1)
	assert_eq(Equipment.stored_count(s.industry.players.alice.backpack, "sword"), 1)
	assert_eq(s.inventory.scrap, 4)

func test_material_stacks_and_equipment_use_one_cell_each():
	var pack := Equipment.starter()
	pack.items.wood = 201
	pack.items.wheat = 100
	assert_eq(Equipment.occupied(pack), 8)
	pack.slots[1] = "axe"
	assert_eq(Equipment.occupied(pack), 7)
	assert_eq(Equipment.stored_count(pack, "axe"), 0)
	assert_eq(Equipment.stored_count(pack, "wood"), 201)
	pack.items.wood = 9601
	assert_false(Equipment.can_store(pack))

func test_full_backpack_rejects_harvest_and_unequip_atomically():
	var s := state()
	s.industry.players.alice = {"health": 100, "life": "alive", "backpack": Equipment.starter()}
	s.industry.players.alice.backpack.items.wood = 9600
	assert_eq(Equipment.occupied(s.industry.players.alice.backpack), 100)
	var before := s.duplicate(true)
	assert_eq(command(s, "melee", {"melee_targets": [{"kind": "crop", "id": "crop:1:1:4"}]}).error, "backpack_full")
	assert_eq(s, before)
	s.industry.players.alice.backpack.items.wood = 9700
	s.industry.players.alice.backpack.slots[1] = "axe"
	assert_eq(Equipment.occupied(s.industry.players.alice.backpack), 100)
	assert_eq(command(s, "assign", {"slot": 1, "target": ""}).error, "backpack_full")

func test_overfull_legacy_backpack_can_switch_but_cannot_expand():
	var s := state()
	s.industry.players.alice = {"health": 100, "life": "alive", "backpack": Equipment.starter()}
	s.industry.players.alice.backpack.items.wood = 10000
	assert_eq(command(s, "equip", {"slot": 2}).state.industry.players.alice.backpack.selected, 2)
	assert_eq(command(s, "melee", {"melee_targets": [{"kind": "crop", "id": "crop:1:1:4"}]}).error, "backpack_full")

func test_hud_has_100_cells_and_drag_moves_equipment_out_of_inventory():
	var hud := preload("res://scripts/player/backpack_hud.gd").new()
	add_child_autofree(hud)
	assert_eq(hud.inventory_cells.size(), 100)
	var pack := Equipment.starter()
	pack.items.wood = 101
	hud.refresh(pack, false)
	assert_eq(hud.inventory_cells[0].item_id, "axe")
	assert_eq(hud.inventory_cells[4].item_id, "wood")
	assert_eq(hud.inventory_cells[4].text, "木材\n×100")
	assert_eq(hud.inventory_cells[5].text, "木材\n×1")
	var requests: Array = []
	hud.assign_requested.connect(func(slot: int, item: String): requests.append([slot, item]))
	hud._drop_item(-1, "axe", 1)
	assert_eq(requests, [[1, "axe"]])
	pack.slots[1] = "axe"
	hud.refresh(pack, false)
	assert_eq(hud.inventory_cells[0].item_id, "gun")
	hud._drop_item(1, "axe", -1)
	assert_eq(requests, [[1, "axe"], [1, ""]])

func test_default_punch_and_gun_permission_and_shared_attack_cooldown():
	var s := state()
	assert_eq(command(s, "shoot").error, "gun_required")
	s = command(s, "melee", {"melee_targets": [{"kind": "enemy", "id": ""}]}).state
	assert_eq(s.industry.defense.health, 90)
	assert_eq(command(s, "melee", {"melee_targets": []}).error, "weapon_cooldown")
	s = equipped(s, 4)
	assert_eq(command(s, "shoot").error, "weapon_cooldown")
	assert_eq(command(s, "melee", {"melee_targets": []}, 11).error, "melee_required")
	s = command(s, "shoot", {}, 11).state
	assert_eq(s.industry.defense.health, 65)
	s = equipped(s, 0)
	assert_eq(command(s, "shoot", {}, 12).error, "gun_required")
	assert_eq(command(s, "melee", {"melee_targets": []}, 11).error, "weapon_cooldown")

func test_sector_covers_forward_arc_not_behind_out_of_reach_or_other_floor():
	for item in ["", "axe", "pickaxe", "sword"]:
		assert_true(Equipment.in_sector(Vector3.ZERO, Vector3.FORWARD * 100, Vector3(0.4, 0, -1), item))
		assert_false(Equipment.in_sector(Vector3.ZERO, Vector3.FORWARD, Vector3.BACK, item))
		assert_false(Equipment.in_sector(Vector3.ZERO, Vector3.FORWARD, Vector3(0, 0, -5), item))
		assert_false(Equipment.in_sector(Vector3.ZERO, Vector3.FORWARD, Vector3(0, 4, -1), item))
		assert_false(Equipment.in_sector(Vector3.ZERO, Vector3.ZERO, Vector3.FORWARD, item))
	assert_false(Equipment.in_sector(Vector3.ZERO, Vector3.FORWARD, Vector3.FORWARD, "gun"))

func test_swing_harvests_multiple_crops_and_tree_atomically_into_player_backpack():
	var s := equipped(state(), 1)
	var hit := [{"kind": "tree", "id": "tree:1:1:0"}, {"kind": "crop", "id": "crop:1:1:4"}, {"kind": "crop", "id": "crop:1:1:5"}]
	var original := s.duplicate(true)
	s = command(s, "melee", {"melee_targets": hit}, 20).state
	assert_eq(original.resources.get("harvested", {}), {})
	assert_eq(s.resources.harvested["tree:1:1:0"], 2)
	assert_eq(s.industry.players.alice.backpack.items.wheat, 2)
	assert_eq(s.industry.players.alice.backpack.items.get("wood", 0), 0)
	s = command(s, "melee", {"melee_targets": [hit[0]]}, 21).state
	assert_eq(s.resources.harvested["tree:1:1:0"], 3)
	assert_eq(s.industry.players.alice.backpack.items.wood, 5)
	assert_eq(s.inventory, original.inventory, "Backpack is distinct from base stock")
	assert_eq(command(s, "melee", {"melee_targets": [hit[0]]}, 22).error, "resource_exhausted")

func test_fists_need_three_hits_and_pickaxe_mines():
	var s := state()
	for i in 3:
		s = command(s, "melee", {"melee_targets": [{"kind": "tree", "id": "tree:1:1:0"}]}, 20 + i).state
	assert_eq(s.industry.players.alice.backpack.items.wood, 3)
	s = equipped(s, 2)
	# A pickaxe mines a metre, and the payout is that block's own yield: RUIN_CONCRETE is one
	# scrap, paid out of the block pool, and the metre is written to the ledger so it cannot be
	# mined twice.
	s = command(s, "melee", {"melee_targets": [{"kind": "voxel", "id": "10:3:20", "block": VoxelBlockCatalog.RUIN_CONCRETE}]}, 24).state
	assert_eq(s.resources.scrap, 4)
	assert_eq(s.industry.players.alice.backpack.items.scrap, 1)
	assert_true(s.resources.dug.has("10:3:20"))
	assert_eq(command(s, "melee", {"melee_targets": [{"kind": "voxel", "id": "10:3:20", "block": VoxelBlockCatalog.RUIN_CONCRETE}]}, 25).error, "block_already_mined")

func test_invalid_multi_hit_is_atomic_and_downed_cannot_equip():
	var s := state()
	var before := s.duplicate(true)
	var hit := {"kind": "crop", "id": "crop:1:1:1"}
	assert_eq(command(s, "melee", {"melee_targets": [hit, hit]}).error, "invalid_targets")
	assert_eq(s, before)
	s.industry.players.alice = {"health": 0, "life": "downed"}
	assert_eq(command(s, "equip", {"slot": 4}).error, "player_incapacitated")
	assert_eq(command(s, "melee", {"melee_targets": []}).error, "player_incapacitated")

func test_server_resolves_sweep_from_generated_resources_and_blocks_walls():
	# `LocalSession` skips `_ready`, so nothing built a voxel world: the sweep reads whatever
	# harvest layer the session carries, which is exactly the seam this test drives.
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	var session := LocalSession.new()
	add_child_autofree(session)
	authority.session = session
	var block := FlatSamples.new()
	session.harvest_layer = preload("res://scripts/world/voxel/voxel_harvest.gd").new(CropSurface.new(block))
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.samples = block
	authority.committed = state()
	authority.committed.industry.defense.status = "ready"
	var executor := MeleeExecutor.new()
	executor.authority = authority
	var from := Vector3(60, 2.6, 60)
	var aim := from + Vector3.FORWARD * 10
	var hits := executor.resolve_melee("alice", from, aim, "sword")
	assert_gt(hits.size(), 1, "One sweep should find multiple actual crop columns")
	for hit: Dictionary in hits:
		var entry: Dictionary = session.harvest_layer.resolve(hit.id)
		assert_false(entry.is_empty(), hit.id)
		assert_true(Equipment.in_sector(from, aim, entry.position + Vector3.UP * 0.6, "sword"))
		authority.committed.resources.get_or_add("harvested", {})[hit.id] = 1
	assert_true(executor.resolve_melee("alice", from, aim, "sword").is_empty())
	authority.committed.resources.erase("harvested")
	executor.unobstructed = false
	assert_true(executor.resolve_melee("alice", from, aim, "sword").is_empty())

func test_backpack_survives_portable_profile_transfer_without_base_inventory():
	var s := equipped(state(), 3)
	s.campaign = {"block": "source", "assets": {}}
	s.industry.players.alice.current_block = "source"
	s.industry.players.alice.backpack.items.wood = 8
	var portable := Transfer.split(s, "alice", s.industry.players.alice, {}, {}).portable as Dictionary
	var target := state()
	target.campaign = {"block": "destination", "assets": {}}
	var result := Transfer.merge(target, portable)
	assert_eq(result.target_state.industry.players.alice.backpack, s.industry.players.alice.backpack)
	assert_eq(result.target_state.industry.players.alice.current_block, "destination")

func test_equipment_hotkeys_and_backpack_do_not_clear_held_movement():
	var rig := Controller.new()
	add_child_autofree(rig)
	rig.set_physics_process(false)
	rig.state.set_available(true)
	for key in [KEY_W, KEY_SPACE]:
		var event := InputEventKey.new()
		event.physical_keycode = key
		event.pressed = true
		rig._input(event)
	for key in [KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_B]:
		var event := InputEventKey.new()
		event.physical_keycode = key
		event.pressed = true
		rig._input(event)
		assert_eq(rig.sample_input().direction, Vector2(0, -1))
		assert_true(rig.sample_input().jump)
		assert_eq(rig.state.mode, rig.ModeState.Mode.ACTION)
	assert_true(rig.backpack_hud.panel.visible)
	assert_eq(rig.queued_slot, 9)
	for button in rig.backpack_hud.slots: assert_eq(button.focus_mode, Control.FOCUS_NONE)

## A pickaxe has to be able to reach the ground it is swinging at. This is the regression that
## made mining impossible in a real session while every unit test still passed: the sweep found
## fifteen metres, `resolve_melee` then asked `clear_line` whether the segment from the eye to
## each block's *centre* was unobstructed, and that segment always crosses the block's own near
## face first. Comparing whole cells afterwards was wrong a second time, because a face belongs
## to both blocks that meet there and `floori` of it names the one above.
func test_a_swing_strike_reaches_the_metre_it_stands_on():
	var metre := Vector3i(2689, 4, 126)
	var front = MeleeExecutor
	# The centre of the metre, which is what the ray is aimed at.
	assert_true(front.strike_reaches(metre, Vector3(2689.5, 4.5, 126.5)), "the centre is inside")
	# The top face, shared with the block above: exactly what a crosshair on a surface returns.
	assert_true(front.strike_reaches(metre, Vector3(2689.5, 5.0, 126.5)), "the top face is the metre's own surface")
	assert_true(front.strike_reaches(metre, Vector3(2689.0, 4.0, 126.0)), "a corner is shared too")
	# A neighbouring metre is not: a wall between the player and the block is a real obstruction.
	assert_false(front.strike_reaches(metre, Vector3(2689.5, 5.5, 126.5)), "the block above is not this metre")
	assert_false(front.strike_reaches(metre, Vector3(2690.5, 4.5, 126.5)), "the block beside is not this metre")
	assert_false(front.strike_reaches(metre, Vector3(2689.5, 3.4, 126.5)), "the block below is not this metre")

## The routing half of the same bug: `resolve_melee` must ask the metre-aware test about a voxel
## candidate, not the building-aware one. The stub sweep is used because a real one needs a
## physics world, and the point here is which predicate the voxel branch consults: with the old
## wiring every metre was judged by `clear_line`, whose answer for a block's own face is "blocked".
func test_voxel_candidates_are_judged_by_the_metre_test():
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	var session := LocalSession.new()
	add_child_autofree(session)
	var block := FlatSamples.new()
	session.surface = GroundSurface.new(block, {Vector3i(60, 2, 60): true})
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.samples = block
	authority.committed = state()
	authority.committed.industry.defense.status = "ready"
	var executor := RoutingExecutor.new()
	executor.authority = authority
	var from := Vector3(60.5, 3.6, 60.5)
	var aim := Vector3(61.5, 3.0, 60.5)
	var hits := executor.resolve_melee("alice", from, aim, "pickaxe")
	assert_gt(hits.size(), 0, "a reachable metre must survive the filters")
	assert_true(executor.asked_metre, "a voxel candidate is judged by clear_to_metre")
	assert_false(executor.asked_line, "a voxel candidate is never judged by clear_line")
	assert_true(hits[0].has("metre"), "the hit carries the metre it broke")
	assert_eq(hits[0].metre, Vector3i(60, 2, 60))