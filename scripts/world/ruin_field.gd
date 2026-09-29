extends RefCounted
## Client-only rubble ground. Each OSM footprint grows by a spread scaled with its height, and
## overlapping spreads merge, so neighbouring buildings read as one continuous debris field.
## Rendering only: authority, ruin ids, the 4m dig range and every collider keep the single
## representative ruin point, so the server never sees this merged shape.
const CELL := 2.0
const CHUNK := 64.0
## Grid nodes per chunk side; border nodes are shared with the neighbouring chunk.
const SIDE := 33
const BLOCKS := ["apartments", "commercial", "office", "retail", "school", "hospital", "university", "public", "civic", "hotel", "government", "college", "train_station", "transportation", "dormitory"]
const INDUSTRIAL := ["industrial", "warehouse", "factory", "manufacture", "hangar", "barn", "farm_auxiliary", "garage", "garages", "greenhouse", "service", "storage_tank", "silo"]
const MINOR := ["hut", "cabin", "kiosk", "roof", "shelter", "toilets", "bunker", "shed", "ruins", "collapsed", "construction"]
var samples: WorldSamples
## {id, center, half, axis, spread, peak, height, tone}; local metres, X east, Z south.
var sites: Array[Dictionary] = []
var by_chunk: Dictionary = {}
var _cache: Dictionary = {}
var _seed := 0

static func tone(building: String) -> String:
	if building in BLOCKS: return "block"
	if building in INDUSTRIAL: return "industrial"
	if building in MINOR: return "minor"
	return "residential"

static func default_height(building: String) -> float:
	match tone(building):
		"block": return 15.0 if building == "apartments" else 12.0
		"industrial": return 8.0
		"minor": return 3.0
	return 6.0

static func default_size(building: String) -> Vector2:
	match tone(building):
		"block": return Vector2(22, 14)
		"industrial": return Vector2(26, 16)
		"minor": return Vector2(5, 4)
	return Vector2(10, 8)

func _init(source: WorldSamples) -> void:
	samples = source
	_seed = source.block_id.hash()
	var ids: Array = source.ruins.keys()
	ids.sort()
	for id: String in ids:
		var ruin: Dictionary = source.ruins[id]
		var building := str(ruin.get("building", "yes"))
		var height := clampf(float(ruin.get("height", default_height(building))), 2.0, 60.0)
		var center := Vector2(ruin.position[0], ruin.position[1])
		var size := default_size(building)
		var angle := float(posmod(id.hash(), 628)) / 100.0
		if ruin.get("footprint") is Dictionary:
			var footprint: Dictionary = ruin.footprint
			center = Vector2(footprint.center[0], footprint.center[1])
			size = Vector2(footprint.size[0], footprint.size[1])
			angle = float(footprint.angle)
		size = size.clamp(Vector2.ONE * 3.0, Vector2.ONE * 160.0)
		# Taller and larger buildings collapse into wider, deeper piles that swallow the street gap.
		var spread := clampf(1.5 + height * 0.35 + minf(size.x, size.y) * 0.05, 2.0, 12.0)
		var site := {"id": id, "center": center, "half": size * 0.5, "axis": Vector2.from_angle(angle),
			"spread": spread, "peak": clampf(0.4 + height * 0.12, 0.5, 3.5), "height": height, "tone": tone(building)}
		var reach := (size * 0.5).length() + spread
		for z in range(floori((center.y - reach) / CHUNK), floori((center.y + reach) / CHUNK) + 1):
			for x in range(floori((center.x - reach) / CHUNK), floori((center.x + reach) / CHUNK) + 1):
				by_chunk.get_or_add(Vector2i(x, z), []).append(sites.size())
		sites.append(site)

