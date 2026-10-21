class_name GeographicTerrain
extends RefCounted
## Immutable CPU grid shared by Terrain3D and authoritative headless collision.
const VERSION := "terrain-heightfield-v1"
const SPACING := 4.0
const REGION_SIZE := 256
const SOIL := Color("777c61")
var extent := Vector2.ZERO
var size := Vector2i.ZERO
var heights := PackedFloat32Array()
var regions: Array[Terrain3DRegion] = []
## Base sampler, kept so confirmed terrain edits can be rolled back to the
## immutable source before a new patch log is replayed.
var base: WorldSamples
var identity := ""
var revision := ""

func configure(samples: WorldSamples) -> Error:
	if not heights.is_empty():
		return ERR_ALREADY_IN_USE
	if samples.extent_m.x < SPACING or samples.extent_m.y < SPACING or not samples.generation_issues.is_empty():
		return ERR_UNAVAILABLE
	samples.seal()
	base = samples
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
					color.set_pixel(x, z, SOIL)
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

## Drop every applied patch. The base sampler is immutable, so this restores
## the exact source heights before the next log is replayed.
func restore_base() -> void:
	if base == null or heights.is_empty(): return
	for z in size.y:
		for x in size.x:
			heights[z * size.x + x] = base.ground_at(x * SPACING, z * SPACING)

## Rewrite this grid in place from the base plus a confirmed patch log. Used by
## the client when a terrain edit is accepted: the immutable input is kept, so
## replaying the same ordered log always lands on the same heights. Returns
## whether any region actually changed, so an unchanged view costs nothing.
func apply_patches(patches: Array) -> bool:
	if patches.is_empty(): return false
	var previous := heights.duplicate()
	for patch: Dictionary in patches:
		if patch.get("status", "applied") != "applied": continue
		_patch(patch)
	var dirty := false
	for i in heights.size():
		if absf(heights[i] - previous[i]) > 0.0001:
			dirty = true
			break
	if dirty: revision = (identity + "|" + heights.to_byte_array().hex_encode().sha256_text()).sha256_text()
	return dirty

func _patch(patch: Dictionary) -> void:
	var centre := Vector2(float(patch.cell[0]), float(patch.cell[1])) * 2.0
	var radius := float(patch.get("radius", 1)) * 2.0
	var target := float(patch.get("height", 0.0))
	var fill := str(patch.get("kind", "flatten")) == "fill"
	var span := int(ceil(radius / SPACING)) + 1
	var node := Vector2i(floori(centre.x / SPACING), floori(centre.y / SPACING))
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			var at := node + Vector2i(dx, dz)
			if at.x < 0 or at.y < 0 or at.x >= size.x or at.y >= size.y: continue
			var distance := (Vector2(float(at.x), float(at.y)) * SPACING).distance_to(centre)
			if distance > radius: continue
			var weight := 1.0 - distance / radius
			var index := at.y * size.x + at.x
			if fill: heights[index] = heights[index] + target * weight
			else: heights[index] = heights[index] + (target - heights[index]) * weight

## Push the current heights into the uploaded regions and let Terrain3D refresh
## its maps. Only the regions touched by the patch need a new height image.
func repaint(terrain: Terrain3D, patches: Array) -> Error:
	if terrain == null or not terrain.is_inside_tree(): return ERR_UNCONFIGURED
	for patch: Dictionary in patches:
		if patch.get("status", "applied") != "applied": continue
		var centre := Vector2(float(patch.cell[0]), float(patch.cell[1])) * 2.0
		var radius := float(patch.get("radius", 1)) * 2.0 + SPACING
		var low := Vector2i(floori((centre.x - radius) / SPACING), floori((centre.y - radius) / SPACING))
		var high := Vector2i(ceili((centre.x + radius) / SPACING), ceili((centre.y + radius) / SPACING))
		for rz in range(floori(float(low.y) / REGION_SIZE), floori(float(high.y) / REGION_SIZE) + 1):
			for rx in range(floori(float(low.x) / REGION_SIZE), floori(float(high.x) / REGION_SIZE) + 1):
				var region := terrain.data.get_region(Vector2i(rx, rz))
				if region == null or region.height_map == null: continue
				var image := region.height_map
				for z in REGION_SIZE:
					for x in REGION_SIZE:
						var gx := rx * REGION_SIZE + x
						var gz := rz * REGION_SIZE + z
						if gx >= size.x or gz >= size.y: continue
						image.set_pixel(x, z, Color(heights[gz * size.x + gx], 0, 0))
				region.height_map = image
	terrain.data.update_maps(Terrain3DRegion.TYPE_HEIGHT, true, true)
	return OK

## Vertical band a body may occupy in the block, in metres relative to the block datum.
## Mirrors `VoxelWorldNode.FLOOR_MARGIN`/`CEILING_MARGIN`: below the floor there is bedrock and
## above the ceiling nothing is generated, so a position outside this band cannot be standing
## on anything. Declared here rather than read from `VoxelWorldNode` because this class is
## pure data and must stay loadable without the voxel extension.
const BODY_FLOOR := -32.0
const BODY_CEILING := 96.0

func contains(point: Vector3) -> bool:
	return point.x >= 0.0 and point.z >= 0.0 and point.x < (size.x - 1) * SPACING and point.z < (size.y - 1) * SPACING

## Horizontal extent *and* a height a body could actually be standing at.
##
## `contains()` deliberately answers only the planar question — the heightfield has no opinion
## on how high a player may be. Callers that restore a saved position or admit a body need
## both, because an xz test alone accepted a player sitting at y = -54541 after falling
## through a streamed-but-not-yet-collided world, and then restored that position on every
## later entry.
func holds_body(point: Vector3) -> bool:
	return contains(point) and is_finite(point.y) and point.y >= BODY_FLOOR and point.y <= BODY_CEILING

## Nearest grid node's height, for a body that has to be placed on the surface without a
## voxel world to read. `heights` is the immutable OSM grid at `SPACING`, so this is the same
## number `create_server_collision` collides; the interpolated sampler is on `base` and is a
## different (smoother) curve, which is why it is not used to seat a body.
func height_at_nearest(x_m: float, z_m: float) -> float:
	if heights.is_empty():
		return NAN
	var x := clampi(roundi(x_m / SPACING), 0, size.x - 1)
	var z := clampi(roundi(z_m / SPACING), 0, size.y - 1)
	return heights[z * size.x + x]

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

## `override` lets the field replant confirmed terrain edits without touching
## the immutable base grid: pass the edited copy (same size and origin) and the
## resulting shapes follow it. An empty override means the base heights.
func create_server_collision(override := PackedFloat32Array()) -> Node3D:
	var root := Node3D.new()
	root.name = "AuthoritativeGround"
	var source := override if override.size() == size.x * size.y else heights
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
					values[depth - 1 - z + x * depth] = source[(z0 + z) * size.x + x0 + x]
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
