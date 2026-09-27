extends Node3D
## Camera-local, deterministic vegetation tiles. Land cover controls density, not soil tint.
const Grass = preload("res://addons/simplegrasstextured/grass.gd")
const Art = preload("res://scripts/art/vegetation_art.gd")
const TREE_LOD_DISTANCE := 56.0
const CROP_LOD_DISTANCE := 36.0
const TILE := 24.0
const RADIUS := 2
var samples: WorldSamples
var center := Vector3.ZERO
var tiles: Dictionary = {}
var last_tile := Vector2i(-99999, -99999)
var meshes: Dictionary = {}

const Resources = preload("res://scripts/world/harvest_resources.gd")
var harvested: Dictionary = {}

static func density(cover: int) -> Vector3:
	return Resources.density(cover)

func _ready() -> void:
	add_to_group("harvest_vegetation")
	name = "LandCoverVegetation"
	_build_meshes()

func _build_meshes() -> void:
	# Current authority awards wheat, so maize is a catalogue asset, not a wheat disguise.
	meshes["crop"] = Art.parts("wheat").crop
	meshes["crop_lod"] = Art.parts("wheat_lod").crop
	meshes["stump"] = Art.parts("stump").stump
	for id in ["oak", "pine", "dead_tree"]:
		meshes[id] = Art.parts(id)
		meshes[id + "_lod"] = Art.parts(id + "_lod")

func _update_tree_lod(root: Node3D) -> void:
	var distance := Vector2(center.x, center.z).distance_to(Vector2(root.position.x, root.position.z) + Vector2.ONE * TILE * 0.5)
	var crop := root.get_node_or_null("crop") as MultiMeshInstance3D
	var crop_was_low: bool = root.get_meta("crop_low", false)
	var crop_low := distance > CROP_LOD_DISTANCE + (-4.0 if crop_was_low else 4.0)
	if crop != null and crop_low != crop_was_low:
		crop.multimesh.mesh = meshes["crop_lod" if crop_low else "crop"]
		root.set_meta("crop_low", crop_low)
	var was_low: bool = root.get_meta("tree_low", false)
	var low := distance > TREE_LOD_DISTANCE + (-4.0 if was_low else 4.0)
	if low == was_low: return
	root.set_meta("tree_low", low)
	var id: String = root.get_meta("tree_asset")
	var parts: Dictionary = meshes[id + ("_lod" if low else "")]
	for part in ["trunk", "crown"]:
		var instance := root.get_node_or_null(NodePath(part)) as MultiMeshInstance3D
		if instance != null: instance.multimesh.mesh = parts[part]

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
	for root: Node3D in tiles.values(): _update_tree_lod(root)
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
	return Resources.dry(samples, at)

func _tile(key: Vector2i) -> Node3D:
	var root := Node3D.new()
	root.position = Vector3(key.x * TILE, 0, key.y * TILE)
	add_child(root)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(samples.block_id + ":vegetation-v2:" + str(key))
	var grass_transforms: Array = []
	var entries := {}
	var transforms := {"trunk": [], "crown": [], "stump": [], "crop": []}
	var tree_asset := Art.tree_for_tile(samples.block_id, key)
	root.set_meta("tree_asset", tree_asset)
	root.set_meta("tree_low", false)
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
			var id := Resources.resource_id(key, i, "tree")
			var scale_factor := 0.85 + turn / TAU * 0.3
			var tree_basis := Basis(Vector3.UP, turn).scaled(Vector3.ONE * scale_factor)
			entries[id] = {"kind": "tree", "position": origin + root.position, "index": transforms.trunk.size(), "basis": tree_basis}
			transforms.trunk.append(Transform3D(tree_basis, origin))
			transforms.crown.append(Transform3D(tree_basis, origin))
			transforms.stump.append(Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), origin))
		if chance < d.z:
			var id := Resources.resource_id(key, i, "crop")
			entries[id] = {"kind": "crop", "position": origin + root.position, "index": transforms.crop.size()}
			transforms.crop.append(Transform3D(Basis(Vector3.UP, turn), origin))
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
		mesh.mesh = meshes[tree_asset][kind] if kind in ["trunk", "crown"] else meshes[kind]
		mesh.instance_count = transforms[kind].size()
		for i in mesh.instance_count: mesh.set_instance_transform(i, transforms[kind][i])
		var instance := MultiMeshInstance3D.new()
		instance.name = kind
		instance.multimesh = mesh
		root.add_child(instance)
	root.set_meta("resources", entries)
	_apply_harvest(root)
	_update_tree_lod(root)
	return root

func apply_harvest(value: Dictionary) -> void:
	var changed := false
	for id in value:
		if harvested.get(id, 0) != value[id]: changed = true
	if not changed: return
	harvested.merge(value, true)
	for root: Node3D in tiles.values(): _apply_harvest(root)

func _apply_harvest(root: Node3D) -> void:
	var entries: Dictionary = root.get_meta("resources", {})
	for id in harvested:
		if not entries.has(id): continue
		var entry: Dictionary = entries[id]
		if int(harvested.get(id, 0)) < Resources.limit(entry.kind): continue
		for part in (["trunk", "crown", "stump"] if entry.kind == "tree" else ["crop"]):
			var instance: MultiMeshInstance3D = root.get_node(NodePath(part))
			var transform := instance.multimesh.get_instance_transform(entry.index)
			# All parts are ground-origin: show the authored stump, not a squashed tree.
			transform.basis = entry.basis if part == "stump" else Basis.IDENTITY.scaled(Vector3.ZERO)
			instance.multimesh.set_instance_transform(entry.index, transform)

func nearest_resource(point: Vector3, kind: String) -> Dictionary:
	var nearest := {}
	var distance := 4.0
	for root: Node3D in tiles.values():
		if point.x < root.position.x - distance or point.x > root.position.x + TILE + distance or point.z < root.position.z - distance or point.z > root.position.z + TILE + distance: continue
		for id in root.get_meta("resources", {}):
			var entry: Dictionary = root.get_meta("resources")[id]
			if entry.kind != kind or int(harvested.get(id, 0)) >= Resources.limit(kind): continue
			var candidate := point.distance_to(entry.position + Vector3.UP * 0.6)
			if candidate <= distance:
				distance = candidate
				nearest = {"id": id, "position": entry.position, "hits": int(harvested.get(id, 0))}
	return nearest
