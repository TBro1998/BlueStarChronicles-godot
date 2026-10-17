extends RefCounted
## Defence-works catalogue: barricade, bunker and sentry art.
##
## Rendering only. The authority collider, the 2x2m cell and the building body's
## origin stay owned by construction_site.gd; nothing here adds a collision body.
## Kept apart from batch_01 so the rules-only server export and the existing 33
## first-wave deliverables keep their own manifest and checks.
const ROOT := "res://assets/art/defense/"
static var _scenes: Dictionary = {}
static var _meshes: Dictionary = {}
static var _manifest: Dictionary = {}

static func manifest() -> Dictionary:
	if _manifest.is_empty():
		_manifest = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "manifest.json"))
	return _manifest

static func has(id: String) -> bool:
	return manifest().get("assets", {}).has(id)

static func instance(id: String) -> Node3D:
	assert(has(id), "Unknown defence art asset: " + id)
	if not _scenes.has(id): _scenes[id] = load(ROOT + id + ".glb")
	return (_scenes[id] as PackedScene).instantiate() as Node3D

static func mesh(id: String) -> Mesh:
	# Static exports are joined and origin-baked, exactly like batch_01: one mesh
	# with material slots, origin on the ground reference of the 2x2m cell.
	if not _meshes.has(id):
		var root := instance(id)
		var found := root.find_children("*", "MeshInstance3D", true, false)
		assert(found.size() == 1, "Expected one joined mesh: " + id)
		_meshes[id] = (found[0] as MeshInstance3D).mesh
		root.free()
	return _meshes[id]

static func prop(id: String, parent: Node3D, at := Vector3.ZERO) -> MeshInstance3D:
	var item := MeshInstance3D.new()
	item.name = id.to_pascal_case()
	item.mesh = mesh(id)
	item.position = at
	parent.add_child(item)
	return item

static func socket(id: String, socket_name: String) -> Vector3:
	# Manifest socket positions are Blender Z-up; glTF drops empties here, so the
	# game reads the recorded position and converts to Godot's Y-up basis.
	for spec: Dictionary in manifest().assets[id].get("sockets", []):
		if spec.name == socket_name:
			var p: Array = spec.blender_position
			return Vector3(float(p[0]), float(p[2]), -float(p[1]))
	push_error("Unknown socket %s on %s" % [socket_name, id])
	return Vector3.ZERO
