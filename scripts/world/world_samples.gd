class_name WorldSamples
extends RefCounted
## Construct once before attaching a generator. Private packed arrays are read-only by convention.
## Local X points east, local Z points south; height is in metres.

const RoadCatalog = preload("res://scripts/world/road_catalog.gd")

var block_id: String
var revision: String
var extent_m := Vector2.ZERO
var generation_issues: Array = []
var _heights := PackedFloat32Array()
var _classes := PackedByteArray()
var _height_width := 0
var _height_rows := 0
var _class_width := 0
var _class_rows := 0
var water_revision := ""
var _water_width := 0
var _water_rows := 0
var _water_distance := PackedFloat32Array()
var _water_surface := PackedFloat32Array()
var _water_depth := PackedFloat32Array()
## Server-baked ground offset (v2+). Empty means the legacy client-side 2 m carve.
var _water_ground := PackedFloat32Array()
var _sealed := false
var ruins: Dictionary = {}
var ruin_cells: Dictionary = {}
## Road segments by chunk (`RoadCatalog.index`); read-only after `configure()`.
var road_chunks: Dictionary = {}
## Chunk -> `RoadCatalog.tile`, filled the first time a chunk is asked about. Generators read it
## on worker threads, so it is the one mutable field here and every access holds `_road_mutex`.
var _road_tiles: Dictionary = {}
var _road_mutex := Mutex.new()

func seal() -> void:
	_sealed = true

func configure_water(envelope: Dictionary) -> Error:
	if _sealed or not water_revision.is_empty():
		return ERR_ALREADY_IN_USE
	var solution: Dictionary = envelope.get("solution", {})
	var derived_revision := str(envelope.get("revision", ""))
	if _heights.is_empty() or derived_revision.length() != 64 or solution.get("base_revision") != revision or solution.get("block_id") != block_id:
		return ERR_INVALID_DATA
	var solver: Variant = solution.get("solver_version")
	if solver not in ["inland-water-v1", "game-static-water-v1", "game-static-water-v2"] or not solution.get("ready", false) or not solution.get("issues", ["missing"]).is_empty():
		return ERR_UNAVAILABLE
	for issue in generation_issues:
		if issue != "water_solver_not_implemented":
			return ERR_UNAVAILABLE
	var grid: Dictionary = solution.get("grid", {})
	var width := int(grid.get("width", 0))
	var rows := int(grid.get("height", 0))
	if width < 3 or rows < 3 or width > 601 or rows > 601 or grid.get("layout") != "north_to_south_row_major_nodes":
		return ERR_INVALID_DATA
	var keys := ["signed_distance_m", "surface_m", "depth_m"]
	# v2 publishes the carve and shore band as an offset from source terrain; the
	# client must not re-derive it, or the band would drift from the server.
	if solver == "game-static-water-v2":
		keys.append("ground_offset_m")
	for key in keys:
		var values: Array = grid.get(key, [])
		if values.size() != width * rows:
			return ERR_INVALID_DATA
		for value in values:
			if not (value is float or value is int) or not is_finite(float(value)):
				return ERR_INVALID_DATA
			if key == "depth_m" and (float(value) < 0.0 or float(value) > 100.0):
				return ERR_INVALID_DATA
	_water_width = width
	_water_rows = rows
	_water_distance = PackedFloat32Array(grid.signed_distance_m)
	_water_surface = PackedFloat32Array(grid.surface_m)
	_water_depth = PackedFloat32Array(grid.depth_m)
	if solver == "game-static-water-v2":
		_water_ground = PackedFloat32Array(grid.ground_offset_m)
	water_revision = derived_revision
	generation_issues.clear()
	return OK

## Level of the water the voxel world digs in, in metres: the measured terrain at that point.
##
## A river runs downhill, and the DEM already says how: following it keeps the water on the land
## it flows across. Any one flat level per body (the solved surface, or the lowest point of its
## shore) leaves the upstream end in a canyon or the downstream end in the air. A block without a
## source grid (a hand-made test) answers its solved surface.
func water_level_at(x_m: float, z_m: float) -> float:
	var level := height_at(x_m, z_m)
	return level if is_finite(level) else water_column_at(x_m, z_m).y

