extends CanvasLayer
## Full-screen blueprint editor. Edits one layer of the 16×8×16 assembly grid
## at a time, validates with the shared rule kernel on every change and shows
## the built model in its own 3D world. It never talks to the server: `saved`
## hands the blueprint to the caller, which sends it and lets the authority
## re-validate. Left click places, right click removes, R turns, T tilts,
## PageUp/PageDown change layer, Ctrl+Z undoes, M toggles mirrored placement.
signal saved(slot: int, blueprint: Dictionary)
signal closed
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")
const PALETTE := ["frame", "beam", "deck", "slope", "armor", "core", "engine", "battery",
	"wheel", "wheel_steer", "track", "leg", "hover", "rotor", "cargo", "harvester", "turret", "cockpit"]
const UNDO_LIMIT := 50
const SLOTS := 8
var parts: Array = []
var design_name := ""
var selected := "frame"
var rotation_index := 0
var level := 1 # edited grid layer; `layer` is the CanvasLayer draw order
var mirror := false
var undo: Array = []
var report: Dictionary = {}
var grid: Control
var layer_label: Label
var rotation_label: Label
var mirror_button: Button
var stats_label: Label
var errors_label: Label
var name_edit: LineEdit
var slot_picker: OptionButton
var save_button: Button
var palette_buttons: Dictionary = {}
var preview_root: Node3D
var preview_model: Node3D
var font: Font

## Opens a copy of `blueprint` (or an empty design) and preselects `slot`.
func open(blueprint: Dictionary, slot: int, busy_slots: Dictionary = {}) -> void:
	parts = recentre(blueprint.get("parts", []).duplicate(true))
	design_name = str(blueprint.get("name", "新载具"))
	undo.clear()
	if name_edit != null:
		name_edit.text = design_name
		slot_picker.clear()
		for i in SLOTS:
			slot_picker.add_item("槽位 %d%s" % [i + 1, " · " + str(busy_slots[str(i)]) if busy_slots.has(str(i)) else " · 空"])
		slot_picker.select(clampi(slot, 0, SLOTS - 1))
	visible = true
	changed()

