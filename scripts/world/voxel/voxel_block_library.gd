class_name VoxelBlockLibrary
extends RefCounted
## Builds the runtime VoxelBlockyLibrary from VoxelBlockCatalog.
##
## The blocky library is a model table indexed by voxel id: index N must be the model for
## id N, because VoxelMesherBlocky resolves voxels by array position. That makes the array
## order load-bearing, so it is generated from the catalog instead of being authored by
## hand in the editor, where a single reorder would corrupt every saved block.
##
## Models are cubes with a flat tint while no texture atlas exists. `culls_neighbors` is
## left on for opaque solids so interior faces are dropped, and turned off for leaves and
## crops, which must stay visible against their neighbours.

static func build(bake := true) -> VoxelBlockyLibrary:
	var library := VoxelBlockyLibrary.new()
	library.bake_tangents = false
	# Index 0 is air. VoxelBlockyModelEmpty is what the mesher expects at the sentinel,
	# so the remaining ids stay aligned with the catalog's constants.
	library.add_model(VoxelBlockyModelEmpty.new())
	for id in range(1, VoxelBlockCatalog.MAX_ID + 1):
		library.add_model(_model_for(id))
	if bake:
		library.bake()
	return library

static func _model_for(id: int) -> VoxelBlockyModel:
	var model := VoxelBlockyModelCube.new()
	model.color = VoxelBlockCatalog.color_of(id)
	# Non-culling: these are see-through or individually shaped, so a shared face must
	# still be emitted or the canopy and crop rows would collapse into holes.
	model.culls_neighbors = not (id in [VoxelBlockCatalog.LEAVES, VoxelBlockCatalog.CROP_WHEAT,
		VoxelBlockCatalog.CROP_RICE, VoxelBlockCatalog.BUSH, VoxelBlockCatalog.WATER])
	# Blocks that are drawn but never stood on. A cube model contributes a collision box by
	# default, so anything `VoxelSurface.GROUND_IDS` excludes has to lose its collider here, or
	# the world gets two answers about where the ground is: the reader skips the block and
	# reports the soil underneath, while physics still stops the player on top of it.
	#
	# Water is the loudest case: without this the sea surface is a floor, the collision ray
	# stops at the water top while the surface reads the bed, and a player walks on the lake.
	#
	# Crops, bushes and leaves are the quiet one, and the one a player sees as "坑洼". They sit
	# one metre proud of a flat soil top, so a collidable crop row turned level OSM ground into
	# a metre-high checkerboard of steps that `height_at()` never reported. The soil beneath is
	# what a body stands on there, exactly as the surface read says.
	#
	# Trunks are deliberately *not* in this list: felling a tree is a voxel edit, and a trunk
	# that cannot be walked into would make the felled metres ambiguous.
	if id in [VoxelBlockCatalog.WATER, VoxelBlockCatalog.CROP_WHEAT, VoxelBlockCatalog.CROP_RICE,
			VoxelBlockCatalog.BUSH, VoxelBlockCatalog.LEAVES]:
		# Per *surface*: a cube model has one, and the mesher emits a collider per surface.
		model.set_mesh_collision_enabled(0, false)
	return model

## `true` when every catalog id has a model and the air slot is empty.
static func validate(library: VoxelBlockyLibrary) -> String:
	var models := library.get_models()
	if models.size() < VoxelBlockCatalog.MAX_ID + 1:
		return "方块库模型不足：需要 %d，实际 %d" % [VoxelBlockCatalog.MAX_ID + 1, models.size()]
	if not models[VoxelBlockCatalog.AIR] is VoxelBlockyModelEmpty:
		return "方块库第 0 号必须是空气模型"
	for id in range(1, VoxelBlockCatalog.MAX_ID + 1):
		if models[id] == null:
			return "方块库缺少 id %d 的模型" % id
	return ""

## Opaque blocky material. Vertex colours carry the catalog tint, so the same material
## serves every block and no texture array is needed yet.
static func create_material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	# Blocky meshes cannot be relied on to wind consistently around non-culling models.
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.roughness = 0.95
	material.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return material
