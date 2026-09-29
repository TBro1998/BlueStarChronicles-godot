extends Node3D
## Client-only ruin dressing streamed around the local player out to RANGE metres:
## merged rubble ground chunks (ruin_field.gd), Blender scatter pieces on top, and scrap
## markers plus captions at the authoritative dig points. Nothing here collides or reaches authority.
const Field = preload("res://scripts/world/ruin_field.gd")
const RuinArt = preload("res://scripts/art/ruin_art.gd")
const RANGE := 250.0
const MARKER_LIMIT := 512
const LABEL_RANGE := 40.0
const LABELS := 8
## Rubble thinner than this is treated as bare terrain.
const EDGE := 0.05
var samples: WorldSamples
var session: Node
var focus: Callable
var field: Field
var chunks: Dictionary = {}
## Last authorised remaining scrap per ruin id; the server only reports ruins within 100m.
var remembered: Dictionary = {}
var markers: Dictionary = {}
var marker_instance: MultiMeshInstance3D
var labels: Array[Label3D] = []
var due := 0
var _marker_center := Vector2(INF, INF)
var _marker_state := 0

func _ready() -> void:
	name = "RuinPresentation"
	if field == null and samples != null: field = Field.new(samples)
	marker_instance = MultiMeshInstance3D.new()
	marker_instance.name = "ScrapMarkers"
	marker_instance.multimesh = MultiMesh.new()
	marker_instance.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	marker_instance.multimesh.mesh = RuinArt.mesh("ruin_scrap")
	add_child(marker_instance)
	for i in LABELS:
		var label := Label3D.new()
		label.name = "Caption%d" % i
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.font_size = 24
		label.pixel_size = 0.008
		label.visible = false
		add_child(label)
		labels.append(label)

func center() -> Vector2:
	var at := Vector3.ZERO
	if focus.is_valid(): at = focus.call()
	elif get_viewport().get_camera_3d() != null: at = get_viewport().get_camera_3d().global_position
	return Vector2(at.x, at.z)

func _process(_delta: float) -> void:
	if samples == null: return
	var at := center()
	_stream(at)
	if Time.get_ticks_msec() < due: return
	due = Time.get_ticks_msec() + 300
	refresh(at)

## Build at most one rubble chunk per frame, nearest first; drop chunks past RANGE.
func _stream(at: Vector2) -> void:
	for key: Vector2i in chunks.keys():
		if _distance(at, key) > RANGE + Field.CHUNK:
			chunks[key].queue_free()
			chunks.erase(key)
	var best := Vector2i.ZERO
	var nearest := INF
	var reach := ceili(RANGE / Field.CHUNK) + 1
	var home := Vector2i(floori(at.x / Field.CHUNK), floori(at.y / Field.CHUNK))
	for z in range(home.y - reach, home.y + reach + 1):
		for x in range(home.x - reach, home.x + reach + 1):
			var key := Vector2i(x, z)
			if chunks.has(key) or not field.by_chunk.has(key): continue
			var distance := _distance(at, key)
			if distance <= RANGE and distance < nearest:
				nearest = distance
				best = key
	if nearest < INF: chunks[best] = build_chunk(best)

func _distance(at: Vector2, key: Vector2i) -> float:
	var lo := Vector2(key) * Field.CHUNK
	return at.distance_to(at.clamp(lo, lo + Vector2.ONE * Field.CHUNK))

