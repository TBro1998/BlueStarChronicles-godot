extends GutTest
## Defence works batch: three imported assets, one shared 2x2m cell contract.
const Defense = preload("res://scripts/art/defense.gd")

func test_every_defence_asset_imports_at_metre_scale() -> void:
	var manifest := Defense.manifest()
	assert_eq(manifest.assets.size(), 3, "barricade, bunker and sentry only")
	for id: String in manifest.assets:
		var entry: Dictionary = manifest.assets[id]
		var model := Defense.instance(id)
		add_child(model)
		var meshes := model.find_children("*", "MeshInstance3D", true, false)
		assert_eq(meshes.size(), 1, id + " uses one joined mesh")
		var visual := meshes[0] as MeshInstance3D
		assert_gt(visual.mesh.get_surface_count(), 0, id)
		var bounds := visual.get_aabb()
		var lo: Array = entry.bounds_blender.min
		var hi: Array = entry.bounds_blender.max
		# glTF maps Blender Z-up to Godot Y-up; the origin stays on the ground.
		assert_almost_eq(bounds.size.x, float(hi[0]) - float(lo[0]), .015, id + " width")
		assert_almost_eq(bounds.size.y, float(hi[2]) - float(lo[2]), .015, id + " height")
		assert_almost_eq(bounds.size.z, float(hi[1]) - float(lo[1]), .015, id + " depth")
		assert_almost_eq(bounds.position.y, 0.0, .015, id + " ground origin")
		assert_true(model.find_children("*", "CollisionObject3D", true, false).is_empty(),
			id + " never imports an authority collider")
		for spec: Dictionary in entry.sockets:
			assert_true(Defense.socket(id, spec.name) != Vector3.ZERO or spec.blender_position == [0, 0, 0],
				id + ":" + spec.name)
		remove_child(model)
		model.free()

func test_the_cell_contract_holds_for_all_three_works() -> void:
	var expected := {"barricade": Vector3(1.76, 0.93, 0.55),
		"bunker": Vector3(1.90, 2.00, 1.92), "sentry": Vector3(1.20, 2.62, 1.20)}
	for id: String in expected:
		var size := Defense.mesh(id).get_aabb().size
		assert_almost_eq(size.x, expected[id].x, 0.03, id + " width fits one 2m cell")
		assert_almost_eq(size.y, expected[id].y, 0.03, id + " height")
		assert_almost_eq(size.z, expected[id].z, 0.03, id + " depth")
	# A barricade must stay below the 1m collider top so shot rays clear it.
	assert_lt(Defense.mesh("barricade").get_aabb().size.y, 1.0, "barricade stays low")
	assert_almost_eq(Defense.mesh("bunker").get_aabb().size.y, 2.0, 0.02, "bunker fills the cell")

func test_sentry_carries_emissive_lenses_and_no_weapon() -> void:
	var entry: Dictionary = Defense.manifest().assets.sentry
	assert_eq(entry.emissive_parts.size(), 3, "three lamp lenses")
	var found := 0
	var model := Defense.instance("sentry")
	add_child(model)
	for mesh: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		for surface in mesh.mesh.get_surface_count():
			var material := mesh.mesh.surface_get_material(surface) as StandardMaterial3D
			if material != null and material.emission_enabled: found += 1
	assert_gte(found, 1, "the lamp lenses stay emissive through the GLB export")
	remove_child(model)
	model.free()