func _water_at(values: PackedFloat32Array, x_m: float, z_m: float) -> float:
	var x := clampf(x_m / extent_m.x, 0.0, 1.0) * (_water_width - 1)
	var z := clampf(z_m / extent_m.y, 0.0, 1.0) * (_water_rows - 1)
	var x0 := int(floorf(x))
	var z0 := int(floorf(z))
	var x1 := mini(x0 + 1, _water_width - 1)
	var z1 := mini(z0 + 1, _water_rows - 1)
	return lerpf(lerpf(values[z0 * _water_width + x0], values[z0 * _water_width + x1], x - x0),
		lerpf(values[z1 * _water_width + x0], values[z1 * _water_width + x1], x - x0), z - z0)

func water_probe_position() -> Vector2:
	for z in _water_rows:
		for x in _water_width:
			if _water_distance[z * _water_width + x] < -2.0:
				return Vector2(float(x) / (_water_width - 1) * extent_m.x,
					float(z) / (_water_rows - 1) * extent_m.y)
	return Vector2.ZERO

func ground_at(x_m: float, z_m: float) -> float:
	var original := height_at(x_m, z_m)
	if _water_distance.is_empty():
		return original
	if not _water_ground.is_empty():
		# Exactly zero away from water, so dry land keeps full source resolution.
		return original + _water_at(_water_ground, x_m, z_m)
	var distance := _water_at(_water_distance, x_m, z_m)
	if distance >= 0.0:
		return original
	var top := _water_at(_water_surface, x_m, z_m)
	var depth := _water_at(_water_depth, x_m, z_m)
	return minf(original, top - depth * clampf(-distance / 2.0, 0.0, 1.0))

func water_column_at(x_m: float, z_m: float) -> Vector3:
	if _water_distance.is_empty():
		return Vector3(1000000.0, 0.0, height_at(x_m, z_m))
	return Vector3(_water_at(_water_distance, x_m, z_m), _water_at(_water_surface, x_m, z_m), ground_at(x_m, z_m))

func water_sdf_at(x_m: float, y_m: float, z_m: float) -> float:
	if _water_distance.is_empty():
		return 1000000.0
	var distance := _water_at(_water_distance, x_m, z_m)
	if distance >= 0.0:
		return maxf(distance, 0.001)
	var top := _water_at(_water_surface, x_m, z_m)
	return maxf(distance, maxf(y_m - top, ground_at(x_m, z_m) - y_m))

