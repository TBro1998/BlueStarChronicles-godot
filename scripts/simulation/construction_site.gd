class_name ConstructionSite
extends Node3D
## Shared collision geometry, installed only with a stopped prediction baseline.
const Budget = preload("res://scripts/world/presentation_budget.gd")
const Art = preload("res://scripts/art/batch_01.gd")
var state: Dictionary = {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {}}
var grid_origin := Vector2.ZERO
var bodies: Dictionary = {}
var presented_shots: Dictionary = {} # building id -> last tracer sequence
var _aim: Dictionary = {} # firing building id -> last authoritative aim point
var _bearings: Dictionary = {} # firing building id -> smoothed head yaw
var _heads: Dictionary = {} # firing building id -> cached head node (null once resolved)

## Draws one tracer per newly observed turret volley. Presentation only: the
## sequence number is what makes a dropped frame lose nothing, and no shot is
## ever predicted from local input.
func present_shots(shots: Dictionary) -> void:
	for id: String in shots:
		var shot: Dictionary = shots[id]
		var sequence := int(shot.get("n", 0))
		if sequence == 0 or sequence == int(presented_shots.get(id, 0)): continue
		var first := not presented_shots.has(id)
		presented_shots[id] = sequence
		if first or not bodies.has(id): continue
		_aim[id] = shot.get("to", Vector3.ZERO)
		var muzzle := muzzle_point(bodies[id])
		tracer(muzzle, _aim[id])

## Gun height of a built emplacement: the pedestal top, where the art sits.
func muzzle_point(body: Node3D) -> Vector3:
	var emplacement := body.get_node_or_null("TurretEmplacement") as Node3D
	return (emplacement.global_position if emplacement != null else body.global_position) + Vector3.UP * 1.4

## Short-lived unshaded line, matching the vehicle tracer look.
func tracer(from: Vector3, to: Vector3) -> void:
	if from.distance_to(to) < 0.1: return
	var line := MeshInstance3D.new()
	line.name = "Tracer"
	var mesh := ImmediateMesh.new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color("ffd27a")
	mesh.surface_begin(Mesh.PRIMITIVE_LINES, material)
	mesh.surface_add_vertex(from)
	mesh.surface_add_vertex(to)
	mesh.surface_end()
	line.mesh = mesh
	add_child(line)
	get_tree().create_timer(0.15).timeout.connect(line.queue_free)

func _process(_delta: float) -> void:
	for id: String in bodies:
		var tool := bodies[id].get_node_or_null("AssemblyArm") as Node3D
		if tool != null and tool.visible:
			tool.rotation.y = float(Time.get_ticks_msec()) * 0.0015
		if not _aim.has(id): continue
		# Found once per building: a per-frame find_children across the whole
		# site would scale with the 128-building cap.
		if not _heads.has(id): _heads[id] = turret_head(bodies[id])
		var head: Node3D = _heads[id]
		if head != null: head.rotation.y = _turret_yaw(id, head)

## Turret head node of a built emplacement, or null when absent.
func turret_head(body: Node) -> Node3D:
	var emplacement := body.get_node_or_null("TurretEmplacement")
	if emplacement == null: return null
	var art := emplacement.get_node_or_null("Art")
	if art == null: return null
	for piece: Node3D in art.find_children("MOV_*", "MeshInstance3D", true, false):
		if str(piece.get_meta("spin_group", "")) == "yaw": return piece
	return null

## Planar bearing from the gun at `from` to `to`, minus the parent chain's yaw,
## because the piece is turned in its own parent's space. Falls back to the last
## bearing so a missing target never snaps the head to north.
func _turret_yaw(id: String, head: Node3D) -> float:
	var target: Variant = _aim.get(id)
	if target == null: return float(_bearings.get(id, 0.0))
	var from := head.global_position
	var bearing := atan2(-(target.x - from.x), -(target.z - from.z))
	var parent_yaw := 0.0
	var node: Node = head.get_parent()
	while node != null and node != self:
		if node is Node3D: parent_yaw += (node as Node3D).global_rotation.y
		node = node.get_parent()
	_bearings[id] = bearing - parent_yaw
	return float(_bearings[id])

## Last authoritative aim point per firing building, published with the volley.
func set_aim(points: Dictionary) -> void:
	for id: String in points: _aim[id] = points[id]

## Half extents of a building footprint in metres. Every building is one 2x2m
## cell (2026-10-17), so rotation no longer changes the footprint: it only turns
## the art. Kept as a function because callers still pass the stored rotation.
static func half_size(_rotation: int) -> Vector2:
	return Vector2(1, 1)

