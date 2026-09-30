extends VBoxContainer
## F3 vehicle factory: pick a design (built-in template or saved slot), open
## the designer, queue production and give orders to own vehicles. Presents
## confirmed state only; every intent goes through `session.request_vehicle`
## and is re-validated by the field authority.
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Templates = preload("res://scripts/vehicle/vehicle_templates.gd")
const Designer = preload("res://scripts/vehicle/vehicle_designer.gd")
const VehicleDamage = preload("res://scripts/vehicle/vehicle_damage.gd")
const FACTORY := "vehicle_factory"
const REACH := 8.0
var session: LifecycleSession
var host: Node # parent of the designer overlay; outlives F3 panel visibility
var factory_picker: OptionButton
var design_picker: OptionButton
var hint: Label
var design_button: Button
var queue_button: Button
var delete_button: Button
var fleet: VBoxContainer
var designer: CanvasLayer
var factory_ids: Array = []
var designs: Array = [] # [{"template": id} | {"slot": n, "hash": h, "name": s}]
var rows: Dictionary = {} # vehicle id -> {"label", "near", "home", "drop"}
var view_cache: Dictionary = {}
var last_enabled := false

func _ready() -> void:
	add_theme_constant_override("separation", 8)
	var title := Label.new()
	title.text = "载具工厂"
	title.add_theme_font_size_override("font_size", 20)
	add_child(title)
	factory_picker = _picker()
	design_picker = _picker()
	design_picker.item_selected.connect(func(_i: int): refresh(view_cache, last_enabled))
	hint = Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(hint)
	var actions := HBoxContainer.new()
	add_child(actions)
	design_button = _button(actions, "设计器", open_designer)
	queue_button = _button(actions, "排产", queue)
	delete_button = _button(actions, "删除蓝图", func():
		var entry := selected_design()
		if entry.has("slot"): session.request_vehicle("delete_blueprint", "", int(entry.slot)))
	fleet = VBoxContainer.new()
	fleet.add_theme_constant_override("separation", 4)
	add_child(fleet)

func _picker() -> OptionButton:
	var picker := OptionButton.new()
	picker.custom_minimum_size.y = 40
	picker.focus_mode = Control.FOCUS_NONE
	add_child(picker)
	return picker

