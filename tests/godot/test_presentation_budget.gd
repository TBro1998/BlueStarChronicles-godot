extends GutTest
const Budget = preload("res://scripts/world/presentation_budget.gd")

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
	assert_eq(root.get_child_count(), Budget.VEGETATION_LIMIT)
	for child in root.get_children():
		assert_true(child is MeshInstance3D)
		assert_eq(child.get_child_count(), 0, "no authority, resource or collision nodes")
		assert_eq(child.visibility_range_end, Budget.VEGETATION_END)
	samples.cover = 50
	var urban: Node3D = Budget.vegetation(samples, Vector3(128, 2, 128))
	assert_eq(urban.get_child_count(), 0)
	urban.free()
	samples.cover = 30
	samples.water = true
	var wet: Node3D = Budget.vegetation(samples, Vector3(128, 2, 128))
	assert_eq(wet.get_child_count(), 0)
	wet.free()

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
