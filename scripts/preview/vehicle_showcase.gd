extends Node3D
## Offline blueprint inspection. Renders every built-in template from the rule
## kernel and prints its derived stats, so a rule change is visible as a change
## in the picture and in the numbers. No server connection, no save changes.
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Templates = preload("res://scripts/vehicle/vehicle_templates.gd")
const Chibi = preload("res://scripts/art/chibi_player.gd")
const SPACING := 6.5
var vehicles: Array[Node3D] = []
var captions: Array[Label3D] = []

func _ready() -> void:
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("172b3d")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color("e3e9ef")
	settings.ambient_light_energy = 0.45
	environment.environment = settings
	add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45, -30, 0)
	sun.light_energy = 0.9
	sun.shadow_enabled = true
	add_child(sun)
	Chibi.piece(self, Vector3(40, 0.2, 24), Vector3(0, -0.1, 0), Color("284454"))
	var camera := Camera3D.new()
	camera.position = Vector3(6, 8, 15)
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 15
	add_child(camera)
	camera.look_at(Vector3(0, 1.0, 0))
	camera.current = true
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	var first := -SPACING
	for i in Templates.ORDER.size():
		var id: String = Templates.ORDER[i]
		var blueprint := Templates.blueprint(id)
		var report := Rules.validate(blueprint)
		var stats: Dictionary = report.stats
		var model := Builder.build(blueprint)
		model.position = Vector3(first + i * SPACING, 0, 0)
		model.rotation.y = 0.35
		add_child(model)
		vehicles.append(model)
		var label := Label3D.new()
		label.font = font
		label.text = "%s  %s\n%s" % ["ABC"[i], Templates.NAMES[id], summary(stats)]
		label.position = model.position + Vector3(0, 3.4, 0)
		label.font_size = 26
		label.pixel_size = 0.01
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		add_child(label)
		captions.append(label)
		print("VEHICLE_STATS ", id, " errors=", report.errors, " ", JSON.stringify(stats))
	var layer := CanvasLayer.new()
	add_child(layer)
	var title := Label.new()
	title.position = Vector2(32, 24)
	title.add_theme_font_override("font", font)
	title.add_theme_font_size_override("font_size", 28)
	title.text = "载具蓝图 → 规则校验 → 派生属性"
	layer.add_child(title)
	var help := Label.new()
	help.position = Vector2(32, 76)
	help.add_theme_font_override("font", font)
	help.add_theme_font_size_override("font_size", 18)
	help.text = "自由拼装部件，属性全部由纯函数派生；离线外观预览，不修改存档\n蓝图格式 schema=1 · 部件上限 %d · 装配空间 8×4×8m · 必须有且只有一个控制核心" % Rules.Parts.MAX_PARTS
	layer.add_child(help)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--focus="):
			var index := clampi(int(arg.trim_prefix("--focus=")), 0, vehicles.size() - 1)
			camera.size = 7.0
			camera.position = vehicles[index].position + Vector3(3.5, 3.5, 6.5)
			camera.look_at(vehicles[index].position + Vector3(0, 1.0, 0))
			title.hide()
			help.hide()
			for caption in captions: caption.hide()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture="): _capture(arg.trim_prefix("--capture="))

## One-line readout of the numbers a designer cares about most.
static func summary(stats: Dictionary) -> String:
	if stats.is_empty(): return "蓝图无效"
	return "质量 %dkg · 装甲 %d · 生命 %d · 火力 %d\n速度 %.1fm/s · 转向 %.0f°/s · 爬坡 %.0f° · 载货 %d · %s" % [
		int(stats.mass), int(stats.armor), int(stats.health), int(stats.damage),
		float(stats.speed), float(stats.turn), float(stats.slope), int(stats.cargo), str(stats.nav_class)]

func _capture(path: String) -> void:
	await get_tree().create_timer(0.5).timeout
	await RenderingServer.frame_post_draw
	var error := get_viewport().get_texture().get_image().save_png(path)
	print("VEHICLE_PREVIEW ", path, " result=", error)
	get_tree().quit(error)
