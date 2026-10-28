class_name VoxelBlockVegetation
extends RefCounted
## Blender-authored vegetation as voxel block models: the trees, crops and bushes of the 1 m
## world draw their modelled geometry instead of a coloured cube.
##
## ## The GLBs are not used whole
##
## A vegetation GLB is authored at real size — an oak is 6.7 m tall, wheat is 1.05 m — while a
## block model must fit the cell it stands in. Each asset is therefore *packed*: scaled to its
## cell, centred horizontally, and grounded on the cell floor. The assets are authored for
## this: `trunk_segment` is one metre of bark that tiles with itself and `leaf_clump` is one
## metre of canopy, so a 6 m oak is six TRUNK blocks under a crown of LEAVES blocks. That is
## what keeps the picture and the world the same object — felling a tree removes cubic metres,
## and the metre of trunk on screen goes with them.
##
## ## Colours become surfaces
##
## The blocky mesher writes the *model's* single `color` into every vertex of the built mesh
## (measured: a two-tone source mesh came out one flat colour, and `tint_mode` does not change
## that). Per-surface materials do survive. So each asset is split into one surface per
## authored colour, and every surface carries the block's own atlas material tinted to the
## colour its triangles were authored with. Bark, cut wood and leaf highlights keep their
## palette; a single flat tint per block id would not.
##
## ## Failure is loud but not fatal
##
## A missing or malformed GLB returns `null` and the library falls back to a cube. A world that
## renders as blocks is a visible, reportable state; a world that refuses to load because one
## export was skipped is not.

const ROOT := "res://assets/art/vegetation/"

## How an asset is packed into its cell.
##
## - `ground`: stands on the cell floor at its authored height, centred horizontally. A trunk
##   segment and a crop are plants with a root, and the air above a crop has to stay empty.
## - `fill`: scaled to fill the cell and centred on all three axes. A leaf clump is a volume,
##   not a plant, and a clump hugging the floor would leave the top of its cell empty.
const GROUND := "ground"
const FILL := "fill"

## Asset per block id.
##
## `part` is the node name inside the GLB (also the part name in the manifest); `""` takes
## every mesh in the file, which is how a single-part asset is read without depending on an
## export detail. `height` is the fraction of the cell the packed model may occupy vertically.
## `rooted` marks a plant that stands on the smooth ground (see `ROOT_DEPTH`).
const ASSETS := {
	VoxelBlockCatalog.TRUNK: {"file": "trunk_segment", "part": "trunk", "pack": GROUND, "height": 1.0, "rooted": true},
	VoxelBlockCatalog.LEAVES: {"file": "leaf_clump", "part": "crown", "pack": FILL, "height": 1.0},
	VoxelBlockCatalog.CROP_WHEAT: {"file": "wheat", "part": "crop", "pack": GROUND, "height": 1.0, "rooted": true},
	VoxelBlockCatalog.CROP_RICE: {"file": "rice", "part": "crop", "pack": GROUND, "height": 1.0, "rooted": true},
	VoxelBlockCatalog.BUSH: {"file": "bush_a", "part": "", "pack": FILL, "height": 0.92,
		"root": "res://assets/art/batch_01/", "rooted": true},
	VoxelBlockCatalog.STUMP: {"file": "stump", "part": "stump", "pack": GROUND, "height": 1.0, "rooted": true},
	VoxelBlockCatalog.GRASS_TUFT: {"file": "grass_tuft", "part": "crop", "pack": GROUND, "height": 1.0, "rooted": true},
}

## Meshes cached per (block id, atlas material). A block library is built once per terrain, but
## a preview and a session in one process build two, and the tint of a surface belongs to the
## material the library passes in.
static var _cache: Dictionary = {}

## One block's model mesh, or `null` when the asset is unavailable.
##
## `material` is the library's atlas material for this block. Every surface is that material
## tinted to its authored colour, so the atlas detail keeps working while the palette is
## preserved.
static func mesh(id: int, material: Material) -> ArrayMesh:
	var key := "%d:%d" % [id, material.get_instance_id() if material != null else 0]
	if _cache.has(key):
		return _cache[key] as ArrayMesh
	var built := _build(id, material)
	_cache[key] = built
	return built

## Whether an id has a Blender model at all. The library asks this before choosing between a
## mesh model and a cube, so an id moves between the two by editing `ASSETS`.
static func has_model(id: int) -> bool:
	return ASSETS.has(id)

## Asset paths this file reads, for the acceptance tools that check the exports exist.
static func asset_paths() -> PackedStringArray:
	var out := PackedStringArray()
	for id: int in ASSETS:
		var entry: Dictionary = ASSETS[id]
		out.append(str(entry.get("root", ROOT)) + str(entry.file) + ".glb")
	return out

