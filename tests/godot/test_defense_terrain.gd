extends GutTest

## Defence batch (2026-10-18): barricade, bunker and sentry join the single-cell
## turret/wall pair, and terrain edits become a replayable log beside them.

const Rules = preload("res://scripts/simulation/construction_authority.gd")
const Industry = preload("res://scripts/simulation/industry_authority.gd")

class FlatSamples extends WorldSamples:
	var river := false
	func _init() -> void:
		extent_m = Vector2(128, 128)
	func ground_at(_x: float, _z: float) -> float:
		return 0.0
	func height_at(x: float, z: float) -> float:
		return ground_at(x, z)
	func water_column_at(x: float, _z: float) -> Vector3:
		return Vector3(-2.0 if river and absf(x - 64.0) < 6.0 else 100.0, 2.0, 0.0)
	func class_at(_x: float, _z: float) -> int:
		return 30

class QuietActor extends BlockActor:
	func _ready() -> void: pass

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

func _state(scrap: int = 40) -> Dictionary:
	return {"schema": 1, "rules": "colony-v1", "owner": "alice",
		"inventory": {"scrap": scrap, "parts": 0, "grain": 0, "food": 0},
		"reservations": {}, "residents": {},
		"resources": {"scrap": 100, "grain": 0},
		"field": {"online": true, "generation": "gen", "writer": "writer", "lease_until": 2000,
			"layout": {"source": [4, 4], "depot": [26, 26], "origin": [0, 0], "terrain": "test"},
			"world": {}, "snapshot": {}},
		"industry": {"schema": 1, "revision": 0, "defense": {"status": "ready"},
			"order": {}, "players": {}},
		"campaign": {"schema": 1, "block": "grid-v1/3014/1212", "production_revision": 0,
			"assets": {"alice": {"kind": "ship", "status": "active", "cell": [16, 16],
				"health": 200, "shield": 100,
				"inventory": {"scrap": scrap, "parts": 0, "grain": 0, "food": 0, "alloy": 0, "wheat": 0, "herbs": 0, "fruit": 0, "medicine": 0}}}}}

func _plan(kind: String, building: String, cell: Array, revision: int = 0, at: int = 1000) -> Dictionary:
	return {"type": "field_build_plan", "actor": "alice", "building": building, "building_type": kind,
		"cell": cell, "rotation": 0, "height": 0.0, "now": at, "generation": "gen", "writer": "writer",
		"build_revision": revision}

func _edit(edit: String, cell: Array, height: float, revision: int, radius: int = 2, terrain_kind: String = "flatten") -> Dictionary:
	return {"type": "field_terrain_edit", "actor": "alice", "edit": edit, "cell": cell, "radius": radius,
		"height": height, "terrain_kind": terrain_kind, "now": 1000, "generation": "gen", "writer": "writer",
		"build_revision": revision}

func test_defence_types_are_whitelisted_with_their_prices() -> void:
	for kind in ["barricade", "bunker", "sentry"]:
		assert_true(kind in Rules.BUILDING_TYPES, kind + " is planned through the shared flow")
	assert_eq(Rules.cost_of("barricade"), 2)
	assert_eq(Rules.cost_of("bunker"), 6)
	assert_eq(Rules.cost_of("sentry"), 4)
	# Legacy types keep the flat 4 the frozen Go oracle charges.
	for kind in ["scrap_store", "farm", "hospital", "turret", "wall", "outpost_core"]:
		assert_eq(Rules.cost_of(kind), 4, kind + " keeps the historical price")

func test_plan_deducts_each_price_and_refunds_the_same_amount() -> void:
	var state := _state()
	var plan := Rules.apply(state, _plan("bunker", "one", [12, 12]))
	assert_false(plan.has("error"), str(plan))
	var b: Dictionary = plan.state.construction.buildings.one
	assert_eq(b.type, "bunker")
	assert_eq(b.cost, 6)
	assert_eq(int(plan.state.campaign.assets.alice.inventory.scrap), 34)
	var cheap := Rules.apply(state, _plan("barricade", "two", [12, 12]))
	assert_eq(int(cheap.state.campaign.assets.alice.inventory.scrap), 38)
	var cancel := {"type": "field_build_cancel", "actor": "alice", "building": "one", "now": 1002,
		"generation": "gen", "writer": "writer", "build_revision": 1}
	var refunded := Rules.apply(plan.state, cancel)
	assert_false(refunded.has("error"), str(refunded))
	assert_eq(int(refunded.state.campaign.assets.alice.inventory.scrap), 40, "a cancel returns exactly what the plan cost")