## Rubble thickness contributed by one site: a plateau over the footprint, easing to zero at its spread.
static func profile(site: Dictionary, at: Vector2) -> float:
	var d: Vector2 = at - site.center
	var axis: Vector2 = site.axis
	var q := Vector2(absf(d.dot(axis)), absf(d.dot(Vector2(-axis.y, axis.x)))) - (site.half as Vector2)
	var outside := Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length()
	var peak: float = site.peak
	if outside >= site.spread: return 0.0
	if outside > 0.0:
		var f := 1.0 - outside / float(site.spread)
		return peak * 0.6 * f * f * (3.0 - 2.0 * f)
	var half: Vector2 = site.half
	return peak * (0.6 + 0.4 * clampf(-maxf(q.x, q.y) / maxf(minf(half.x, half.y), 1.0), 0.0, 1.0))

## Cached grid for one chunk: "thickness" above terrain per node and the dominant site index ("owner").
func chunk(key: Vector2i) -> Dictionary:
	if _cache.has(key): return _cache[key]
	var thickness := PackedFloat32Array()
	thickness.resize(SIDE * SIDE)
	var total := thickness.duplicate()
	var owner := PackedInt32Array()
	owner.resize(SIDE * SIDE)
	owner.fill(-1)
	var origin := Vector2(key) * CHUNK
	for index: int in by_chunk.get(key, []):
		var site: Dictionary = sites[index]
		var reach: float = (site.half as Vector2).length() + float(site.spread)
		var lo := ((site.center as Vector2) - Vector2.ONE * reach - origin) / CELL
		var hi := ((site.center as Vector2) + Vector2.ONE * reach - origin) / CELL
		for z in range(maxi(0, floori(lo.y)), mini(SIDE - 1, ceili(hi.y)) + 1):
			for x in range(maxi(0, floori(lo.x)), mini(SIDE - 1, ceili(hi.x)) + 1):
				var h := profile(site, origin + Vector2(x, z) * CELL)
				if h <= 0.0: continue
				var i := z * SIDE + x
				total[i] += h
				if h > thickness[i]:
					thickness[i] = h
					owner[i] = index
	for z in SIDE:
		for x in SIDE:
			var i := z * SIDE + x
			if owner[i] < 0: continue
			var at := origin + Vector2(x, z) * CELL
			if samples.water_column_at(at.x, at.y).x < 0.0:
				thickness[i] = 0.0
				owner[i] = -1
				continue
			# Overlapping spreads fill the gap between neighbours instead of leaving a saddle.
			var merged := minf(thickness[i] + 0.5 * (total[i] - thickness[i]), 4.0)
			thickness[i] = merged * (0.7 + 0.6 * noise(at))
	# Bounded cache: the 250m window needs about 60 chunks.
	if _cache.size() >= 192: _cache.clear()
	_cache[key] = {"thickness": thickness, "owner": owner}
	return _cache[key]

## Deterministic value noise in block coordinates, so shared chunk borders always match.
func noise(at: Vector2) -> float:
	var g := at / 6.0
	var c := g.floor()
	var f := g - c
	var x := int(c.x)
	var z := int(c.y)
	return lerpf(lerpf(_lattice(x, z), _lattice(x + 1, z), f.x), lerpf(_lattice(x, z + 1), _lattice(x + 1, z + 1), f.x), f.y)

func _lattice(x: int, z: int) -> float:
	return float(posmod(hash(Vector3i(x, z, _seed)), 1000)) / 999.0

## Bilinear rubble thickness at a block-local point; zero off the debris field.
func thickness_at(at: Vector2) -> float:
	var key := Vector2i(floori(at.x / CHUNK), floori(at.y / CHUNK))
	if not by_chunk.has(key): return 0.0
	var grid: PackedFloat32Array = chunk(key).thickness
	var g := (at - Vector2(key) * CHUNK) / CELL
	var x := clampi(floori(g.x), 0, SIDE - 2)
	var z := clampi(floori(g.y), 0, SIDE - 2)
	var f := g - Vector2(x, z)
	var i := z * SIDE + x
	return lerpf(lerpf(grid[i], grid[i + 1], f.x), lerpf(grid[i + SIDE], grid[i + SIDE + 1], f.x), f.y)
