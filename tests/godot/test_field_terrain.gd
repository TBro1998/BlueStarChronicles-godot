extends GutTest

class FlatSamples extends WorldSamples:
	var incline := 0.0
	var river := false
	func _init() -> void:
		extent_m = Vector2(128, 128)
	func ground_at(x: float, _z: float) -> float:
		return x * incline
	func height_at(x: float, z: float) -> float:
		return ground_at(x, z)
	func water_column_at(x: float, z: float) -> Vector3:
		return Vector3(-2.0 if river and absf(x - 64.0) < 6.0 else 100.0, 2.0, ground_at(x, z))
	func class_at(_x: float, _z: float) -> int:
		return 30

func terrain_for(samples: WorldSamples) -> GeographicTerrain:
	var ground := GeographicTerrain.new()
	assert_eq(ground.configure(samples), OK)
	return ground

func test_flat_ground_route_and_metric_speed() -> void:
	var samples := FlatSamples.new()
	var nav := FieldTerrainNavigation.new()
	assert_true(nav.configure(samples, terrain_for(samples), Vector2(64, 64)))
	assert_false(nav.grid.get_id_path(nav.source, nav.depot).is_empty())
	var sim := FieldSimulation.new()
	sim.terrain_navigation = nav
	add_child_autofree(sim)
	var unit := sim.spawn(nav.source)
	assert_not_null(unit)
	assert_eq(sim.block_width, 0.0)
	assert_eq(sim.movement_speed * nav.CELL, 4.0)
	for tick in 1000:
		sim.step(0.05)
	assert_gt(sim.delivered, 0)
	assert_eq(sim.transfers, 0, "Real block must not use the demo x=16 seam")
	assert_eq(sim.accounted_stock(), 12)

func test_water_corridor_never_connects_opposite_banks() -> void:
	var samples := FlatSamples.new()
	samples.river = true
	var nav := FieldTerrainNavigation.new()
	assert_true(nav.configure(samples, terrain_for(samples), Vector2(64, 64)))
	var path := nav.grid.get_id_path(nav.source, nav.depot)
	assert_gt(path.size(), 0)
	for cell in path:
		assert_gt(absf(nav.world_xz(Vector2(cell)).x - 64.0), 6.0)
	assert_true(nav.grid.get_id_path(Vector2i(4, 16), Vector2i(28, 16)).is_empty())

func test_steep_slope_and_outside_block_are_rejected() -> void:
	var samples := FlatSamples.new()
	samples.incline = 0.8
	var nav := FieldTerrainNavigation.new()
	assert_false(nav.configure(samples, terrain_for(samples), Vector2(64, 64)))
	assert_false(nav.walkable(Vector2(-1, 50)))
	assert_false(nav.walkable(Vector2(128, 50)))

func test_guard_freezes_progress_without_losing_cargo() -> void:
	var sim := FieldSimulation.new()
	add_child_autofree(sim)
	var unit := sim.spawn(Vector2i(3, 8))
	sim.step(0.05)
	assert_eq(unit.cargo, 1)
	var position := unit.cell_position
	sim.movement_guard = func(_from: Vector2, _to: Vector2): return false
	for tick in 100:
		sim.step(0.05)
	assert_eq(unit.cell_position, position)
	assert_eq(unit.cargo, 1)
	assert_eq(sim.delivered, 0)
	assert_eq(sim.accounted_stock(), 12)
	assert_null(sim.spawn(Vector2i(3, 8)))

func test_site_uses_real_physics_floor_and_cleans_up() -> void:
	var samples := FlatSamples.new()
	samples.incline = 0.1
	var ground := terrain_for(samples)
	var root := Node3D.new()
	add_child_autofree(root)
	var collision := ground.create_server_collision()
	root.add_child(collision)
	var observer := PreviewObserver.new()
	observer.samples = samples
	observer.ground = ground
	root.add_child(observer)
	observer.set_physics_process(false)
	observer.set_process_unhandled_input(false)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var nav := FieldTerrainNavigation.new()
	assert_true(nav.configure(samples, ground, Vector2(64, 64)))
	var site := FieldTerrainSite.new()
	site.navigation = nav
	site.observer = observer
	root.add_child(site)
	assert_eq(site.simulation.units.size(), 3)
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(site.views.size(), 3)
	for view: MeshInstance3D in site.views.values():
		assert_almost_eq(view.position.y - 0.9, view.position.x * 0.1, 0.02)
	var unit: FieldUnit = site.simulation.units.values()[0]
	root.remove_child(collision)
	collision.queue_free()
	await get_tree().physics_frame
	await get_tree().physics_frame
	var frozen := unit.cell_position
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_eq(unit.cell_position, frozen, "Missing collision must stop movement")
	assert_gt(site.waiting, 0)
	root.remove_child(site)
	site.queue_free()
	await get_tree().process_frame
	assert_false(is_instance_valid(site))

func test_bundled_shanghai_samples_produce_safe_local_route() -> void:
	var payload := BlockWorldData.bundled_payload({"block_id": "grid-v1/6029/2424"})
	assert_false(payload.has("error"))
	var samples := WorldSamples.new()
	assert_eq(samples.configure(payload.terrain), OK)
	assert_eq(samples.configure_water(payload.water), OK)
	var ground := terrain_for(samples)
	var nav := FieldTerrainNavigation.new()
	assert_true(nav.configure(samples, ground, samples.extent_m * 0.5), nav.error)
	if nav.source.x >= 0 and nav.depot.x >= 0:
		var path := nav.grid.get_id_path(nav.source, nav.depot)
		assert_gt(path.size(), 4)
		for cell in path:
			assert_true(nav.walkable(nav.world_xz(Vector2(cell))))
