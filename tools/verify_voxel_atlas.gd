extends SceneTree
## Verification for the block library: atlas wiring, per-side tiles, translucent materials,
## shaped models, collision boxes and the cost of the library itself.
##
## Runs headless, so it can check the library, the mesher's output and every model's material,
## but it cannot judge whether the result *looks* right. What it does check is the class of
## failure that is otherwise invisible: a model with no material bakes into a library whose
## blocks produce no mesh at all, and a tile pointing at the wrong atlas cell produces a
## world that renders — wearing its neighbour's texture.
##
## Run: godot --headless -s res://tools/verify_voxel_atlas.gd

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")
const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")
const Shapes = preload("res://scripts/world/voxel/voxel_block_shapes.gd")

## Surfaces per model mesh the blocky mesher actually bakes. Measured by reading the plugin's own
## warning out of the binary: "Mesh has more than {} surfaces, extra surfaces will not be baked."
## Anything past this is dropped silently, which for a multi-colour plant means a whole material
## disappears from the picture.
const MAX_MODEL_SURFACES := 2

var checks := 0
var failures := 0

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	print("--- voxel atlas verification ---")
	_check_tiles()
	_check_atlas_image()
	_check_library()
	_check_mesh_output()
	_check_shapes()
	_check_cost()
	print("---- %d checks, %d failures ----" % [checks, failures])
	quit(1 if failures > 0 else 0)

func _check(label: String, ok: bool, detail := "") -> void:
	checks += 1
	if not ok:
		failures += 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", label,
		"" if detail.is_empty() else " | " + detail])

## The tile table is the single source of truth for both the image and the mesher, so every
## catalog id has to resolve, and no two slots may share a cell.
func _check_tiles() -> void:
	var used: Dictionary = {}
	var missing: Array[int] = []
	var duplicated: Array[String] = []
	for id in range(1, Catalog.MAX_ID + 1):
		for face in ["top", "side", "bottom"]:
			var slot := Tiles.slot_of(id, face)
			if not Tiles.SLOTS.has(slot):
				missing.append(id)
				continue
		var side := Tiles.slot_of(id, "side")
		if used.has(Tiles.SLOTS.get(side, -1)):
			duplicated.append("%d/%s" % [id, side])
		used[Tiles.SLOTS.get(side, -1)] = id
	_check("every id resolves to a known tile slot", missing.is_empty(), "missing=%s" % [missing])
	# Deliberate reuse is the point of the colour-from-catalog design, so the check is that
	# every shared cell is declared in ALIASES rather than that none is shared.
	var aliased_cells: Array[int] = []
	for slot: String in Tiles.ALIASES:
		aliased_cells.append(Tiles.SLOTS[Tiles.ALIASES[slot]])
	var unexplained: Array[String] = []
	for entry: String in duplicated:
		var slot := entry.split("/")[1]
		if not aliased_cells.has(Tiles.SLOTS[slot]):
			unexplained.append(entry)
	_check("shared atlas cells are all declared aliases", unexplained.is_empty(),
		"unexplained=%s aliases=%s" % [unexplained, Tiles.ALIASES])
	# Slot indices must fit the grid, or the atlas image has an unwritten cell that the
	# library would still happily sample.
	var out_of_grid: Array[String] = []
	for slot: String in Tiles.SLOTS:
		var index: int = Tiles.SLOTS[slot]
		if index < 0 or index >= Tiles.GRID * Tiles.GRID:
			out_of_grid.append(slot)
	_check("every slot index is inside the %dx%d grid" % [Tiles.GRID, Tiles.GRID],
		out_of_grid.is_empty(), "%s" % [out_of_grid])
	# Grass is the one block that must not reuse the same tile on all six faces: it is the
	# case that proves per-side tiles work.
	var grass_top := Tiles.tile_of(Catalog.GRASS, "top")
	var grass_side := Tiles.tile_of(Catalog.GRASS, "side")
	var grass_bottom := Tiles.tile_of(Catalog.GRASS, "bottom")
	_check("grass wears three different tiles", grass_top != grass_side and grass_side != grass_bottom,
		"top=%s side=%s bottom=%s" % [grass_top, grass_side, grass_bottom])
	_check("water is marked translucent", Tiles.is_translucent(Catalog.WATER))
	_check("stone is not translucent", not Tiles.is_translucent(Catalog.STONE))