func build_chunk(key: Vector2i) -> Node3D:
	var grid: Dictionary = field.chunk(key)
	var thickness: PackedFloat32Array = grid.thickness
	var owner: PackedInt32Array = grid.owner
	var origin := Vector2(key) * Field.CHUNK
	var root := Node3D.new()
	root.name = "Rubble_%d_%d" % [key.x, key.y]
	root.position = Vector3(origin.x, 0, origin.y)
	add_child(root)
	var side := Field.SIDE
	# Nodes jitter by their block-wide index, so neighbouring chunks share identical borders.
	var nodes := PackedVector3Array()
	nodes.resize(side * side)
	for z in side:
		for x in side:
			var i := z * side + x
			var global := key * (side - 1) + Vector2i(x, z)
			var local := Vector2(x, z) * Field.CELL
			if thickness[i] > EDGE:
				local += (Vector2(_hash(global, 1), _hash(global, 2)) - Vector2.ONE * 0.5) * Field.CELL * 0.45
			var world := origin + local
			# Bare edge nodes sink below terrain so the heap never shows a hard rim.
			var lift := thickness[i] if thickness[i] > EDGE else -0.15
			nodes[i] = Vector3(local.x, samples.ground_at(world.x, world.y) + lift, local.y)
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colours := PackedColorArray()
	for z in side - 1:
		for x in side - 1:
			var i := z * side + x
			var corners := [i, i + 1, i + side + 1, i + side]
			var top := -1
			var peak := EDGE
			for c: int in corners:
				if thickness[c] > peak:
					peak = thickness[c]
					top = c
			if top < 0: continue
			var global := key * (side - 1) + Vector2i(x, z)
			var tones: Array = RuinArt.TONES[field.sites[owner[top]].tone] if peak > 0.3 else RuinArt.DIRT
			var tint := Color.html(tones[int(_hash(global, 3) * tones.size()) % tones.size()]) * (0.85 + 0.25 * _hash(global, 4))
			# Alternate the split diagonal per cell: the facets read as broken debris, not a grid.
			var tris := [[0, 1, 2], [0, 2, 3]] if _hash(global, 5) < 0.5 else [[0, 1, 3], [1, 2, 3]]
			for tri: Array in tris:
				var a := nodes[corners[tri[0]]]
				var b := nodes[corners[tri[1]]]
				var c := nodes[corners[tri[2]]]
				var normal := (c - a).cross(b - a).normalized()
				if normal.y < 0.0: normal = -normal
				vertices.append_array([a, b, c])
				normals.append_array([normal, normal, normal])
				colours.append_array([tint, tint, tint])
	if not vertices.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colours
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(0, RuinArt.ground_material())
		var ground := MeshInstance3D.new()
		ground.name = "Ground"
		ground.mesh = mesh
		ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(ground)
	_scatter(root, key, grid)
	return root

func _scatter(root: Node3D, key: Vector2i, grid: Dictionary) -> void:
	var thickness: PackedFloat32Array = grid.thickness
	var owner: PackedInt32Array = grid.owner
	var origin := Vector2(key) * Field.CHUNK
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(samples.block_id + ":ruin-scatter:" + str(key))
	var pieces := {"ruin_chunks": [], "ruin_slab": [], "ruin_beams": [], "ruin_overgrowth": [], "ruin_wall": []}
	var side := Field.SIDE
	for z in side - 1:
		for x in side - 1:
			var i := z * side + x
			var roll := rng.randf()
			var pick := rng.randf()
			var offset := Vector2(rng.randf(), rng.randf())
			var yaw := rng.randf() * TAU
			if thickness[i] < 0.3 or roll > 0.22: continue
			var at := origin + (Vector2(x, z) + offset) * Field.CELL
			var site: Dictionary = field.sites[owner[i]]
			var kind := "ruin_chunks"
			if pick < 0.18: kind = "ruin_overgrowth"
			elif pick < 0.34 and thickness[i] > 0.8: kind = "ruin_slab"
			elif pick < 0.42 and site.tone in ["industrial", "block"]: kind = "ruin_beams"
			var scale := rng.randf_range(0.8, 1.25) * ((1.0 + 0.1 * minf(float(site.peak), 3.0)) if kind == "ruin_chunks" else 1.0)
			pieces[kind].append(_piece(origin, at, yaw, scale))
	# Low wall remnants along each footprint edge owned by this chunk: taller buildings leave more.
	for index: int in field.by_chunk.get(key, []):
		var site: Dictionary = field.sites[index]
		if Vector2i(((site.center as Vector2) / Field.CHUNK).floor()) != key: continue
		var axis: Vector2 = site.axis
		var normal := Vector2(-axis.y, axis.x)
		var half: Vector2 = site.half
		for n in clampi(1 + int(float(site.height) / 8.0), 1, 3):
			var along := rng.randf_range(-0.8, 0.8)
			var side_sign := 1.0 if rng.randf() < 0.5 else -1.0
			var long_edge := rng.randf() < 0.6
			var at: Vector2 = site.center + (axis * along * half.x + normal * side_sign * half.y if long_edge else axis * side_sign * half.x + normal * along * half.y)
			var yaw := -(axis if long_edge else normal).angle() + rng.randf_range(-0.2, 0.2)
			if samples.water_column_at(at.x, at.y).x < 0.0: continue
			pieces.ruin_wall.append(_piece(origin, at, yaw, rng.randf_range(0.7, 1.1)))
	for kind: String in pieces:
		if pieces[kind].is_empty(): continue
		var multimesh := MultiMesh.new()
		multimesh.transform_format = MultiMesh.TRANSFORM_3D
		multimesh.mesh = RuinArt.mesh(kind)
		multimesh.instance_count = pieces[kind].size()
		for i in multimesh.instance_count: multimesh.set_instance_transform(i, pieces[kind][i])
		var instance := MultiMeshInstance3D.new()
		instance.name = kind
		instance.multimesh = multimesh
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(instance)
	root.set_meta("pieces", pieces)

