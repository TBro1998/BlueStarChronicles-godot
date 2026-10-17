extends GutTest
const Equipment = preload("res://scripts/player/equipment.gd")
const Reducer = preload("res://scripts/simulation/industry_authority.gd")
const Construction = preload("res://scripts/simulation/construction_authority.gd")
const Controller = preload("res://scripts/player/top_down_controller.gd")
const Chibi = preload("res://scripts/art/chibi_player.gd")

class LocalSession extends LifecycleSession:
	var requests_sent: Array = []
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass
	func request_industry(action: String, building: String = "", _resident: String = "", enabled: bool = true, _aim: Vector3 = Vector3.ZERO, target: String = "", _slot: int = -1) -> void:
		requests_sent.append([action, building, target, enabled])

class WorkshopExecutor extends "res://scripts/simulation/industry_executor.gd":
	var unobstructed := true
	func clear_line(_from: Vector3, _to: Vector3, _target_building: String = "") -> bool: return unobstructed

func test_executor_checks_live_position_owner_range_and_obstructions():
	var session := LocalSession.new()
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
	var executor := WorkshopExecutor.new()
	executor.authority = authority
	actor.position = Vector3(20, 1, 24)
	assert_eq(executor.workshop_error("alice", "workshop"), "")
	executor.unobstructed = false
	assert_eq(executor.workshop_error("alice", "workshop"), "shot_blocked")
	executor.unobstructed = true
	actor.position.z = 28.01
	assert_eq(executor.workshop_error("alice", "workshop"), "workshop_out_of_range")
	actor.position.z = 28
	assert_eq(executor.workshop_error("alice", "workshop"), "")
	authority.committed.construction.buildings.workshop.owner = "bob"
	assert_eq(executor.workshop_error("alice", "workshop"), "equipment_workshop_required")
	assert_eq(executor.workshop_error("offline-player", "workshop"), "player_dead")

func state() -> Dictionary:
	return {"inventory": {"scrap": 0}, "resources": {"scrap": 0},
		"campaign": {"block": "home", "assets": {"alice": {"status": "active", "kind": "ship", "inventory": {"scrap": 100}}}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000, "world": {}, "layout": {"source": [3, 3], "depot": [6, 6]}},
		"construction": {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {"workshop": {"type": Equipment.WORKSHOP, "owner": "alice", "status": "completed", "cell": [10, 10], "height": 0, "rotation": 0}}},
		"industry": {"schema": 1, "revision": 0, "order": {}, "defense": {"status": "ready"}, "players": {"alice": {"life": "alive", "health": 100, "current_block": "home", "ship_block": "home", "ship_status": "active"}}}}

func command(s: Dictionary, action: String, part := "", enabled := true, extra: Dictionary = {}) -> Dictionary:
	var cmd := {"type": "field_industry_" + action, "actor": "alice", "target": part, "enabled": enabled,
		"building": "workshop", "now": 20, "generation": "g", "writer": "w", "industry_revision": s.industry.revision}
	cmd.merge(extra, true)
	return Reducer.apply(s, cmd)

func wear(s: Dictionary, part: String) -> Dictionary:
	if part in Equipment.ATTACHMENTS and not Equipment.wearing(s.industry.players.alice, "torso"):
		s = wear(s, "torso")
	if not Equipment.owned(s.industry.players.alice, part): s = command(s, "craft_armor", part).state
	return command(s, "wear_armor", part).state