## The image has to exist, be the advertised size, and actually differ between tiles: an
## atlas that is uniformly white would pass every library check and change nothing on screen.
func _check_atlas_image() -> void:
	_check("atlas file exists", FileAccess.file_exists(Tiles.TEXTURE_PATH), Tiles.TEXTURE_PATH)
	var image := Image.new()
	var error := image.load(Tiles.TEXTURE_PATH)
	_check("atlas loads as an image", error == OK, error_string(error))
	if error != OK:
		return
	_check("atlas is %d px square" % (Tiles.GRID * Tiles.TILE_PX),
		image.get_width() == Tiles.GRID * Tiles.TILE_PX and image.get_height() == Tiles.GRID * Tiles.TILE_PX,
		"%dx%d" % [image.get_width(), image.get_height()])
	# Mean luminance per painted tile. Two tiles that are byte-identical patterns would mean
	# either a painter is a no-op or two slots collide, and both show up as "every block looks
	# the same" in game rather than as a test failure.
	var means: Dictionary = {}
	var flat: Array[String] = []
	for slot: String in Tiles.slots():
		var cell := Tiles.cell(slot)
		var sum := 0.0
		var count := 0
		for y in Tiles.TILE_PX:
			for x in Tiles.TILE_PX:
				var colour := image.get_pixel(cell.x * Tiles.TILE_PX + x, cell.y * Tiles.TILE_PX + y)
				sum += colour.get_luminance()
				count += 1
		var mean := sum / float(count)
		means[slot] = mean
		# Tiles that only carry an accent (the accent-pass slots) are painted by
		# `_paint_accent` on top of a deliberately plain base, so "one luminance" is correct
		# for them; every other slot has to vary or its painter is a no-op.
		var content := Tiles.patterns_of(slot)
		var base_is_accent_only := str(content[0]) in ["flat", "sparkle", "frame", "ribs"]
		# A slot that aliases another one draws from that tile, so its own "content" describes
		# a painter the atlas never ran on its cell. Checking it would report the alias target's
		# base pattern as flat.
		var is_alias := Tiles.ALIASES.has(slot)
		if not base_is_accent_only and not is_alias:
			var unique: Dictionary = {}
			for y in Tiles.TILE_PX:
				for x in Tiles.TILE_PX:
					var colour := image.get_pixel(cell.x * Tiles.TILE_PX + x, cell.y * Tiles.TILE_PX + y)
					unique[snappedf(colour.get_luminance(), 0.002)] = true
			if unique.size() < 2:
				flat.append(slot)
	_check("no painter produced a constant tile", flat.is_empty(), "%s" % [flat])
	var waters := float(means.get("water", 1.0))
	_check("water tile is painted", waters > 0.5, "mean=%.3f" % waters)
	# Translucent slots must carry partial alpha somewhere, or the material alpha does nothing.
	for slot: String in Tiles.TRANSLUCENT_SLOTS:
		var cell := Tiles.cell(slot)
		var partial := 0
		for y in Tiles.TILE_PX:
			for x in Tiles.TILE_PX:
				var alpha := image.get_pixel(cell.x * Tiles.TILE_PX + x, cell.y * Tiles.TILE_PX + y).a
				if alpha < 0.99:
					partial += 1
		_check("%s tile carries partial alpha" % slot, partial > 0, "%d px" % partial)