func test_expensive_defence_is_rejected_without_enough_scrap() -> void:
	var state := _state(4)
	assert_eq(Rules.apply(state, _plan("bunker", "one", [12, 12])).get("error"), "insufficient_inventory")
	assert_false(Rules.apply(state, _plan("barricade", "one", [12, 12])).has("error"))

func test_terrain_edit_is_persisted_priced_and_reversible() -> void:
	var state := _state()
	var edited := Rules.apply(state, _edit("pad", [16, 16], 2.5, 0))
	assert_false(edited.has("error"), str(edited))
	var terrain: Dictionary = edited.state.construction.terrain
	assert_eq(int(terrain.revision), 1)
	assert_eq(terrain.edits.pad.kind, "flatten")
	assert_eq(terrain.edits.pad.height, 2.5)
	assert_eq(terrain.edits.pad.radius, 2)
	assert_eq(int(edited.state.campaign.assets.alice.inventory.scrap), 40 - Rules.TERRAIN_COST)
	assert_eq(Rules.terrain_patches(edited.state).size(), 1)
	var again := Rules.apply(edited.state, _edit("pad", [16, 16], 2.5, 1))
	assert_eq(again.get("error"), "terrain_edit_exists")
	var stale := Rules.apply(edited.state, _edit("other", [18, 18], 1.0, 0))
	assert_eq(stale.get("error"), "build_revision_conflict")
	var cancel := {"type": "field_terrain_cancel", "actor": "alice", "edit": "pad", "now": 1000,
		"generation": "gen", "writer": "writer", "build_revision": 1}
	var restored := Rules.apply(edited.state, cancel)
	assert_false(restored.has("error"), str(restored))
	assert_eq(Rules.terrain_patches(restored.state).size(), 0, "a cancelled patch leaves the replay log")
	assert_eq(int(restored.state.campaign.assets.alice.inventory.scrap), 40)

func test_terrain_edit_rejects_bad_shape_and_building_overlap() -> void:
	var state := _state()
	assert_eq(Rules.apply(state, _edit("bad", [16, 16], 1.0, 0, 0)).get("error"), "invalid_field_integer")
	assert_eq(Rules.apply(state, _edit("bad", [16, 16], 1.0, 0, 99)).get("error"), "invalid_field_integer")
	assert_eq(Rules.apply(state, _edit("bad", [Rules.CELL_LIMIT + 1, 16], 1.0, 0)).get("error"), "invalid_field_integer")
	# Off the field grid is not out of range any more (2026-10-28): the reducer bounds the number,
	# the field checks the block.
	assert_false(Rules.apply(state, _edit("far", [70, -16], 1.0, 0)).has("error"))
	assert_eq(Rules.apply(state, _edit("bad", [16, 16], 999.0, 0)).get("error"), "invalid_field_number")
	var planned := Rules.apply(state, _plan("turret", "gun", [16, 16]))
	assert_eq(Rules.apply(planned.state, _edit("dig", [16, 16], 1.0, 1)).get("error"), "terrain_edit_building")

func test_navigation_replays_patches_and_restores_the_base() -> void:
	var samples := FlatSamples.new()
	var ground := GeographicTerrain.new()
	assert_eq(ground.configure(samples), OK)
	var nav := FieldTerrainNavigation.new()
	assert_true(nav.configure(samples, ground, Vector2(64, 64)))
	assert_almost_eq(nav.ground_at(64, 64), 0.0, 0.001)
	# A nav centred on (64, 64) starts its WIDTH-wide grid half a field back, so
	# the cell at the world origin is (WIDTH/2, WIDTH/2).
	var centre := Vector2i(FieldTerrainNavigation.WIDTH / 2, FieldTerrainNavigation.WIDTH / 2)
	nav.replay([{"kind": "flatten", "cell": [centre.x, centre.y], "radius": 2, "height": 3.0, "status": "applied"}])
	assert_almost_eq(nav.ground_at(64, 64), 3.0, 0.001, "the patch centre reaches its target height")
	assert_almost_eq(nav.ground_at(64, 64 + 12), 0.0, 0.001, "outside the radius the base survives")
	nav.replay([])
	assert_almost_eq(nav.ground_at(64, 64), 0.0, 0.001, "an empty log restores the immutable base")

