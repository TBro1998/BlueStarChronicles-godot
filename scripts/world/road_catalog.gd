extends RefCounted
## OSM paved road lines as a metre grid of road class, for the voxel generator.
## World data, not presentation: `WorldSamples` loads it and the generator reads it per column,
## so nothing here draws anything and every chunk asks the same table.

## Half the paved width in metres, by `highway` class. A line has no width in OSM; these are the
## widths a century-old road still shows through the weeds.
const HALF_WIDTH := {
	"motorway": 6.0, "trunk": 5.0, "primary": 4.0, "secondary": 3.5, "tertiary": 3.0,
	"unclassified": 2.5, "residential": 2.5, "living_street": 2.0, "service": 1.5,
	"motorway_link": 3.0, "trunk_link": 3.0, "primary_link": 2.5, "secondary_link": 2.5,
	"tertiary_link": 2.0,
}
## Wider roads win where two overlap, so a junction keeps its trunk road.
const RANK := ["service", "living_street", "tertiary_link", "unclassified", "residential",
	"secondary_link", "primary_link", "motorway_link", "tertiary", "secondary", "primary",
	"trunk", "motorway"]

## `{Vector2i metre: road class index}` for every metre a road covers, or {} when the snapshot
## carries no road lines (an older atlas). `extent` is the block size in metres.
static func catalog(snapshot: Dictionary, extent: Vector2) -> Dictionary:
	var grid := {}
	var bbox: Array = snapshot.get("bbox", [])
	if bbox.size() != 4:
		return grid
	for feature: Dictionary in snapshot.get("osm", {}).get("features", []):
		var tags: Dictionary = feature.get("properties", {})
		var kind := str(tags.get("highway", ""))
		if not HALF_WIDTH.has(kind):
			continue
		var geometry: Dictionary = feature.get("geometry", {})
		var lines: Array = []
		if geometry.get("type") == "LineString":
			lines = [geometry.get("coordinates", [])]
		elif geometry.get("type") == "MultiLineString":
			lines = geometry.get("coordinates", [])
		for line: Array in lines:
			_stamp(grid, line, bbox, extent, kind)
	return grid

static func _stamp(grid: Dictionary, line: Array, bbox: Array, extent: Vector2, kind: String) -> void:
	var half: float = HALF_WIDTH[kind]
	var rank := RANK.find(kind)
	for i in range(line.size() - 1):
		var a := _local(line[i], bbox, extent)
		var b := _local(line[i + 1], bbox, extent)
		var run := b - a
		var length := run.length()
		var steps := maxi(1, ceili(length))
		var reach := ceili(half)
		for s in range(steps + 1):
			var centre := a + run * (float(s) / float(steps))
			for dz in range(-reach, reach + 1):
				for dx in range(-reach, reach + 1):
					var metre := Vector2i(floori(centre.x) + dx, floori(centre.y) + dz)
					if Vector2(float(metre.x) + 0.5, float(metre.y) + 0.5).distance_to(centre) > half:
						continue
					if float(metre.x) < 0.0 or float(metre.y) < 0.0 or float(metre.x) >= extent.x or float(metre.y) >= extent.y:
						continue
					if int(grid.get(metre, -1)) < rank:
						grid[metre] = rank

## Same frame as `RuinCatalog`: local X east, local Z south, metres from the block's north-west corner.
static func _local(point: Array, bbox: Array, extent: Vector2) -> Vector2:
	return Vector2((float(point[0]) - float(bbox[0])) / (float(bbox[2]) - float(bbox[0])) * extent.x,
		(float(bbox[3]) - float(point[1])) / (float(bbox[3]) - float(bbox[1])) * extent.y)
