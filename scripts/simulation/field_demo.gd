extends Node3D

const Player = preload("res://scripts/simulation/field_player.gd")

var player: CharacterBody3D
var simulation: FieldSimulation
var views: Dictionary = {}
var status: Label

func _ready() -> void:
	simulation = FieldSimulation.new()
	add_child(simulation)
	for offset in range(3):
		simulation.spawn(Vector2i(3, 7 + offset))
	_box(Vector3(7.5, -0.2, 7.5), Vector3(16, 0.3, 16), Color("344b46"), true)
	_box(Vector3(23.5, -0.2, 7.5), Vector3(16, 0.3, 16), Color("394757"), true)
	for y in range(3, 13):
		_box(Vector3(12, 0.6, y), Vector3(0.95, 1.2, 0.95), Color("73818a"), true)
	_box(Vector3(3, 0.1, 8), Vector3(2, 0.2, 2), Color("dfb561"))
	_box(Vector3(28, 0.1, 8), Vector3(2, 0.2, 2), Color("63bbb2"))
	player = Player.new()
	player.name = "FieldPlayer"
	player.position = player.spawn_position
	add_child(player)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("8daeba")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_color = Color.WHITE
	environment.environment.ambient_light_energy = 0.5
	add_child(environment)
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-65, -25, 0)
	light.shadow_enabled = true
	add_child(light)
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := VBoxContainer.new()
	panel.position = Vector2(20, 20)
	layer.add_child(panel)
	status = Label.new()
	panel.add_child(status)
	var raid := Button.new()
	raid.text = "生成袭击者 / 中断搬运"
	raid.pressed.connect(func(): simulation.spawn(Vector2i(19, 8), 1))
	panel.add_child(raid)
	var supply := Button.new()
	supply.text = "补充 6 份物资"
	supply.pressed.connect(func(): simulation.stock += 6)
	panel.add_child(supply)
	var gate := CheckButton.new()
	gate.text = "暂停右侧区块接收（边界等待）"
	gate.toggled.connect(func(paused: bool): simulation.block_ready[1] = not paused)
	panel.add_child(gate)
	var reset := Button.new()
	reset.text = "重新开始"
	reset.pressed.connect(func(): get_tree().reload_current_scene())
	panel.add_child(reset)

func _physics_process(delta: float) -> void:
	simulation.step(delta)
	for unit: FieldUnit in simulation.units.values():
		if not views.has(unit.unit_id):
			var body := _box(Vector3.ZERO, Vector3(0.55, 1.1, 0.55), Color("6cdac3") if unit.faction == 0 else Color("ec7769"))
			var caption := Label3D.new()
			caption.position.y = 1.3
			caption.font_size = 26
			caption.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			body.add_child(caption)
			views[unit.unit_id] = body
		var body: MeshInstance3D = views[unit.unit_id]
		body.position = Vector3(unit.cell_position.x, 0.55, unit.cell_position.y)
		body.visible = unit.health > 0
		var brain: LimboHSM = simulation.brains[unit.unit_id]
		(body.get_child(0) as Label3D).text = "%s HP:%d\n%s | cargo:%d | B%d" % [unit.unit_id, unit.health, brain.get_active_state().name, unit.cargo, unit.block]
	status.text = "GECS + LimboAI / 本地现场闭环（非跨服）\n左：物资源  →  绕障  →  右：仓库\n库存 %d  已送达 %d  死亡掉落 %d  交接 %d  击杀 %d" % [simulation.stock, simulation.delivered, simulation.dropped, simulation.transfers, simulation.kills]

func _box(at: Vector3, size: Vector3, color: Color, solid: bool = false) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	instance.material_override = material
	instance.position = at
	add_child(instance)
	if solid:
		var body := StaticBody3D.new()
		var collider := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = size
		collider.shape = shape
		body.add_child(collider)
		instance.add_child(body)
	return instance
