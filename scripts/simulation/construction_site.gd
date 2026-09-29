class_name ConstructionSite
extends Node3D
## Shared collision geometry, installed only with a stopped prediction baseline.
const Budget = preload("res://scripts/world/presentation_budget.gd")
const Art = preload("res://scripts/art/batch_01.gd")
var state: Dictionary = {"schema": 1, "revision": 0, "collision_revision": 0, "buildings": {}}
var grid_origin := Vector2.ZERO
var bodies: Dictionary = {}

func _process(_delta: float) -> void:
	for id: String in bodies:
		var tool := bodies[id].get_node_or_null("AssemblyArm") as Node3D
		if tool != null and tool.visible:
			tool.rotation.y = float(Time.get_ticks_msec()) * 0.0015

static func half_size(rotation: int) -> Vector2:
	return Vector2(2, 1) if rotation % 2 == 0 else Vector2(1, 2)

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
		# External work station is decoration, never a new authority obstacle.
		var station := Art.prop("processing_station", mesh, Vector3(2.8, 0, 0))
		station.name = "ProcessingStation"
		Budget.detail(station)
		var props := Art.prop("construction_props", mesh, Vector3(0, 0, -1.7))
		props.name = "ConstructionProps"
		Budget.detail(props)
		var arm := MeshInstance3D.new()
		arm.name = "AssemblyArm"
		var beam := BoxMesh.new()
		beam.size = Vector3(2.5, 0.2, 0.25)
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
			var block := BoxMesh.new()
			block.size = Vector3(3.8, 0.3 if kind == "farm" else 1.8, 1.8)
			mesh.mesh = block
			var material := StandardMaterial3D.new()
			material.albedo_color = Color("739345") if kind == "farm" else Color("e6efed")
			mesh.material_override = material
			mesh.position.y = -0.8 if kind == "farm" else 0.0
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
		bodies[id].get_node("Caption").text = (str({"farm": "农田", "hospital": "医院 · 医药生产", "scrap_store": "废料仓台", "outpost_core": "据点核心", "equipment_workshop": "装备工坊 · F3 制作", "vehicle_factory": "载具工厂 · F3 设计／排产"}.get(kind, kind)) + " · 已完成") if building.status == "completed" else "自动设备施工 %d/5" % int(building.get("progress", 0))

func snapshot() -> Dictionary:
	return {"state": state.duplicate(true), "origin": [grid_origin.x, grid_origin.y]}

func restore(payload: Dictionary) -> void:
	if payload.is_empty(): return
	install(payload.state, Vector2(payload.origin[0], payload.origin[1]))