func test_torso_is_required_for_every_attachment_and_cannot_be_removed_under_them():
	var s := state()
	for part in Equipment.ARMOR_ORDER: s = command(s, "craft_armor", part).state
	for part in Equipment.ATTACHMENTS:
		var before := s.duplicate(true)
		assert_eq(command(s, "wear_armor", part).error, "torso_required")
		assert_eq(s, before, "Rejected installation must not mutate the profile or stock")
	s = command(s, "wear_armor", "torso").state
	assert_false(Equipment.humanoid_complete(s.industry.players.alice))
	for part in Equipment.ATTACHMENTS:
		s = command(s, "wear_armor", part).state
		assert_eq(command(s, "wear_armor", "torso", false).error, "torso_has_attachments")
	assert_true(Equipment.humanoid_complete(s.industry.players.alice), "Shield is independent, not a body segment")
	for part in Equipment.ATTACHMENTS:
		s = command(s, "wear_armor", part, false).state
		assert_false(Equipment.humanoid_complete(s.industry.players.alice))
	s = command(s, "wear_armor", "torso", false).state
	assert_eq(Equipment.max_health(s.industry.players.alice), 100)
	assert_eq(s.industry.players.alice.health, 100)

func test_left_and_right_limbs_have_independent_costs_and_additive_effects():
	var s := wear(state(), "torso")
	s = wear(s, "left_hand")
	assert_eq(Equipment.attack_damage(s.industry.players.alice, ""), 15)
	assert_false(Equipment.owned(s.industry.players.alice, "right_hand"))
	s = wear(s, "right_hand")
	assert_eq(Equipment.attack_damage(s.industry.players.alice, "gun"), 35)
	s = command(s, "wear_armor", "left_hand", false).state
	assert_eq(Equipment.attack_damage(s.industry.players.alice, "gun"), 30)
	assert_true(Equipment.wearing(s.industry.players.alice, "right_hand"))
	s = wear(s, "right_foot")
	assert_eq(Equipment.feet_count(s.industry.players.alice), 1)
	assert_eq(Equipment.move_speed(1, false), 5.25)
	assert_eq(Equipment.move_speed(1, true), 5.25, "One foot cannot sprint")
	s = wear(s, "left_foot")
	assert_eq(Equipment.feet_count(s.industry.players.alice), 2)
	assert_eq(Equipment.move_speed(2, false), 6.0)
	assert_eq(Equipment.move_speed(2, true), 9.0)
	assert_eq(s.campaign.assets.alice.inventory.scrap, 86, "Torso 6 + four individual limbs at 2 each")
	s = command(s, "wear_armor", "right_foot", false).state
	assert_eq(Equipment.feet_count(s.industry.players.alice), 1)
	assert_true(Equipment.wearing(s.industry.players.alice, "left_foot"))

func test_legacy_pairs_split_without_duplicate_charges_or_orphan_bonuses():
	var s := state()
	var p: Dictionary = s.industry.players.alice
	p.armor_owned = {"hands": true, "feet": true, "head": true}
	p.armor = p.armor_owned.duplicate()
	assert_true(Equipment.owned(p, "left_hand"))
	assert_true(Equipment.owned(p, "right_foot"))
	assert_eq(Equipment.feet_count(p), 0, "Legacy attachments without torso have no active effects")
	assert_eq(Equipment.max_distance(p), 100.0)
	assert_eq(command(s, "craft_armor", "left_hand").error, "armor_already_owned")
	s = wear(s, "torso")
	assert_eq(s.campaign.assets.alice.inventory.scrap, 94)
	for part in Equipment.ATTACHMENTS:
		assert_true(Equipment.owned(s.industry.players.alice, part))
		assert_false(Equipment.wearing(s.industry.players.alice, part))
		s = command(s, "wear_armor", part).state
	assert_true(Equipment.humanoid_complete(s.industry.players.alice))
	assert_false(s.industry.players.alice.armor.has("hands"))
	assert_false(s.industry.players.alice.armor_owned.has("feet"))
	# Already valid legacy builds continue to have both feet and both hands.
	p = {"armor_owned": {"torso": true, "hands": true, "feet": true}, "armor": {"torso": true, "hands": true, "feet": true}}
	Equipment.ensure_armor(p)
	assert_eq(Equipment.feet_count(p), 2)
	assert_eq(Equipment.attack_damage(p, ""), 20)
	p.armor.left_hand = false
	assert_eq(Equipment.attack_damage(p, ""), 15)