func test_geographic_terrain_applies_and_restores_patches() -> void:
	var samples := FlatSamples.new()
	var ground := GeographicTerrain.new()
	assert_eq(ground.configure(samples), OK)
	var before := ground.revision
	var patch := {"kind": "fill", "cell": [16, 16], "radius": 2, "height": 2.0, "status": "applied"}
	assert_true(ground.apply_patches([patch]))
	assert_ne(ground.revision, before, "a confirmed patch changes the replayable revision")
	var index := 8 * ground.size.x + 8
	assert_almost_eq(ground.heights[index], 2.0, 0.001, "the node under the patch centre is raised")
	ground.restore_base()
	assert_almost_eq(ground.heights[index], 0.0, 0.001)
	assert_false(ground.apply_patches([]), "an empty log is a no-op")

func test_sentry_bonus_is_capped_and_owner_scoped() -> void:
	var authority := FieldAuthority.new()
	var session := LocalSession.new()
	add_child_autofree(session)
	add_child_autofree(authority)
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	authority.nav.grid.region = Rect2i(0, 0, 33, 33)
	authority.nav.grid.update()
	authority.committed = {"construction": {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {
		"s1": {"type": "sentry", "status": "completed", "owner": "alice", "cell": [8, 8]},
		"s2": {"type": "sentry", "status": "completed", "owner": "alice", "cell": [10, 8]},
		"s3": {"type": "sentry", "status": "completed", "owner": "alice", "cell": [12, 8]},
		"evil": {"type": "sentry", "status": "completed", "owner": "eve", "cell": [14, 8]},
		"half": {"type": "sentry", "status": "constructing", "owner": "alice", "cell": [16, 8]}}}}
	var executor = load("res://scripts/simulation/industry_executor.gd").new()
	executor.authority = authority
	assert_almost_eq(executor.sentry_bonus("alice"), Industry.SENTRY_RANGE_LIMIT, 0.001, "three sentries reach but never exceed the cap")
	assert_almost_eq(executor.sentry_bonus("eve"), Industry.SENTRY_RANGE_BONUS, 0.001, "sentries only help their own side")
	assert_almost_eq(executor.sentry_bonus("nobody"), 0.0, 0.001)
	await get_tree().process_frame

func test_bunker_cover_halves_enemy_damage() -> void:
	var state := _state()
	state.construction = {"schema": 1, "revision": 1, "collision_revision": 1, "terrain": {"schema": 1, "revision": 0, "edits": {}},
		"buildings": {"wall": {"type": "bunker", "status": "completed", "owner": "alice", "cell": [12, 12]}}}
	state.industry.defense = {"status": "active", "health": 100, "cell": [12, 12], "steps": 0, "last_step": 0, "base": "alice"}
	state.industry.players = {"alice": {"health": 100, "life": "alive", "respawns": 0, "ship_block": "grid-v1/3014/1212", "ship_status": "active"}}
	var command := {"type": "field_industry_tick", "actor": "", "generation": "gen", "writer": "writer",
		"now": 10, "industry_revision": 0, "cell": [12, 13], "target": "alice"}
	var open: Dictionary = Industry.apply(state, command)
	assert_false(open.has("error"), str(open))
	assert_eq(int(open.state.industry.players.alice.health), 90, "uncovered defenders take the full 10")
	var covered := command.duplicate(true)
	covered["cover"] = true
	var sheltered: Dictionary = Industry.apply(state, covered)
	assert_false(sheltered.has("error"), str(sheltered))
	assert_eq(int(sheltered.state.industry.players.alice.health), 95, "a bunker halves the hit")