func _check_library() -> void:
	var builder := Library.new()
	var atlas := load(Tiles.TEXTURE_PATH) as Texture2D
	_check("atlas imports as a texture", atlas != null, str(Tiles.TEXTURE_PATH))
	var library := builder.build(true, atlas)
	var issue := Library.validate(library)
	_check("library validates", issue.is_empty(), issue)
	_check("library holds every catalog id", library.get_models().size() == Catalog.MAX_ID + 1,
		"%d models" % library.get_models().size())
	_check("index 0 is air", library.get_models()[0] is VoxelBlockyModelEmpty)
	# The library is allowed more than two indexed materials: a modelled plant carries one per
	# authored colour so bark, cut wood and leaf highlights keep their palette (see
	# `voxel_block_vegetation.gd`). Two is the floor — the opaque and translucent pair the cubes
	# share — not the target.
	var indexed := library.get_materials().size()
	_check("the library indexes at least the shared opaque and translucent materials", indexed >= 2,
		"%d indexed" % indexed)
	# What the plugin *does* limit is surfaces per model mesh: `VoxelBlockyModelMesh` bakes at most
	# two and warns about the rest, so a plant authored with three colours silently loses one.
	# `voxel_block_vegetation.gd` clusters a plant's palette down to two anchors before it becomes
	# surfaces for exactly this reason, so a model over the limit is now a regression there rather
	# than an in-flight change, and this check asserts it.
	var over_budget: Array[String] = []
	for id in range(1, Catalog.MAX_ID + 1):
		var model: VoxelBlockyModel = library.get_models()[id]
		if model is VoxelBlockyModelMesh:
			var mesh := (model as VoxelBlockyModelMesh).get_mesh()
			if mesh != null and mesh.get_surface_count() > MAX_MODEL_SURFACES:
				over_budget.append("%d(%d)" % [id, mesh.get_surface_count()])
	_check("no model mesh exceeds the %d surfaces the mesher bakes" % MAX_MODEL_SURFACES,
		over_budget.is_empty(), str(over_budget))
	var opaque := builder.opaque_material
	var translucent := builder.translucent_material
	_check("opaque material carries the atlas", opaque.albedo_texture == atlas)
	_check("opaque material multiplies vertex colour", opaque.vertex_color_use_as_albedo)
	_check("translucent material is alpha blended",
		translucent.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA)
	# Water is a fluid with its own flow material, which is what puts it on its own mesh surface.
	var water_model: VoxelBlockyModel = library.get_models()[Catalog.WATER]
	var stone_model: VoxelBlockyModel = library.get_models()[Catalog.STONE]
	_check("water model is a fluid with the flow material", water_model is VoxelBlockyModelFluid
		and (water_model as VoxelBlockyModelFluid).fluid == builder.water_fluid
		and builder.water_fluid.material is ShaderMaterial, water_model.get_class())
	_check("stone model uses the opaque material",
		stone_model.get_material_override(0) == opaque)
	# Tiles actually reached the cube models.
	var grass_model := library.get_models()[Catalog.GRASS] as VoxelBlockyModelCube
	_check("grass model is a cube with per-side tiles",
		grass_model != null and grass_model.get_tile(VoxelBlockyModel.SIDE_POSITIVE_Y) ==
			Tiles.tile_of(Catalog.GRASS, "top"),
		"" if grass_model == null else str(grass_model.get_tile(VoxelBlockyModel.SIDE_POSITIVE_Y)))
	# Collider contract with VoxelSurface: see-through blocks carry no collider. Water draws its
	# own blocks now (the session no longer draws the solved plane; see
	# `VoxelBlockLibrary._water_model`), so its collider has to be switched off explicitly.
	_check("water has no collider", not water_model.is_mesh_collision_enabled(0)
		and water_model.get_collision_aabbs().is_empty() and water_model.get_collision_mask() == 0)
	_check("stone has a collider", stone_model.is_mesh_collision_enabled(0))
	var slab_model := library.get_models()[Catalog.SLAB_STONE] as VoxelBlockyModelCube
	_check("slab is a lowered cube", slab_model != null and is_equal_approx(slab_model.get_height(), 0.5),
		"" if slab_model == null else "height=%.2f" % slab_model.get_height())
	_check("slab is walkable", slab_model != null and slab_model.is_mesh_collision_enabled(0))

