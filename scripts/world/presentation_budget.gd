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
	var root: Node3D = load("res://scripts/world/land_cover_vegetation.gd").new()
	root.samples = samples
	root.center = center
	return root
