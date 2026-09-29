extends RefCounted
## Stable building locations shared by presentation and the authoritative dig command.
## Authority reads only position/remaining; footprint and height are client rubble dressing.
const YIELD := 2

static func catalog(snapshot: Dictionary, extent: Vector2) -> Dictionary:
	var result := {}
	var bbox: Array = snapshot.get("bbox", [])
	if bbox.size() != 4: return result
	for feature: Dictionary in snapshot.get("osm", {}).get("features", []):
		var tags: Dictionary = feature.get("properties", {})
		if tags.get("building", "no") in ["no", ""]: continue
		var geometry: Dictionary = feature.get("geometry", {})
		var coordinates: Array = geometry.get("coordinates", [])
		var point: Array = []
		if geometry.get("type") == "Point": point = coordinates
		elif geometry.get("type") == "Polygon" and not coordinates.is_empty():
			# Use an interior-ish footprint centre for old snapshots with polygons.
			var ring: Array = coordinates[0]
			if ring.size() < 4: continue
			var sum := Vector2.ZERO
			for i in ring.size() - 1: sum += Vector2(ring[i][0], ring[i][1])
			sum /= ring.size() - 1
			point = [sum.x, sum.y]
		if point.size() != 2: continue
		var local := _local(point, bbox, extent)
		if local.x < 0 or local.y < 0 or local.x >= extent.x or local.y >= extent.y: continue
		var id := str(feature.get("id", ""))
		if id.is_empty(): continue
		var entry := {"position": [local.x, local.y], "remaining": YIELD, "building": str(tags.building)}
		var footprint: Variant = tags.get("ruin_footprint")
		if footprint is Dictionary and footprint.get("center", []) is Array and footprint.center.size() == 2:
			var center := _local(footprint.center, bbox, extent)
			# Local X is east and Z is south, so a counter-clockwise geographic angle flips sign.
			entry["footprint"] = {"center": [center.x, center.y],
				"size": [float(footprint.get("length_m", 0.0)), float(footprint.get("width_m", 0.0))],
				"angle": -deg_to_rad(float(footprint.get("angle_deg", 0.0)))}
		if tags.has("ruin_height_m"): entry["height"] = float(tags.ruin_height_m)
		result[id] = entry
	return result

static func _local(point: Array, bbox: Array, extent: Vector2) -> Vector2:
	return Vector2((float(point[0]) - float(bbox[0])) / (float(bbox[2]) - float(bbox[0])) * extent.x,
		(float(bbox[3]) - float(point[1])) / (float(bbox[3]) - float(bbox[1])) * extent.y)

static func available(resources: Dictionary) -> int:
	var reserved := 0
	for remaining in resources.get("ruins", {}).values(): reserved += int(remaining)
	return maxi(0, int(resources.get("scrap", 0)) - reserved)
