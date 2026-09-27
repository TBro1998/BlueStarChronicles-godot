extends RefCounted
## Lightweight first-pass held-tool silhouettes and a short, world-space melee arc.
const Equipment = preload("res://scripts/player/equipment.gd")

static func held(item: String) -> Node3D:
	var root := Node3D.new()
	root.name = "HeldEquipment"
	if item.is_empty():
		_box(root, Vector3(0.16, 0.16, 0.22), Vector3.ZERO, Color("b7c9d4"))
		return root
	if item == "gun":
		preload("res://scripts/art/batch_01.gd").prop("rifle", root)
		return root
	_box(root, Vector3(0.06, 0.65, 0.06), Vector3(0, 0, 0), Color("77563c"))
	if item == "axe":
		_box(root, Vector3(0.35, 0.22, 0.09), Vector3(0.1, 0.28, 0), Color("b7c9d4"))
	elif item == "pickaxe":
		_box(root, Vector3(0.6, 0.08, 0.08), Vector3(0, 0.28, 0), Color("93adb8"))
	elif item == "sword":
		_box(root, Vector3(0.12, 0.72, 0.035), Vector3(0, 0.52, 0), Color("cadfe7"))
		_box(root, Vector3(0.3, 0.06, 0.07), Vector3(0, 0.12, 0), Color("c1a56b"))
	return root

static func _box(parent: Node3D, size: Vector3, at: Vector3, color: Color) -> void:
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mesh.mesh = box
	mesh.position = at
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	mesh.material_override = material
	parent.add_child(mesh)

static func swing(parent: Node3D, from: Vector3, aim: Vector3, item: String) -> void:
	var direction := Vector2(aim.x - from.x, aim.z - from.z)
	if direction.length_squared() < 0.0001: return
	var arc := MeshInstance3D.new()
	var mesh := ImmediateMesh.new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.albedo_color = Color(0.8, 0.94, 1, 0.65)
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES, material)
	var radius := float(Equipment.ITEMS[item].reach)
	var angle := deg_to_rad(float(Equipment.ITEMS[item].angle))
	var heading := atan2(direction.x, direction.y)
	for i in 20:
		var a := heading - angle * 0.5 + angle * float(i) / 20.0
		var b := heading - angle * 0.5 + angle * float(i + 1) / 20.0
		var p := Vector3(sin(a), 0, cos(a)) * radius
		var q := Vector3(sin(b), 0, cos(b)) * radius
		for v in [p * 0.65, p, q, p * 0.65, q, q * 0.65]: mesh.surface_add_vertex(v)
	mesh.surface_end()
	arc.mesh = mesh
	parent.add_child(arc)
	arc.global_position = from
	var tween := arc.create_tween()
	tween.tween_property(material, "albedo_color:a", 0.0, 0.22)
	tween.tween_callback(arc.queue_free)
