extends GutTest
## The vegetation blocks draw modelled geometry, not coloured cubes, and that geometry stays
## inside the cell it stands in.
##
## These assertions exist because the failure they catch is invisible in a diff and easy to
## reintroduce:
##
## - A model packed a little too wide hangs into the four neighbouring blocks. It still renders,
##   so only a bounds check notices.
## - The blocky mesher bakes at most two material surfaces per mesh model and silently drops
##   the rest, so a three-tone asset loses its palette with one warning in the log.
## - A block whose model failed to load falls back to a cube. That is the designed fallback,
##   which is exactly why a test has to say when it happened for an asset that should exist.

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")
const Vegetation = preload("res://scripts/world/voxel/voxel_block_vegetation.gd")
const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")

## Ids that must be drawn from a Blender export. Kept explicit rather than "everything in
## `ASSETS`", so deleting an asset from that table fails here instead of quietly downgrading the
## world to cubes.
const MODELLED := {
	"TRUNK": Catalog.TRUNK, "LEAVES": Catalog.LEAVES, "CROP_WHEAT": Catalog.CROP_WHEAT,
	"CROP_RICE": Catalog.CROP_RICE, "BUSH": Catalog.BUSH, "STUMP": Catalog.STUMP,
	"GRASS_TUFT": Catalog.GRASS_TUFT,
}

var _library: VoxelBlockyLibrary

func before_all() -> void:
	# A cube-only library: no atlas is a supported state, and the bounds and surface counts are
	# what these tests are about.
	_library = Library.new().build(false)

func test_every_modelled_block_is_a_mesh_model_not_a_cube() -> void:
	for name: String in MODELLED:
		var model := _library.get_model(MODELLED[name])
		assert_true(model is VoxelBlockyModelMesh, "%s must draw a modelled mesh" % name)

func test_a_modelled_block_stays_inside_its_cell() -> void:
	# The cell is [0, 1] on every axis. A tenth of a metre of root flare poking out of the stump
	# is a block drawn inside its neighbour, which reads as a texture glitch at 1 m scale.
	for name: String in MODELLED:
		var model := _library.get_model(MODELLED[name]) as VoxelBlockyModelMesh
		if model == null:
			continue
		var bounds := model.get_mesh().get_aabb()
		assert_gte(bounds.position.x, -0.001, "%s must not hang out of the cell on -X" % name)
		# A plant stands on smooth ground now: its foot reaches `ROOT_DEPTH` below the cell floor so
		# it does not hover over the downhill half of a slope. Nothing may go deeper than that.
		assert_gte(bounds.position.y, -0.001 - VoxelBlockVegetation.ROOT_DEPTH, "%s must not hang below its root depth" % name)
		assert_gte(bounds.position.z, -0.001, "%s must not hang out of the cell on -Z" % name)
		assert_lte(bounds.end.x, 1.001, "%s must not hang out of the cell on +X" % name)
		assert_lte(bounds.end.z, 1.001, "%s must not hang out of the cell on +Z" % name)

func test_a_modelled_block_uses_at_most_two_surfaces() -> void:
	# Two is the mesher's limit: a third surface is dropped, with one warning per asset and no
	# other symptom. The palette is clustered down to two before it becomes surfaces for this
	# reason, so a model with more is a regression in the clustering, not a richer plant.
	for name: String in MODELLED:
		var model := _library.get_model(MODELLED[name]) as VoxelBlockyModelMesh
		if model == null:
			continue
		var mesh := model.get_mesh()
		assert_lte(mesh.get_surface_count(), 2, "%s exceeds the mesher's surface limit" % name)
		assert_gte(mesh.get_surface_count(), 1, "%s produced no geometry" % name)
		for surface in mesh.get_surface_count():
			assert_not_null(mesh.surface_get_material(surface),
				"%s surface %d has no material, so the block draws as nothing" % [name, surface])

func test_every_modelled_block_carries_real_geometry() -> void:
	for name: String in MODELLED:
		var model := _library.get_model(MODELLED[name]) as VoxelBlockyModelMesh
		if model == null:
			continue
		var mesh := model.get_mesh()
		var triangles := 0
		for surface in mesh.get_surface_count():
			var indices: PackedInt32Array = mesh.surface_get_arrays(surface)[Mesh.ARRAY_INDEX]
			triangles += indices.size() / 3
		assert_gt(triangles, 8, "%s is too coarse to read as the plant it stands for" % name)

