extends GutTest

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

class ProgressProbe extends FieldAuthority:
	var sent: Dictionary = {}
	func _construction_commit(_action: String, payload: Dictionary) -> Dictionary:
		sent = payload
		return {"error": "construction_not_due"}

func test_progress_normalizes_json_revision_to_integer() -> void:
	var authority := ProgressProbe.new()
	add_child_autofree(authority)
	authority.committed = {"construction": {"revision": 1.0}}
	await authority._step_construction("one")
	assert_eq(typeof(authority.sent.build_revision), TYPE_INT, "Godot construction intents normalize persisted JSON revisions")
	assert_false(authority.busy)

func test_terrain_collision_uses_parent_identity() -> void:
	var root := Node3D.new()
	root.name = "AuthoritativeGround"
	add_child_autofree(root)
	var patch := StaticBody3D.new()
	root.add_child(patch)
	var authority := FieldAuthority.new()
	add_child_autofree(authority)
	assert_true(authority._is_ground(patch))
	assert_false(authority._is_ground(authority))

func test_construction_collision_footprint_and_restore() -> void:
	var site := ConstructionSite.new()
	add_child_autofree(site)
	var building := {"type": "scrap_store", "cell": [10, 10], "rotation": 0, "height": 3.0, "status": "constructing", "progress": 0, "cost": 4}
	var state := {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {"one": building}}
	site.install(state, Vector2(100, 200))
	assert_eq(site.bodies.size(), 1)
	var body: StaticBody3D = site.bodies.one
	assert_eq(body.position, Vector3(120, 4, 220))
	assert_eq((body.get_child(0).shape as BoxShape3D).size, Vector3(2, 2, 2), "single 2x2m cell footprint")
	assert_true(ConstructionSite.contains_point(building, Vector2(21, 19)))
	assert_false(ConstructionSite.contains_point(building, Vector2(23, 20)))
	var original_mesh := (body.get_child(1) as MeshInstance3D).mesh
	assert_eq(body.get_node("BuildingArt").position.y, -1.0, "model origin aligns with authority ground")
	var original_caption: String = body.get_node("Caption").text
	site.refresh(state)
	assert_same((body.get_child(1) as MeshInstance3D).mesh, original_mesh, "unchanged 5Hz views reuse render resources")
	assert_eq(body.get_node("Caption").text, original_caption)
	var progress := state.duplicate(true)
	progress.buildings.one.progress = 3
	site.refresh(progress)
	assert_string_contains(body.get_node("Caption").text, "3/5")
	assert_true(body.get_node("AssemblyArm").visible)
	var complete := state.duplicate(true)
	complete.revision = 6
	complete.buildings.one.status = "completed"
	site.refresh(complete)
	assert_same(site.bodies.one, body, "completion never replaces collision/prediction geometry")
	assert_same((body.get_child(1) as MeshInstance3D).mesh, preload("res://scripts/art/batch_01.gd").mesh("scrap_store"), "completed stage uses cached art")
	assert_null((body.get_child(1) as MeshInstance3D).material_override, "retain imported multi-material palette")
	assert_true(body.get_node("BuildingArt/ProcessingStation").visible)
	assert_false(body.get_node("BuildingArt/ConstructionProps").visible)
	assert_eq(body.get_node("Caption").text, "废料仓台 · 已完成")
	assert_false(body.get_node("AssemblyArm").visible)
	var cancelled := complete.duplicate(true)
	cancelled.collision_revision = 2
	cancelled.buildings.one.status = "cancelled"
	site.refresh(cancelled)
	assert_eq(site.bodies.size(), 1, "unreliable view cannot remove collision outside baseline")
	site.install(cancelled, Vector2(100, 200))
	assert_eq(site.bodies.size(), 0)
	state.buildings.one.rotation = 1
	site.restore({"state": state, "origin": [100, 200]})
	assert_eq((site.bodies.one.get_child(0).shape as BoxShape3D).size, Vector3(2, 2, 2), "rotation only turns the art")
	assert_true(ConstructionSite.contains_point(state.buildings.one, Vector2(21, 19)))
	assert_eq(site.snapshot().state, state)
	await get_tree().process_frame

class FlatSamples extends WorldSamples:
	var wet := false
	func _init() -> void: extent_m = Vector2(128, 128)
	func ground_at(_x: float, _z: float) -> float: return 0.0
	func height_at(_x: float, _z: float) -> float: return 0.0
	func class_at(_x: float, _z: float) -> int: return 30
	func water_column_at(_x: float, _z: float) -> Vector3: return Vector3(-1 if wet else 100, 0, 0)

class QuietActor extends BlockActor:
	func _ready() -> void: pass

