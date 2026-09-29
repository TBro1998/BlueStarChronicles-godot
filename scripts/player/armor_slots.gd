extends VBoxContainer
## Torso-first assembly: head, independent left/right limbs and a separate shield.
signal wear_requested(part: String, enabled: bool)
const Equipment = preload("res://scripts/player/equipment.gd")
var buttons: Dictionary = {}
var profile: Dictionary = {}
var summary: Label

func _ready() -> void:
	add_theme_constant_override("separation", 8)
	summary = Label.new()
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(summary)
	for part in Equipment.ARMOR_ORDER:
		var button := Button.new()
		button.custom_minimum_size.y = 52
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.focus_mode = Control.FOCUS_NONE
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.pressed.connect(func(): wear_requested.emit(part, not Equipment.wearing(profile, part)))
		add_child(button)
		buttons[part] = button
	refresh({}, true)

func refresh(value: Dictionary, waiting: bool) -> void:
	profile = value
	if summary == null: return
	summary.text = "组装 · 生命 %d/%d · 护盾 %d/100\n先装中心躯体，再装头部和左右手脚。\n六个身体部件齐备后成为人形；护盾独立。" % [profile.get("health", 100), Equipment.max_health(profile), Equipment.shield_points(profile)]
	for part in buttons:
		var owned := Equipment.owned(profile, part)
		var equipped := Equipment.wearing(profile, part)
		var dependency := Equipment.installation_error(profile, part, not equipped)
		var blocked := {"torso_required": "需先安装躯体", "torso_has_attachments": "先卸下头部和四肢"}.get(dependency, "") as String
		var button: Button = buttons[part]
		button.disabled = waiting or not owned or not dependency.is_empty() or profile.get("life", "alive") != "alive"
		var status := ("已安装 · 点击卸下" if equipped else "点击安装") if owned else "未制作"
		if not blocked.is_empty(): status = blocked
		button.text = "%s · %s\n%s" % [Equipment.ARMOR[part].name, status, Equipment.ARMOR[part].effect]
		button.tooltip_text = "等待服务器确认" if waiting else ("去自己的装备工坊制作" if not owned else (blocked if not blocked.is_empty() else "部件不占用快捷栏；卸装不会回复生命或护盾"))