func _ready() -> void:
	layer = 20
	font = SystemFont.new()
	(font as SystemFont).font_names = PackedStringArray(["Microsoft YaHei", "Noto Sans CJK SC", "sans-serif"])
	var backdrop := PanelContainer.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.07, 0.1, 0.13, 0.94)
	style.set_content_margin_all(16)
	backdrop.add_theme_stylebox_override("panel", style)
	backdrop.theme = Theme.new()
	backdrop.theme.default_font = font
	backdrop.theme.default_font_size = 15
	add_child(backdrop)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 16)
	backdrop.add_child(columns)
	# Part palette and tools.
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 230
	columns.add_child(left)
	left.add_child(_title("部件"))
	var list := GridContainer.new()
	list.columns = 2
	left.add_child(list)
	for def in PALETTE:
		var spec: Dictionary = Parts.PARTS[def]
		var button := Button.new()
		button.text = spec.name
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(110, 34)
		button.tooltip_text = "%s\n%s\n%s" % [spec.name, spec.effect, cost_text(spec.cost)]
		button.add_theme_color_override("font_color", Builder.color(def).lightened(0.35))
		button.pressed.connect(func(): pick(def))
		list.add_child(button)
		palette_buttons[def] = button
	rotation_label = Label.new()
	rotation_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(rotation_label)
	var turn_row := HBoxContainer.new()
	left.add_child(turn_row)
	_button(turn_row, "旋转 R", turn)
	_button(turn_row, "翻转 T", tilt)
	layer_label = Label.new()
	left.add_child(layer_label)
	var layer_row := HBoxContainer.new()
	left.add_child(layer_row)
	_button(layer_row, "上一层 PgUp", func(): set_level(level + 1))
	_button(layer_row, "下一层 PgDn", func(): set_level(level - 1))
	mirror_button = _button(left, "对称放置 M：关", toggle_mirror)
	_button(left, "撤销 Ctrl+Z", revert)
	_button(left, "清空", func():
		remember()
		parts.clear()
		changed())
	var help := Label.new()
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.add_theme_font_size_override("font_size", 13)
	help.modulate = Color(1, 1, 1, 0.7)
	help.text = "左键放置、右键移除。上方为车头（-Z）。浅色是下一层的部件，红框是未连回核心的部件。对称放置以网格中线为镜面。"
	left.add_child(help)
	# Layer grid.
	var center := VBoxContainer.new()
	columns.add_child(center)
	center.add_child(_title("装配网格 · ↑ 车头"))
	grid = LayerGrid.new()
	grid.designer = self
	center.add_child(grid)
	# Preview, stats and saving.
	var right := VBoxContainer.new()
	right.custom_minimum_size.x = 380
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(right)
	right.add_child(_title("预览"))
	var container := SubViewportContainer.new()
	container.stretch = true
	container.custom_minimum_size = Vector2(380, 280)
	right.add_child(container)
	var viewport := SubViewport.new()
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_2X
	container.add_child(viewport)
	preview_root = Node3D.new()
	viewport.add_child(preview_root)
	var environment := WorldEnvironment.new()
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("1b2e3c")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color("e3e9ef")
	settings.ambient_light_energy = 0.5
	environment.environment = settings
	viewport.add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.shadow_enabled = true
	viewport.add_child(sun)
	var floor := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(12, 12)
	floor.mesh = plane
	var floor_material := StandardMaterial3D.new()
	floor_material.albedo_color = Color("2c4556")
	floor.material_override = floor_material
	viewport.add_child(floor)
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 7.5
	camera.position = Vector3(6.5, 6.0, 6.5)
	viewport.add_child(camera)
	camera.look_at_from_position(camera.position, Vector3(0, 0.9, 0))
	stats_label = Label.new()
	stats_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(stats_label)
	errors_label = Label.new()
	errors_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	errors_label.add_theme_color_override("font_color", Color("ff9b8a"))
	right.add_child(errors_label)
	name_edit = LineEdit.new()
	name_edit.max_length = 24
	name_edit.placeholder_text = "蓝图名称"
	name_edit.text_changed.connect(func(text: String): design_name = text)
	right.add_child(name_edit)
	var save_row := HBoxContainer.new()
	right.add_child(save_row)
	slot_picker = OptionButton.new()
	slot_picker.focus_mode = Control.FOCUS_NONE
	for i in SLOTS: slot_picker.add_item("槽位 %d" % (i + 1))
	save_row.add_child(slot_picker)
	save_button = _button(save_row, "保存蓝图", func():
		saved.emit(slot_picker.selected, blueprint()))
	_button(save_row, "关闭 Esc", close)
	pick(selected)
	set_level(level)
	changed()

func _process(delta: float) -> void:
	if visible and preview_root != null: preview_root.rotation.y += delta * 0.4

## Designer keys run before world input and are consumed, so R/T/PageUp never
## also rotate a build preview or the camera behind the overlay.
func _shortcut_input(event: InputEvent) -> void:
	if not visible or not (event is InputEventKey) or not event.pressed or event.echo: return
	if get_viewport().gui_get_focus_owner() is LineEdit: return
	var key: int = event.physical_keycode if event.physical_keycode != 0 else event.keycode
	match key:
		KEY_R: turn()
		KEY_T: tilt()
		KEY_PAGEUP: set_level(level + 1)
		KEY_PAGEDOWN: set_level(level - 1)
		KEY_M: toggle_mirror()
		KEY_ESCAPE: close()
		KEY_Z:
			if event.ctrl_pressed: revert()
			else: return
		_: return
	get_viewport().set_input_as_handled()

func close() -> void:
	visible = false
	closed.emit()

func blueprint() -> Dictionary:
	return {"schema": Rules.SCHEMA, "name": design_name.strip_edges().left(24) if not design_name.strip_edges().is_empty() else "新载具", "parts": parts.duplicate(true)}

func pick(def: String) -> void:
	selected = def
	var allowed := Parts.allowed(def)
	if rotation_index not in allowed: rotation_index = allowed[0]
	for id in palette_buttons: palette_buttons[id].set_pressed_no_signal(id == def)
	describe_rotation()
	if grid != null: grid.queue_redraw()

## Quarter turn about +Y, skipping orientations the part does not allow (an
## axle part only has its two mirror-image yaws).
func turn() -> void:
	rotation_index = next_allowed(selected, rotation_index, Parts.yaw(1))
	describe_rotation()

## Quarter turn about +X, for parts that may take any orientation.
func tilt() -> void:
	rotation_index = next_allowed(selected, rotation_index, tilt_rotation())
	describe_rotation()