func test_ui_shows_dependency_and_unlocks_only_after_torso_is_installed():
	var s := state()
	for part in Equipment.ARMOR_ORDER: s = command(s, "craft_armor", part).state
	var slots := preload("res://scripts/player/armor_slots.gd").new()
	add_child_autofree(slots)
	slots.refresh(s.industry.players.alice, false)
	assert_eq(slots.buttons.size(), 7)
	assert_false(slots.buttons.torso.disabled)
	for part in Equipment.ATTACHMENTS:
		assert_true(slots.buttons[part].disabled)
		assert_string_contains(slots.buttons[part].text, "需先安装躯体")
	assert_false(slots.buttons.shield.disabled)
	s = command(s, "wear_armor", "torso").state
	slots.refresh(s.industry.players.alice, false)
	for part in Equipment.ATTACHMENTS: assert_false(slots.buttons[part].disabled)
	s = command(s, "wear_armor", "left_hand").state
	slots.refresh(s.industry.players.alice, false)
	assert_true(slots.buttons.torso.disabled)
	assert_string_contains(slots.buttons.torso.text, "先卸下头部和四肢")

func test_old_profiles_are_unarmored_and_unowned_flags_cannot_grant_bonuses():
	var profile := {"health": 100, "armor": {"head": true, "torso": true, "hands": true, "feet": true, "shield": true}, "shield_charge": 100}
	assert_eq(Equipment.max_health(profile), 100)
	assert_eq(Equipment.max_distance(profile), 100.0)
	assert_eq(Equipment.attack_damage(profile, ""), 10)
	assert_eq(Equipment.shield_points(profile), 0)
	assert_eq(Equipment.feet_count(profile), 0)
	assert_eq(Equipment.move_speed(0, false), 4.5)
	assert_eq(Equipment.move_speed(0, true), 4.5)
	assert_eq(ArenaActor.SPEED, 4.5)

func test_craft_seven_parts_once_and_equip_independently_of_weapons():
	var s := state()
	for part in Equipment.ARMOR_ORDER:
		s = wear(s, part)
		assert_true(Equipment.wearing(s.industry.players.alice, part))
		assert_eq(command(s, "craft_armor", part).error, "armor_already_owned")
	var p: Dictionary = s.industry.players.alice
	assert_eq(s.campaign.assets.alice.inventory.scrap, 76)
	assert_eq(s.industry.armor_scrap_spent, 24)
	assert_eq(p.health, 200)
	assert_eq(Equipment.max_distance(p), 200.0)
	assert_eq(Equipment.shield_points(p), 100)
	assert_eq(Equipment.equipped(Equipment.backpack(p)), "")
	assert_eq(Equipment.occupied(Equipment.backpack(p)), 4)

func test_crafting_rejects_wrong_owner_unfinished_wrong_type_missing_stock_and_stale_revision_atomically():
	for mutation in ["owner", "status", "type", "stock", "revision", "dead", "missing"]:
		var s := state()
		var expected := "equipment_workshop_required"
		match mutation:
			"owner": s.construction.buildings.workshop.owner = "bob"
			"status": s.construction.buildings.workshop.status = "constructing"
			"type": s.construction.buildings.workshop.type = "scrap_store"
			"missing": s.construction.buildings.clear()
			"stock":
				s.campaign.assets.alice.inventory.scrap = 3
				expected = "armor_materials_required"
			"revision": expected = "industry_revision_conflict"
			"dead":
				s.industry.players.alice.life = "downed"
				s.industry.players.alice.health = 0
				expected = "player_incapacitated"
		var before := s.duplicate(true)
		assert_eq(command(s, "craft_armor", "head", true, {"industry_revision": 99} if mutation == "revision" else {}).error, expected)
		assert_eq(s, before)
	assert_eq(command(state(), "wear_armor", "head").error, "armor_not_owned")
	assert_eq(command(state(), "craft_armor", "unknown").error, "invalid_armor")