func _button(parent: Control, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 40
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(action)
	parent.add_child(button)
	return button

func selected_design() -> Dictionary:
	return designs[design_picker.selected] if design_picker.selected >= 0 and design_picker.selected < designs.size() else {}

func selected_factory() -> String:
	return str(factory_picker.get_item_metadata(factory_picker.selected)) if factory_picker.selected >= 0 else ""

## Blueprint content for a picker entry; saved slots arrive over the reliable
## blueprint channel and may lag the slot index by one view.
func design_blueprint(entry: Dictionary) -> Dictionary:
	if entry.has("template"): return Templates.blueprint(str(entry.template))
	if entry.has("hash"): return session.vehicle_blueprint_cache.get(str(entry.hash), {})
	return {}

func queue() -> void:
	var blueprint := design_blueprint(selected_design())
	if not blueprint.is_empty(): session.request_vehicle("queue_vehicle", selected_factory(), -1, {"blueprint": blueprint})

func open_designer() -> void:
	if designer == null:
		designer = Designer.new()
		(host if host != null else self).add_child(designer)
		designer.saved.connect(func(slot: int, blueprint: Dictionary):
			session.request_vehicle("save_blueprint", "", slot, {"blueprint": blueprint}))
	var entry := selected_design()
	var slots: Dictionary = {}
	var mine: Dictionary = view_cache.get("my_blueprints", {})
	for slot in mine: slots[str(slot)] = str(mine[slot].get("name", ""))
	var target := int(entry.get("slot", -1))
	if target < 0:
		for i in Designer.SLOTS:
			if not slots.has(str(i)):
				target = i
				break
	designer.open(design_blueprint(entry), maxi(target, 0), slots)

func order(id: String, goal: Vector2i) -> void:
	session.request_vehicle("vehicle_order", "", -1, {"vehicle": id, "goal": [clampi(goal.x, 0, 32), clampi(goal.y, 0, 32)]})

func own_cell(view: Dictionary) -> Vector2i:
	var index := session.actor_ids.find(session.own_id)
	if index < 0 or index >= session.actors.size(): return Vector2i(-1, -1)
	var origin: Array = view.get("construction_origin", [0, 0])
	var at: Vector3 = session.actors[index].position
	return Vector2i(roundi((at.x - float(origin[0])) / 2.0), roundi((at.z - float(origin[1])) / 2.0))

func factory_position(view: Dictionary, id: String) -> Vector3:
	var b: Dictionary = view.get("construction", {}).get("buildings", {}).get(id, {})
	if b.is_empty(): return Vector3.INF
	var origin: Array = view.get("construction_origin", [0, 0])
	return Vector3(float(origin[0]) + float(b.cell[0]) * 2, float(b.height) + 1, float(origin[1]) + float(b.cell[1]) * 2)

func near(view: Dictionary, factory: String) -> bool:
	var index := session.actor_ids.find(session.own_id)
	return index >= 0 and index < session.actors.size() and session.actors[index].position.distance_to(factory_position(view, factory)) <= REACH

func refresh(view: Dictionary, enabled: bool) -> void:
	view_cache = view
	last_enabled = enabled
	var profile: Dictionary = view.get("industry", {}).get("players", {}).get(session.own_id, {})
	var buildings: Dictionary = view.get("construction", {}).get("buildings", {})
	var ids: Array = []
	for id in buildings:
		var b: Dictionary = buildings[id]
		if b.get("owner") == session.own_id and b.get("type") == FACTORY and b.get("status") == "completed": ids.append(id)
	ids.sort()
	if ids != factory_ids:
		var previous := selected_factory()
		factory_ids = ids
		factory_picker.clear()
		for id in ids:
			factory_picker.add_item("工厂 (%d, %d)" % [buildings[id].cell[0], buildings[id].cell[1]])
			factory_picker.set_item_metadata(factory_picker.item_count - 1, id)
		if previous in ids: factory_picker.select(ids.find(previous))
	# Design list: templates first, then this player's saved slots.
	var list: Array = []
	for id in Templates.ORDER: list.append({"template": id, "name": "模板 · " + str(Templates.NAMES[id])})
	var mine: Dictionary = view.get("my_blueprints", {})
	var slots := mine.keys()
	slots.sort_custom(func(a, b): return int(a) < int(b))
	for slot in slots: list.append({"slot": int(slot), "hash": str(mine[slot].hash), "name": "槽位 %d · %s" % [int(slot) + 1, str(mine[slot].get("name", ""))]})
	if list != designs:
		var keep := selected_design()
		designs = list
		design_picker.clear()
		for entry in list: design_picker.add_item(str(entry.name))
		var index := 0
		for i in list.size():
			if list[i].get("template") == keep.get("template", null) and list[i].get("slot") == keep.get("slot", null): index = i
		design_picker.select(index)
	var entry := selected_design()
	var blueprint := design_blueprint(entry)
	var report := Rules.validate(blueprint) if not blueprint.is_empty() else {"errors": ["blueprint_loading"], "stats": {}}
	var stats: Dictionary = report.stats
	var factory := selected_factory()
	var vehicles: Dictionary = view.get("vehicles", {})
	var own := vehicles.keys().filter(func(v): return vehicles[v].owner == session.own_id)
	var busy := vehicles.values().any(func(v): return v.get("factory") == factory and v.status == "building")
	var inventory: Dictionary = view.get("inventory", {})
	var reason := ""
	if ids.is_empty(): reason = "先按 F2 建造载具工厂，等待施工完成。"
	elif profile.get("life", "alive") != "alive": reason = "倒地或死亡时不能操作工厂。"
	elif not enabled: reason = "等待同步，或先恢复自己的基地。"
	elif not near(view, factory): reason = "请在 F1 移动到所选工厂 8m 内，再按 F3 排产。"
	var queue_reason := reason
	if queue_reason.is_empty():
		if blueprint.is_empty(): queue_reason = "蓝图同步中…"
		elif not report.errors.is_empty(): queue_reason = "蓝图未通过校验：" + Rules.message(str(report.errors[0]))
		elif busy: queue_reason = "该工厂正在生产。"
		elif own.size() >= 4: queue_reason = "每人最多 4 台载具（含生产中）。"
		else:
			for material in stats.cost:
				if int(inventory.get(material, 0)) < int(stats.cost[material]): queue_reason = "据点库存不足。"
	var summary := ""
	if not stats.is_empty():
		summary = "%s · %d 部件 · %s · %d 秒\n极速 %.1f m/s · 爬坡 %d° · 载货 %d · 火力 %d" % [
			Rules.LOCOMOTION.get(stats.locomotion_kinds[0] if stats.locomotion_kinds.size() == 1 else "", {}).get("name", "—"),
			blueprint.parts.size(), Designer.cost_text(stats.cost), 5 + 2 * blueprint.parts.size(),
			float(stats.speed), int(stats.slope), int(stats.cargo), int(stats.damage)]
	hint.text = "库存：%d 废料 · %d 加工材料 · 载具 %d/4\n%s\n%s\n%s" % [int(inventory.get("scrap", 0)), int(inventory.get("alloy", 0)), own.size(),
		summary, queue_reason if not queue_reason.is_empty() else "可排产；出厂后在下方下达命令。", session.industry_feedback]
	queue_button.disabled = not queue_reason.is_empty()
	queue_button.tooltip_text = queue_reason
	delete_button.disabled = not enabled or not entry.has("slot")
	present_fleet(view, own, enabled and profile.get("life", "alive") == "alive")

func present_fleet(view: Dictionary, own: Array, enabled: bool) -> void:
	own.sort()
	if own != rows.keys():
		for child in fleet.get_children(): child.queue_free()
		rows.clear()
		for id in own:
			var box := VBoxContainer.new()
			fleet.add_child(box)
			var label := Label.new()
			label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			box.add_child(label)
			var line := HBoxContainer.new()
			box.add_child(line)
			var chores := HBoxContainer.new()
			box.add_child(chores)
			var vid: String = id
			rows[id] = {"label": label,
				"near": _button(line, "到我身边", func(): order(vid, own_cell(view_cache))),
				"home": _button(line, "回工厂", func():
					var factory: Dictionary = view_cache.get("construction", {}).get("buildings", {}).get(str(view_cache.get("vehicles", {}).get(vid, {}).get("factory", "")), {})
					if not factory.is_empty(): order(vid, Vector2i(int(factory.cell[0]), int(factory.cell[1])))),
				"drop": _button(line, "", func():
					var status := str(view_cache.get("vehicles", {}).get(vid, {}).get("status", ""))
					session.request_vehicle("cancel_vehicle" if status == "building" else "dismantle_vehicle", "", -1, {"vehicle": vid})),
				"harvest": _button(chores, "采集", func():
					var here := own_cell(view_cache)
					assign(vid, "harvest", {"anchor": [clampi(here.x, 0, 32), clampi(here.y, 0, 32)]})),
				"escort": _button(chores, "护卫", func(): assign(vid, "escort")),
				"idle": _button(chores, "待命", func(): assign(vid, "idle")),
				"repair": _button(chores, "维修", func(): session.request_vehicle("repair_vehicle", "", -1, {"vehicle": vid})),
				"crew": _button(chores, "居民登车", func():
					var v: Dictionary = view_cache.get("vehicles", {}).get(vid, {})
					if v.has("driver"): session.request_vehicle("vehicle_leave", "", -1, {"vehicle": vid})
					else:
						var rid := free_resident(view_cache)
						if not rid.is_empty(): session.request_vehicle("vehicle_board", "", -1, {"vehicle": vid, "resident": rid}))}
	var vehicles: Dictionary = view.get("vehicles", {})
	var inventory: Dictionary = view.get("inventory", {})
	for id in own:
		var v: Dictionary = vehicles[id]
		var row: Dictionary = rows[id]
		var building: bool = v.status in ["building", "arriving"]
		var wrecked: bool = v.status == "wrecked"
		var mobile: bool = v.get("mobile", true)
		var blueprint: Dictionary = session.vehicle_blueprint_cache.get(str(v.get("hash", "")), {})
		var damage: Dictionary = v.get("damage", {})
		var state: String
		if v.status == "arriving": state = "随你跨区块抵达，正在卸车"
		elif building: state = "生产中 %d%%" % roundi(float(v.get("progress", 0)) * 100)
		elif wrecked: state = "残骸（核心被毁）"
		elif not mobile: state = "瘫痪，无法行驶"
		else: state = "行驶中" if v.get("moving", false) or v.has("goal") else {"blocked": "受阻，已停下", "arrived": "已到达"}.get(str(v.get("result", "")), "停放")
		var parts := [str(v.get("name", id)), state]
		if not building:
			if not blueprint.is_empty(): parts.append("完好 %d%%" % roundi(VehicleDamage.integrity(blueprint, damage) * 100))
			if v.has("capacity"): parts.append("货 %d/%d" % [int(v.get("cargo", 0)), int(v.capacity)])
			parts.append({"harvest": "任务 采集", "escort": "任务 护卫"}.get(str(v.get("task", "")), "任务 待命"))
			if v.has("mode") and not str(v.mode).is_empty(): parts.append(str(v.mode))
			if v.has("driver"): parts.append("驾驶 %s" % str(v.driver))
		row.label.text = " · ".join(parts)
		var at_factory := near(view, str(v.get("factory", "")))
		var usable: bool = enabled and not building and not wrecked
		row.near.disabled = not usable or not mobile
		row.home.disabled = not usable or not mobile
		row.harvest.disabled = not usable or not mobile or int(v.get("capacity", 0)) <= 0
		row.harvest.tooltip_text = "在你当前位置附近采集树木、作物和废墟，满载后自动回工厂卸货" if int(v.get("capacity", 0)) > 0 else "需要货箱和采集臂"
		row.escort.disabled = not usable or not mobile
		row.idle.disabled = not usable or not v.has("task")
		# Wrecks and crippled vehicles are salvaged where they lie.
		var in_place: bool = not building and (wrecked or not mobile)
		var reachable := at_factory or (in_place and own_position().distance_to(v.get("pos", Vector3.INF)) <= REACH)
		row.drop.text = "取消（全额退料）" if building else ("就地回收（退完好部件一半）" if in_place else "拆解（退一半）")
		row.drop.disabled = not enabled or not reachable or v.status == "arriving"
		row.drop.tooltip_text = "" if reachable else ("需在载具或其工厂 8m 内" if in_place else "需在该载具所属工厂 8m 内")
		var cost := VehicleDamage.repair_cost(blueprint, damage) if not blueprint.is_empty() and not damage.is_empty() else {}
		var repair_reason := ""
		if damage.is_empty(): repair_reason = "无需维修"
		elif not docked(view, v): repair_reason = "需停在所属工厂旁"
		elif not at_factory: repair_reason = "需在该载具所属工厂 8m 内"
		else:
			for material in cost:
				if int(inventory.get(material, 0)) < int(cost[material]): repair_reason = "据点库存不足"
		row.repair.text = "维修" if cost.is_empty() else "维修（%s）" % Designer.cost_text(cost)
		row.repair.disabled = not enabled or building or not repair_reason.is_empty()
		row.repair.tooltip_text = repair_reason
		var crewed: bool = v.has("driver")
		var spare := free_resident(view)
		row.crew.text = "居民下车" if crewed else "居民登车"
		row.crew.disabled = not usable or not crewed and (not v.get("seats", false) or spare.is_empty())
		if crewed or v.get("seats", false) and not spare.is_empty(): row.crew.tooltip_text = "居民驾驶时速度与转向 +10%"
		else: row.crew.tooltip_text = "需要完好的驾驶舱" if not v.get("seats", false) else "没有空闲的自有居民"

## First own resident that is alive, not processing and not already driving.
func free_resident(view: Dictionary) -> String:
	var owners: Dictionary = view.get("resident_owners", {})
	var units: Dictionary = view.get("units", {})
	var ids := units.keys()
	ids.sort()
	for rid in ids:
		if owners.get(rid) != view.get("actor") or str(units[rid].get("activity", "")) in ["driving", "processing", "carrying"]: continue
		return str(rid)
	return ""

func assign(id: String, task: String, extra: Dictionary = {}) -> void:
	var payload := {"vehicle": id, "task": task}
	payload.merge(extra)
	session.request_vehicle("vehicle_task", "", -1, payload)

func own_position() -> Vector3:
	var index := session.actor_ids.find(session.own_id)
	return session.actors[index].position if index >= 0 and index < session.actors.size() else Vector3.INF

## Parked within the dock ring of its own factory (mirrors the reducer).
func docked(view: Dictionary, v: Dictionary) -> bool:
	var b: Dictionary = view.get("construction", {}).get("buildings", {}).get(str(v.get("factory", "")), {})
	if b.is_empty() or v.has("goal") or not v.has("pos"): return false
	var origin: Array = view.get("construction_origin", [0, 0])
	var at: Vector3 = v.pos
	var cell := Vector2i(roundi((at.x - float(origin[0])) / 2.0), roundi((at.z - float(origin[1])) / 2.0))
	return maxi(absi(cell.x - int(b.cell[0])), absi(cell.y - int(b.cell[1]))) <= IndustryAuthority.VEHICLE_DOCK