func test_authority_rejects_water_people_and_severed_routes() -> void:
	var session := LocalSession.new()
	add_child_autofree(session)
	var samples := FlatSamples.new()
	var ground := GeographicTerrain.new()
	assert_eq(ground.configure(samples), OK)
	session.add_child(ground.create_server_collision())
	var actor := QuietActor.new()
	actor.position = Vector3(64, 1, 64)
	session.add_child(actor)
	session.actors.append(actor)
	session.actor_ids.append("owner")
	var authority := FieldAuthority.new()
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	assert_true(authority.nav.configure(samples, ground, Vector2(64, 64)))
	authority.simulation = FieldSimulation.new()
	authority.simulation.terrain_navigation = authority.nav
	add_child_autofree(authority)
	authority.add_child(authority.simulation)
	authority.set_physics_process(false)
	var unit := authority.simulation.spawn(Vector2i(16, 16), 0, "worker")
	var task := {"actor": "owner", "cell": [20, 20], "rotation": 0, "building": "one"}
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(authority._validate_build(task), "")
	samples.wet = true
	assert_eq(authority._validate_build(task), "build_wet_or_steep")
	samples.wet = false
	actor.position = Vector3(72, 1, 72)
	assert_eq(authority._validate_build(task), "build_actor_occupied")
	actor.position = Vector3(64, 1, 64)
	unit.cell_position = Vector2(20, 20)
	assert_eq(authority._validate_build(task), "build_resident_occupied")
	unit.cell_position = Vector2(16, 16)
	authority.nav.depot = Vector2i(28, 16)
	# A corridor between two walls with a single five-cell gap at row 20. One
	# 2x2m plan in that gap is the only thing that can sever it, so the rejection
	# is about the severed route and not about the terrain already being blocked.
	for y in 33:
		for x in [16, 24]:
			if y != 20: authority.terrain_solids.append(Vector2i(x, y))
	assert_eq(authority._validate_build(task), "build_blocks_route")
	assert_false(authority.nav.grid.is_point_solid(Vector2i(20, 20)), "rejected plan must restore the original grid")

func test_real_character_sweep_hits_scaffold_and_cancel_releases_it() -> void:
	var site := ConstructionSite.new()
	add_child_autofree(site)
	var data := {"schema": 1, "revision": 1, "collision_revision": 1,
		"buildings": {"one": {"cell": [10, 10], "rotation": 0, "height": 0, "status": "constructing"}}}
	site.install(data, Vector2.ZERO)
	var player := CharacterBody3D.new()
	player.collision_layer = 2
	player.collision_mask = 1
	var collision := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.4
	capsule.height = 1.8
	collision.shape = capsule
	player.add_child(collision)
	player.position = Vector3(20, 1, 16)
	add_child_autofree(player)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var hit := player.move_and_collide(Vector3(0, 0, 6))
	assert_not_null(hit)
	assert_same(hit.get_collider(), site.bodies.one)
	assert_lt(player.position.z, 19.0)
	data.collision_revision = 2
	data.buildings.one.status = "cancelled"
	site.install(data, Vector2.ZERO)
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_null(player.move_and_collide(Vector3(0, 0, 6)))
	assert_gt(player.position.z, 24.0)

func test_building_navigation_blocks_and_invalidates_existing_path() -> void:
	var authority := FieldAuthority.new()
	var session := LocalSession.new()
	add_child_autofree(session)
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.grid.region = Rect2i(0, 0, 33, 33)
	authority.nav.grid.update()
	authority.terrain_solids = [Vector2i(2, 2)]
	authority.simulation = FieldSimulation.new()
	authority.simulation.terrain_navigation = authority.nav
	add_child_autofree(authority)
	authority.add_child(authority.simulation)
	var unit := authority.simulation.spawn(Vector2i(5, 5), 0, "builder-test")
	unit.path = [Vector2i(10, 10)]
	unit.destination = Vector2i(10, 10)
	authority.committed = {"construction": {"schema": 1, "revision": 1, "collision_revision": 1,
		"buildings": {"one": {"cell": [10, 10], "rotation": 0, "height": 0, "status": "constructing"}}}}
	authority.install_construction()
	assert_true(authority.nav.grid.is_point_solid(Vector2i(10, 10)))
	assert_true(authority.nav.grid.is_point_solid(Vector2i(2, 2)), "preserve base terrain obstacles")
	assert_true(unit.path.is_empty())
	assert_eq(unit.destination, Vector2i(-1, -1))
	authority.committed.construction.buildings.one.status = "cancelled"
	authority.committed.construction.collision_revision = 2
	authority.install_construction()
	assert_false(authority.nav.grid.is_point_solid(Vector2i(10, 10)))
	assert_true(authority.nav.grid.is_point_solid(Vector2i(2, 2)))
	await get_tree().process_frame