func configure(envelope: Dictionary) -> Error:
	if not _heights.is_empty():
		return ERR_ALREADY_IN_USE
	var data: Dictionary = envelope.get("snapshot", {})
	if int(data.get("schema_version", 0)) != 1:
		return ERR_INVALID_DATA
	var bbox: Array = data.get("bbox", [])
	var terrain: Dictionary = data.get("terrain", {})
	var cover: Dictionary = data.get("landcover", {})
	var heights: Array = terrain.get("values_m", [])
	var classes: Array = cover.get("classes", [])
	var width := int(terrain.get("width", 0))
	var rows := int(terrain.get("height", 0))
	var cw := int(cover.get("width", 0))
	var cr := int(cover.get("height", 0))
	if bbox.size() != 4 or width < 2 or rows < 2 or cw < 1 or cr < 1:
		return ERR_INVALID_DATA
	if heights.size() != width * rows or classes.size() != cw * cr:
		return ERR_INVALID_DATA
	if terrain.get("layout") != "north_to_south_row_major_nodes" or cover.get("layout") != "north_to_south_row_major_cells":
		return ERR_INVALID_DATA
	for value in bbox:
		if not (value is float or value is int) or not is_finite(float(value)):
			return ERR_INVALID_DATA
	if float(bbox[2]) <= float(bbox[0]) or float(bbox[3]) <= float(bbox[1]):
		return ERR_INVALID_DATA
	for value in heights:
		if not (value is float or value is int) or not is_finite(float(value)):
			return ERR_INVALID_DATA
	for value in classes:
		if not (value is float or value is int) or float(value) != floorf(float(value)):
			return ERR_INVALID_DATA
		if int(value) not in [10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100]:
			return ERR_INVALID_DATA
	block_id = str(data.get("block_id", ""))
	revision = str(envelope.get("revision", ""))
	if block_id.is_empty() or revision.length() != 64:
		return ERR_INVALID_DATA
	# Explicit local equirectangular approximation, versioned with the generator.
	# Resource areas are computed separately using a metric pyproj projection on the server.
	var latitude := deg_to_rad((float(bbox[1]) + float(bbox[3])) * 0.5)
	extent_m = Vector2(6378137.0 * cos(latitude) * deg_to_rad(float(bbox[2]) - float(bbox[0])),
		6378137.0 * deg_to_rad(float(bbox[3]) - float(bbox[1])))
	_height_width = width
	_height_rows = rows
	_class_width = cw
	_class_rows = cr
	_heights = PackedFloat32Array(heights)
	_classes = PackedByteArray(classes)
	ruins = preload("res://scripts/world/ruin_catalog.gd").catalog(data, extent_m)
	for ruin: Dictionary in ruins.values():
		var point := Vector2(ruin.position[0], ruin.position[1])
		var key := Vector2i(floori(point.x / 16.0), floori(point.y / 16.0))
		if not ruin_cells.has(key): ruin_cells[key] = []
		ruin_cells[key].append(point)
	# Paved road segments by chunk; empty for an atlas extracted before roads were kept.
	road_chunks = RoadCatalog.index(data, extent_m)
	generation_issues = data.get("generation_issues", []).duplicate()
	return OK

## Height nodes per side, boundaries included: node `i` sits at `i / (size.x - 1) * extent_m.x`.
## Read-only, for layers that lay their own grid over the block's.
func height_grid() -> Vector2i:
	return Vector2i(_height_width, _height_rows)

func height_at(x_m: float, z_m: float) -> float:
	if _heights.is_empty():
		return NAN
	var x := clampf(x_m / extent_m.x, 0.0, 1.0) * (_height_width - 1)
	var z := clampf(z_m / extent_m.y, 0.0, 1.0) * (_height_rows - 1)
	var x0 := int(floorf(x))
	var z0 := int(floorf(z))
	var x1 := mini(x0 + 1, _height_width - 1)
	var z1 := mini(z0 + 1, _height_rows - 1)
	return lerpf(lerpf(_heights[z0 * _height_width + x0], _heights[z0 * _height_width + x1], x - x0),
		lerpf(_heights[z1 * _height_width + x0], _heights[z1 * _height_width + x1], x - x0), z - z0)

## Rank of the paved road covering the metre under this point (higher is a wider road), or -1
## where none does.
func road_at(x_m: float, z_m: float) -> int:
	var metre := Vector2i(floori(x_m), floori(z_m))
	var key := Vector2i(floori(float(metre.x) / RoadCatalog.CHUNK), floori(float(metre.y) / RoadCatalog.CHUNK))
	if not road_chunks.has(key):
		return -1
	_road_mutex.lock()
	var tile: Variant = _road_tiles.get(key)
	_road_mutex.unlock()
	if tile == null:
		# Worked out outside the lock: two threads may both build it, and both get the same bytes.
		tile = RoadCatalog.tile(road_chunks[key], key)
		_road_mutex.lock()
		_road_tiles[key] = tile
		_road_mutex.unlock()
	var local := metre - key * RoadCatalog.CHUNK
	return int((tile as PackedByteArray)[local.x + local.y * RoadCatalog.CHUNK]) - 1

func class_at(x_m: float, z_m: float) -> int:
	if _classes.is_empty():
		return 0
	var x := clampi(int(floorf(x_m / extent_m.x * _class_width)), 0, _class_width - 1)
	var z := clampi(int(floorf(z_m / extent_m.y * _class_rows)), 0, _class_rows - 1)
	return int(_classes[z * _class_width + x])