static func contains_point(building: Dictionary, point: Vector2, margin: float = 0.0) -> bool:
	var center := Vector2(building.cell[0], building.cell[1]) * 2.0
	var extent := half_size(int(building.rotation)) + Vector2.ONE * margin
	var delta := (point - center).abs()
	return delta.x <= extent.x and delta.y <= extent.y

func install(value: Dictionary, origin: Vector2) -> void:
	state = value.duplicate(true)
	grid_origin = origin
	for body: StaticBody3D in bodies.values():
		remove_child(body)
		body.queue_free()
	bodies.clear()
	for id: String in state.get("buildings", {}):
		var building: Dictionary = state.buildings[id]
		if building.status == "cancelled": continue
		var body := StaticBody3D.new()
		body.collision_layer = 1
		body.collision_mask = 0
		body.add_to_group("camera_occluder")
		body.set_meta("building_id", id)
		body.position = Vector3(origin.x + float(building.cell[0]) * 2.0, float(building.height) + 1.0, origin.y + float(building.cell[1]) * 2.0)
		var size := half_size(int(building.rotation)) * 2.0
		var shape := BoxShape3D.new()
		shape.size = Vector3(size.x, 2.0, size.y)
		var collision := CollisionShape3D.new()
		collision.shape = shape
		body.add_child(collision)
		var mesh := MeshInstance3D.new()
		mesh.name = "BuildingArt"
		mesh.mesh = Art.mesh("construction_frame")
		mesh.position.y = -1.0
		mesh.rotation.y = float(building.rotation) * PI / 2.0
		body.add_child(mesh)
		# Decoration only, never a new authority obstacle. Both were placed
		# outside the old 4x2m block; a 2x2m cell has no outside, so they sit
		# within the footprint and shrink with the art's 0.5 X compression.
		var station := Art.prop("processing_station", mesh, Vector3(0.1, 0, 0))
		station.name = "ProcessingStation"
		station.scale = Vector3(0.5, 1, 1)
		Budget.detail(station)
		var props := Art.prop("construction_props", mesh, Vector3(0, 0, -0.2))
		props.name = "ConstructionProps"
		props.scale = Vector3(0.5, 1, 0.5)
		Budget.detail(props)
		var arm := MeshInstance3D.new()
		arm.name = "AssemblyArm"
		var beam := BoxMesh.new()
		beam.size = Vector3(1.8, 0.2, 0.25)
		arm.mesh = beam
		arm.position.y = 1.3
		var tool_material := StandardMaterial3D.new()
		tool_material.albedo_color = Color("f8d580")
		arm.material_override = tool_material
		Budget.detail(arm)
		body.add_child(arm)
		var caption := Label3D.new()
		caption.name = "Caption"
		caption.position.y = 2.0
		caption.font_size = 32
		caption.pixel_size = 0.01
		caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		Budget.detail(caption, Budget.LABEL_END)
		body.add_child(caption)
		add_child(body)
		bodies[id] = body
	refresh(value)