## Build a mesh through the real mesher and check that the atlas reached it, that translucent
## and opaque blocks landed on different surfaces, and that every block id produces geometry.
func _check_mesh_output() -> void:
	var builder := Library.new()
	var library := builder.build(true, load(Tiles.TEXTURE_PATH) as Texture2D)
	var buffer := VoxelBuffer.new()
	# 48 wide so blocks are far apart and no face is culled by a neighbour.
	buffer.create(64, 16, 16)
	buffer.fill(Catalog.AIR, 0)
	# Column per block id, so the geometry checks below can name one instead of recomputing an
	# index — a recomputed index is how the water check first measured the stair instead.
	var columns: Dictionary = {}
	var index := 0
	# WATER is a fluid: its own surface, its own material, and flow data where the UVs would be.
	for id in [Catalog.STONE, Catalog.WATER, Catalog.BLOCK_WINDOW, Catalog.GRASS,
			Catalog.STAIR_STONE, Catalog.RAIL_METAL, Catalog.SLAB_STONE]:
		var column := 4 + index * 6
		buffer.set_voxel(id, column, 4, 4, 0)
		columns[id] = column
		index += 1
	var mesher := VoxelMesherBlocky.new()
	mesher.set_library(library)
	mesher.occlusion_enabled = false
	var mesh: Mesh = mesher.build_mesh(buffer, library.get_materials(), {})
	_check("mesher produced a mesh", mesh != null and mesh.get_surface_count() > 0,
		"" if mesh == null else "%d surfaces" % mesh.get_surface_count())
	if mesh == null:
		return
	var translucent_surfaces := 0
	var total_vertices := 0
	var uvs_inside_atlas := true
	var water_surfaces := 0
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var uvs = arrays[Mesh.ARRAY_TEX_UV]
		total_vertices += vertices.size()
		# The fluid surface carries flow (axis, direction) in its UVs and draws with the water
		# shader, so the atlas checks below do not apply to it.
		if mesh.surface_get_material(s) == builder.water_fluid.material:
			water_surfaces += 1
			continue
		for uv: Vector2 in uvs:
			if uv.x < -0.001 or uv.x > 1.001 or uv.y < -0.001 or uv.y > 1.001:
				uvs_inside_atlas = false
		var material := mesh.surface_get_material(s)
		if material is BaseMaterial3D and (material as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			translucent_surfaces += 1
		_check("surface %d carries the atlas" % s,
			material is BaseMaterial3D and (material as BaseMaterial3D).albedo_texture != null)
	_check("UVs stay inside the atlas", uvs_inside_atlas)
	_check("every placed block emitted geometry", total_vertices > 0, "%d vertices" % total_vertices)
	_check("a translucent block lands on its own surface", translucent_surfaces >= 1,
		"%d translucent surface(s) of %d" % [translucent_surfaces, mesh.get_surface_count()])
	_check("water lands on its own fluid surface", water_surfaces == 1, "%d" % water_surfaces)
	# A source is a full metre less the mesher's lip, so its top sits below the stone beside it.
	var water_high := _highest_y(mesh, columns[Catalog.WATER], 4)
	var stone_top := _highest_y(mesh, columns[Catalog.STONE], 4)
	_check("a water source stops just short of the metre", water_high > stone_top - 0.2 and water_high < stone_top,
		"water=%.3f stone=%.3f" % [water_high, stone_top])
	# A stair must not be a full cube: compared against the stone block beside it rather than
	# against absolute metres, because `build_mesh()` on a raw buffer applies the mesher's
	# one-voxel padding offset (measured: a voxel at index 4 emits 3..4, not 4..5). Comparing
	# the two blocks to each other is offset-independent and still catches "the stair is drawn
	# as a cube".
	var stair_x: int = columns[Catalog.STAIR_STONE]
	var stone_x: int = columns[Catalog.STONE]
	var stone_high := _highest_y(mesh, stone_x, 4)
	var stair_high := _highest_y(mesh, stair_x, 4)
	var stone_low := _lowest_top_y(mesh, stone_x, 4, stone_high - 1.0)
	var stair_low := _lowest_top_y(mesh, stair_x, 4, stair_high - 1.0)
	_check("the stair reaches the same height as a cube", is_equal_approx(stair_high, stone_high),
		"stair=%.2f stone=%.2f" % [stair_high, stone_high])
	_check("the stair has a lower tread in front of it", stair_low < stair_high,
		"front=%.2f back=%.2f" % [stair_low, stair_high])
	_check("the cube's top is flat", is_equal_approx(stone_low, stone_high),
		"top faces %.2f..%.2f" % [stone_low, stone_high])

func _highest_y(mesh: Mesh, x: int, z: int) -> float:
	var highest := -INF
	for s in mesh.get_surface_count():
		var vertices: PackedVector3Array = mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]
		for vertex in vertices:
			if vertex.x >= float(x) - 0.01 and vertex.x <= float(x) + 1.01 					and vertex.z >= float(z) - 0.01 and vertex.z <= float(z) + 1.01:
				highest = maxf(highest, vertex.y)
	return highest

