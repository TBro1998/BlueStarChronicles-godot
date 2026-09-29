extends Node3D
## Replicated vehicles: one model per id from `resident_view.vehicles`, built
## from the blueprint cache and eased toward the confirmed pose. No local
## motion prediction; the server drives, this only smooths 5Hz updates.
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")
const Budget = preload("res://scripts/world/presentation_budget.gd")
const SNAP := 8.0 # metres; farther jumps (restart, rejoin) teleport
var session: LifecycleSession
var font: Font
var nodes: Dictionary = {} # id -> Node3D holding "Model" (optional) and "Caption"

func _process(delta: float) -> void:
	if session == null or session.resident_view.is_empty(): return
	var view := session.resident_view
	var vehicles: Dictionary = view.get("vehicles", {})
	for id in nodes.keys():
		if not vehicles.has(id):
			nodes[id].queue_free()
			nodes.erase(id)
	var ease := 1.0 - exp(-10.0 * delta)
	for id: String in vehicles:
		var v: Dictionary = vehicles[id]
		var node: Node3D = nodes.get(id)
		if node == null:
			node = Node3D.new()
			node.name = id
			add_child(node)
			var caption := Label3D.new()
			caption.name = "Caption"
			caption.font = font
			caption.font_size = 30
			caption.pixel_size = 0.01
			caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			Budget.detail(caption, Budget.LABEL_END)
			node.add_child(caption)
			nodes[id] = node
		# The model follows the blueprint cache; rebuild when the content arrives.
		var model := node.get_node_or_null("Model") as Node3D
		var cached: bool = session.vehicle_blueprint_cache.has(str(v.hash))
		if model == null or str(model.get_meta("hash", "")) != (str(v.hash) if cached else ""):
			if model != null: model.free()
			model = Builder.build(session.vehicle_blueprint_cache[str(v.hash)]) if cached else placeholder()
			model.name = "Model"
			model.set_meta("hash", str(v.hash) if cached else "")
			node.add_child(model)
		var caption := node.get_node("Caption") as Label3D
		var mine: bool = v.owner == session.own_id
		if v.status == "building":
			# Production shows at the factory door; the chassis is not out yet.
			model.visible = false
			node.position = factory_position(view, str(v.get("factory", "")))
			caption.position.y = 4.0
			caption.text = "%s · 生产中 %d%%" % [str(v.get("name", "")), roundi(float(v.get("progress", 0)) * 100)]
			caption.modulate = Color("f2cd6e")
			continue
		model.visible = true
		var target: Vector3 = v.get("pos", node.position)
		var yaw := float(v.get("yaw", 0.0))
		if not node.has_meta("placed") or node.position.distance_to(target) > SNAP:
			node.position = target
			node.rotation.y = yaw
			node.set_meta("placed", true)
		else:
			node.position = node.position.lerp(target, ease)
			node.rotation.y = lerp_angle(node.rotation.y, yaw, ease)
		caption.position.y = 3.0
		var state: String = "行驶中" if v.get("moving", false) else {"blocked": "受阻"}.get(str(v.get("result", "")), "")
		caption.text = str(v.get("name", "")) + ("" if state.is_empty() else " · " + state)
		caption.modulate = Color("9be3a4") if mine else Color("dde6ec")

func factory_position(view: Dictionary, id: String) -> Vector3:
	var b: Dictionary = view.get("construction", {}).get("buildings", {}).get(id, {})
	if b.is_empty(): return Vector3.ZERO
	var origin: Array = view.get("construction_origin", [0, 0])
	return Vector3(float(origin[0]) + float(b.cell[0]) * 2, float(b.height), float(origin[1]) + float(b.cell[1]) * 2)

## Stand-in until the reliable blueprint push arrives (normally one view).
static func placeholder() -> Node3D:
	var root := Node3D.new()
	var box := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(1.5, 1.0, 2.0)
	box.mesh = mesh
	box.position.y = 0.5
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("6f7480")
	box.material_override = material
	root.add_child(box)
	return root
