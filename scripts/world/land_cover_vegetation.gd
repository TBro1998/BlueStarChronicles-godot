extends Node3D
## Camera-local, deterministic vegetation tiles. Land cover controls density, not soil tint.
const Grass = preload("res://addons/simplegrasstextured/grass.gd")
const Art = preload("res://scripts/art/batch_01.gd")
const TILE := 24.0
const RADIUS := 2
var samples: WorldSamples
var center := Vector3.ZERO
var tiles: Dictionary = {}
var last_tile := Vector2i(-99999, -99999)
var meshes: Dictionary = {}

static func density(cover: int) -> Vector3:
	# Grass, trees/shrubs, crops: probabilities per candidate.
	match cover:
		10, 95: return Vector3(0.75, 0.85, 0.0)
		20: return Vector3(0.65, 0.4, 0.0)
		30: return Vector3(0.95, 0.06, 0.0)
		40: return Vector3(0.18, 0.02, 0.95)
		50: return Vector3(0.12, 0.015, 0.0)
		90: return Vector3(0.6, 0.12, 0.0)
		60, 100: return Vector3(0.08, 0.01, 0.0)
		_: return Vector3.ZERO

func _ready() -> void:
	name = "LandCoverVegetation"
	_build_meshes()

func _build_meshes() -> void:
	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.16
	trunk.bottom_radius = 0.28
	trunk.height = 3.0
	trunk.radial_segments = 6
	var crown := SphereMesh.new()
	crown.radius = 1.9
	crown.height = 4.5
	crown.radial_segments = 8
	crown.rings = 4
	var crop := CylinderMesh.new()
	crop.top_radius = 0.09
	crop.bottom_radius = 0.045
	crop.height = 0.9
	crop.radial_segments = 4
	for entry in [["trunk", trunk, Color("63503b")], ["crown", crown, Color("416843")], ["crop", crop, Color("b5a352")]]:
		var material := StandardMaterial3D.new()
		material.albedo_color = entry[2]
		material.roughness = 1.0
		entry[1].material = material
		meshes[entry[0]] = entry[1]

func _process(_delta: float) -> void:
	if samples == null: return
	var camera := get_viewport().get_camera_3d()
	if camera != null: center = camera.global_position
	var tile := Vector2i(floori(center.x / TILE), floori(center.z / TILE))
	if tile != last_tile:
		last_tile = tile
		for key: Vector2i in tiles.keys():
			if absi(key.x - tile.x) > RADIUS or absi(key.y - tile.y) > RADIUS:
				tiles[key].queue_free()
				tiles.erase(key)
	# At most two uploads per frame; headless authority never instantiates this node.
	var built := 0
	for z in range(tile.y - RADIUS, tile.y + RADIUS + 1):
		for x in range(tile.x - RADIUS, tile.x + RADIUS + 1):
			var key := Vector2i(x, z)
			if tiles.has(key): continue
			tiles[key] = _tile(key)
			built += 1
			if built == 2: return

func _dry(at: Vector2) -> bool:
	if at.x < 0 or at.y < 0 or at.x >= samples.extent_m.x - 4 or at.y >= samples.extent_m.y - 4: return false
	if samples.water_column_at(at.x, at.y).x < 2.0: return false
	var cell := Vector2i(floori(at.x / 16.0), floori(at.y / 16.0))
	for z in range(cell.y - 1, cell.y + 2):
		for x in range(cell.x - 1, cell.x + 2):
			for point: Vector2 in samples.ruin_cells.get(Vector2i(x, z), []):
				if at.distance_squared_to(point) < 9.0: return false
	var h := samples.ground_at(at.x, at.y)
	return absf(samples.ground_at(at.x + 1, at.y) - h) < 0.5 and absf(samples.ground_at(at.x, at.y + 1) - h) < 0.5

func _tile(key: Vector2i) -> Node3D:
	var root := Node3D.new()
	root.position = Vector3(key.x * TILE, 0, key.y * TILE)
	add_child(root)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(samples.block_id + ":vegetation-v2:" + str(key))
	var grass_transforms: Array = []
	var transforms := {"trunk": [], "crown": [], "crop": []}
	for i in 1024:
		var p := Vector2(rng.randf_range(0, TILE), rng.randf_range(0, TILE))
		var at := p + Vector2(root.position.x, root.position.z)
		var chance := rng.randf()
		var turn := rng.randf() * TAU
		if not _dry(at): continue
		var d := density(samples.class_at(at.x, at.y))
		var origin := Vector3(p.x, samples.ground_at(at.x, at.y), p.y)
		if chance < d.x:
			grass_transforms.append(Transform3D(Basis(Vector3.UP, turn).scaled(Vector3(1.1, 0.8, 1.1)), origin))
		if i < 16 and chance < d.y:
			transforms.trunk.append(Transform3D(Basis.IDENTITY, origin + Vector3.UP * 1.5))
			transforms.crown.append(Transform3D(Basis(Vector3.UP, turn), origin + Vector3.UP * 4.0))
		if chance < d.z:
			transforms.crop.append(Transform3D(Basis(Vector3.UP, turn), origin + Vector3.UP * 0.45))
	if not grass_transforms.is_empty():
		var grass := Grass.new()
		grass.name = "SimpleGrassTextured"
		grass.interactive = false
		grass.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(grass)
		# Plugin painting buffers are editor-only; runtime uploads use its MultiMesh.
		grass.multimesh.instance_count = grass_transforms.size()
		for i in grass_transforms.size():
			grass.multimesh.set_instance_transform(i, grass_transforms[i])
	for kind in transforms:
		if transforms[kind].is_empty(): continue
		var mesh := MultiMesh.new()
		mesh.transform_format = MultiMesh.TRANSFORM_3D
		mesh.mesh = meshes[kind]
		mesh.instance_count = transforms[kind].size()
		for i in mesh.instance_count: mesh.set_instance_transform(i, transforms[kind][i])
		var instance := MultiMeshInstance3D.new()
		instance.name = kind
		instance.multimesh = mesh
		root.add_child(instance)
	return root
