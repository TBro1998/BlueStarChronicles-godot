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
	assert_eq((body.get_child(0).shape as BoxShape3D).size, Vector3(4, 2, 2))
	assert_true(ConstructionSite.contains_point(building, Vector2(22, 20)))
	assert_false(ConstructionSite.contains_point(building, Vector2(20, 22)))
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
	assert_eq((site.bodies.one.get_child(0).shape as BoxShape3D).size, Vector3(2, 2, 4))
	assert_true(ConstructionSite.contains_point(state.buildings.one, Vector2(20, 22)))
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
	for y in 33:
		if y not in [19, 20, 21]: authority.terrain_solids.append(Vector2i(20, y))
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