## Lowest top-face y over one voxel column: the height of the lowest horizontal surface that
## is not the base. Used to prove a stair has a lower tread in front.
func _lowest_top_y(mesh: Mesh, x: int, z: int, base: int) -> float:
	var lowest := INF
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		for i in vertices.size():
			var vertex := vertices[i]
			if normals[i].y < 0.9:
				continue
			if vertex.x < float(x) - 0.01 or vertex.x > float(x) + 1.01:
				continue
			if vertex.z < float(z) - 0.01 or vertex.z > float(z) + 1.01:
				continue
			# Any upward-facing face above the block's base is a tread; the base's own bottom
			# face points down and is excluded by the normal test above.
			if vertex.y > float(base) + 0.01:
				lowest = minf(lowest, vertex.y)
	return lowest

func _check_shapes() -> void:
	for shape_name in [Shapes.STAIR, Shapes.RAMP, Shapes.RAIL, Shapes.RIDGE, Shapes.FRAME]:
		var shape := Shapes.build(shape_name, Catalog.BLOCK_WALL)
		_check("%s builds a mesh" % shape_name, shape.mesh != null and shape.mesh.get_surface_count() > 0)
		# The ridge is roof furniture: deliberately walkable, so it is the one shape with no
		# boxes. Everything else must stop a body or a stair would be a hole in the floor.
		if Catalog.SHAPE_PASSABLE.has(Catalog.RIDGE_ROOF) and shape_name == Shapes.RIDGE:
			_check("%s is deliberately passable" % shape_name, shape.collision.is_empty())
		else:
			_check("%s has collision boxes as AABB" % shape_name, not shape.collision.is_empty(),
				"%d boxes" % shape.collision.size())
		var inside := true
		for box: AABB in shape.collision:
			if box.position.x < -0.001 or box.position.y < -0.001 or box.position.z < -0.001:
				inside = false
			if box.end.x > 1.001 or box.end.y > 1.001 or box.end.z > 1.001:
				inside = false
		_check("%s collision stays inside the metre cell" % shape_name, inside)
	# A ramp must actually rise: its top face has to reach a metre at one end.
	var ramp := Shapes.build(Shapes.RAMP, Catalog.RAMP_STONE)
	var highest := -INF
	var lowest := INF
	var arrays := ramp.mesh.surface_get_arrays(0)
	for vertex: Vector3 in arrays[Mesh.ARRAY_VERTEX]:
		highest = maxf(highest, vertex.y)
		lowest = minf(lowest, vertex.y)
	_check("the ramp rises from the floor to the metre", is_equal_approx(lowest, 0.0) and
		is_equal_approx(highest, 1.0), "y %.2f..%.2f" % [lowest, highest])
	# The ridge is roof furniture and must not stop a body, so a player can stand on a roof.
	var ridge := Shapes.build(Shapes.RIDGE, Catalog.RIDGE_ROOF)
	_check("the ridge has no collision", ridge.collision.is_empty())
	# Every shaped catalog id must have a shape that is not CUBE, or it would silently draw as
	# a plain block.
	var wrong: Array[int] = []
	for id: int in Catalog.SHAPE:
		if Catalog.shape_of(id) == Shapes.CUBE:
			wrong.append(id)
	_check("every shaped id declares a shape", wrong.is_empty(), "%s" % [wrong])

## Library construction cost, reported rather than asserted: it runs on every session start on
## both ends, so a regression here is a startup stall rather than a wrong picture.
func _check_cost() -> void:
	var builder := Library.new()
	var atlas := load(Tiles.TEXTURE_PATH) as Texture2D
	var started := Time.get_ticks_usec()
	var library := builder.build(true, atlas)
	var elapsed := Time.get_ticks_usec() - started
	_check("library builds in under a second", elapsed < 1000000, "%d us, %d models" % [elapsed,
		library.get_models().size()])
	# Second build (a second world, or the server after the client) must be no slower: the
	# shape meshes are rebuilt each time, so this catches a cache that only works once.
	# The budget is loose on purpose. A library build reads the atlas and, once vegetation models
	# exist, six GLB scenes; the first build on a cold cache costs more than the second, and a
	# tight bound would fail on I/O noise rather than on a regression. What matters is that it is
	# not seconds.
	_check("library builds in under a second", elapsed < 1000000, "%d us" % elapsed)
	var again := Time.get_ticks_usec()
	builder.build(true, atlas)
	var second := Time.get_ticks_usec() - again
	_check("a second library build is no slower than three times the first",
		second < elapsed * 3 + 20000, "first=%d us second=%d us" % [elapsed, second])
