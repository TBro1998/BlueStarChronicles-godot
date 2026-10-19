extends GutTest
const Equipment = preload("res://scripts/player/equipment.gd")
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const VoxelBlockCatalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

class StashSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

class StashExecutor extends "res://scripts/simulation/industry_executor.gd":
	var unobstructed := true
	func clear_line(_from: Vector3, _to: Vector3, _target_building: String = "") -> bool: return unobstructed

func state() -> Dictionary:
	return {"inventory": {"scrap": 0}, "resources": {"scrap": 50, "ruins": {"ruin": 2}},
		"campaign": {"block": "here", "assets": {
			"alice": {"kind": "outpost", "building": "core", "status": "active", "health": 200, "shield": 100, "cell": [10, 10], "inventory": {"scrap": 3, "alloy": 2, "wheat": 0}},
			"bob": {"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": [20, 20], "inventory": {"scrap": 12, "alloy": 0}}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000, "world": {}, "layout": {"source": [3, 3], "depot": [6, 6]}},
		"construction": {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {
			"core": {"type": "outpost_core", "owner": "alice", "status": "completed", "cell": [10, 10], "height": 0, "rotation": 0},
			"store": {"type": "scrap_store", "owner": "alice", "status": "completed", "cell": [20, 10], "height": 0, "rotation": 0}}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {
			"alice": {"life": "alive", "health": 100, "backpack": {"schema": 1, "items": {"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1, "scrap": 9, "wood": 5}, "slots": ["", "pickaxe", "", "", "", "", "", "", "", ""], "selected": 1}},
			"bob": {"life": "alive", "health": 100}}}}

func stash(s: Dictionary, action: String, items: Dictionary, actor := "alice") -> Dictionary:
	return Reducer.apply(s, {"type": "field_industry_" + action, "actor": actor, "items": items,
		"now": 20, "generation": "g", "writer": "w", "industry_revision": s.industry.revision})

func pack(s: Dictionary) -> Dictionary:
	return s.industry.players.alice.backpack.items

func base(s: Dictionary, id := "alice") -> Dictionary:
	return s.campaign.assets[id].inventory

func test_deposit_and_withdraw_move_materials_atomically_and_record_the_ledger():
	var s: Dictionary = stash(state(), "deposit", {"scrap": 9, "wood": 5}).state
	assert_eq(pack(s).scrap, 0)
	assert_eq(pack(s).wood, 0)
	assert_eq(base(s).scrap, 12)
	assert_eq(base(s).wood, 5)
	assert_eq(s.industry.stash_deposited, {"scrap": 9, "wood": 5})
	assert_eq(s.industry.revision, 1)
	s = stash(s, "withdraw", {"alloy": 2, "scrap": 4}).state
	assert_eq(pack(s).alloy, 2, "Processed alloy is portable")
	assert_eq(pack(s).scrap, 4)
	assert_eq(base(s).alloy, 0)
	assert_eq(base(s).scrap, 8)
	assert_eq(s.industry.stash_withdrawn, {"alloy": 2, "scrap": 4})
	assert_eq(base(s, "bob"), state().campaign.assets.bob.inventory, "Another player's base is untouched")
	assert_eq(s.resources, state().resources)
	assert_eq(Equipment.title("alloy"), "加工材料")

func test_rejections_leave_state_unchanged():
	var cases := [
		["deposit", {"scrap": 10}, "alice", "stash_insufficient"],
		["withdraw", {"alloy": 3}, "alice", "stash_insufficient"],
		["deposit", {"medicine": 1}, "alice", "invalid_stash"],
		["deposit", {"axe": 1}, "alice", "invalid_stash"],
		["deposit", {"scrap": 0}, "alice", "invalid_stash"],
		["deposit", {"scrap": -1}, "alice", "invalid_stash"],
		["deposit", {"scrap": 1.5}, "alice", "invalid_stash"],
		["deposit", {"scrap": Equipment.STASH_LIMIT + 1}, "alice", "invalid_stash"],
		["deposit", {}, "alice", "invalid_stash"],
		["deposit", {"scrap": 1}, "carol", "asset_required"],
	]
	for case in cases:
		var s := state()
		var before := s.duplicate(true)
		assert_eq(stash(s, case[0], case[1], case[2]).get("error"), case[3], str(case))
		assert_eq(s, before)
	var malformed := state()
	assert_eq(Reducer.apply(malformed, {"type": "field_industry_deposit", "actor": "alice", "items": ["scrap"], "now": 20, "generation": "g", "writer": "w", "industry_revision": 0}).error, "invalid_stash")

func test_incapacitated_or_destroyed_base_cannot_stash():
	var s := state()
	s.industry.players.alice.life = "downed"
	s.industry.players.alice.health = 0
	assert_eq(stash(s, "deposit", {"scrap": 1}).error, "player_incapacitated")
	s = state()
	s.campaign.assets.alice.status = "destroyed"
	assert_eq(stash(s, "withdraw", {"scrap": 1}).error, "asset_required", "A lost base keeps its stock as a lost asset")

func test_withdrawal_respects_backpack_capacity():
	var s := state()
	base(s).wood = 10000
	assert_eq(stash(s, "withdraw", {"wood": 9900}).error, "backpack_full")
	var ok := stash(s, "withdraw", {"wood": 9000})
	assert_false(ok.has("error"), str(ok))

## Mining is per metre now. A dug block pays its own yield out of the block pool and writes
## itself to the ledger; the old per-building reserve is not consulted at all.
func test_pickaxe_mine_hit_records_dug_scrap():
	var s := state()
	# RUIN_REBAR: 2 scrap and 1 part.
	var result := Reducer.apply(s, {"type": "field_industry_melee", "actor": "alice",
		"melee_targets": [{"kind": "voxel", "id": "10:3:20", "block": VoxelBlockCatalog.RUIN_REBAR}],
		"now": 20, "generation": "g", "writer": "w", "industry_revision": 0})
	assert_eq(result.state.resources.scrap, 48)
	assert_eq(pack(result.state).scrap, 11)
	assert_eq(pack(result.state).parts, 1)
	assert_eq(result.state.industry.dug_scrap, 2)
	assert_true(result.state.resources.dug.has("10:3:20"))

func test_a_mined_metre_cannot_be_mined_twice():
	var s := state()
	var hit := {"kind": "voxel", "id": "10:3:20", "block": VoxelBlockCatalog.RUIN_REBAR}
	var once := Reducer.apply(s, {"type": "field_industry_melee", "actor": "alice", "melee_targets": [hit],
		"now": 20, "generation": "g", "writer": "w", "industry_revision": 0})
	assert_false(once.has("error"), str(once))
	assert_eq(Reducer.apply(once.state, {"type": "field_industry_melee", "actor": "alice", "melee_targets": [hit],
		"now": 21, "generation": "g", "writer": "w", "industry_revision": 1}).error, "block_already_mined")

## A tree is a harvest target with its own hit counter, so a pickaxe must not mine it for a
## second payout.
func test_a_pickaxe_cannot_mine_a_tree():
	var s := state()
	var result := Reducer.apply(s, {"type": "field_industry_melee", "actor": "alice",
		"melee_targets": [{"kind": "voxel", "id": "10:3:21", "block": VoxelBlockCatalog.TRUNK}],
		"now": 20, "generation": "g", "writer": "w", "industry_revision": 0})
	assert_eq(result.error, "block_not_diggable")

func test_stash_tab_reflects_confirmed_stock_and_deposits_everything():
	var hud: Control = preload("res://scripts/player/backpack_hud.gd").new()
	add_child_autofree(hud)
	var sent: Array = []
	hud.stash_requested.connect(func(action: String, items: Dictionary): sent.append([action, items]))
	var s := state()
	hud.refresh(s.industry.players.alice.backpack, false)
	hud.refresh_stash(base(s), true, false)
	assert_false(hud.deposit_all.disabled)
	assert_false(hud.stash_rows.scrap.deposit.disabled)
	assert_true(hud.stash_rows.wheat.deposit.disabled, "Nothing carried")
	assert_false(hud.stash_rows.alloy.withdraw.disabled)
	assert_true(hud.stash_rows.wood.withdraw.disabled, "Nothing stored")
	assert_string_contains(hud.stash_rows.scrap.label.text, "背包 9 · 据点 3")
	hud.deposit_all.pressed.emit()
	assert_eq(sent, [["deposit", {"scrap": 9, "wood": 5}]], "Tools never leave the backpack")
	hud.stash_rows.alloy.amount.value = 2
	hud.stash_rows.alloy.withdraw.pressed.emit()
	assert_eq(sent[1], ["withdraw", {"alloy": 2}])
	hud.refresh_stash(base(s), false, false)
	assert_true(hud.deposit_all.disabled)
	assert_true(hud.stash_rows.scrap.deposit.disabled)
	hud.refresh_stash(base(s), true, true)
	assert_true(hud.stash_rows.scrap.deposit.disabled, "Locked while a request is pending")

func executor() -> StashExecutor:
	var session := StashSession.new()
	add_child_autofree(session)
	var actor := BlockActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	session.actor_ids = ["alice"]
	session.actors.append(actor)
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	authority.session = session
	authority.committed = state()
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.origin = Vector2.ZERO
	var result := StashExecutor.new()
	result.authority = authority
	return result

func test_executor_requires_own_base_or_completed_store_within_reach():
	var e := executor()
	var actor: ArenaActor = e.authority.session.actors[0]
	# Core at (20, 0.9, 20); scrap store at (40, 1, 20). Reach is 8m from the chest.
	actor.position = Vector3(20, 0.6, 27.9)
	assert_eq(e.stash_error("alice"), "")
	actor.position = Vector3(20, 0.6, 28.1)
	assert_eq(e.stash_error("alice"), "stash_out_of_range")
	actor.position = Vector3(40, 0.7, 27.9)
	assert_eq(e.stash_error("alice"), "", "Own completed scrap store is a stash point")
	e.unobstructed = false
	assert_eq(e.stash_error("alice"), "stash_out_of_range", "Walls block reach")
	e.unobstructed = true
	e.authority.committed.construction.buildings.store.status = "constructing"
	assert_eq(e.stash_error("alice"), "stash_out_of_range", "Unfinished stores do not count")
	e.authority.committed.construction.buildings.store.status = "completed"
	e.authority.committed.construction.buildings.store.owner = "bob"
	assert_eq(e.stash_error("alice"), "stash_out_of_range", "Another player's store does not count")
	actor.position = Vector3(20, 0.6, 21)
	e.authority.committed.campaign.assets.alice.status = "destroyed"
	assert_eq(e.stash_error("alice"), "asset_required")
	assert_eq(e.stash_error("offline"), "player_dead")