static func tilt_rotation() -> int:
	for i in Parts.rotations().size():
		var axes: Array = Parts.rotations()[i]
		if axes[0] == Vector3i.RIGHT and axes[1] == Vector3i.BACK: return i
	return 0

static func compose(a: int, b: int) -> int:
	var target: Array = []
	for axis in Parts.rotations()[b]: target.append(Parts.rotate(a, axis))
	for i in Parts.rotations().size():
		if Parts.rotations()[i] == target: return i
	return 0

static func next_allowed(def: String, current: int, step: int) -> int:
	var allowed := Parts.allowed(def)
	var rot := current
	for i in 4:
		rot = compose(step, rot)
		if rot in allowed: return rot
	return current

func describe_rotation() -> void:
	if rotation_label == null: return
	var axes: Array = Parts.rotations()[rotation_index]
	var up: Vector3i = axes[1]
	var facing: Vector3i = axes[2]
	var names := {Vector3i.RIGHT: "右", Vector3i.LEFT: "左", Vector3i.UP: "上", Vector3i.DOWN: "下", Vector3i.BACK: "后", Vector3i.FORWARD: "前"}
	rotation_label.text = "当前：%s\n朝向：局部 +Z → %s，顶面 → %s" % [Parts.PARTS[selected].name, names.get(facing, "?"), names.get(up, "?")]

func set_level(value: int) -> void:
	level = clampi(value, 0, Parts.BOUNDS.y - 1)
	if layer_label != null: layer_label.text = "当前层 %d / %d（高 %.1fm）" % [level, Parts.BOUNDS.y - 1, level * Parts.CELL]
	if grid != null: grid.queue_redraw()

func toggle_mirror() -> void:
	mirror = not mirror
	mirror_button.text = "对称放置 M：%s" % ("开" if mirror else "关")
	if grid != null: grid.queue_redraw()

func remember() -> void:
	undo.append(parts.duplicate(true))
	if undo.size() > UNDO_LIMIT: undo.pop_front()

func revert() -> void:
	if undo.is_empty(): return
	parts = undo.pop_back()
	changed()

## uid of the part occupying `cell`, or -1.
func occupant(cell: Vector3i) -> int:
	for p in parts:
		if cell in Parts.cells(str(p.def), Vector3i(p.pos[0], p.pos[1], p.pos[2]), int(p.rot)): return int(p.uid)
	return -1

func fits(cells: Array[Vector3i], taken: Dictionary) -> bool:
	for c in cells:
		if c.x < 0 or c.y < 0 or c.z < 0 or c.x >= Parts.BOUNDS.x or c.y >= Parts.BOUNDS.y or c.z >= Parts.BOUNDS.z: return false
		if taken.has(c): return false
	return true

func occupied() -> Dictionary:
	var taken := {}
	for p in parts:
		for c in Parts.cells(str(p.def), Vector3i(p.pos[0], p.pos[1], p.pos[2]), int(p.rot)): taken[c] = int(p.uid)
	return taken

## Placements for a click at grid cell `anchor`: the part itself and, with
## mirroring on, its reflection across the grid centre line when that lands on
## different cells. Returns [] when the primary placement does not fit.
func placements(anchor: Vector3i) -> Array:
	var taken := occupied()
	var first := Parts.cells(selected, anchor, rotation_index)
	if not fits(first, taken): return []
	var result := [[anchor, rotation_index]]
	if mirror:
		var twin := Array(mirrored(selected, anchor, rotation_index))
		if not twin.is_empty():
			var twin_cells := Parts.cells(selected, twin[0], twin[1])
			for c in first: taken[c] = -1
			var overlaps := false
			for c in twin_cells:
				if c in first: overlaps = true
			if not overlaps and fits(twin_cells, taken): result.append(twin)
	return result

func place(anchor: Vector3i) -> void:
	var list := placements(anchor)
	if list.is_empty(): return
	if parts.size() + list.size() > Parts.MAX_PARTS: return
	remember()
	for entry in list:
		var uid := 0
		for p in parts: uid = maxi(uid, int(p.uid) + 1)
		parts.append(Rules.part(uid, selected, entry[0], entry[1]))
	changed()

