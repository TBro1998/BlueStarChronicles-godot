extends RefCounted
## Ground-origin Blender parts, cached once and shared by camera-local MultiMeshes.
const ROOT := "res://assets/art/vegetation/"
const ASSETS := ["wheat", "wheat_lod", "maize", "oak", "pine", "dead_tree", "stump", "oak_lod", "pine_lod", "dead_tree_lod"]
static var _parts: Dictionary = {}

static func parts(id: String) -> Dictionary:
	assert(id in ASSETS, "Unknown vegetation asset: " + id)
	if not _parts.has(id):
		var scene := load(ROOT + id + ".glb") as PackedScene
		var root := scene.instantiate() as Node3D
		var result := {}
		for node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
			# Exports bake geometry into ground-origin meshes, with identity node transforms.
			assert(node.transform.is_equal_approx(Transform3D.IDENTITY))
			# Some importer versions retain COLOR_0 but leave material modulation off.
			var mesh := node.mesh.duplicate() as Mesh
			for surface in mesh.get_surface_count():
				var mat := mesh.surface_get_material(surface).duplicate() as StandardMaterial3D
				mat.vertex_color_use_as_albedo = true
				mesh.surface_set_material(surface, mat)
			result[String(node.name)] = mesh
		_parts[id] = result
		root.free()
	return _parts[id]

static func tree_for_tile(block_id: String, key: Vector2i) -> String:
	# Separate hash: never consume the authority resource generator's RNG stream.
	var choice := posmod((block_id + ":tree-art:" + str(key)).hash(), 10)
	return "dead_tree" if choice == 0 else ("pine" if choice < 4 else "oak")
