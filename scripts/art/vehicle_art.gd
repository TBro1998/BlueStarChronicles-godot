extends RefCounted
## Blender vehicle part set and factory (tools/blender/build_vehicle_parts.py).
## Loaded lazily with load() behind ResourceLoader.exists, so rules-only server
## exports that ship no art still parse every script that references this one;
## callers fall back to placeholder boxes when an asset is missing.
## Part meshes are authored in part-local space with identity node transforms:
## origin at the centre of local cell (0,0,0), +X right, +Y up, -Z forward,
## 0.5m cells. The factory's origin is its ground centre.
## Each glb also carries a box collision proxy (`COL_<id>_proxy`, never drawn),
## `CONN_<id>__<i>_<dir>` empties on its connection faces and `MOUNT_<id>__<name>`
## pivots; markers() keys them without the id, e.g. "CONN_00_px", "MOUNT_spin".
## Geometry that turns ships as `MOV_<id>__<group>[_NN]` children whose origin is
## their own pivot; instance() puts each on a node of its own so the presentation
## layer can turn it (see SPIN_AXES) without touching anything else.
const ROOT := "res://assets/art/vehicle/"
## Part-space axis each movable group turns about.
const SPIN_AXES := {"spin": Vector3.UP, "yaw": Vector3.UP, "axle": Vector3.RIGHT, "run": Vector3.RIGHT, "head": Vector3.RIGHT}
static var _meshes: Dictionary = {}
static var _movers: Dictionary = {}
static var _markers: Dictionary = {}
static var _proxies: Dictionary = {}

## Shared meshes for `id` (empty when the asset is absent).
static func meshes(id: String) -> Array:
	if not _meshes.has(id):
		var result: Array = []
		var path := ROOT + id + ".glb"
		var scene := load(path) as PackedScene if ResourceLoader.exists(path) else null
		if scene != null:
			var root := scene.instantiate() as Node3D
			var markers := {}
			for node: Node3D in root.find_children("*", "Node3D", true, false):
				var n := String(node.name)
				if n.begins_with("CONN_") or n.begins_with("MOUNT_"):
					# "CONN_<id>__00_px" -> "CONN_00_px": the id keeps Blender names unique and sits
					# mid-name so no node ends in a Godot import hint such as "_wheel".
					markers[n.get_slice("_", 0) + "_" + n.get_slice("__", 1)] = _local(root, node)
			_markers[id] = markers
			var movers: Array = []
			for node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
				var n := String(node.name)
				if n.begins_with("COL_"):
					_proxies[id] = node.mesh.get_aabb()
					continue
				# Some importer versions retain COLOR_0 but leave material modulation off.
				var mesh := node.mesh.duplicate() as Mesh
				for surface in mesh.get_surface_count():
					var material := mesh.surface_get_material(surface)
					if material is StandardMaterial3D:
						material = material.duplicate()
						material.vertex_color_use_as_albedo = true
						mesh.surface_set_material(surface, material)
				result.append(mesh)
				if n.begins_with("MOV_"):
					# "MOV_<id>__run_02" -> group "run"; group names carry no underscore.
					movers.append({"mesh": mesh, "group": n.get_slice("__", 1).get_slice("_", 0), "at": _local(root, node)})
			_movers[id] = movers
			root.free()
		_meshes[id] = result
	return _meshes[id]

## Movable pieces of `id`: [{mesh, group, at: Transform3D in part space}], the
## origin of `at` on the piece's pivot. Their meshes are also in meshes().
static func movers(id: String) -> Array:
	meshes(id)
	return _movers.get(id, [])

## Transform of every CONN_/MOUNT_ marker relative to the part origin.
static func markers(id: String) -> Dictionary:
	meshes(id)
	return _markers.get(id, {})

## Box collision proxy in part space (empty AABB when the asset is absent).
static func proxy(id: String) -> AABB:
	meshes(id)
	return _proxies.get(id, AABB())

static func _local(root: Node, node: Node3D) -> Transform3D:
	var t := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != root:
		if n is Node3D: t = (n as Node3D).transform * t
		n = n.get_parent()
	return t

## Instances `id` under `parent`, or returns null when the asset is absent.
static func instance(id: String, parent: Node3D) -> Node3D:
	var list := meshes(id)
	if list.is_empty(): return null
	var root := Node3D.new()
	root.name = "Art"
	var moving := {}
	for mover: Dictionary in movers(id):
		moving[mover.mesh] = mover
	for mesh in list:
		var node := MeshInstance3D.new()
		node.mesh = mesh
		if moving.has(mesh):
			var mover: Dictionary = moving[mesh]
			# Only the pivot's translation is kept: the node's basis is what gets turned.
			node.name = "MOV_%s_%d" % [mover.group, root.get_child_count()]
			node.position = (mover.at as Transform3D).origin
			node.set_meta("spin_group", mover.group)
			node.set_meta("spin_axis", SPIN_AXES.get(mover.group, Vector3.UP))
			node.add_to_group(&"vehicle_spin")
		root.add_child(node)
	parent.add_child(root)
	return root