func remove(cell: Vector3i) -> void:
	var uid := occupant(cell)
	if uid < 0: return
	remember()
	var removed: Dictionary = parts.filter(func(p): return int(p.uid) == uid)[0]
	parts = parts.filter(func(p): return int(p.uid) != uid)
	if mirror:
		var twin: Array = mirrored(str(removed.def), Vector3i(removed.pos[0], removed.pos[1], removed.pos[2]), int(removed.rot))
		if not twin.is_empty():
			parts = parts.filter(func(p): return not (str(p.def) == str(removed.def) and Vector3i(p.pos[0], p.pos[1], p.pos[2]) == twin[0] and int(p.rot) == int(twin[1])))
	changed()

## Reflection of a placed part across the plane x = (BOUNDS.x - 1) / 2: the
## orientation and anchor whose cells and connection faces are the mirror image
## of the original, or [] when no allowed orientation produces it.
static func mirrored(def: String, pos: Vector3i, rot: int) -> Array:
	var span := Parts.BOUNDS.x - 1
	var want_cells := {}
	for c in Parts.cells(def, pos, rot): want_cells[Vector3i(span - c.x, c.y, c.z)] = true
	var want_faces := {}
	for f in Parts.faces(def, pos, rot):
		want_faces[str([Vector3i(span - f[0].x, f[0].y, f[0].z), Vector3i(-f[1].x, f[1].y, f[1].z)])] = true
	var low := Vector3i(1 << 20, 1 << 20, 1 << 20)
	for c in want_cells: low = low.min(c)
	for r in Parts.allowed(def):
		var base := Vector3i(1 << 20, 1 << 20, 1 << 20)
		for c in Parts.cells(def, Vector3i.ZERO, r): base = base.min(c)
		var at := low - base
		var cells := Parts.cells(def, at, r)
		if cells.size() != want_cells.size() or cells.any(func(c): return not want_cells.has(c)): continue
		var faces := Parts.faces(def, at, r)
		if faces.size() == want_faces.size() and faces.all(func(f): return want_faces.has(str([f[0], f[1]]))): return [at, r]
	return []

## Shifts a loaded design so its footprint is centred on the grid, which puts
## the mirror plane on the vehicle's centre line for even widths.
static func recentre(list: Array) -> Array:
	if list.is_empty(): return list
	var low := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var high := -low
	for p in list:
		for c in Parts.cells(str(p.def), Vector3i(int(p.pos[0]), int(p.pos[1]), int(p.pos[2])), int(p.rot)):
			low = low.min(c)
			high = high.max(c)
	var shift := Vector3i(floori((Parts.BOUNDS.x - 1 - low.x - high.x) / 2.0), 0, floori((Parts.BOUNDS.z - 1 - low.z - high.z) / 2.0))
	shift.x = clampi(shift.x, -low.x, Parts.BOUNDS.x - 1 - high.x)
	shift.z = clampi(shift.z, -low.z, Parts.BOUNDS.z - 1 - high.z)
	for p in list: p.pos = [int(p.pos[0]) + shift.x, int(p.pos[1]), int(p.pos[2]) + shift.z]
	return list

func changed() -> void:
	report = Rules.validate(blueprint())
	if grid != null: grid.queue_redraw()
	if stats_label == null: return
	if preview_model != null:
		preview_model.free()
		preview_model = null
	if not parts.is_empty():
		# Rules.validate() drives the origin; build even partial designs so the
		# preview follows every click.
		preview_model = Builder.build(blueprint())
		preview_root.add_child(preview_model)
	var stats: Dictionary = report.stats
	if stats.is_empty():
		stats_label.text = "部件 %d / %d" % [parts.size(), Parts.MAX_PARTS]
	else:
		var kinds: Array = stats.get("locomotion_kinds", [])
		var kind: String = Rules.LOCOMOTION[kinds[0]].name if kinds.size() == 1 else "—"
		stats_label.text = "部件 %d / %d · %s · %s\n造价 %s · 生产 %d 秒\n质量 %d kg · 耐久 %d · 装甲 %d\n极速 %.1f m/s · 加速 %.1f m/s² · 转向 %d°/s · 爬坡 %d°\n供电 %d / 用电 %d · 载货 %d · 采集 %d · 火力 %d" % [
			parts.size(), Parts.MAX_PARTS, kind, "可生产" if report.errors.is_empty() else "不可生产",
			cost_text(stats.cost), 5 + 2 * parts.size(), int(stats.mass), int(stats.health), int(stats.armor),
			float(stats.speed), float(stats.accel), int(stats.turn), int(stats.slope),
			int(stats.power), int(stats.power_use), int(stats.cargo), int(stats.harvest), int(stats.damage)]
	var messages: Array = []
	for code in report.errors: messages.append("· " + Rules.message(str(code)))
	errors_label.text = "\n".join(messages) if not messages.is_empty() else "校验通过"
	errors_label.add_theme_color_override("font_color", Color("ff9b8a") if not messages.is_empty() else Color("9be3a4"))
	save_button.disabled = parts.is_empty()

