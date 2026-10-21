class_name OSMMap
extends Control

signal block_selected(block: Dictionary)
signal zoom_changed(level: int)

# 瓦片占位样式：整块深色底、自左下角斜向拉开，读起来像一张正在扫描的图纸。
const PLACEHOLDER_LEFT := Color("1c2a2e")
const PLACEHOLDER_RIGHT := Color("31464a")
const PLACEHOLDER_BORDER := Color("4a6367")
const RADAR_SWEEP := Color("6ad5af")
const RADAR_ARM := Color(0.55, 0.78, 0.72, 0.3)
const RADAR_RING := Color(0.62, 0.78, 0.73, 0.2)
const RADAR_CORE := Color("eef7f1")
const BADGE_FILL := Color(0.047, 0.129, 0.11, 0.86)
const BADGE_BORDER := Color(0.0, 0.494, 0.408, 0.85)
const BADGE_TEXT := Color("a8dbcb")
# 叠在拉伸的上一级底图上时用的暗色罩，保证扫描线和文字在浅色地形上仍然可读。
const RADAR_WASH := Color(0.06, 0.11, 0.1, 0.5)
# 缓存命中的瓦片通常在延迟内就到位，不闪雷达；真正在下载的瓦片才淡入扫描。
const RADAR_DELAY_MS := 200.0
const RADAR_FADE_MS := 320.0

const Geo = preload("res://scripts/map/map_coordinates.gd")
const CACHE := "user://imagery_tiles/"
const TILE_URL := "https://server.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/%d/%d/%d"
const MAX_SOURCE_ZOOM := 8
const MIN_ZOOM := 0
const MAX_ZOOM := 10
const DEFAULT_CACHE_LIFETIME := 30 * 24 * 60 * 60
const USER_AGENT := "BlueStarChronicles/0.1 (Godot map selection; interactive viewport)"
const FADE_MS := 180
# How many finer levels to borrow from while zooming out.
const FALLBACK_CHILD_DEPTH := 2
var center := Vector2(121.475, 31.225)
var zoom := 3
var destinations: Array = []
var selected: Dictionary = {}
var _textures: Dictionary = {}
var _loaded_at: Dictionary = {}
var _fade_until := 0
var _pending: Dictionary = {}
var _failed: Dictionary = {}
var _visible_tiles: Dictionary = {}
var _press := Vector2.ZERO
var _dragging := false
var _moved := false
var _settle := 0.0
var _active := 0
var _offline := false
var _radar_onset: Dictionary = {}
var _radar_leave: Dictionary = {}
var _radars := 0

func _ready() -> void:
	clip_contents = true
	focus_mode = Control.FOCUS_ALL
	mouse_default_cursor_shape = Control.CURSOR_CROSS
	DirAccess.make_dir_recursive_absolute(CACHE)
	resized.connect(_schedule)
	_schedule()

func _schedule() -> void:
	_settle = 0.18
	queue_redraw()

## Losing the window mid-drag never delivers a release to `_gui_input`, and the next motion
## after coming back would pan the map with no button held. Drop the state at the boundary.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_MOUSE_EXIT:
		_cancel_drag()

func _process(delta: float) -> void:
	if _settle > 0.0:
		_settle -= delta
		if _settle <= 0.0:
			_refresh_tiles()
	if _settle <= 0.0:
		_pump()
	# 雷达扫描与瓦片淡入都需要连续重绘，两者都由 _fade_until 兜底。
	if Time.get_ticks_msec() < _fade_until or _radars > 0:
		queue_redraw()

func _source_tile(x: int, y: int) -> Vector3i:
	var level := mini(zoom, MAX_SOURCE_ZOOM)
	var shift := zoom - level
	return Vector3i(level, posmod(x, 1 << zoom) >> shift, y >> shift)

func _key(tile: Vector3i) -> String:
	return "%d_%d_%d" % [tile.x, tile.y, tile.z]

func _tile_key(x: int, y: int) -> String:
	return _key(_source_tile(x, y))

