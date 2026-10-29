extends RefCounted
## OSM paved road lines, for the voxel generator to lay pavement under.
## World data, not presentation: `WorldSamples` loads it and the generator asks it per column, so
## nothing here draws anything and every chunk gets the same answer.
##
## ## Why a segment index, not a metre grid
##
## A real block carries about 1,600 km of road over 8% of its ground: some eight million metres.
## Stamping all of them at load (90 million inner steps) and keeping them in a dictionary would cost
## a minute and most of a gigabyte on every client and server. So loading only buckets the segments
## by `CHUNK`, and a chunk's metres are worked out the first time something asks about that chunk
## (`tile`), which is a few thousand steps for the three segments a chunk typically holds.

## Bucket edge in metres: the stride the terrain meshes at.
const CHUNK := 32
## Floats per segment in a bucket: a.x, a.z, b.x, b.z, half width, rank.
const STRIDE := 6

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

## `{Vector2i chunk: PackedFloat32Array}` of the road segments reaching into each chunk, or {} when
## the snapshot carries no road lines (an atlas extracted before roads were kept). `extent` is the
## block size in metres.
static func index(snapshot: Dictionary, extent: Vector2) -> Dictionary:
	var buckets := {}
	var bbox: Array = snapshot.get("bbox", [])
	if bbox.size() != 4:
		return buckets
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
		var half: float = HALF_WIDTH[kind]
		var rank := RANK.find(kind)
		for line: Array in lines:
			for i in range(line.size() - 1):
				var a := _local(line[i], bbox, extent)
				var b := _local(line[i + 1], bbox, extent)
				var low := Vector2i(floori((minf(a.x, b.x) - half) / CHUNK), floori((minf(a.y, b.y) - half) / CHUNK))
				var high := Vector2i(floori((maxf(a.x, b.x) + half) / CHUNK), floori((maxf(a.y, b.y) + half) / CHUNK))
				for cz in range(low.y, high.y + 1):
					for cx in range(low.x, high.x + 1):
						var key := Vector2i(cx, cz)
						if not buckets.has(key):
							buckets[key] = PackedFloat32Array()
						var segments: PackedFloat32Array = buckets[key]
						segments.append_array([a.x, a.y, b.x, b.y, half, float(rank)])
						buckets[key] = segments
	return buckets

## The `CHUNK` x `CHUNK` metres of one chunk, row by row (`x + z * CHUNK`): the rank of the widest
## road covering each metre's centre plus one, or 0 where no road does.
static func tile(segments: PackedFloat32Array, chunk: Vector2i) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(CHUNK * CHUNK)
	var origin := chunk * CHUNK
	for s in range(0, segments.size(), STRIDE):
		var a := Vector2(segments[s], segments[s + 1])
		var b := Vector2(segments[s + 2], segments[s + 3])
		var half := segments[s + 4]
		var value := int(segments[s + 5]) + 1
		var low := Vector2i(maxi(floori(minf(a.x, b.x) - half), origin.x), maxi(floori(minf(a.y, b.y) - half), origin.y))
		var high := Vector2i(mini(floori(maxf(a.x, b.x) + half), origin.x + CHUNK - 1), mini(floori(maxf(a.y, b.y) + half), origin.y + CHUNK - 1))
		var run := b - a
		var span := run.length_squared()
		for z in range(low.y, high.y + 1):
			for x in range(low.x, high.x + 1):
				var index := (x - origin.x) + (z - origin.y) * CHUNK
				if out[index] >= value:
					continue
				var p := Vector2(float(x) + 0.5, float(z) + 0.5)
				var t := 0.0 if span <= 0.0 else clampf((p - a).dot(run) / span, 0.0, 1.0)
				if p.distance_squared_to(a + run * t) <= half * half:
					out[index] = value
	return out

## Same frame as `RuinCatalog`: local X east, local Z south, metres from the block's north-west corner.
static func _local(point: Array, bbox: Array, extent: Vector2) -> Vector2:
	return Vector2((float(point[0]) - float(bbox[0])) / (float(bbox[2]) - float(bbox[0])) * extent.x,
		(float(bbox[3]) - float(point[1])) / (float(bbox[3]) - float(bbox[1])) * extent.y)