func _piece(origin: Vector2, at: Vector2, yaw: float, scale: float) -> Transform3D:
	var height := samples.ground_at(at.x, at.y) + field.thickness_at(at) - 0.08
	return Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * scale), Vector3(at.x - origin.x, height, at.y - origin.y))

func _hash(node: Vector2i, channel: int) -> float:
	return float(posmod(hash(Vector3i(node.x, node.y, channel)), 10007)) / 10006.0

func _remaining(id: String) -> int:
	if session == null: return int(samples.ruins[id].remaining)
	return int(remembered.get(id, samples.ruins[id].remaining))

## Scrap markers at the nearest undug dig points and captions for the closest few.
func refresh(at: Vector2) -> void:
	if session != null:
		var view: Dictionary = session.resident_view.get("ruins", {})
		for id in view: remembered[id] = int(view[id])
	var state := hash(remembered)
	if at.distance_squared_to(_marker_center) > 64.0 or state != _marker_state:
		_marker_center = at
		_marker_state = state
		var candidates: Array = []
		for id: String in samples.ruins:
			var p: Array = samples.ruins[id].position
			var distance := at.distance_squared_to(Vector2(p[0], p[1]))
			if distance < RANGE * RANGE and _remaining(id) > 0: candidates.append([distance, id])
		candidates.sort()
		markers.clear()
		for entry: Array in candidates:
			if markers.size() >= MARKER_LIMIT: break
			var p: Array = samples.ruins[entry[1]].position
			if samples.water_column_at(p[0], p[1]).x < 0.0: continue
			var point := Vector2(p[0], p[1])
			markers[entry[1]] = Vector3(point.x, samples.ground_at(point.x, point.y) + field.thickness_at(point) - 0.1, point.y)
		var multimesh := marker_instance.multimesh
		multimesh.instance_count = markers.size()
		var i := 0
		for id: String in markers:
			multimesh.set_instance_transform(i, Transform3D(Basis(Vector3.UP, float(posmod(id.hash(), 628)) / 100.0), markers[id]))
			i += 1
	_label(at)

func _label(at: Vector2) -> void:
	var near: Array = []
	for id: String in samples.ruins:
		var p: Array = samples.ruins[id].position
		var distance := at.distance_squared_to(Vector2(p[0], p[1]))
		if distance < LABEL_RANGE * LABEL_RANGE and samples.water_column_at(p[0], p[1]).x >= 0.0: near.append([distance, id])
	near.sort()
	for i in labels.size():
		var label := labels[i]
		label.visible = i < near.size()
		if not label.visible: continue
		var id: String = near[i][1]
		var p: Array = samples.ruins[id].position
		var point := Vector2(p[0], p[1])
		label.position = Vector3(point.x, samples.ground_at(point.x, point.y) + field.thickness_at(point) + 1.6, point.y)
		var remaining := _remaining(id)
		if session == null: label.text = "建筑废墟 · 地理预览"
		elif not remembered.has(id): label.text = "建筑废墟 · 靠近查看"
		else: label.text = "废墟 · 废料 %d · 靠近按 F 挖掘" % remaining if remaining > 0 else "废墟 · 已挖空"