func _refresh_tiles() -> void:
	_visible_tiles.clear()
	var origin := Geo.project(center, zoom) - size / 2.0
	for y in range(maxi(0, int(floor(origin.y / 256.0))), mini(1 << zoom, int(ceil((origin.y + size.y) / 256.0)))):
		for x in range(int(floor(origin.x / 256.0)), int(ceil((origin.x + size.x) / 256.0))):
			_visible_tiles[_tile_key(x, y)] = _source_tile(x, y)
	# 离开视野的瓦片重新计时，回到视野时同样先等延迟再出现扫描。
	for key in _radar_onset.keys():
		if not _visible_tiles.has(key):
			_radar_onset.erase(key)
	# Keep only a bounded working set in GPU memory; persistent cache is on disk.
	# Coarser and finer tiles over the view stay resident as placeholders while zooming.
	if _textures.size() > 160:
		var keep: Dictionary = {}
		for key in _visible_tiles:
			var tile: Vector3i = _visible_tiles[key]
			for d in tile.x + 1:
				keep[_key(Vector3i(tile.x - d, tile.y >> d, tile.z >> d))] = true
			_collect_children(tile, FALLBACK_CHILD_DEPTH, keep)
		for key in _textures.keys():
			if not keep.has(key):
				_textures.erase(key)
				_loaded_at.erase(key)
	queue_redraw()

func _collect_children(tile: Vector3i, depth: int, keep: Dictionary) -> void:
	if depth <= 0 or tile.x >= MAX_SOURCE_ZOOM:
		return
	for j in 2:
		for i in 2:
			var child := Vector3i(tile.x + 1, tile.y * 2 + i, tile.z * 2 + j)
			keep[_key(child)] = true
			_collect_children(child, depth - 1, keep)

func _store_texture(key: String, image: Image) -> void:
	_textures[key] = ImageTexture.create_from_image(image)
	_loaded_at[key] = Time.get_ticks_msec()
	# 扫描动画从到达时的强度开始淡出，图片淡入的同时雷达退场。
	if _radar_onset.has(key):
		var shown := _radar_ramp(int(_radar_onset[key]), _loaded_at[key])
		if shown > 0.0:
			_radar_leave[key] = [_loaded_at[key], shown]
		_radar_onset.erase(key)
	_fade_until = maxi(_fade_until, _loaded_at[key] + FADE_MS)
	queue_redraw()

func _pump() -> void:
	if _offline:
		return
	for key in _visible_tiles:
		if _active >= 2:
			return
		if _textures.has(key) or _pending.has(key) or _failed.has(key):
			continue
		var path: String = CACHE + key + ".jpg"
		var expiry := 0
		if FileAccess.file_exists(path + ".expires"):
			expiry = int(FileAccess.get_file_as_string(path + ".expires"))
		if expiry > int(Time.get_unix_time_from_system()) and _load_tile(key, path):
			continue
		_fetch_tile(key, _visible_tiles[key])

func _load_tile(key: String, path: String) -> bool:
	var image := Image.new()
	if image.load(path) != OK:
		return false
	_store_texture(key, image)
	return true

func _tile_url(tile: Vector3i) -> String:
	# ArcGIS addresses tiles as level/row/column, unlike XYZ providers.
	return TILE_URL % [tile.x, tile.z, tile.y]

func _fetch_tile(key: String, tile: Vector3i) -> void:
	_pending[key] = true
	_active += 1
	var http := HTTPRequest.new()
	http.timeout = 15.0
	http.body_size_limit = 2 * 1024 * 1024
	add_child(http)
	var error := http.request(_tile_url(tile), PackedStringArray(["User-Agent: " + USER_AGENT]))
	if error != OK:
		_finish_request(key, http, false)
		return
	var response: Array = await http.request_completed
	var success := false
	if response[0] == HTTPRequest.RESULT_SUCCESS and response[1] == 200:
		var image := Image.new()
		if image.load_jpg_from_buffer(response[3]) == OK:
			_store_texture(key, image)
			var lifetime := DEFAULT_CACHE_LIFETIME
			for header in response[2]:
				if String(header).to_lower().begins_with("cache-control:"):
					for part in String(header).to_lower().split(","):
						var value := part.strip_edges().trim_prefix("cache-control:").strip_edges()
						if value.begins_with("max-age="):
							lifetime = maxi(0, int(value.trim_prefix("max-age=")))
			var file := FileAccess.open(CACHE + key + ".jpg", FileAccess.WRITE)
			if file != null:
				file.store_buffer(response[3])
				file.close()
				var meta := FileAccess.open(CACHE + key + ".jpg.expires", FileAccess.WRITE)
				if meta != null:
					meta.store_string(str(int(Time.get_unix_time_from_system()) + lifetime))
			success = true
	_finish_request(key, http, success)

