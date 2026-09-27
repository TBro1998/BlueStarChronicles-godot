extends RefCounted
## Stable building locations shared by presentation and the authoritative dig command.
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
		var x := (float(point[0]) - float(bbox[0])) / (float(bbox[2]) - float(bbox[0])) * extent.x
		var z := (float(bbox[3]) - float(point[1])) / (float(bbox[3]) - float(bbox[1])) * extent.y
		if x < 0 or z < 0 or x >= extent.x or z >= extent.y: continue
		var id := str(feature.get("id", ""))
		if id.is_empty(): continue
		result[id] = {"position": [x, z], "remaining": YIELD}
	return result

static func available(resources: Dictionary) -> int:
	var reserved := 0
	for remaining in resources.get("ruins", {}).values(): reserved += int(remaining)
	return maxi(0, int(resources.get("scrap", 0)) - reserved)
