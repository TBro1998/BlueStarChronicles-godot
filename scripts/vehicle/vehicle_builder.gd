extends RefCounted
## Turns a blueprint into geometry for the designer, presentation and the
## showcase. Each part instances its Blender scene (`VehicleArt`) rotated by the
## part orientation; without art (or with `use_art = false`) every cell becomes
## a 0.5m placeholder box. Every part node carries `vehicle_uid` /
## `vehicle_def` so later phases can attach damage, detach single parts and
## rebuild stats after losses.
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Chibi = preload("res://scripts/art/chibi_player.gd")
const VehicleArt = preload("res://scripts/art/vehicle_art.gd")
const CATEGORY := {
	"structure": Color("6f7480"), "armor": Color("8d949e"), "core": Color("d8a63c"),
	"power": Color("c96b32"), "locomotion": Color("2f3a44"), "utility": Color("3f8f7a"),
	"weapon": Color("a8332f")}

## Returns a Node3D whose origin is the vehicle origin: footprint centre on the
## ground plane, facing -Z. Node rotation is applied through cell placement, so
## part nodes stay axis-aligned; use `Parts.basis(rot)` for functional children.
static func build(blueprint, use_art := true) -> Node3D:
	var root := Node3D.new()
	root.name = "Vehicle"
	var stats: Dictionary = Rules.validate(blueprint).stats
	var origin = stats.get("origin", [0, 0, 0])
	var offset := Vector3(origin[0], origin[1], origin[2])
	for p in blueprint.get("parts", []):
		var def := str(p.get("def", ""))
		if not Parts.PARTS.has(def): continue
		var pos := Vector3i(int(p.pos[0]), int(p.pos[1]), int(p.pos[2]))
		var rot := int(p.get("rot", 0))
		var part := Node3D.new()
		part.name = "%d_%s" % [int(p.get("uid", 0)), def]
		part.position = Vector3(pos) * Parts.CELL - offset
		part.set_meta("vehicle_uid", int(p.get("uid", 0)))
		part.set_meta("vehicle_def", def)
		part.set_meta("vehicle_rotation", rot)
		root.add_child(part)
		var art := VehicleArt.instance(def, part) if use_art else null
		if art != null:
			art.basis = Parts.basis(rot)
			continue
		for c in Parts.cells(def, pos, rot):
			var piece := Chibi.piece(part, Vector3(Parts.CELL, Parts.CELL, Parts.CELL) * 0.98, (Vector3(c) - Vector3(pos)) * Parts.CELL, color(def))
			piece.name = "%d_%d_%d" % [c.x, c.y, c.z]
	return root

static func color(def: String) -> Color:
	return CATEGORY.get(str(Parts.PARTS[def].category), Color("8d949e"))

static func piece(root: Node3D, uid: int) -> Node3D:
	for part in root.get_children():
		if part.get_meta("vehicle_uid", -1) == uid: return part
	return null

## Matches the visuals of a saved instance to its blueprint: parts missing from
## `alive` are hidden rather than removed, so repairing restores them in place.
static func apply_damage(root: Node3D, alive: Array) -> void:
	for part in root.get_children():
		part.visible = int(part.get_meta("vehicle_uid", -1)) in alive