func _finish_request(key: String, http: HTTPRequest, success: bool) -> void:
	http.queue_free()
	_active -= 1
	_pending.erase(key)
	if not success:
		_failed[key] = true
		if FileAccess.file_exists(CACHE + key + ".jpg"):
			_load_tile(key, CACHE + key + ".jpg")
	queue_redraw()

func retry() -> void:
	_failed.clear()
	_schedule()

func set_zoom(level: int, anchor: Vector2 = size / 2.0) -> void:
	level = clampi(level, MIN_ZOOM, MAX_ZOOM)
	if level == zoom:
		return
	var geographic := Geo.unproject(Geo.project(center, zoom) + anchor - size / 2.0, zoom)
	zoom = level
	center = Geo.unproject(Geo.project(geographic, zoom) - anchor + size / 2.0, zoom)
	zoom_changed.emit(zoom)
	_schedule()

func select_at(point: Vector2) -> void:
	selected = Geo.block_at(point.x, point.y)
	block_selected.emit(selected.duplicate(true))
	queue_redraw()

func recenter() -> void:
	center = Vector2(121.475, 31.225) if selected.is_empty() else Vector2(selected.longitude, selected.latitude)
	_schedule()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			set_zoom(zoom + 1, event.position)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			set_zoom(zoom - 1, event.position)
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				grab_focus()
				_press = event.position
				_dragging = true
				_moved = false
			else:
				if _dragging and not _moved:
					select_at(Geo.unproject(Geo.project(center, zoom) + event.position - size / 2.0, zoom))
				_dragging = false
		accept_event()
	elif event is InputEventMouseMotion and _dragging:
		# A drag that ended outside the window never delivers its release here, so the stored
		# state is what decides: the next motion to arrive with the button up ends the drag
		# instead of panning the map under a cursor the player is not holding down.
		if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_cancel_drag()
			return
		if event.position.distance_to(_press) > 5.0:
			_moved = true
		if _moved:
			center = Geo.unproject(Geo.project(center, zoom) - event.relative, zoom)
			_schedule()
		accept_event()
	elif event is InputEventKey and event.pressed:
		var movement := Vector2.ZERO
		match event.keycode:
			KEY_LEFT: movement.x = -128
			KEY_RIGHT: movement.x = 128
			KEY_UP: movement.y = -128
			KEY_DOWN: movement.y = 128
			KEY_EQUAL, KEY_PLUS: set_zoom(zoom + 1)
			KEY_MINUS: set_zoom(zoom - 1)
			KEY_ENTER, KEY_SPACE: select_at(center)
		center = Geo.unproject(Geo.project(center, zoom) + movement, zoom)
		_schedule()
		accept_event()

func _cancel_drag() -> void:
	_dragging = false
	_moved = false
	_press = Vector2.ZERO

func _screen(point: Vector2) -> Vector2:
	var delta := Geo.project(point, zoom) - Geo.project(center, zoom)
	var scale := 256.0 * pow(2.0, zoom)
	delta.x = fposmod(delta.x + scale / 2.0, scale) - scale / 2.0
	return delta + size / 2.0

func _radar_ramp(onset: int, now: int) -> float:
	return clampf((float(now - onset) - RADAR_DELAY_MS) / RADAR_FADE_MS, 0.0, 1.0)

func _radar_progress(key: String, now: int) -> float:
	if _textures.has(key):
		if not _radar_leave.has(key):
			return 0.0
		var leave: Array = _radar_leave[key]
		var strength := float(leave[1]) * (1.0 - float(now - int(leave[0])) / RADAR_FADE_MS)
		if strength <= 0.0:
			_radar_leave.erase(key)
		return maxf(strength, 0.0)
	if not _radar_onset.has(key):
		_radar_onset[key] = now
	return _radar_ramp(int(_radar_onset[key]), now)