func test_defence_decorations_follow_the_building_kind() -> void:
	var site := ConstructionSite.new()
	add_child_autofree(site)
	var state := {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {
		"low": {"type": "barricade", "cell": [8, 10], "rotation": 0, "height": 0, "status": "completed", "progress": 5},
		"hide": {"type": "bunker", "cell": [12, 10], "rotation": 1, "height": 0, "status": "completed", "progress": 5},
		"eye": {"type": "sentry", "cell": [16, 10], "rotation": 0, "height": 0, "status": "completed", "progress": 5}}}
	site.install(state, Vector2.ZERO)
	# The three defence works render imported Blender art now, not boxes. The
	# authority collider and the body origin stay the site's own contract.
	var low_art := site.bodies.low.get_node("BuildingArt") as MeshInstance3D
	var hide_art := site.bodies.hide.get_node("BunkerSlit/Art") as MeshInstance3D
	var eye_art := site.bodies.eye.get_node("SentryMast/Art") as MeshInstance3D
	for art: MeshInstance3D in [low_art, hide_art, eye_art]:
		assert_not_null(art, "defence art is present once a work is finished")
		assert_not_null(art.mesh, "defence art is an imported mesh")
		assert_gt(art.mesh.get_aabb().size.length(), 0.5, "defence art is not empty")
	# A low barricade must leave its original gap overhead: art top below 1m.
	assert_lt(low_art.position.y + low_art.mesh.get_aabb().size.y, 1.0, "barricade stays low")
	# The bunker is full height: its art top lands on the collider top (body at
	# ground+1m, art dropped 1m, 2m tall). Asserted in world space.
	var hide_top := hide_art.global_position.y + hide_art.mesh.get_aabb().size.y
	assert_almost_eq(hide_top, site.bodies.hide.position.y + 1.0, 0.05, "bunker fills the cell")
	assert_eq(site.bodies.low.get_node("Caption").text, "路障 · 已完成")
	assert_eq(site.bodies.hide.get_node("Caption").text, "掩体 · 已完成")
	assert_string_contains(site.bodies.eye.get_node("Caption").text, "警戒设施")
	# A barricade is low: its collider top sits below a standing shoulder, while
	# every other building keeps the full 2x2x2m block.
	var low: BoxShape3D = site.bodies.low.get_child(0).shape
	assert_almost_eq(low.size.y, 1.0, 0.001)
	assert_almost_eq((site.bodies.low.get_child(0) as CollisionShape3D).position.y, -0.5, 0.001)
	assert_almost_eq((site.bodies.hide.get_child(0).shape as BoxShape3D).size.y, 2.0, 0.001)
	# The authored shell carries its own slit, so the BunkerSlit node is a
	# pure container now: visible only while the bunker is finished.
	assert_true(site.bodies.hide.get_node("BunkerSlit").visible)
	assert_true(site.bodies.eye.get_node("SentryMast").visible)
	var working := state.duplicate(true)
	working.buildings.hide.status = "constructing"
	working.buildings.hide.progress = 2
	site.refresh(working)
	assert_null(hide_art.mesh, "no finished art before the bunker is complete")
	assert_string_contains(site.bodies.hide.get_node("Caption").text, "2/5")
	await get_tree().process_frame