static func cost_text(cost: Dictionary) -> String:
	var bits: Array = []
	if int(cost.get("scrap", 0)) > 0: bits.append("%d 废料" % int(cost.scrap))
	if int(cost.get("alloy", 0)) > 0: bits.append("%d 加工材料" % int(cost.alloy))
	return " + ".join(bits) if not bits.is_empty() else "免费"

func _title(text: String) -> Label:
	var title := Label.new()
	title.text = text
	title.add_theme_font_size_override("font_size", 20)
	return title

func _button(parent: Control, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.focus_mode = Control.FOCUS_NONE
	button.custom_minimum_size.y = 34
	button.pressed.connect(action)
	parent.add_child(button)
	return button

## One horizontal slice of the grid. Row 0 (top) is the front of the vehicle.
class LayerGrid extends Control:
	const PIXELS := 30
	var designer
	var hover := Vector2i(-1, -1)

	func _init() -> void:
		custom_minimum_size = Vector2(Parts.BOUNDS.x, Parts.BOUNDS.z) * PIXELS
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var at := Vector2i((event.position / PIXELS).floor())
			if at != hover:
				hover = at
				queue_redraw()
		elif event is InputEventMouseButton and event.pressed and inside(hover):
			var cell := Vector3i(hover.x, designer.level, hover.y)
			if event.button_index == MOUSE_BUTTON_LEFT: designer.place(cell)
			elif event.button_index == MOUSE_BUTTON_RIGHT: designer.remove(cell)
			accept_event()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT:
			hover = Vector2i(-1, -1)
			queue_redraw()

	func inside(at: Vector2i) -> bool:
		return at.x >= 0 and at.y >= 0 and at.x < Parts.BOUNDS.x and at.y < Parts.BOUNDS.z

	func rect(x: int, z: int) -> Rect2:
		return Rect2(Vector2(x, z) * PIXELS + Vector2.ONE, Vector2.ONE * (PIXELS - 2))

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color("15222c"))
		var flagged: Array = designer.report.get("flagged", [])
		var defs := {}
		for p in designer.parts: defs[int(p.uid)] = str(p.def)
		var taken: Dictionary = designer.occupied()
		for x in Parts.BOUNDS.x:
			for z in Parts.BOUNDS.z:
				var here := Vector3i(x, designer.level, z)
				var below := Vector3i(x, designer.level - 1, z)
				var box := rect(x, z)
				if taken.has(here):
					var uid: int = taken[here]
					draw_rect(box, Builder.color(defs[uid]))
					if uid in flagged: draw_rect(box, Color("ff5a4a"), false, 2.0)
				elif taken.has(below):
					draw_rect(box, Builder.color(defs[taken[below]]).darkened(0.55))
				else:
					draw_rect(box, Color("1f313e"))
		var middle := Parts.BOUNDS.x * PIXELS * 0.5
		draw_line(Vector2(middle, 0), Vector2(middle, size.y), Color(1, 1, 1, 0.35 if designer.mirror else 0.12), 2.0)
		if not inside(hover): return
		var list: Array = designer.placements(Vector3i(hover.x, designer.level, hover.y))
		var tint := Color(0.5, 1.0, 0.55, 0.55) if not list.is_empty() else Color(1.0, 0.35, 0.3, 0.55)
		if list.is_empty(): list = [[Vector3i(hover.x, designer.level, hover.y), designer.rotation_index]]
		for entry in list:
			for c in Parts.cells(designer.selected, entry[0], entry[1]):
				if c.x < 0 or c.z < 0 or c.x >= Parts.BOUNDS.x or c.z >= Parts.BOUNDS.z: continue
				var box := rect(c.x, c.z)
				# Cells on other layers show as outlines only.
				if c.y == designer.level: draw_rect(box, tint)
				else: draw_rect(box, tint, false, 2.0)
