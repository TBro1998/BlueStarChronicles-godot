extends Node3D
## Progressive assembly: plush core → torso + individual modules → complete humanoid.
## Origin at feet; the original equipped humanoid and gameplay colliders are unchanged.
const PlushCore = preload("res://scripts/art/plush_core.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
const SKIN := Color("f3c5a1")
const SUIT := Color("397f91")
const METAL := Color("d3e5e9")
const DARK := Color("23394d")
const GLOW := Color("63eee0")
var parts: Dictionary = {}
var right_hand: Node3D
var left_hand: Node3D
var legs: Array[Node3D] = []
var phase := 0.0
var reaction := 0.0
var shield: MeshInstance3D
var plush: Node3D
var human_head: Node3D
var torso_base: MeshInstance3D
var tool_mount: Node3D
var complete := false

static func piece(parent: Node3D, size: Vector3, at: Vector3, color: Color, rounded := false) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	if rounded:
		var mesh := SphereMesh.new()
		mesh.radius = 0.5
		mesh.height = 1.0
		mesh.radial_segments = 16
		mesh.rings = 8
		node.mesh = mesh
		node.scale = size
	else:
		var mesh := BoxMesh.new()
		mesh.size = size
		node.mesh = mesh
	node.position = at
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.65
	node.material_override = material
	parent.add_child(node)
	return node

func _ready() -> void:
	name = "ChibiPlayer"
	plush = PlushCore.new()
	add_child(plush)
	torso_base = piece(self, Vector3(0.61, 0.68, 0.4), Vector3(0, 0.83, 0), SUIT, true)
	human_head = Node3D.new()
	human_head.name = "CompletedHumanHead"
	add_child(human_head)
	piece(human_head, Vector3(0.86, 0.85, 0.73), Vector3(0, 1.43, 0), SKIN, true)
	piece(human_head, Vector3(0.89, 0.40, 0.74), Vector3(0, 1.70, 0.03), DARK, true)
	for side in [-1.0, 1.0]:
		piece(human_head, Vector3(0.12, 0.17, 0.05), Vector3(side * 0.17, 1.44, -0.355), DARK, true)
		piece(human_head, Vector3(0.036, 0.05, 0.02), Vector3(side * 0.17 - 0.017, 1.47, -0.38), Color.WHITE, true)
		piece(human_head, Vector3(0.13, 0.06, 0.025), Vector3(side * 0.28, 1.32, -0.30), Color("e7a28d"), true)
	piece(human_head, Vector3(0.10, 0.028, 0.03), Vector3(0, 1.27, -0.35), DARK, true)
	for part in Equipment.ARMOR_ORDER:
		var root := Node3D.new()
		root.name = part.to_pascal_case() + "Armor"
		parts[part] = root
		add_child(root)
		root.hide()
	piece(parts.head, Vector3(0.99, 0.43, 0.86), Vector3(0, 1.76, 0.015), METAL, true)
	piece(parts.head, Vector3(0.96, 0.085, 0.82), Vector3(0, 1.60, -0.02), SUIT)
	piece(parts.head, Vector3(0.14, 0.12, 0.10), Vector3(0, 1.69, -0.44), GLOW)
	piece(parts.head, Vector3(0.045, 0.34, 0.045), Vector3(0.42, 1.94, 0), DARK)
	piece(parts.head, Vector3.ONE * 0.10, Vector3(0.42, 2.12, 0), GLOW, true)
	piece(parts.torso, Vector3(0.72, 0.53, 0.52), Vector3(0, 0.91, 0), METAL, true)
	piece(parts.torso, Vector3(0.39, 0.30, 0.10), Vector3(0, 0.94, -0.25), SUIT)
	piece(parts.torso, Vector3(0.13, 0.16, 0.03), Vector3(0, 0.96, -0.31), GLOW)
	for side in [-1.0, 1.0]:
		var arm: Node3D = parts.right_hand if side > 0 else parts.left_hand
		arm.position = Vector3(side * 0.37, 1.05, 0)
		piece(arm, Vector3(0.24, 0.37, 0.26), Vector3(0, -0.13, 0), SUIT, true)
		piece(arm, Vector3.ONE * 0.23, Vector3(0, -0.34, -0.03), SKIN, true)
		if side > 0: right_hand = arm
		else: left_hand = arm
		var glove := piece(arm, Vector3(0.30, 0.29, 0.30), Vector3(0, -0.30, -0.03), METAL, true)
		glove.name = "Glove"
		glove.hide()
		piece(glove, Vector3(0.5, 0.2, 0.15), Vector3(0, 0, -0.46), SUIT)
		var leg: Node3D = parts.right_foot if side > 0 else parts.left_foot
		leg.position = Vector3(side * 0.18, 0.51, 0)
		legs.append(leg)
		piece(leg, Vector3(0.24, 0.31, 0.26), Vector3(0, -0.14, 0), DARK, true)
		piece(leg, Vector3(0.28, 0.18, 0.37), Vector3(0, -0.40, -0.06), DARK, true)
		var boot := piece(leg, Vector3(0.34, 0.29, 0.43), Vector3(0, -0.34, -0.06), METAL, true)
		boot.name = "Boot"
		boot.hide()
		piece(boot, Vector3(0.8, 0.12, 0.8), Vector3(0, -0.35, 0), SUIT)
	piece(parts.shield, Vector3(0.16, 0.50, 0.32), Vector3(-0.46, 0.86, 0), SUIT, true)
	shield = piece(parts.shield, Vector3(1.25, 1.65, 0.95), Vector3(0, 0.94, 0), Color(0.25, 0.9, 1, 0.16), true)
	var material := shield.material_override as StandardMaterial3D
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	shield.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	tool_mount = Node3D.new()
	tool_mount.name = "ToolMount"
	add_child(tool_mount)
	set_loadout({})

func set_loadout(profile: Dictionary) -> void:
	for part in parts: parts[part].visible = Equipment.wearing(profile, part)
	complete = Equipment.humanoid_complete(profile)
	plush.visible = not complete
	human_head.visible = complete
	var torso := Equipment.wearing(profile, "torso")
	torso_base.visible = torso
	# The core docks on the chassis; it is not replaced by a human head until complete.
	plush.scale = Vector3.ONE * (0.76 if torso else 1.0)
	plush.position.y = 0.72 if torso else 0.0
	parts.head.scale = Vector3.ONE if complete else Vector3(1.12, 1.0, 1.12)
	for arm in [right_hand, left_hand]: arm.get_node("Glove").show()
	for leg in legs: leg.get_node("Boot").show()
	if shield != null: shield.visible = Equipment.shield_points(profile) > 0
	_update_tool_mount()

func _update_tool_mount() -> void:
	# Tools remain usable as a hovering core attachment even without a right arm.
	tool_mount.transform = right_hand.transform if right_hand.visible else Transform3D(Basis.IDENTITY, Vector3(0.65, 1.15, -0.05))

func one_shot(_clip: String) -> void:
	reaction = 0.2

func face_and_shoot(target: Vector3) -> void:
	var direction := target - global_position
	rotation.y = atan2(-direction.x, -direction.z)
	one_shot("shoot")

## `activity` is `"swim"` while the body is swimming (see `swimming.gd`); anything else walks.
func present(delta: float, movement: Vector3, activity := "idle", _carrying := false, dead := false) -> void:
	rotation.z = lerp_angle(rotation.z, -PI * 0.45 if dead else 0.0, minf(1.0, delta * 10))
	var swimming := activity == "swim" and not dead
	var speed := Vector2(movement.x, movement.z).length() / maxf(delta, 0.001)
	var moving := speed > 0.1
	# A swimmer leans into the stroke when moving and stays upright treading water.
	rotation.x = lerp_angle(rotation.x, (-0.7 if moving else -0.15) if swimming else 0.0, minf(1.0, delta * 6))
	if dead: return
	if plush.visible: plush.present(delta, moving)
	if moving:
		rotation.y = lerp_angle(rotation.y, atan2(-movement.x, -movement.z), minf(1.0, delta * 14))
	if swimming:
		# Arms reach forward and pull back alternately; legs flutter. Slower when treading water.
		phase += delta * (7.0 if moving else 3.5)
		for i in legs.size(): legs[i].rotation.x = sin(phase * 2.0) * 0.35 * (-1 if i == 0 else 1)
		if right_hand != null: right_hand.rotation.x = -1.6 + sin(phase) * 1.2
		if left_hand != null: left_hand.rotation.x = -1.6 - sin(phase) * 1.2
		_update_tool_mount()
		reaction = maxf(0, reaction - delta)
		return
	phase += delta * (14 if speed > 7 else 9)
	var swing := sin(phase) * minf(0.7, speed * 0.1) if moving else 0.0
	for i in legs.size(): legs[i].rotation.x = swing * (-1 if i == 0 else 1)
	if right_hand != null: right_hand.rotation.x = -swing - (0.7 if reaction > 0 else 0.0)
	if left_hand != null: left_hand.rotation.x = swing
	_update_tool_mount()
	reaction = maxf(0, reaction - delta)

static func workshop(parent: Node3D) -> Node3D:
	var root := Node3D.new()
	root.name = "EquipmentWorkshopArt"
	parent.add_child(root)
	piece(root, Vector3(3.9, 0.18, 1.9), Vector3(0, 0.10, 0), DARK)
	piece(root, Vector3(3.5, 0.65, 1.35), Vector3(0, 0.47, 0), SUIT)
	piece(root, Vector3(3.7, 0.15, 1.55), Vector3(0, 0.85, 0), METAL)
	for x in [-1.65, 1.65]:
		piece(root, Vector3(0.16, 1.15, 0.16), Vector3(x, 1.35, 0.65), DARK)
	piece(root, Vector3(3.7, 0.32, 0.40), Vector3(0, 1.84, 0.60), SUIT)
	for x in [-1.2, -0.6, 0.0, 0.6, 1.2]:
		piece(root, Vector3(0.25, 0.08, 0.08), Vector3(x, 1.85, 0.37), GLOW)
	# Helmet, breastplate and paired gauntlets on the assembly bench.
	piece(root, Vector3(0.58, 0.40, 0.55), Vector3(-1.05, 1.10, 0), METAL, true)
	piece(root, Vector3(0.60, 0.55, 0.30), Vector3(0, 1.15, 0), METAL, true)
	for x in [0.8, 1.15]: piece(root, Vector3(0.22, 0.27, 0.28), Vector3(x, 1.05, 0), GLOW, true)
	return root