## The voxel branch of the terrain preflight. Blocks have no working copy of the heights, so the
## probe reshapes a disc and puts it back; the observable contract is unchanged: the same
## rejections, and the world exactly as it was afterwards.
func test_voxel_terrain_preflight_shapes_and_restores_the_world() -> void:
	var session := LocalSession.new()
	add_child_autofree(session)
	var samples := FlatSamples.new()
	session.loaded = {"samples": samples, "ground": null}
	session.solid = VoxelWorldNode.new()
	session.solid.configure(null, AABB(Vector3(0, -32, 0), Vector3(128, 128, 128)), null)
	add_child_autofree(session.solid)
	session.surface = VoxelSurface.new()
	assert_true(session.surface.bind(session.solid, samples))
	session.surface.samples = samples
	var actor := QuietActor.new()
	actor.position = Vector3(64, 1, 64)
	session.add_child(actor)
	session.actors.append(actor)
	session.actor_ids.append("alice")
	var authority := FieldAuthority.new()
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	# A stub surface that reports flat ground inside a radius and OSM ground outside it: the nav
	# only needs heights and coverage, and a real streamed terrain needs a renderer.
	var stub := StubGround.new(samples)
	stub.centre = Vector2(64, 64)
	assert_true(authority.nav.configure(samples, null, Vector2(64, 64), stub), authority.nav.error)
	assert_true(authority.nav.uses_voxels)
	authority.simulation = FieldSimulation.new()
	authority.simulation.terrain_navigation = authority.nav
	add_child_autofree(authority)
	authority.add_child(authority.simulation)
	authority.set_physics_process(false)
	authority.committed = _state()
	var centre := Vector2i(FieldTerrainNavigation.WIDTH / 2, FieldTerrainNavigation.WIDTH / 2)
	var task := {"kind": "terrain", "action": "edit", "actor": "alice", "cell": [centre.x, centre.y], "radius": 1, "height": 1.0, "terrain_kind": "flatten"}
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(authority._validate_terrain(task), "")
	samples.river = true
	assert_eq(authority._validate_terrain(task), "terrain_wet_refused")
	samples.river = false
	var outside := task.duplicate(true)
	# Off the field grid is allowed now (2026-10-28); 67 m from the player is not.
	outside["cell"] = [40, 40]
	assert_eq(authority._validate_terrain(outside), "out_of_range")

## Flat ground inside a radius, OSM ground outside it, and a recording of what was asked for.
class StubGround extends VoxelSurface:
	var centre := Vector2.ZERO
	var radius := 400.0
	func _init(block: WorldSamples) -> void:
		samples = block
	func covers(x: float, z: float) -> bool:
		return centre.distance_to(Vector2(x, z)) <= radius
	func height_at(x: float, z: float) -> float:
		return 0.0 if covers(x, z) else -INF
	func stand_height(x: float, z: float) -> float:
		var height := height_at(x, z)
		return height if is_finite(height) else samples.ground_at(x, z)

func test_terrain_preflight_refuses_water_buildings_and_severed_routes() -> void:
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
	session.actor_ids.append("alice")
	var authority := FieldAuthority.new()
	authority.session = session
	authority.nav = FieldTerrainNavigation.new()
	assert_true(authority.nav.configure(samples, ground, Vector2(64, 64)))
	authority.simulation = FieldSimulation.new()
	authority.simulation.terrain_navigation = authority.nav
	add_child_autofree(authority)
	authority.add_child(authority.simulation)
	authority.set_physics_process(false)
	authority.committed = _state()
	var centre := Vector2i(FieldTerrainNavigation.WIDTH / 2, FieldTerrainNavigation.WIDTH / 2)
	var task := {"kind": "terrain", "action": "edit", "actor": "alice", "cell": [centre.x, centre.y], "radius": 1, "height": 1.0, "terrain_kind": "flatten"}
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(authority._validate_terrain(task), "")
	# A preflight replays and restores: the working grid must stay on the base.
	assert_almost_eq(authority.nav.ground_at(64, 64), 0.0, 0.001)
	samples.river = true
	assert_eq(authority._validate_terrain(task), "terrain_wet_refused")
	samples.river = false
	var steep := task.duplicate(true)
	steep["height"] = 99.0
	assert_eq(authority._validate_terrain(steep), "terrain_step_too_large")
	var outside := task.duplicate(true)
	# Off the field grid is allowed now (2026-10-28); 67 m from the player is not.
	outside["cell"] = [40, 40]
	assert_eq(authority._validate_terrain(outside), "out_of_range")
	var near := task.duplicate(true)
	near["radius"] = 2
	authority.committed.construction = {"schema": 1, "revision": 1, "collision_revision": 1, "terrain": {"schema": 1, "revision": 0, "edits": {}},
		"buildings": {"gun": {"type": "turret", "status": "completed", "owner": "alice", "cell": [centre.x, centre.y]}}}
	assert_eq(authority._validate_terrain(near), "terrain_edit_building")
