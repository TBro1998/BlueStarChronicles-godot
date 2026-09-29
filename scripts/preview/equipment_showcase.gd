extends Node3D
## Offline assembly inspection. No server connection or player-save changes.
const Avatar = preload("res://scripts/art/chibi_player.gd")
const Equipment = preload("res://scripts/player/equipment.gd")
var models: Array[Node3D] = []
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
	Avatar.piece(self, Vector3(19, 0.2, 6), Vector3(0, -0.2, 0), Color("284454"))
	var camera := Camera3D.new()
	camera.position = Vector3(4, 6.5, 14)
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 16
	add_child(camera)
	camera.look_at(Vector3(0, 0.9, 0))
	camera.current = true
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	var stages := [[], ["torso"], ["torso", "left_hand", "left_foot"],
		["torso", "head", "left_hand", "right_hand", "left_foot"], Equipment.ARMOR_ORDER]
	for i in stages.size():
		var model := Avatar.new()
		model.position = Vector3(-5.6 + i * 2.8, 0, 0.5)
		model.rotation.y = PI + 0.28
		add_child(model)
		models.append(model)
		var profile := {"armor_owned": {}, "armor": {}, "shield_charge": 100}
		for part in stages[i]:
			profile.armor_owned[part] = true
			profile.armor[part] = true
		model.set_loadout(profile)
		var label := Label3D.new()
		label.font = font
		label.text = ["01 初始\n毛绒圆球", "02 中心躯体\n开放安装接口", "03 局部安装\n左手 + 左脚", "04 尚缺右脚\n仍保留毛绒核心", "05 身体装齐\n完整人形 + 护盾"][i]
		label.position = model.position + Vector3(0, 2.7, 0)
		label.font_size = 26
		label.pixel_size = 0.009
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		add_child(label)
		captions.append(label)
	var layer := CanvasLayer.new()
	add_child(layer)
	var title := Label.new()
	title.position = Vector2(32, 24)
	title.add_theme_font_override("font", font)
	title.add_theme_font_size_override("font_size", 28)
	title.text = "毛绒核心 → 躯体优先组装 → 完整人形"
	layer.add_child(title)
	var help := Label.new()
	help.position = Vector2(32, 76)
	help.add_theme_font_override("font", font)
	help.add_theme_font_size_override("font_size", 18)
	help.text = "先装躯体，才能安装头部、左手、右手、左脚、右脚；护盾独立\n单手攻击 +5 · 单脚移速 +0.75 · 双脚解锁 Shift 奔跑\n离线外观预览，不修改存档"
	layer.add_child(help)
	if "--equipment-ui" in OS.get_cmdline_user_args():
		var hud := preload("res://scripts/player/backpack_hud.gd").new()
		layer.add_child(hud)
		hud.panel.show()
		hud.tabs.current_tab = 1
		var profile := {"health": 200, "armor_owned": {}, "armor": {"torso": true, "left_hand": true}, "shield_charge": 100}
		for part in Equipment.ARMOR_ORDER: profile.armor_owned[part] = true
		hud.armor_slots.refresh(profile, false)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--focus="):
			var index := clampi(int(arg.trim_prefix("--focus=")), 0, models.size() - 1)
			camera.size = 3.5
			camera.position = models[index].position + Vector3(0.9, 2.0, 4)
			camera.look_at(models[index].position + Vector3(0, 1.0, 0))
			title.hide()
			help.hide()
			for caption in captions: caption.hide()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture="): _capture(arg.trim_prefix("--capture="))

func _process(delta: float) -> void:
	for model in models: model.present(delta, Vector3.ZERO)

func _capture(path: String) -> void:
	await get_tree().create_timer(0.5).timeout
	await RenderingServer.frame_post_draw
	var error := get_viewport().get_texture().get_image().save_png(path)
	print("EQUIPMENT_PREVIEW ", path, " result=", error)
	get_tree().quit(error)
