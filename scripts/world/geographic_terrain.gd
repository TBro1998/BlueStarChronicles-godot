class_name GeographicTerrain
extends RefCounted
## Immutable CPU grid shared by Terrain3D and authoritative headless collision.
const VERSION := "terrain-heightfield-v1"
const SPACING := 4.0
const REGION_SIZE := 256
const COLORS := {10: Color("3f6947"), 20: Color("768a45"), 30: Color("91aa62"), 40: Color("c2b55d"), 50: Color("b7b8b5"), 60: Color("9b9180"), 70: Color("eef3f4"), 80: Color("606b63"), 90: Color("6d8973"), 95: Color("345e50"), 100: Color("a5a681")}
var extent := Vector2.ZERO
var size := Vector2i.ZERO
var heights := PackedFloat32Array()
var regions: Array[Terrain3DRegion] = []
var identity := ""
var revision := ""

func configure(samples: WorldSamples) -> Error:
	if not heights.is_empty():
		return ERR_ALREADY_IN_USE
	if samples.extent_m.x < SPACING or samples.extent_m.y < SPACING or not samples.generation_issues.is_empty():
		return ERR_UNAVAILABLE
	samples.seal()
	extent = samples.extent_m
	size = Vector2i(floori(extent.x / SPACING) + 1, floori(extent.y / SPACING) + 1)
	heights.resize(size.x * size.y)
	for z in size.y:
		for x in size.x:
			heights[z * size.x + x] = samples.ground_at(x * SPACING, z * SPACING)
	# Conservative boundary: the last partial cell is excluded, never expanded.
	var counts := Vector2i(ceili(float(size.x) / REGION_SIZE), ceili(float(size.y) / REGION_SIZE))
	var hole := Terrain3DUtil.as_float(Terrain3DUtil.enc_hole(true))
	for rz in counts.y:
		for rx in counts.x:
			var height := Image.create(REGION_SIZE, REGION_SIZE, false, Image.FORMAT_RF)
			var control := Image.create(REGION_SIZE, REGION_SIZE, false, Image.FORMAT_RF)
			var color := Image.create(REGION_SIZE, REGION_SIZE, false, Image.FORMAT_RGBA8)
			for z in REGION_SIZE:
				for x in REGION_SIZE:
					var gx := rx * REGION_SIZE + x
					var gz := rz * REGION_SIZE + z
					height.set_pixel(x, z, Color(heights[mini(gz, size.y - 1) * size.x + mini(gx, size.x - 1)], 0, 0))
					control.set_pixel(x, z, Color(hole if gx >= size.x or gz >= size.y else 0.0, 0, 0))
					color.set_pixel(x, z, COLORS[samples.class_at(gx * SPACING, gz * SPACING)])
			var region := Terrain3DRegion.new()
			region.region_size = REGION_SIZE
			region.vertex_spacing = SPACING
			region.location = Vector2i(rx, rz)
			region.height_map = height
			region.control_map = control
			region.color_map = color
			regions.append(region)
	identity = "%s|%s|%s|%s|%.1f|%d|color-v1" % [samples.block_id, samples.revision, samples.water_revision, VERSION, SPACING, REGION_SIZE]
	revision = (identity + "|" + heights.to_byte_array().hex_encode().sha256_text()).sha256_text()
	return OK

func contains(point: Vector3) -> bool:
	return point.x >= 0.0 and point.z >= 0.0 and point.x < (size.x - 1) * SPACING and point.z < (size.y - 1) * SPACING

func create_terrain() -> Terrain3D:
	var terrain := Terrain3D.new()
	terrain.name = "SolidTerrain"
	# Assets are generated in memory: plugin must not reload an empty resource path.
	terrain.free_editor_textures = false
	terrain.region_size = REGION_SIZE
	terrain.vertex_spacing = SPACING
	# Clipmap rings simplify the distant public surface; CPU collision is unchanged.
	terrain.mesh_size = 32
	terrain.mesh_lods = 7
	terrain.collision_mode = 1
	terrain.collision_layer = 1
	terrain.collision_mask = 2
	terrain.collision_radius = 128
	terrain.assets = Terrain3DAssets.new()
	var texture := Terrain3DTextureAsset.new()
	texture.name = "Geographic base"
	var albedo := Image.create(4, 4, true, Image.FORMAT_RGBA8)
	albedo.fill(Color.WHITE)
	albedo.generate_mipmaps()
	texture.albedo_texture = ImageTexture.create_from_image(albedo)
	var normal := Image.create(4, 4, true, Image.FORMAT_RGBA8)
	normal.fill(Color(0.5, 0.5, 1.0, 1.0))
	normal.generate_mipmaps()
	texture.normal_texture = ImageTexture.create_from_image(normal)
	terrain.assets.set_texture(0, texture)
	terrain.material = Terrain3DMaterial.new()
	terrain.material.world_background = Terrain3DMaterial.NONE
	terrain.material.show_checkered = false
	terrain.material.show_colormap = true
	return terrain

func upload(terrain: Terrain3D) -> Error:
	if not terrain.is_inside_tree() or regions.is_empty():
		return ERR_UNCONFIGURED
	for region in regions:
		var result := terrain.data.add_region(region, false)
		if result != OK:
			return result
	terrain.data.update_maps(Terrain3DRegion.TYPE_MAX, true, true)
	return OK

func create_server_collision() -> Node3D:
	var root := Node3D.new()
	root.name = "AuthoritativeGround"
	# One-cell overlap avoids Jolt ray cracks on rotated patch seams.
	# Overlap uses identical global samples; no region padding becomes walkable.
	for z0 in range(0, size.y - 1, 64):
		for x0 in range(0, size.x - 1, 64):
			var width := mini(66, size.x - x0)
			var depth := mini(66, size.y - z0)
			var values := PackedFloat32Array()
			values.resize(width * depth)
			for z in depth:
				for x in width:
					values[depth - 1 - z + x * depth] = heights[(z0 + z) * size.x + x0 + x]
			var shape := HeightMapShape3D.new()
			shape.map_width = depth
			shape.map_depth = width
			shape.map_data = values
			var body := StaticBody3D.new()
			body.collision_layer = 1
			body.collision_mask = 2
			var collider := CollisionShape3D.new()
			collider.shape = shape
			# Terrain3D rotates height maps by +90 degrees to match its mesh diagonal.
			# Exact orthogonal basis avoids tiny cracks at patch boundaries.
			collider.transform = Transform3D(Basis(Vector3(0, 0, -SPACING), Vector3.UP, Vector3(SPACING, 0, 0)), Vector3.ZERO)
			body.position = Vector3((x0 + (width - 1) * 0.5) * SPACING, 0, (z0 + (depth - 1) * 0.5) * SPACING)
			body.add_child(collider)
			root.add_child(body)
	return root