func test_torso_preserves_health_fraction_and_never_heals_by_toggle():
	var s := wear(state(), "torso")
	s.industry.players.alice.health = 151
	for i in 3:
		s = command(s, "wear_armor", "torso", false).state
		assert_eq(s.industry.players.alice.health, 75)
		s = command(s, "wear_armor", "torso").state
		assert_eq(s.industry.players.alice.health, 150)
	s.industry.players.alice.health = 1
	assert_eq(command(s, "wear_armor", "torso", false).error, "armor_low_health")

func test_shield_absorbs_then_overflows_and_re_equipping_cannot_refill():
	var s := wear(state(), "shield")
	var reducer := Reducer.new()
	var p: Dictionary = s.industry.players.alice
	reducer.damage(p, 35)
	assert_eq(p.health, 100)
	assert_eq(p.shield_charge, 65)
	s = command(s, "wear_armor", "shield", false).state
	s = command(s, "wear_armor", "shield").state
	p = s.industry.players.alice
	assert_eq(p.shield_charge, 65)
	reducer.damage(p, 80)
	assert_eq(p.shield_charge, 0)
	assert_eq(p.health, 85)
	s = command(s, "charge_shield", "shield").state
	assert_eq(s.industry.players.alice.shield_charge, 100)
	assert_eq(s.campaign.assets.alice.inventory.scrap, 92)
	assert_eq(command(s, "charge_shield", "shield").error, "shield_full")
	s = command(s, "wear_armor", "shield", false).state
	p = s.industry.players.alice
	reducer.damage(p, 100)
	assert_eq(p.health, 0)
	assert_eq(p.life, "downed")
	assert_eq(p.shield_charge, 100, "Unequipped shield provides no protection")

func test_gloves_boost_fists_tools_gun_and_damage_to_shielded_players():
	var s := wear(wear(state(), "left_hand"), "right_hand")
	for item in Equipment.ITEMS:
		assert_eq(Equipment.attack_damage(s.industry.players.alice, item), int(Equipment.ITEMS[item].damage) + 10)
	s.industry.defense = {"status": "active", "health": 100, "base": "alice"}
	s = command(s, "melee", "", true, {"melee_targets": [{"kind": "enemy", "id": ""}]}).state
	assert_eq(s.industry.defense.health, 80)
	s.industry.players.alice.backpack.slots[0] = "gun"
	s = command(s, "shoot", "", true, {"now": 22}).state
	assert_eq(s.industry.defense.health, 45)
	s.industry.players.bob = {"life": "alive", "health": 100, "armor_owned": {"shield": true}, "armor": {"shield": true}, "shield_charge": 20}
	s = command(s, "attack_player", "bob", true, {"now": 24}).state
	assert_eq(s.industry.players.bob.shield_charge, 0)
	assert_eq(s.industry.players.bob.health, 85)

func test_healing_and_respawn_respect_torso_maximum_without_free_shield_charge():
	var s := wear(wear(state(), "torso"), "shield")
	s.industry.players.alice.health = 160
	s.industry.players.alice.shield_charge = 7
	s.industry.players.alice.items = {"medicine": 2}
	s = command(s, "heal", "alice").state
	assert_eq(s.industry.players.alice.health, 200)
	assert_eq(command(s, "heal", "alice").error, "medical_full_health")
	s.industry.players.alice.life = "dead"
	s.industry.players.alice.health = 0
	s = command(s, "respawn").state
	assert_eq(s.industry.players.alice.health, 200)
	assert_eq(s.industry.players.alice.shield_charge, 7)

func test_armor_profile_survives_json_and_cross_block_transfer():
	var s := wear(wear(wear(state(), "left_foot"), "right_foot"), "head")
	var transfer = preload("res://scripts/network/player_transfer.gd")
	var portable: Dictionary = transfer.split(s, "alice", s.industry.players.alice, {}, {}).portable
	portable = JSON.parse_string(JSON.stringify(portable))
	var destination := state()
	destination.campaign.block = "elsewhere"
	var p: Dictionary = transfer.merge(destination, portable).target_state.industry.players.alice
	assert_true(Equipment.wearing(p, "left_foot"))
	assert_true(Equipment.wearing(p, "right_foot"))
	assert_eq(Equipment.max_distance(p), 200.0)
	assert_eq(p.current_block, "elsewhere")

