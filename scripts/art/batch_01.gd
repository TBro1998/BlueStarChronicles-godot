extends RefCounted
## First-wave art catalogue. Rendering only: never installs authority colliders.
const ROOT := "res://assets/art/batch_01/"
const ACTOR = preload("res://scripts/art/batch_actor.gd")
static var _scenes: Dictionary = {}
static var _meshes: Dictionary = {}
static var _manifest: Dictionary = {}

static func manifest() -> Dictionary:
	if _manifest.is_empty():
		_manifest = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "manifest.json"))
	return _manifest

static func instance(id: String) -> Node3D:
	assert(manifest().assets.has(id), "Unknown art asset: " + id)
	if not _scenes.has(id): _scenes[id] = load(ROOT + id + ".glb")
	return (_scenes[id] as PackedScene).instantiate() as Node3D

static func mesh(id: String) -> Mesh:
	# Static exports are joined, origin-baked and use material slots on the mesh.
	# Mesh reuse keeps vegetation/props compatible with existing rendering budgets.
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

static func actor(id: String, parent: Node3D, at := Vector3.ZERO) -> Node3D:
	var item := Node3D.new()
	item.set_script(ACTOR)
	item.name = id.to_pascal_case()
	item.asset_id = id
	item.position = at
	item.add_child(instance(id))
	item.animation_specs = manifest().assets[id].animations
	parent.add_child(item)
	return item

static func resident_id(stable_id: String) -> String:
	return ["resident_worker", "resident_technician", "resident_medic"][posmod(stable_id.hash(), 3)]

static func proxy(id: String, parent: Node3D) -> void:
	# Opt-in for offline inspection only. Gameplay keeps its original authority shapes.
	for spec: Dictionary in manifest().assets[id].collision_proxies:
		var body := StaticBody3D.new()
		body.name = "InspectionCollider"
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		var s: Array = spec.size
		var c: Array = spec.center
		box.size = Vector3(s[0], s[2], s[1])
		shape.shape = box
		shape.position = Vector3(c[0], c[2], -c[1])
		body.add_child(shape)
		parent.add_child(body)
