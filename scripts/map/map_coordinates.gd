class_name MapCoordinates
extends RefCounted

const MAX_LAT := 85.05112878

## Grid geometry. Mirrors server/world_data/grid.py; keep both in step.
const STEP := 0.1
const COLUMNS := 3600
const ROWS := 1800
const COVERED_ROWS := Vector2i(300, 1727)

static func project(point: Vector2, zoom: int) -> Vector2:
	var latitude := deg_to_rad(clampf(point.y, -MAX_LAT, MAX_LAT))
	var scale := 256.0 * pow(2.0, zoom)
	return Vector2((point.x + 180.0) / 360.0, (1.0 - log(tan(latitude) + 1.0 / cos(latitude)) / PI) / 2.0) * scale

static func unproject(pixel: Vector2, zoom: int) -> Vector2:
	var scale := 256.0 * pow(2.0, zoom)
	return Vector2(fposmod(pixel.x / scale * 360.0, 360.0) - 180.0, rad_to_deg(atan(sinh(PI * (1.0 - 2.0 * clampf(pixel.y / scale, 0.0, 1.0))))))

static func block_at(longitude: float, latitude: float) -> Dictionary:
	if not is_finite(longitude) or not is_finite(latitude) or latitude < -90.0 or latitude >= 90.0:
		return {}
	longitude = fposmod(longitude + 180.0, 360.0) - 180.0
	# Remove floating point noise at exact decimal grid boundaries.
	var column := clampi(int(floor(snappedf((longitude + 180.0) / STEP, 0.000000001))), 0, COLUMNS - 1)
	var row := clampi(int(floor(snappedf((latitude + 90.0) / STEP, 0.000000001))), 0, ROWS - 1)
	var west := column * STEP - 180.0
	var south := row * STEP - 90.0
	return {"block_id": "grid-v1/%d/%d" % [column, row], "column": column, "row": row,
		"bbox": [west, south, west + STEP, south + STEP],
		"longitude": west + STEP * 0.5, "latitude": south + STEP * 0.5,
		"covered": row >= COVERED_ROWS.x and row < COVERED_ROWS.y}

## Block for an already-parsed grid index, for ids that did not originate from a map click.
static func block_center(column: int, row: int) -> Dictionary:
	if column < 0 or column >= COLUMNS or row < 0 or row >= ROWS:
		return {}
	return block_at(column * STEP - 180.0 + STEP * 0.5, row * STEP - 90.0 + STEP * 0.5)
