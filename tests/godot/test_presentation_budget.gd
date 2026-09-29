extends GutTest
const Budget = preload("res://scripts/world/presentation_budget.gd")
const GrassMaterial = preload("res://addons/simplegrasstextured/materials/grass.tres")

class PublicLandCover extends WorldSamples:
	var cover := 30
	var water := false
	func _init() -> void:
		extent_m = Vector2(256, 256)
	func class_at(_x: float, _z: float) -> int: return cover
	func ground_at(_x: float, _z: float) -> float: return 2.0
	func water_column_at(_x: float, _z: float) -> Vector3:
		return Vector3(-1.0 if water else 100.0, 0, 2.0)

func test_vegetation_is_bounded_public_dressing_without_collision() -> void:
	var samples := PublicLandCover.new()
	var root: Node3D = Budget.vegetation(samples, Vector3(128, 2, 128))
	add_child_autofree(root)
	root.set_process(false)
	assert_eq(root.get_child_count(), 0, "tiles are loaded lazily, not 128 legacy props")
	root._process(0.0)
	assert_eq(root.tiles.size(), 2, "at most two new tiles per frame")
	for i in 20: root._process(0.0)
	assert_eq(root.tiles.size(), 25, "camera-local 5x5 tile budget")
	for tile: Node3D in root.tiles.values():
		for child in tile.get_children():
			assert_true(child is MultiMeshInstance3D)
			assert_lte(child.multimesh.instance_count, 1024)
			assert_eq(child.find_children("*", "CollisionObject3D", true, false).size(), 0)
	assert_lt(root.density(50).x, root.density(30).x, "urban land is sparse, not disabled")
	for i in 60: root._process(0.0)
	assert_gt(root.far.size(), 0, "LOD far layer streams once the near window is complete")
	for key: Vector2i in root.far:
		assert_lte(root._far_distance(key), root.FAR_END)
		assert_eq(root.far[key].find_children("*", "CollisionObject3D", true, false).size(), 0)
		assert_eq(root.far[key].find_children("*", "SimpleGrassTextured", true, false).size(), 0, "grass stays near")
	var far_ids := {}
	for chunk: Node3D in root.far.values():
		for tile: Vector2i in chunk.get_meta("entries"):
			for entry: Dictionary in chunk.get_meta("entries")[tile]:
				far_ids[entry.id] = tile
				assert_eq(root.far_hidden(tile, entry), root.tiles.has(tile), "near tiles hide their far copies")
	assert_false(far_ids.is_empty())
	# Far instances replay the resource RNG: every far tree id exists in the full-detail tile.
	var near_tile: Vector2i = far_ids.values()[0]
	var near_ids: Dictionary = root._tile(near_tile).get_meta("resources")
	for id in far_ids:
		if far_ids[id] == near_tile: assert_true(near_ids.has(id), "far id %s matches a near resource" % id)
	root.center = Vector3(200, 2, 200)
	root._process(0.0)
	assert_lte(root.tiles.size(), 25, "moving the camera evicts distant tiles")
	samples.water = true
	var wet: Node3D = Budget.vegetation(samples, Vector3(128, 2, 128))
	add_child_autofree(wet)
	wet.set_process(false)
	var tile: Node3D = wet._tile(Vector2i(5, 5))
	assert_eq(tile.get_child_count(), 0, "water contains no grass, tree or crop instances")
	assert_true(tile.get_meta("resources").is_empty())

func test_distant_residents_keep_body_and_authorized_state() -> void:
	var presentation = load("res://scripts/network/online_residents.gd").new()
	add_child_autofree(presentation)
	var view := {"units": {"r": {"position": Vector3(3, 0, 4), "cargo": 1, "activity": "carrying", "work": "gather_scrap"}},
		"source": Vector3.ZERO, "depot": Vector3.ONE, "inventory": {"scrap": 2}, "delivered": 2, "checkpoint": 1,
		"batch_stock": 0, "can_assign": false}
	presentation.update_view(view)
	var original: Dictionary = presentation.latest.duplicate(true)
	var visual: Dictionary = presentation.visuals.r
	assert_eq(visual.caption.visibility_range_end, Budget.LABEL_END)
	assert_eq(visual.cargo.visibility_range_end, Budget.DETAIL_END)
	var far: MeshInstance3D = visual.root.get_node("ResidentFar")
	assert_eq(far.visibility_range_begin, 36.0)
	assert_eq(far.visibility_range_end, 0.0, "authorized resident remains represented at far zoom")
	assert_eq(presentation.latest, original, "render policy cannot change authority or reveal extra units")
	assert_false(presentation.can_request("idle"), "zoom does not grant observer write permission")

func test_building_detail_budget_never_removes_collision() -> void:
	var site := ConstructionSite.new()
	add_child_autofree(site)
	var data := {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {
		"a": {"cell": [8, 8], "height": 0, "rotation": 0, "status": "constructing", "progress": 1}}}
	site.install(data, Vector2.ZERO)
	var body: StaticBody3D = site.bodies.a
	assert_eq(body.get_node("Caption").visibility_range_end, Budget.LABEL_END)
	assert_eq(body.get_node("AssemblyArm").visibility_range_end, Budget.DETAIL_END)
	assert_eq(body.collision_layer, 1)
	assert_false((body.get_child(0) as CollisionShape3D).disabled)
	assert_eq((body.get_child(1) as MeshInstance3D).visibility_range_end, 0.0, "building silhouette persists")
	assert_eq(site.state, data)

func test_navigation_probe_observes_real_path_without_changing_it() -> void:
	var nav := FieldTerrainNavigation.new()
	nav.grid.region = Rect2i(0, 0, 5, 5)
	nav.grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	nav.grid.update()
	nav.grid.set_point_solid(Vector2i(2, 1))
	var original := nav.grid.get_id_path(Vector2i.ZERO, Vector2i(4, 4))
	var metrics = load("res://scripts/network/runtime_metrics.gd").new()
	nav.metrics = metrics
	assert_eq(nav.find_path(Vector2i.ZERO, Vector2i(4, 4)), original)
	assert_eq(metrics.samples.navigation_ms.size(), 1)
	assert_gte(float(metrics.samples.navigation_ms[0]), 0.0)
	metrics.free()
