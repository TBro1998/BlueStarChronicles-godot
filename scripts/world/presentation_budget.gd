extends RefCounted
## Rendering-only budgets. Never filters authoritative state, colliders or RPC views.
const DETAIL_END := 40.0
const LABEL_END := 38.0
const VEGETATION_END := 56.0
const VEGETATION_LIMIT := 128
const Art = preload("res://scripts/art/batch_01.gd")

static func detail(node: GeometryInstance3D, distance: float = DETAIL_END) -> void:
	node.visibility_range_end = distance
	node.visibility_range_end_margin = 2.0
	# Disabled fading uses hysteresis, and works in Compatibility too.
	node.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED

static func resident(parent: Node3D, near: MeshInstance3D) -> void:
	detail(near, 36.0)
	var far := MeshInstance3D.new()
	far.name = "ResidentFar"
	var mesh := CapsuleMesh.new()
	mesh.radius = 0.38
	mesh.height = 1.8
	mesh.radial_segments = 6
	mesh.rings = 1
	far.mesh = mesh
	far.material_override = near.material_override
	far.position = near.position
	far.visibility_range_begin = 36.0
	far.visibility_range_begin_margin = 2.0
	far.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(far)

static func vegetation(samples: WorldSamples, center: Vector3) -> Node3D:
	var root := Node3D.new()
	root.name = "LocalLandCover"
	# Deterministic, bounded public land-cover dressing around this entry patch.
	# Never pretend these are harvested resources or individually mapped trees.
	var dressing := ["grass_sparse", "grass_dense", "grass_dry", "bush_a", "bush_b", "rock_small", "rock_medium", "rock_large"]
	var count := 0
	for z in range(-64, 65, 8):
		for x in range(-64, 65, 8):
			var at := Vector2(center.x + x, center.z + z)
			if count >= VEGETATION_LIMIT: return root
			if at.x < 0 or at.y < 0 or at.x >= samples.extent_m.x or at.y >= samples.extent_m.y: continue
			if samples.class_at(at.x, at.y) not in [10, 20, 30]: continue
			if samples.water_column_at(at.x, at.y).x < 2.0: continue
			var item := MeshInstance3D.new()
			item.mesh = Art.mesh(dressing[posmod(int(x / 8) * 73 + int(z / 8) * 37, dressing.size())])
			item.position = Vector3(at.x, samples.ground_at(at.x, at.y), at.y)
			item.rotation.y = float(posmod(x * 17 + z * 13, 360)) * PI / 180.0
			item.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			detail(item, VEGETATION_END)
			root.add_child(item)
			count += 1
	return root
