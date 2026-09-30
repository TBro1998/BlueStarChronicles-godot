extends Node3D
## Replicated vehicles: one model per id from `resident_view.vehicles`, built
## from the blueprint cache and eased toward the confirmed pose. No local
## motion prediction; the server drives, this only smooths 5Hz updates.
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")
const Budget = preload("res://scripts/world/presentation_budget.gd")
const SNAP := 8.0 # metres; farther jumps (restart, rejoin) teleport
## Rad/s while moving for groups that do not roll on the ground; rolling groups
## (axle, run, head) turn by the distance the model actually travels.
const SPIN_RATES := {"spin": 18.0, "yaw": 0.7}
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
		if v.status == "arriving":
			# Carried in from another block; it appears once it is set down.
			model.visible = false
			caption.text = ""
			continue
		if v.status == "building":
			# Production shows at the factory door; the chassis is not out yet.
			model.visible = false
			node.position = factory_position(view, str(v.get("factory", "")))
			caption.position.y = 4.0
			caption.text = "%s · 生产中 %d%%" % [str(v.get("name", "")), roundi(float(v.get("progress", 0)) * 100)]
			caption.modulate = Color("f2cd6e")
			continue
		model.visible = true
		var alive = v.get("alive", null)
		var signature := JSON.stringify(alive) + str(v.status)
		if str(model.get_meta("condition", "")) != signature:
			model.set_meta("condition", signature)
			if alive is Array: Builder.apply_damage(model, alive)
			else:
				for part in model.get_children(): part.visible = true
			tint(model, v.status == "wrecked")
		var target: Vector3 = v.get("pos", node.position)
		var yaw := float(v.get("yaw", 0.0))
		var travel := 0.0
		if not node.has_meta("placed") or node.position.distance_to(target) > SNAP:
			node.position = target
			node.rotation.y = yaw
			node.set_meta("placed", true)
		else:
			var before := node.position
			node.position = node.position.lerp(target, ease)
			node.rotation.y = lerp_angle(node.rotation.y, yaw, ease)
			travel = (node.position - before).dot(-node.basis.z)
		if v.get("moving", false) and v.get("mobile", true):
			turn(model, delta, travel)
		var shot: Dictionary = v.get("shot", {})
		if not shot.is_empty() and int(shot.n) != int(node.get_meta("shot", 0)):
			if node.has_meta("shot"): tracer(node.position + Vector3.UP * 1.5, shot.to)
			node.set_meta("shot", int(shot.n))
		caption.position.y = 3.0
		var tags := []
		if v.status == "wrecked": tags.append("残骸")
		elif not v.get("mobile", true): tags.append("瘫痪")
		elif v.get("moving", false): tags.append("行驶中")
		elif v.get("result") == "blocked": tags.append("受阻")
		if v.status != "wrecked" and v.has("task"): tags.append({"harvest": "采集", "escort": "护卫"}.get(str(v.task), ""))
		if v.has("capacity") and int(v.get("cargo", 0)) > 0: tags.append("货 %d/%d" % [int(v.cargo), int(v.capacity)])
		caption.text = " · ".join([str(v.get("name", ""))] + tags.filter(func(tag): return not str(tag).is_empty()))
		caption.modulate = Color("8a8f96") if v.status == "wrecked" else (Color("9be3a4") if mine else Color("dde6ec"))

## Advances the model's turning pieces (VehicleArt MOV_ nodes); the caller does
## so only while the confirmed pose says `moving`. Presentation only: it writes
## the pieces' own bases, never the vehicle pose. `travel` is the signed distance
## the model moved forward (-Z) this frame: wheels, running gear and the cutter
## drum roll by it, the rotor and turret turn at SPIN_RATES.
static func turn(model: Node3D, delta: float, travel: float) -> void:
	if not model.has_meta("spinners"):
		var found: Array = []
		for piece: Node3D in model.find_children("MOV_*", "MeshInstance3D", true, false):
			var axis: Vector3 = piece.get_meta("spin_axis", Vector3.UP)
			# Rolling forward is a negative turn about the vehicle's +X; a part
			# placed back-to-front has its local axis flipped, hence the sign.
			var basis := Basis.IDENTITY
			var n: Node = piece.get_parent()
			while n != null and n != model:
				if n is Node3D: basis = (n as Node3D).basis * basis
				n = n.get_parent()
			var size := (piece as MeshInstance3D).mesh.get_aabb().size
			piece.set_meta("spin_roll", -(basis * axis).x / maxf(0.05, maxf(size.y, size.z) * 0.5))
			found.append(piece)
		model.set_meta("spinners", found)
	for piece: Node3D in model.get_meta("spinners"):
		var group := str(piece.get_meta("spin_group", ""))
		var step: float = SPIN_RATES[group] * delta if SPIN_RATES.has(group) else travel * float(piece.get_meta("spin_roll", 0.0))
		var angle := fmod(float(piece.get_meta("spin_angle", 0.0)) + step, TAU)
		piece.set_meta("spin_angle", angle)
		piece.basis = Basis(piece.get_meta("spin_axis", Vector3.UP), angle)

## Wrecks turn dark: a shared override on every mesh, cleared on repair.
static func tint(model: Node3D, wrecked: bool) -> void:
	var material: StandardMaterial3D = null
	if wrecked:
		material = StandardMaterial3D.new()
		material.albedo_color = Color("2b2825")
		material.roughness = 1.0
	for mesh in model.find_children("*", "GeometryInstance3D", true, false):
		(mesh as GeometryInstance3D).material_override = material

## Brief muzzle line for a turret volley (presentation only).
func tracer(from: Vector3, to: Vector3) -> void:
	if from.distance_to(to) < 0.1: return
	var line := MeshInstance3D.new()
	var mesh := ImmediateMesh.new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color("ffd27a")
	mesh.surface_begin(Mesh.PRIMITIVE_LINES, material)
	mesh.surface_add_vertex(from)
	mesh.surface_add_vertex(to)
	mesh.surface_end()
	line.mesh = mesh
	line.name = "Tracer"
	add_child(line)
	get_tree().create_timer(0.15).timeout.connect(line.queue_free)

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