func test_the_collider_contract_matches_the_surface_reader() -> void:
	# `VoxelBlockLibrary` disables the collider of exactly the ids `VoxelSurface.GROUND_IDS`
	# excludes. A plant a body can stand on top of turns level ground into a metre-high
	# checkerboard the surface reader never reports, which is the "坑洼" bug this pair prevents.
	for name: String in MODELLED:
		var id: int = MODELLED[name]
		var model := _library.get_model(id) as VoxelBlockyModelMesh
		if model == null:
			continue
		# Every surface, not just the first: a plant is split into up to two colour surfaces, and
		# a collider left on the second one is exactly how wheat stayed solid.
		for surface in model.get_mesh().get_surface_count():
			if id in [Catalog.TRUNK, Catalog.STUMP]:
				assert_true(model.is_mesh_collision_enabled(surface), "%s surface %d is solid ground" % [name, surface])
			else:
				assert_false(model.is_mesh_collision_enabled(surface), "%s surface %d must not stop a body" % [name, surface])

func test_every_asset_the_table_names_exists() -> void:
	for path in Vegetation.asset_paths():
		assert_true(ResourceLoader.exists(path), "missing vegetation export: " + path)

func test_a_grass_tuft_pays_herbs_and_can_be_cut() -> void:
	# The drawn grass below is decoration; a tuft is the block a player actually harvests, so it
	# has to be diggable and has to pay something. `herbs` is an existing inventory key, which is
	# what lets the tuft use the block yield table instead of a third harvest kind.
	assert_true(Catalog.is_diggable(Catalog.GRASS_TUFT))
	assert_true(Catalog.is_mineable(Catalog.GRASS_TUFT))
	assert_eq(Catalog.yield_of(Catalog.GRASS_TUFT), {"herbs": 1})
	assert_true(Catalog.is_passable(Catalog.GRASS_TUFT), "a body walks through long grass")
	assert_true(Catalog.is_see_through(Catalog.GRASS_TUFT), "its neighbours' faces show through")

func test_land_cover_weights_plants_instead_of_forbidding_them() -> void:
	# Cover only says what is *more common*: each kind is densest under its own cover, and the
	# land a kind used to be banned from still grows it sparsely.
	var covers: Array = Catalog.GROWTH.keys()
	for kind in ["tree", "crop", "tuft", "bush"]:
		var densest: int = covers[0]
		for cover: int in covers:
			if float(Catalog.growth_of(cover)[kind]) > float(Catalog.growth_of(densest)[kind]):
				densest = cover
		match kind:
			"tree": assert_eq(densest, 10, "trees densest under tree cover")
			"crop": assert_eq(densest, 40, "crops densest on cropland")
	for kind in ["tree", "tuft", "bush"]:
		assert_gt(float(Catalog.growth_of(40)[kind]), 0.0, "cropland may still grow a %s" % kind)
	for kind in ["tree", "crop", "tuft", "bush"]:
		assert_gt(float(Catalog.growth_of(50)[kind]), 0.0, "a street may still grow a %s" % kind)
		assert_gt(float(Catalog.growth_of(30)[kind]), 0.0, "grassland may still grow a %s" % kind)
	assert_lt(float(Catalog.growth_of(40).tuft), float(Catalog.growth_of(30).tuft),
		"a wheat field is mostly wheat, not weeds")
	# Crop, tuft and bush share one roll per metre, so their ranges must fit inside it.
	for cover: int in covers:
		var share := Catalog.growth_of(cover)
		assert_lt(float(share.crop) + float(share.tuft) + float(share.bush), 1.0, "cover %d" % cover)
	assert_eq(Catalog.growth_of(12345), Catalog.growth_of(Catalog.GROWTH_DEFAULT),
		"an unknown cover reads as the default")

func test_every_modelled_block_has_atlas_tiles() -> void:
	# A modelled block still asks the atlas for its detail; with no entry it silently falls back
	# to the stone tile, which on bark reads as a trunk wearing masonry.
	for name: String in MODELLED:
		var slot := Tiles.slot_of(MODELLED[name], "side")
		assert_true(Tiles.SLOTS.has(slot), "%s falls back to the default tile" % name)