# 未就绪瓦片的占位：雷达扫描图 + “勘察中”标签。covered 表示下面已经垫了
# 相邻层级的拉伸底图，此时只盖一层半透明暗罩，保留地形轮廓。
func _draw_placeholder(rect: Rect2, key: String, now: int, covered: bool) -> void:
	var loading := not _textures.has(key)
	var strength := _radar_progress(key, now)
	var phase := float(now) / 1000.0 + float(hash(key) % 512) / 512.0
	if loading:
		# 延迟淡入期间也要持续重绘，否则扫描永远不会出现。
		_radars += 1
		if not covered:
			draw_rect(rect.grow(-1), PLACEHOLDER_LEFT.lerp(PLACEHOLDER_RIGHT, 0.5 + 0.35 * sin(phase * 1.3)))
			draw_rect(rect.grow(-1), PLACEHOLDER_BORDER, false, 1.0)
	elif strength > 0.0:
		_radars += 1
	if strength <= 0.001:
		return
	if covered:
		draw_rect(rect, Color(RADAR_WASH.r, RADAR_WASH.g, RADAR_WASH.b, RADAR_WASH.a * strength))
	var hub := rect.get_center()
	# 超过 ~8 格的瓦片缩小扫描半径，边缘只有一小块的瓦片才不会显得被裁掉。
	var radius := minf(rect.size.x, rect.size.y) * 0.5 - 34.0
	radius = clampf(radius, 20.0, 84.0)
	var banner := Vector2(78, 22)
	var inner := radius + 12.0
	var ring := Color(RADAR_RING.r, RADAR_RING.g, RADAR_RING.b, RADAR_RING.a * 2.0 * strength)
	draw_circle(hub, radius, Color(RADAR_RING.r, RADAR_RING.g, RADAR_RING.b, RADAR_RING.a * strength))
	for band in [0.42, 0.74, 1.0]:
		draw_circle(hub, radius * band, ring, false, 1.0, true)
	for i in 4:
		var spoke := TAU * float(i) / 4.0
		draw_line(hub, hub + Vector2.RIGHT.rotated(spoke) * radius, ring, 1.0)
	var angle := phase * 1.7
	var arm := Vector2.RIGHT.rotated(angle)
	var side := arm.rotated(PI / 2.0)
	draw_colored_polygon(PackedVector2Array([
		hub,
		hub + arm * radius,
		hub + arm * radius + side * radius * 0.34,
		hub + arm * radius * 0.55 + side * radius * 0.2,
	]), Color(RADAR_SWEEP.r, RADAR_SWEEP.g, RADAR_SWEEP.b, 0.34 * strength))
	draw_line(hub, hub + arm * radius, Color(RADAR_ARM.r, RADAR_ARM.g, RADAR_ARM.b, RADAR_ARM.a * strength), 2.0)
	draw_circle(hub, 3.5, Color(RADAR_CORE.r, RADAR_CORE.g, RADAR_CORE.b, strength))
	# 标签放在圆心上方的圆弧内，圆足够大才画，避免缩小的瓦片叠字。
	if radius >= 34.0:
		var font := ThemeDB.fallback_font
		var text := "勘察中"
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		var text_origin := Vector2(hub.x - width * 0.5, hub.y - radius * 0.62)
		draw_string(font, text_origin, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.72, 0.88, 0.83, strength))
	# 瓦片本身放不下时，退化成一个右下角的紧凑角标。
	if radius < 34.0 or rect.size.x < inner * 2.0 + 8.0 or rect.size.y < inner * 2.0 + 8.0:
		var badge := Rect2(rect.position + rect.size - banner - Vector2(6, 6), banner)
		var font := ThemeDB.fallback_font
		draw_rect(badge, Color(BADGE_FILL.r, BADGE_FILL.g, BADGE_FILL.b, BADGE_FILL.a * strength))
		draw_rect(badge, Color(BADGE_BORDER.r, BADGE_BORDER.g, BADGE_BORDER.b, BADGE_BORDER.a * strength), false, 1.0)
		var text := "勘察中"
		var text_size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
		draw_string(font, badge.position + Vector2((badge.size.x - text_size.x) * 0.5, badge.size.y * 0.5 + text_size.y * 0.36), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(BADGE_TEXT.r, BADGE_TEXT.g, BADGE_TEXT.b, strength))

func _draw_ancestor(tile: Vector3i, rect: Rect2, region: Rect2) -> bool:
	for d in range(1, tile.x + 1):
		var key := _key(Vector3i(tile.x - d, tile.y >> d, tile.z >> d))
		if _textures.has(key):
			var factor := 1 << d
			var offset := Vector2(tile.y & (factor - 1), tile.z & (factor - 1)) * (256.0 / factor)
			draw_texture_rect_region(_textures[key], rect, Rect2(offset + region.position / factor, region.size / factor))
			return true
	return false

func _draw_children(tile: Vector3i, rect: Rect2, depth: int) -> bool:
	if depth <= 0 or tile.x >= MAX_SOURCE_ZOOM:
		return false
	var drawn := false
	var half := rect.size / 2.0
	for j in 2:
		for i in 2:
			var child := Vector3i(tile.x + 1, tile.y * 2 + i, tile.z * 2 + j)
			var quarter := Rect2(rect.position + Vector2(i, j) * half, half)
			var key := _key(child)
			if _textures.has(key):
				draw_texture_rect(_textures[key], quarter, false)
				drawn = true
			elif _draw_children(child, quarter, depth - 1):
				drawn = true
	return drawn

