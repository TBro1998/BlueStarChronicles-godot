class_name MapCoordinates
extends RefCounted

const MAX_LAT := 85.05112878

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
	var column := clampi(int(floor(snappedf((longitude + 180.0) * 20.0, 0.000000001))), 0, 7199)
	var row := clampi(int(floor(snappedf((latitude + 90.0) * 20.0, 0.000000001))), 0, 3599)
	var west := column / 20.0 - 180.0
	var south := row / 20.0 - 90.0
	return {"block_id": "grid-v1/%d/%d" % [column, row], "column": column, "row": row,
		"bbox": [west, south, west + 0.05, south + 0.05],
		"longitude": west + 0.025, "latitude": south + 0.025,
		"covered": row >= 600 and row < 3455}
