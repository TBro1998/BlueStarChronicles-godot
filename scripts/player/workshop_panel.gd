extends VBoxContainer
## Presents confirmed workshop stock and emits reliable, server-validated intents.
const Equipment = preload("res://scripts/player/equipment.gd")
var session: LifecycleSession
var picker: OptionButton
var hint: Label
var buttons: Dictionary = {}
var recharge: Button
var workshop_ids: Array = []

func _ready() -> void:
	add_theme_constant_override("separation", 8)
	var title := Label.new()
	title.text = "装备工坊"
	title.add_theme_font_size_override("font_size", 20)
	add_child(title)
	picker = OptionButton.new()
	picker.custom_minimum_size.y = 44
	picker.focus_mode = Control.FOCUS_NONE
	add_child(picker)
	hint = Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(hint)
	for part in Equipment.ARMOR_ORDER:
		var button := Button.new()
		button.custom_minimum_size.y = 52
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.focus_mode = Control.FOCUS_NONE
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.pressed.connect(func(): request("craft_armor", part))
		add_child(button)
		buttons[part] = button
	recharge = Button.new()
	recharge.text = "护盾充能至 100 · 2 废料"
	recharge.custom_minimum_size.y = 44
	recharge.focus_mode = Control.FOCUS_NONE
	recharge.pressed.connect(func(): request("charge_shield", "shield"))
	add_child(recharge)

func request(action: String, part: String) -> void:
	if session == null or picker.selected < 0: return
	session.request_industry(action, str(picker.get_item_metadata(picker.selected)), "", true, Vector3.ZERO, part)

func refresh(view: Dictionary, enabled: bool) -> void:
	var profile: Dictionary = view.get("industry", {}).get("players", {}).get(session.own_id, {})
	var buildings: Dictionary = view.get("construction", {}).get("buildings", {})
	var ids: Array = []
	for id in buildings:
		var b: Dictionary = buildings[id]
		if b.get("owner") == session.own_id and b.get("type") == Equipment.WORKSHOP and b.get("status") == "completed": ids.append(id)
	ids.sort()
	if ids != workshop_ids:
		var selected := "" if picker.selected < 0 else str(picker.get_item_metadata(picker.selected))
		workshop_ids = ids
		picker.clear()
		for id in ids:
			picker.add_item("工坊 (%d, %d)" % [buildings[id].cell[0], buildings[id].cell[1]])
			picker.set_item_metadata(picker.item_count - 1, id)
		if selected in ids: picker.select(ids.find(selected))
	var reason := ""
	if ids.is_empty(): reason = "先按 F2 建造装备工坊（4 废料），等待施工完成。"
	elif profile.get("life", "alive") != "alive": reason = "倒地或死亡时不能制作装备。"
	elif not enabled: reason = "等待同步，或先恢复自己的基地。"
	else:
		var index := session.actor_ids.find(session.own_id)
		var b: Dictionary = buildings[ids[picker.selected]]
		var origin: Array = view.get("construction_origin", [0, 0])
		var target := Vector3(float(origin[0]) + float(b.cell[0]) * 2, float(b.height) + 1, float(origin[1]) + float(b.cell[1]) * 2)
		if index < 0 or index >= session.actors.size() or session.actors[index].position.distance_to(target) > 8.0: reason = "请在 F1 移动到所选工坊 8m 内，再按 F3 制作。"
	var scrap := int(view.get("inventory", {}).get("scrap", 0))
	hint.text = "基地库存：%d 废料\n%s\n%s" % [scrap, reason if not reason.is_empty() else "可预制各部件；B 中先装躯体，再装头部与左右手脚。", session.industry_feedback]
	for part in buttons:
		var spec: Dictionary = Equipment.ARMOR[part]
		var owned := Equipment.owned(profile, part)
		var button: Button = buttons[part]
		button.text = "%s · %s\n%s" % [spec.name, "已制作 · B 安装" if owned else "%d 废料" % spec.cost, spec.effect]
		button.disabled = not reason.is_empty() or owned or scrap < int(spec.cost)
		button.tooltip_text = reason if not reason.is_empty() else ("已拥有，无需重复制作" if owned else ("基地废料不足" if scrap < int(spec.cost) else "制作一件，持久保存到个人装备库"))
	recharge.disabled = not reason.is_empty() or not profile.get("armor_owned", {}).get("shield", false) or int(profile.get("shield_charge", 0)) >= 100 or scrap < 2
	recharge.tooltip_text = reason if not reason.is_empty() else "已拥有护盾且能量不足时，用基地 2 废料充满；不自动回复"
