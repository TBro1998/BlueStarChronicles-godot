extends GutTest
const Art = preload("res://scripts/art/batch_01.gd")

func test_all_deliverables_import_at_metre_scale() -> void:
	assert_eq(Art.manifest().assets.size(), 33)
	for id: String in Art.manifest().assets:
		var entry: Dictionary = Art.manifest().assets[id]
		var model := Art.instance(id)
		add_child(model)
		var meshes := model.find_children("*", "MeshInstance3D", true, false)
		assert_eq(meshes.size(), 1, id + " uses one joined mesh")
		var visual := meshes[0] as MeshInstance3D
		assert_gt(visual.mesh.get_surface_count(), 0, id)
		var bounds := visual.get_aabb()
		var lo: Array = entry.bounds_blender.min
		var hi: Array = entry.bounds_blender.max
		# glTF basis maps Blender Z-up to Godot Y-up; origins stay at ground.
		assert_almost_eq(bounds.size.x, float(hi[0]) - float(lo[0]), .015, id + " width")
		assert_almost_eq(bounds.size.y, float(hi[2]) - float(lo[2]), .015, id + " height")
		assert_almost_eq(bounds.size.z, float(hi[1]) - float(lo[1]), .015, id + " depth")
		if id.begins_with("resident") or id == "commander":
			assert_between(bounds.size.y, 1.70, 1.95, id + " human height")
			assert_almost_eq(bounds.position.y, 0.0, .01, id + " feet origin")
		for spec: Dictionary in entry.sockets:
			assert_not_null(model.find_child(spec.name, true, false), id + ":" + spec.name)
		assert_true(model.find_children("*", "CollisionObject3D", true, false).is_empty(), "import cannot add authority colliders")
		remove_child(model)
		model.free()

func test_all_animation_tracks_bind_and_deform_the_skeleton() -> void:
	for id in ["commander", "resident_worker", "resident_technician", "resident_medic", "enemy_melee"]:
		var parent := Node3D.new()
		add_child(parent)
		var actor := Art.actor(id, parent)
		assert_not_null(actor.skeleton, id + " imported skin")
		assert_eq(actor.skeleton.get_bone_count(), Art.manifest().assets[id].bones.size())
		for spec: Dictionary in Art.manifest().assets[id].animations:
			assert_true(actor.player.has_animation(spec.name), id + ":" + spec.name)
			var animation: Animation = actor.player.get_animation(spec.name)
			assert_gt(animation.length, .2)
			assert_gt(animation.get_track_count(), 0)
			for index in animation.get_track_count():
				var track: NodePath = animation.track_get_path(index)
				var target: Node = actor.player.get_node(actor.player.root_node).get_node_or_null(NodePath(track.get_concatenated_names()))
				assert_not_null(target, id + ":" + spec.name + ":" + str(track))
				if target is Skeleton3D and track.get_subname_count() > 0:
					assert_gte(target.find_bone(track.get_subname(0)), 0)
			actor.play_pose(spec.name, true)
			actor.player.advance(animation.length * .35)
			var moved := false
			for bone in actor.skeleton.get_bone_count():
				if actor.skeleton.get_bone_pose_rotation(bone).angle_to(Quaternion.IDENTITY) > .001: moved = true
			assert_true(moved, id + ":" + spec.name + " really changes bone pose")
		actor.get_parent().free()

func test_animated_resident_keeps_far_budget_and_cargo_direction() -> void:
	var parent := Node3D.new()
	add_child_autofree(parent)
	var actor := Art.actor("resident_worker", parent)
	actor.set_detail_distance(36.0)
	actor.present(.2, Vector3(1,0,0), "carrying", true)
	assert_eq(actor.current, "carry_walk")
	assert_almost_eq(actor.rotation.y, -PI/2, .001)
	actor.one_shot("putdown")
	actor.present(.1, Vector3.ZERO)
	assert_eq(actor.current, "putdown", "one-shot not reset by idle updates")
	var crate := Art.prop("crate_raw", actor)
	assert_same(crate.mesh, Art.mesh("crate_raw"), "cargo reuses shared mesh")
	for mesh: MeshInstance3D in actor.find_children("*", "MeshInstance3D", true, false):
		if mesh != crate: assert_eq(mesh.visibility_range_end, 36.0)
