class_name FieldTerrainSite
extends Node3D
## Local-only experiment on the loaded block, never a second economy authority.
var navigation: FieldTerrainNavigation
var observer: PreviewObserver
var simulation: FieldSimulation
var views: Dictionary = {}
var waiting := 0

func _ready() -> void:
	simulation = FieldSimulation.new()
	simulation.terrain_navigation = navigation
	simulation.movement_guard = _can_move
	add_child(simulation)
	_marker(navigation.source, "物资源 / 本地实验", Color("dfb561"))
	_marker(navigation.depot, "仓库 / 本地实验", Color("63bbb2"))
	for offset in [Vector2i.ZERO, Vector2i.LEFT, Vector2i.RIGHT]:
		simulation.spawn(navigation.source + offset)

func _floor(cell: Vector2) -> Dictionary:
	var at := navigation.world_xz(cell)
	return observer.floor_hit(Vector3(at.x, 0, at.y))

func _can_move(from: Vector2, to: Vector2) -> bool:
	var hit := _floor(to)
	if hit.is_empty() or hit.normal.y < cos(deg_to_rad(30.0)):
		waiting += 1
		return false
	var previous := _floor(from)
	if previous.is_empty():
		waiting += 1
		return false
	var distance := from.distance_to(to) * FieldTerrainNavigation.CELL
	if absf(hit.position.y - previous.position.y) > distance * FieldTerrainNavigation.MAX_SLOPE + 0.05:
		waiting += 1
		return false
	return true

func _physics_process(delta: float) -> void:
	waiting = 0
	simulation.step(delta)
	for unit: FieldUnit in simulation.units.values():
		if not views.has(unit.unit_id):
			var body := MeshInstance3D.new()
			var capsule := CapsuleMesh.new()
			capsule.radius = 0.35
			capsule.height = 1.8
			body.mesh = capsule
			var material := StandardMaterial3D.new()
			material.albedo_color = Color("6cdac3") if unit.faction == 0 else Color("ec7769")
			body.material_override = material
			var label := Label3D.new()
			label.position.y = 1.6
			label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			label.font_size = 28
			label.pixel_size = 0.012
			body.add_child(label)
			add_child(body)
			views[unit.unit_id] = body
		var body: MeshInstance3D = views[unit.unit_id]
		var hit := _floor(unit.cell_position)
		body.visible = unit.health > 0 and not hit.is_empty()
		if not hit.is_empty():
			body.position = hit.position + Vector3.UP * 0.9
		var brain: LimboHSM = simulation.brains[unit.unit_id]
		(body.get_child(0) as Label3D).text = "%s HP:%d\n%s  携带:%d" % [unit.unit_id, unit.health, brain.get_active_state().name, unit.cargo]

func _marker(cell: Vector2i, text: String, color: Color) -> void:
	var hit := _floor(Vector2(cell))
	if hit.is_empty():
		return
	var label := Label3D.new()
	label.text = text
	label.modulate = color
	label.font_size = 48
	label.pixel_size = 0.012
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.position = hit.position + Vector3.UP * 3.0
	add_child(label)

func focus_resident() -> void:
	for unit: FieldUnit in simulation.units.values():
		if unit.health <= 0 or unit.faction != 0:
			continue
		var hit := _floor(unit.cell_position)
		if hit.is_empty():
			continue
		observer.set_flying()
		observer.position = hit.position + Vector3(0, 14, 18)
		observer.rotation.y = 0.0
		observer.camera.rotation_degrees.x = -38
		return

func spawn_raider() -> bool:
	return simulation.spawn(navigation.depot, 1) != null

func summary() -> String:
	return "本地居民实验（不记入在线经济）· 库存 %d / 已交付 %d / 掉落 %d / 击杀 %d%s" % [simulation.stock, simulation.delivered, simulation.dropped, simulation.kills, " · 等待地形碰撞" if waiting > 0 else ""]