## Drop the cache. Only a test or an asset re-export needs this.
static func clear() -> void:
	_cache.clear()

static func _build(id: int, material: Material) -> ArrayMesh:
	if not ASSETS.has(id):
		return null
	var entry: Dictionary = ASSETS[id]
	var path := str(entry.get("root", ROOT)) + str(entry.file) + ".glb"
	var scene := load(path) as PackedScene
	if scene == null:
		push_warning("植被模型缺失，退回立方体：%s（方块 id %d）" % [path, id])
		return null
	var instance := scene.instantiate() as Node3D
	var surfaces := _surfaces(instance, str(entry.part))
	instance.free()
	if surfaces.is_empty():
		push_warning("植被模型没有可用网格：%s（方块 id %d）" % [path, id])
		return null
	var packed := _pack(surfaces, str(entry.pack), float(entry.height), bool(entry.get("rooted", false)))
	if packed.is_empty():
		return null
	var mesh := _assemble(packed, id, material)
	return mesh

## Every surface of one part as `{vertices, indices, colours, fallback}`, in the GLB's own
## space.
##
## Vertices are expected to be baked into world space with an identity node transform, which
## is how this project exports, but the node transform is applied rather than assumed so a
## re-export that keeps it does not silently shift every part.
##
## Colours come from COLOR_0 when the export kept it, and from the material's albedo
## otherwise: a joined export with several material slots carries its palette on the slots.
static func _surfaces(root: Node3D, part: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if not part.is_empty() and String(node.name) != part:
			continue
		var mesh := node.mesh
		for surface in mesh.get_surface_count():
			var arrays := mesh.surface_get_arrays(surface)
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			if vertices.is_empty():
				continue
			var transform := node.transform
			for i in vertices.size():
				vertices[i] = transform * vertices[i]
			var indices := PackedInt32Array()
			var raw_indices: Variant = arrays[Mesh.ARRAY_INDEX]
			if raw_indices is PackedInt32Array:
				indices = raw_indices as PackedInt32Array
			if indices.is_empty():
				# A non-indexed surface: every three vertices are one triangle.
				indices.resize(vertices.size())
				for i in vertices.size():
					indices[i] = i
			# COLOR_0 is optional: a joined export with several material slots carries its
			# palette on the slots instead, and `batch_01` assets (the bush) are exported that
			# way. A missing array is an empty one, not an error.
			var colours := PackedColorArray()
			var raw: Variant = arrays[Mesh.ARRAY_COLOR]
			if raw is PackedColorArray:
				colours = raw as PackedColorArray
			var material := mesh.surface_get_material(surface) as StandardMaterial3D
			out.append({"vertices": vertices, "indices": indices, "colours": colours,
				"fallback": material.albedo_color if material != null else Color.WHITE})
	return out

## How far a rooted plant reaches below the floor of its cell, in metres.
##
## The ground is smooth now (`VoxelWorldGenerator`): inside one metre column it can stand anywhere
## between half a metre under a plant's cell floor and half a metre over it
## (`VoxelBlockCatalog.surface_of`), while a block model can only sit on its cell. A plant packed
## onto the floor therefore hovered over every downhill half of a slope. Stretching the bottom of
## the model half a metre down puts its foot into the ground in both cases; the part that ends up
## under the surface is hidden by the terrain, and a trunk's extension sits inside the segment
## below it, drawn slightly narrower so the two do not fight for the same depth.
const ROOT_DEPTH := 0.5
## Height of the band at the bottom of the cell that is stretched down, in metres.
const ROOT_BAND := 0.3
## Horizontal scale of the stretched band at its lowest point.
const ROOT_TAPER := 0.94

static func _root(point: Vector3) -> Vector3:
	if point.y >= ROOT_BAND:
		return point
	var t := 1.0 - clampf(point.y / ROOT_BAND, 0.0, 1.0)
	var squeeze := lerpf(1.0, ROOT_TAPER, t)
	return Vector3(0.5 + (point.x - 0.5) * squeeze, point.y - ROOT_DEPTH * t, 0.5 + (point.z - 0.5) * squeeze)

## Scale, centre and ground every surface as one object, so a multi-part export cannot be
## packed piece by piece and drift apart.
static func _pack(surfaces: Array[Dictionary], mode: String, height: float, rooted := false) -> Array[Dictionary]:
	var bounds := AABB()
	var first := true
	for surface in surfaces:
		for point: Vector3 in surface.vertices:
			if first:
				bounds = AABB(point, Vector3.ZERO)
				first = false
			else:
				bounds = bounds.expand(point)
	if first:
		return []
	var extent := bounds.size
	if extent.y <= 0.0001:
		return []
	# One uniform scale for the whole model. A non-uniform fit would squash a canopy sideways
	# and make a crop read as a different plant, so the target is the largest dimension and
	# the rest follows.
	var target := height
	if mode == FILL:
		target = height * minf(1.0, 1.0 / maxf(maxf(extent.x, extent.z), 0.0001))
	else:
		# Ground: never upscale. Wheat is authored at 1.05 m and belongs at its own size; a
		# trunk segment is exactly one metre and must not poke into the cell above.
		target = minf(height, extent.y)
	var scale := target / extent.y
	# Neither mode may overflow the cell horizontally. This is not cosmetic: the stump is
	# authored 1.2 m wide (root flare) but only 0.3 m tall, so fitting it by height alone left
	# it hanging a tenth of a metre into the four neighbouring blocks, and the bush asset is
	# wider than it is tall for the same reason.
	var widest := maxf(extent.x, extent.z)
	if widest * scale > 1.0:
		scale = 1.0 / widest
	var offset := Vector3(0.5, 0.0, 0.5)
	var centre := Vector3(bounds.position.x + extent.x * 0.5, bounds.position.y,
		bounds.position.z + extent.z * 0.5)
	if mode == FILL:
		centre.y = bounds.position.y + extent.y * 0.5
		offset.y = 0.5
	var out: Array[Dictionary] = []
	for surface in surfaces:
		var vertices := PackedVector3Array()
		vertices.resize(surface.vertices.size())
		for i in surface.vertices.size():
			var point: Vector3 = surface.vertices[i]
			vertices[i] = _root((point - centre) * scale + offset) if rooted else (point - centre) * scale + offset
		out.append({"vertices": vertices, "indices": surface.indices,
			"colours": surface.colours, "fallback": surface.fallback})
	return out

## One ArrayMesh, at most two surfaces, each wearing the block's atlas material tinted to one
## of the asset's colours.
##
## ## Why two, and why clustering
##
## The blocky mesher bakes at most two material surfaces per mesh model and silently drops the
## rest (measured: *"Mesh has more than 2 surfaces, extra surfaces will not be baked"*, five
## assets, one warning each). The procedural assets use 2–3 colours — bark and light bark,
## three leaf greens, straw and two grain tones — so the palette is clustered down to two
## anchors before it becomes surfaces.
##
## The anchors are the two colours that cover the most triangles, so the dominant body colour
## of a plant is never absorbed into a rare highlight. Every other colour joins the nearer
## anchor in RGB, which keeps bark next to bark and grain next to grain rather than splitting
## a plant into a light half and a dark half.
##
## Tint is decided per triangle rather than per vertex: the mesher replaces vertex colour with
## the model's single colour, so a per-vertex gradient cannot survive anyway.
##
## UVs are box-projected from position inside the cell. Without them the atlas detail would
## stop at the cube blocks, and a modelled trunk would be less detailed than the stone beside
## it.
static func _assemble(surfaces: Array[Dictionary], id: int, material: Material) -> ArrayMesh:
	var anchors := _anchors(surfaces)
	var buckets: Array[Dictionary] = []
	for anchor: Color in anchors:
		buckets.append({"tint": anchor, "vertices": PackedVector3Array(),
			"normals": PackedVector3Array(), "uvs": PackedVector2Array(),
			"indices": PackedInt32Array()})
	var tile := VoxelBlockTiles.tile_of(id, "side")
	for surface in surfaces:
		var colours: PackedColorArray = surface.colours
		var indices: PackedInt32Array = surface.indices
		var vertices: PackedVector3Array = surface.vertices
		for triangle in range(0, indices.size() - 2, 3):
			var a := indices[triangle]
			var tint: Color = colours[a] if a < colours.size() else surface.fallback
			var bucket: Dictionary = buckets[_nearest(tint, anchors)]
			var base: int = bucket.vertices.size()
			var normal := Plane(vertices[indices[triangle]], vertices[indices[triangle + 1]],
				vertices[indices[triangle + 2]]).normal
			if not normal.is_finite() or normal.length_squared() < 0.000001:
				normal = Vector3.UP
			else:
				normal = normal.normalized()
			for corner in range(3):
				var point: Vector3 = vertices[indices[triangle + corner]]
				bucket.vertices.append(point)
				bucket.normals.append(normal)
				bucket.uvs.append(_uv(point, normal, tile))
			bucket.indices.append_array(PackedInt32Array([base, base + 1, base + 2]))
	var mesh := ArrayMesh.new()
	for bucket: Dictionary in buckets:
		if bucket.indices.is_empty():
			continue
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = bucket.vertices
		arrays[Mesh.ARRAY_NORMAL] = bucket.normals
		arrays[Mesh.ARRAY_TEX_UV] = bucket.uvs
		arrays[Mesh.ARRAY_INDEX] = bucket.indices
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(mesh.get_surface_count() - 1, _tinted(material, bucket.tint))
	return mesh

## The two colours that own the most triangles, darkest first.
##
## One distinct colour is a legitimate result (a single-material export), and the caller then
## gets a one-surface mesh rather than an empty second surface.
static func _anchors(surfaces: Array[Dictionary]) -> Array[Color]:
	var counts := {}
	var colours := {}
	for surface in surfaces:
		var authored: PackedColorArray = surface.colours
		var indices: PackedInt32Array = surface.indices
		for triangle in range(0, indices.size() - 2, 3):
			var a := indices[triangle]
			var tint: Color = authored[a] if a < authored.size() else surface.fallback
			var key := _colour_key(tint)
			counts[key] = int(counts.get(key, 0)) + 1
			colours[key] = tint
	var ranked: Array = counts.keys()
	# Sorted by coverage, largest first; ties broken by the colour itself so the same asset
	# always produces the same two anchors.
	ranked.sort_custom(func(x: String, y: String) -> bool:
		var cx := int(counts[x])
		var cy := int(counts[y])
		if cx != cy:
			return cx > cy
		return x < y)
	var out: Array[Color] = []
	for i in mini(2, ranked.size()):
		out.append(colours[ranked[i]])
	out.sort_custom(func(x: Color, y: Color) -> bool:
		return x.get_luminance() < y.get_luminance())
	return out

## Index of the anchor nearest to `colour` in RGB. Distance is plain squared RGB, which is
## enough here because the palette of one asset is a family of shades, not a wheel.
static func _nearest(colour: Color, anchors: Array[Color]) -> int:
	var best := 0
	var best_distance := INF
	for i in anchors.size():
		var anchor := anchors[i]
		var dr := colour.r - anchor.r
		var dg := colour.g - anchor.g
		var db := colour.b - anchor.b
		var distance := dr * dr + dg * dg + db * db
		if distance < best_distance:
			best_distance = distance
			best = i
	return best

## Box mapping into one atlas tile.
##
## A projection rather than a real unwrap, for the same reason the shaped blocks project
## theirs: the atlas is near-white detail, so what matters is that a metre of model shows a
## metre of texture at the tile's own scale, not that the mapping follows a UV island.
## `0.6` of the tile per metre keeps the grain at the size the cube tiles were painted.
static func _uv(point: Vector3, normal: Vector3, tile: Vector2i) -> Vector2:
	var local := Vector2.ZERO
	if absf(normal.y) > 0.5:
		local = Vector2(point.x, point.z)
	elif absf(normal.x) > absf(normal.z):
		local = Vector2(point.z, point.y)
	else:
		local = Vector2(point.x, point.y)
	var step := 1.0 / float(VoxelBlockTiles.GRID)
	var origin := Vector2(float(tile.x), float(tile.y)) * step
	return origin + (local * 0.6 + Vector2(0.2, 0.2)) * step

## The block's material, tinted: a copy rather than an edit, because the library's material is
## shared by every opaque block and tinting it would recolour the world.
##
## `vertex_color_use_as_albedo` is turned off on the copy. The mesher writes the model's own
## single colour into the built vertices, and multiplying that into a surface already tinted
## to the same hue would darken it by itself.
static func _tinted(material: Material, colour: Color) -> StandardMaterial3D:
	var tinted := StandardMaterial3D.new()
	var source := material as StandardMaterial3D
	if source != null:
		tinted.albedo_texture = source.albedo_texture
		tinted.texture_filter = source.texture_filter
		tinted.roughness = source.roughness
		tinted.specular_mode = source.specular_mode
		tinted.transparency = source.transparency
	else:
		tinted.roughness = 0.95
		tinted.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	tinted.vertex_color_use_as_albedo = false
	tinted.albedo_color = colour
	tinted.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	# Vegetation is modelled as open shells: a leaf fan and a blade are a single sheet, so both
	# sides have to draw or a canopy turns into a sieve.
	tinted.cull_mode = BaseMaterial3D.CULL_DISABLED
	return tinted

static func _colour_key(colour: Color) -> String:
	return "%d:%d:%d" % [roundi(colour.r * 255.0), roundi(colour.g * 255.0),
		roundi(colour.b * 255.0)]