func test_single_cell_spacing_is_two_cells_and_rotation_keeps_one_footprint() -> void:
	var Rules = preload("res://scripts/simulation/construction_authority.gd")
	assert_true(Rules.separated(Vector2i(12, 12), Vector2i(14, 12)), "two cells apart is free")
	assert_false(Rules.separated(Vector2i(12, 12), Vector2i(13, 12)), "a neighbouring cell collides")
	assert_true(Rules.separated(Vector2i(12, 12), Vector2i(12, 15)), "diagonals are not neighbours")
	assert_true(Rules.separated(Vector2i(12, 12), Vector2i(15, 12), 2), "work sites keep two empty cells")
	assert_false(Rules.separated(Vector2i(12, 12), Vector2i(14, 12), 2))
	assert_eq(Rules.cell_of({"cell": [7, 9]}), Vector2i(7, 9))
	assert_eq(Rules.cell_of({}), Vector2i.ZERO)
	# 2x2m cells on a 2m grid: the half extent and the collider are rotation-free.
	assert_eq(ConstructionSite.half_size(0), Vector2(1, 1))
	assert_eq(ConstructionSite.half_size(1), Vector2(1, 1))

func test_turret_and_wall_are_single_cell_defenses_with_distinct_art() -> void:
	var site := ConstructionSite.new()
	add_child_autofree(site)
	var state := {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {
		"gun": {"type": "turret", "cell": [10, 10], "rotation": 0, "height": 0, "status": "completed", "progress": 5},
		"slab": {"type": "wall", "cell": [14, 10], "rotation": 1, "height": 0, "status": "completed", "progress": 5}}}
	site.install(state, Vector2.ZERO)
	assert_eq((site.bodies.gun.get_child(0).shape as BoxShape3D).size, Vector3(2, 2, 2))
	assert_eq(site.bodies.gun.get_node("Caption").text, "炮塔 · 已完成")
	assert_eq(site.bodies.slab.get_node("Caption").text, "围墙 · 已完成")
	assert_true(site.bodies.gun.get_node("TurretEmplacement").visible)
	var head := site.turret_head(site.bodies.gun)
	# The gun art is optional in a rules-only export; the pedestal always ships.
	if head != null:
		state.buildings.gun.status = "constructing"
		state.buildings.gun.progress = 2
		state.collision_revision = 1
		site.refresh(state)
		assert_false(site.bodies.gun.get_node("TurretEmplacement").visible, "no gun before completion")
		assert_string_contains(site.bodies.gun.get_node("Caption").text, "2/5")

func test_turret_volleys_settle_damage_once_per_listed_building() -> void:
	var Rules = preload("res://scripts/simulation/industry_authority.gd")
	var state := {"construction": {"buildings": {
			"gun": {"type": "turret", "status": "completed", "owner": "alice", "cell": [10, 10]},
			"slab": {"type": "wall", "status": "completed", "owner": "alice", "cell": [14, 10]}}},
		"industry": {"schema": 1, "revision": 0, "defense": {"status": "active", "health": 100, "cell": [12, 12], "steps": 0, "last_step": 0, "base": "alice"}, "players": {}},
		"field": {"online": true, "generation": "g", "writer": "w", "lease_until": 1000},
		"campaign": {"assets": {"alice": {"status": "active", "shield": 100, "health": 200, "inventory": {}}}}}
	var command := {"type": "field_industry_tick", "actor": "", "generation": "g", "writer": "w", "now": 10, "industry_revision": 0,
		"cell": [12, 12], "turrets": ["gun"]}
	var result: Dictionary = Rules.apply(state, command)
	assert_false(result.has("error"), str(result))
	assert_eq(result.state.industry.defense.health, 100 - Rules.TURRET_DAMAGE, "one volley per listed turret")
	var wall_only := state.duplicate(true)
	var wrong := command.duplicate(true)
	wrong.turrets = ["slab"]
	var rejected: Dictionary = Rules.apply(wall_only, wrong)
	assert_false(rejected.has("error"), str(rejected))
	assert_eq(rejected.state.industry.defense.health, 100, "a wall never deals damage")
	var too_many := command.duplicate(true)
	too_many.turrets = range(Rules.BLOCK_TURRET_LIMIT + 1)
	assert_eq(Rules.apply(state, too_many).get("error"), "invalid_targets")
	var unknown := command.duplicate(true)
	unknown.turrets = ["missing"]
	assert_eq(Rules.apply(state, unknown).get("error"), "turret_target_invalid")