func _draw() -> void:
	_radars = 0
	draw_rect(Rect2(Vector2.ZERO, size), Color("1a2523"))
	var origin := Geo.project(center, zoom) - size / 2.0
	var now := Time.get_ticks_msec()
	var subdivisions := 1 << maxi(0, zoom - MAX_SOURCE_ZOOM)
	var span := 256.0 / subdivisions
	for y in range(maxi(0, int(floor(origin.y / 256.0))), mini(1 << zoom, int(ceil((origin.y + size.y) / 256.0)))):
		for x in range(int(floor(origin.x / 256.0)), int(ceil((origin.x + size.x) / 256.0))):
			var rect := Rect2(Vector2(x, y) * 256.0 - origin, Vector2(256, 256))
			var tile := _source_tile(x, y)
			var key := _key(tile)
			var region := Rect2(Vector2(posmod(x, subdivisions), posmod(y, subdivisions)) * span, Vector2.ONE * span)
			var alpha := 0.0
			if _textures.has(key):
				alpha = clampf(float(now - int(_loaded_at.get(key, 0))) / FADE_MS, 0.0, 1.0)
			# Like slippy-map viewers: show the previous level stretched underneath until
			# the new tile arrives, then fade the sharper tile in on top.
			if alpha < 1.0:
				var covered := _draw_ancestor(tile, rect, region)
				if subdivisions == 1:
					covered = _draw_children(tile, rect, FALLBACK_CHILD_DEPTH) or covered
				_draw_placeholder(rect, key, now, covered)
			if alpha > 0.0:
				draw_texture_rect_region(_textures[key], rect, region, Color(1, 1, 1, alpha))
	if zoom >= 11:
		var nw := Geo.unproject(origin, zoom)
		var se := Geo.unproject(origin + size, zoom)
		if nw.x < se.x:
			for column in range(int(floor((nw.x + 180) / Geo.STEP)), int(ceil((se.x + 180) / Geo.STEP)) + 1):
				var x := _screen(Vector2(column * Geo.STEP - 180, center.y)).x
				draw_line(Vector2(x, 0), Vector2(x, size.y), Color(0.05, 0.2, 0.15, 0.3))
		for row in range(int(floor((se.y + 90) / Geo.STEP)), int(ceil((nw.y + 90) / Geo.STEP)) + 1):
			var y := _screen(Vector2(center.x, row * Geo.STEP - 90)).y
			draw_line(Vector2(0, y), Vector2(size.x, y), Color(0.05, 0.2, 0.15, 0.3))
	if not selected.is_empty():
		var box: Array = selected.bbox
		var top_left := _screen(Vector2(box[0], box[3]))
		var extent := Geo.project(Vector2(box[2], box[1]), zoom) - Geo.project(Vector2(box[0], box[3]), zoom)
		var rect := Rect2(top_left, extent)
		draw_rect(rect, Color(0.0, 0.52, 0.42, 0.2))
		draw_rect(rect, Color.WHITE, false, 5.0)
		draw_rect(rect, Color("007e68"), false, 3.0)
		draw_circle(rect.get_center(), 6.0, Color("ffffff"))
		draw_circle(rect.get_center(), 3.5, Color("007e68"))
	var labels: Dictionary = {}
	for place: Dictionary in destinations:
		var block: Dictionary = preload("res://scripts/map/expedition_navigation.gd").block_selection(place.block)
		if block.is_empty(): continue
		var point := _screen(Vector2(block.longitude, block.latitude))
		var row := int(labels.get(place.block, 0))
		labels[place.block] = row + 1
		draw_circle(point, 8.0, Color("17211e"))
		draw_circle(point, 5.0, place.color)
		var label_point := point + Vector2(12, -10 - row * 20)
		var font := ThemeDB.fallback_font
		var text := str(place.label)
		draw_string_outline(font, label_point, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, 4, Color("17211e"))
		draw_string(font, label_point, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, place.color)
	if has_focus():
		draw_line(size / 2.0 - Vector2(9, 0), size / 2.0 + Vector2(9, 0), Color("123b38"), 2)
		draw_line(size / 2.0 - Vector2(0, 9), size / 2.0 + Vector2(0, 9), Color("123b38"), 2)
