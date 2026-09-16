class_name WorldSamples
extends RefCounted
## Construct once before attaching a generator. Private packed arrays are read-only by convention.
## Local X points east, local Z points south; height is in metres.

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
	generation_issues = data.get("generation_issues", []).duplicate()
	return OK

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

func class_at(x_m: float, z_m: float) -> int:
	if _classes.is_empty():
		return 0
	var x := clampi(int(floorf(x_m / extent_m.x * _class_width)), 0, _class_width - 1)
	var z := clampi(int(floorf(z_m / extent_m.y * _class_rows)), 0, _class_rows - 1)
	return int(_classes[z * _class_width + x])