func refresh(value: Dictionary) -> void:
	# Progress/status may change freely; the collider set must match this baseline.
	if int(value.get("collision_revision", 0)) != int(state.get("collision_revision", 0)): return
	var previous := state
	state = value.duplicate(true)
	for id: String in bodies:
		var building: Dictionary = state.buildings[id]
		var mesh := bodies[id].get_child(1) as MeshInstance3D
		var old: Dictionary = previous.get("buildings", {}).get(id, {})
		# Shared mesh resources/materials survive unchanged 5Hz views. A visual
		# stage swap never changes the body, prediction baseline or collision.
		if mesh.has_meta("stage") and old.get("status") == building.status and old.get("progress", 0) == building.get("progress", 0):
			continue
		mesh.set_meta("stage", building.status)
		mesh.mesh = Art.mesh("scrap_store" if building.status == "completed" else "construction_frame")
		var kind := str(building.get("type", "scrap_store"))
		if building.status == "completed" and kind in ["farm", "hospital"]:
			# One 2x2m cell: a 1.9m block leaves a hair of clearance inside the
			# 2m collider so neighbouring cells stay visually separate.
			var block := BoxMesh.new()
			block.size = Vector3(1.9, 0.3 if kind == "farm" else 1.8, 1.9)
			mesh.mesh = block
			var material := StandardMaterial3D.new()
			material.albedo_color = Color("739345") if kind == "farm" else Color("e6efed")
			mesh.material_override = material
			mesh.position.y = -0.1 if kind == "farm" else -0.9
		if kind == "equipment_workshop":
			var workshop := mesh.get_node_or_null("EquipmentWorkshopArt")
			if building.status == "completed":
				mesh.mesh = null
				if workshop == null: workshop = preload("res://scripts/art/chibi_player.gd").workshop(mesh)
			if workshop != null: workshop.visible = building.status == "completed"
		if kind == "vehicle_factory":
			# Loaded lazily: the rules-only server export ships no vehicle art.
			var factory := mesh.get_node_or_null("Art")
			if building.status == "completed" and factory == null:
				factory = load("res://scripts/art/vehicle_art.gd").instance("vehicle_factory", mesh)
			if factory != null:
				mesh.mesh = null
				factory.visible = building.status == "completed"
				if not factory.visible: mesh.mesh = Art.mesh("construction_frame")
		if kind == "turret":
			# Reuses the vehicle turret part on a procedural pedestal, so the
			# defense emplacement reads as a built structure rather than a
			# vehicle. Loaded lazily: the rules-only server export ships no art.
			mesh.mesh = null
			mesh.material_override = null
			var emplacement := bodies[id].get_node_or_null("TurretEmplacement") as Node3D
			if emplacement == null:
				emplacement = Node3D.new()
				emplacement.name = "TurretEmplacement"
				bodies[id].add_child(emplacement)
				var pedestal := MeshInstance3D.new()
				pedestal.name = "Pedestal"
				var block := BoxMesh.new()
				block.size = Vector3(1.7, 1.0, 1.7)
				pedestal.mesh = block
				var concrete := StandardMaterial3D.new()
				concrete.albedo_color = Color("9aa3a3")
				pedestal.material_override = concrete
				pedestal.position.y = 0.5
				Budget.detail(pedestal)
				emplacement.add_child(pedestal)
				if ResourceLoader.exists("res://scripts/art/vehicle_art.gd"):
					var gun: Node3D = load("res://scripts/art/vehicle_art.gd").instance("turret", emplacement)
					if gun != null:
						gun.position.y = 1.0
						# The 0.5m part cells are authored for a small chassis; a
						# 2x2m emplacement mounts the same gun at roughly 2x.
						gun.scale = Vector3.ONE * 2.0
						# The spawned art is a plain container: budget the meshes it holds
						# instead, since detail() only accepts drawable instances.
						for piece: GeometryInstance3D in gun.find_children("*", "GeometryInstance3D", true, false):
							Budget.detail(piece)
			emplacement.visible = building.status == "completed"
			mesh.mesh = Art.mesh("construction_frame") if building.status != "completed" else null
		if kind == "wall":
			# A single 2x2m barrier block: deliberately one solid cell, not a
			# spliced segment, per the 2026-10-17 placement decision.
			var barrier_mesh := BoxMesh.new()
			barrier_mesh.size = Vector3(2, 2, 2) if building.status == "completed" else Vector3(1.6, 1.2, 1.6)
			mesh.mesh = barrier_mesh
			var barrier := StandardMaterial3D.new()
			barrier.albedo_color = Color("8d949b") if building.status == "completed" else Color("5d6469")
			mesh.material_override = barrier
			# The body sits one metre above the ground and the mesh hangs 1m below
			# its origin, so a full 2m block lands exactly on the surface.
			mesh.position.y = -1.0 if building.status == "completed" else -0.7
		if kind == "outpost_core":
			var material := StandardMaterial3D.new()
			material.albedo_color = Color("428c9e") if building.status == "completed" else Color("c99b53")
			mesh.material_override = material
			if bodies[id].get_node_or_null("OutpostBeacon") == null:
				var beacon := MeshInstance3D.new()
				beacon.name = "OutpostBeacon"
				var mast := CylinderMesh.new()
				mast.top_radius = 0.12
				mast.bottom_radius = 0.18
				mast.height = 3.0
				beacon.mesh = mast
				beacon.position.y = 2.0
				beacon.material_override = material
				bodies[id].add_child(beacon)
			bodies[id].get_node("OutpostBeacon").visible = building.status == "completed"
		mesh.get_node("ProcessingStation").visible = building.status == "completed" and kind == "scrap_store"
		mesh.get_node("ConstructionProps").visible = building.status != "completed"
		bodies[id].get_node("AssemblyArm").visible = building.status == "constructing"
		bodies[id].get_node("Caption").text = (str({"farm": "农田", "hospital": "医院 · 医药生产", "scrap_store": "废料仓台", "outpost_core": "据点核心", "equipment_workshop": "装备工坊 · F3 制作", "vehicle_factory": "载具工厂 · F3 设计／排产", "turret": "炮塔", "wall": "围墙"}.get(kind, kind)) + " · 已完成") if building.status == "completed" else "自动设备施工 %d/5" % int(building.get("progress", 0))

func snapshot() -> Dictionary:
	return {"state": state.duplicate(true), "origin": [grid_origin.x, grid_origin.y]}

func restore(payload: Dictionary) -> void:
	if payload.is_empty(): return
	install(payload.state, Vector2(payload.origin[0], payload.origin[1]))