func test_boom_clamps_to_equipped_head_and_returns_to_the_short_lens_after_removal():
	var session := LocalSession.new()
	add_child_autofree(session)
	session.own_id = "alice"
	session.resident_view = state()
	var rig := Controller.new()
	add_child_autofree(rig)
	rig.set_physics_process(false)
	rig.session = session
	rig.view.set_view(preload("res://scripts/player/view_mode.gd").View.THIRD)
	rig.zoom(1000)
	assert_eq(rig.view.distance, Equipment.BASE_BOOM)
	session.resident_view = wear(state(), "head")
	rig.zoom(1000)
	assert_eq(rig.view.distance, Equipment.HEAD_BOOM)
	assert_gt(Equipment.CAMERA_FAR, rig.view.distance)
	session.resident_view = command(session.resident_view, "wear_armor", "head", false).state
	# Losing the head does not wait for a wheel event to pull the boom back in.
	rig._clamp_boom()
	assert_eq(rig.view.distance, Equipment.BASE_BOOM)
	rig.zoom(-1000)
	assert_eq(rig.view.distance, preload("res://scripts/player/view_mode.gd").THIRD_MIN_DISTANCE)

func test_shift_requires_boots_and_rollback_uses_server_owned_permission():
	var actor := ArenaActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	actor.controls.command_tick = 100
	actor.controls.direction = Vector2.RIGHT
	actor.controls.sprint = true
	actor._rollback_tick(0.01, 100, true)
	assert_eq(actor.velocity.x, 4.5)
	actor.set_loadout(wear(wear(state(), "left_foot"), "right_foot").industry.players.alice)
	actor._rollback_tick(0.01, 100, true)
	assert_eq(actor.velocity.x, 9.0)
	actor.controls.sprint = false
	actor._rollback_tick(0.01, 100, true)
	assert_eq(actor.velocity.x, 6.0)
	actor.committed_boots = 0
	actor._rollback_tick(0.01, 100, false)
	assert_eq(actor.velocity.x, 6.0, "Replay retains recorded gear, not a newer profile")
	actor._rollback_tick(0.01, 100, true)
	assert_eq(actor.velocity.x, 4.5)
	actor.combat_dead = true
	actor._rollback_tick(0.01, 100, true)
	assert_eq(actor.velocity.x, 0.0)

func test_shift_clears_when_focus_or_mode_changes_and_diagonal_is_normalized():
	var modes := preload("res://scripts/player/play_mode_state.gd").new()
	modes.set_available(true)
	for key in [KEY_W, KEY_D, KEY_SHIFT]: modes.key_event(key, true)
	assert_true(modes.movement(0).sprint)
	assert_almost_eq(modes.movement(0).direction.length(), 1.0, 0.001)
	modes.set_focused(false)
	assert_false(modes.movement(0).sprint)
	modes.set_focused(true)
	modes.key_event(KEY_SHIFT, false)
	modes.key_event(KEY_SHIFT, true)
	modes.set_mode(modes.Mode.BUILD)
	assert_false(modes.movement(0).sprint)

func test_workshop_construction_and_art_keep_shared_collision():
	var s := state()
	var plan := {"type": "field_build_plan", "actor": "alice", "building": "new_workshop", "building_type": Equipment.WORKSHOP, "cell": [20, 20], "rotation": 1, "height": 0, "now": 20, "generation": "g", "writer": "w", "build_revision": 0}
	s = Construction.apply(s, plan).state
	assert_eq(s.construction.buildings.new_workshop.type, Equipment.WORKSHOP)
	assert_eq(s.campaign.assets.alice.inventory.scrap, 96)
	for i in 5:
		s = Construction.apply(s, {"type": "field_build_step", "actor": "alice", "building": "new_workshop", "now": 22 + i * 2, "generation": "g", "writer": "w", "build_revision": s.construction.revision}).state
	assert_eq(s.construction.buildings.new_workshop.status, "completed")
	var site := ConstructionSite.new()
	add_child_autofree(site)
	site.install(s.construction, Vector2.ZERO)
	assert_not_null(site.bodies.new_workshop.get_node("BuildingArt/EquipmentWorkshopArt"))
	# One 2x2m cell regardless of rotation (2026-10-17 placement decision).
	assert_eq(site.bodies.new_workshop.get_child(0).shape.size, Vector3(2, 2, 2))
	assert_eq(site.bodies.new_workshop.find_children("*", "CollisionShape3D", true, false).size(), 1)

