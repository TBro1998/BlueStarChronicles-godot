extends RefCounted
## Blender vehicle part set and factory (tools/blender/build_vehicle_parts.py).
## Loaded lazily with load() behind ResourceLoader.exists, so rules-only server
## exports that ship no art still parse every script that references this one;
## callers fall back to placeholder boxes when an asset is missing.
## Part meshes are authored in part-local space with identity node transforms:
## origin at the centre of local cell (0,0,0), +X right, +Y up, -Z forward,
## 0.5m cells. The factory's origin is its ground centre.
const ROOT := "res://assets/art/vehicle/"
static var _meshes: Dictionary = {}

## Shared meshes for `id` (empty when the asset is absent).
static func meshes(id: String) -> Array:
	if not _meshes.has(id):
		var result: Array = []
		var path := ROOT + id + ".glb"
		var scene := load(path) as PackedScene if ResourceLoader.exists(path) else null
		if scene != null:
			var root := scene.instantiate() as Node3D
			for node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
				# Some importer versions retain COLOR_0 but leave material modulation off.
				var mesh := node.mesh.duplicate() as Mesh
				for surface in mesh.get_surface_count():
					var material := mesh.surface_get_material(surface)
					if material is StandardMaterial3D:
						material = material.duplicate()
						material.vertex_color_use_as_albedo = true
						mesh.surface_set_material(surface, material)
				result.append(mesh)
			root.free()
		_meshes[id] = result
	return _meshes[id]

## Instances `id` under `parent`, or returns null when the asset is absent.
static func instance(id: String, parent: Node3D) -> Node3D:
	var list := meshes(id)
	if list.is_empty(): return null
	var root := Node3D.new()
	root.name = "Art"
	for mesh in list:
		var node := MeshInstance3D.new()
		node.mesh = mesh
		root.add_child(node)
	parent.add_child(root)
	return root