func test_plush_core_assembles_progressively_and_only_becomes_human_when_complete():
	var model := Chibi.new()
	add_child_autofree(model)
	for part in model.parts: assert_false(model.parts[part].visible)
	assert_true(model.plush.visible)
	assert_false(model.human_head.visible)
	var s := state()
	for part in Equipment.ARMOR_ORDER:
		s = wear(s, part)
		model.set_loadout(s.industry.players.alice)
		var complete := Equipment.humanoid_complete(s.industry.players.alice)
		assert_eq(model.human_head.visible, complete)
		assert_eq(model.plush.visible, not complete)
		for slot in Equipment.ARMOR_ORDER:
			assert_eq(model.parts[slot].visible, Equipment.wearing(s.industry.players.alice, slot))
	for part in model.parts: assert_true(model.parts[part].visible)
	assert_true(model.right_hand.get_node("Glove").visible)
	assert_true(model.legs[0].get_node("Boot").visible)
	assert_true(model.shield.visible)
	s.industry.players.alice.shield_charge = 0
	model.set_loadout(s.industry.players.alice)
	assert_false(model.shield.visible)
	assert_eq(model.find_children("*", "CollisionObject3D", true, false).size(), 0)
	var tool := Node3D.new()
	tool.name = "HeldEquipment"
	model.tool_mount.add_child(tool)
	s = command(s, "wear_armor", "right_hand", false).state
	model.set_loadout(s.industry.players.alice)
	assert_false(model.right_hand.visible)
	assert_true(model.left_hand.visible)
	assert_true(model.plush.visible)
	assert_false(model.human_head.visible)
	assert_true(tool.is_visible_in_tree(), "A missing arm does not hide the existing tool system")

func test_equipment_ui_dispatches_requests_and_disables_unavailable_operations():
	var session := LocalSession.new()
	add_child_autofree(session)
	session.own_id = "alice"
	var actor := BlockActor.new()
	actor.setup(1, 0, false)
	add_child_autofree(actor)
	actor.position = Vector3(20, 1, 24)
	session.actor_ids = ["alice"]
	session.actors.append(actor)
	var panel := preload("res://scripts/player/workshop_panel.gd").new()
	panel.session = session
	add_child_autofree(panel)
	var s := state()
	s.inventory = s.campaign.assets.alice.inventory.duplicate()
	panel.refresh(s, true)
	assert_false(panel.buttons.head.disabled)
	panel.buttons.head.pressed.emit()
	assert_eq(session.requests_sent, [["craft_armor", "workshop", "head", true]])
	actor.position = Vector3.ZERO
	panel.refresh(s, true)
	assert_true(panel.buttons.head.disabled)
	assert_string_contains(panel.hint.text, "8m")
	var slots := preload("res://scripts/player/armor_slots.gd").new()
	add_child_autofree(slots)
	slots.refresh({}, false)
	assert_true(slots.buttons.head.disabled)
	var requests: Array = []
	slots.wear_requested.connect(func(part, enabled): requests.append([part, enabled]))
	s = wear(s, "head")
	slots.refresh(s.industry.players.alice, false)
	slots.buttons.head.pressed.emit()
	assert_eq(requests, [["head", false]])
	slots.refresh(s.industry.players.alice, true)
	assert_true(slots.buttons.head.disabled)
