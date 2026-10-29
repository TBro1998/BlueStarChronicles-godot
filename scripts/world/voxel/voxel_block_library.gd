class_name VoxelBlockLibrary
extends RefCounted
## Builds the runtime VoxelBlockyLibrary from VoxelBlockCatalog.
##
## The blocky library is a model table indexed by voxel id: index N must be the model for
## id N, because VoxelMesherBlocky resolves voxels by array position. That makes the array
## order load-bearing, so it is generated from the catalog instead of being authored by
## hand in the editor, where a single reorder would corrupt every saved block.
##
## ## Shape comes from three model types, not from one
##
## - `VoxelBlockyModelCube` for full cubes, with a per-side atlas tile and an optional
##   `height` below 1.0 (slabs).
## - `VoxelBlockyModelMesh` for anything a cube cannot express: stairs and ramps. See
##   `voxel_block_shapes.gd` for how each shape's mesh is generated.
## - `VoxelBlockyModelEmpty` at index 0, which the mesher expects at the air sentinel.
## - `VoxelBlockyModelFluid` for water, one per level, all sharing one `VoxelBlockyFluid`: the
##   mesher raises each top corner to the highest neighbouring level of the same fluid, which
##   is what draws flowing water as a slope instead of a staircase.
##
## All three carry the atlas through the same path: cube models get tiles from
## `VoxelBlockTiles`, mesh models carry their own UVs painted from the same tiles. The
## catalog colour always reaches the mesh as a vertex colour, so hue stays a catalog edit.
##
## ## Materials
##
## Two materials, not one: opaque and translucent. A model's material override decides which
## mesh surface it lands on (measured: two models with two materials produce two surfaces),
## which is what lets the sea be half transparent while the ore vein next to it is not.
## `vertex_color_use_as_albedo` multiplies the atlas by the catalog colour.
##
## Materials must also be assigned to every model *before* `bake()`: a library whose models
## have no material override bakes with no indexed materials, and `build_mesh()` then returns
## null for the whole block. That failure is silent apart from an empty mesh, so
## `validate()` checks it.

const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")
const Shapes = preload("res://scripts/world/voxel/voxel_block_shapes.gd")
## Blender-authored vegetation, by path for the same reason as the catalog: the rules process
## has no editor class cache.
const Vegetation = preload("res://scripts/world/voxel/voxel_block_vegetation.gd")
## Procedural water: the mesher stores flow, not texture coordinates, on a fluid face.
const WaterShader = preload("res://scripts/art/voxel_water.gdshader")
## Draws nothing; see `_vegetation_model` for why a plant block is invisible.
const HiddenShader = preload("res://scripts/art/voxel_hidden.gdshader")

## Texture filtering for the atlas. Nearest keeps a 32 px tile crisp at one metre, which is
## the point of the texture; the mip chain exists only so a distant block does not shimmer.
const ATLAS_FILTER := BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
## Surfaces the blocky mesher bakes per model; anything past this is dropped (see
## `VoxelBlockVegetation._assemble`). A per-surface flag has to be set on all of them.
const MESH_SURFACES := 2

var opaque_material: StandardMaterial3D
var translucent_material: StandardMaterial3D
## The one fluid every water id belongs to. Shared, because the mesher only blends levels across
## models that point at the same fluid resource.
var water_fluid: VoxelBlockyFluid
## Walls the last `build()` hit, so `VoxelWorldNode.configure()` can fail loudly instead of
## building a world whose blocks all draw as nothing.
var issues: Array[String] = []
## The drawn model of every plant id, as `{id: ArrayMesh}`, for `PlantField`. The blocks
## themselves carry an invisible copy (`_vegetation_model`).
var plant_meshes: Dictionary = {}
var _hidden_material: ShaderMaterial

func build(bake := true, atlas: Texture2D = null) -> VoxelBlockyLibrary:
	issues.clear()
	opaque_material = _create_material(1.0, false)
	translucent_material = _create_material(1.0, true)
	if atlas != null:
		opaque_material.albedo_texture = atlas
		translucent_material.albedo_texture = atlas
		opaque_material.texture_filter = ATLAS_FILTER
		translucent_material.texture_filter = ATLAS_FILTER
	else:
		# No atlas is a supported state (headless tools, a fresh checkout before the import
		# step). Blocks draw as flat catalog colour then, which is what the world looked like
		# before the atlas existed, so nothing downstream has to branch on it.
		issues.append("no atlas texture: blocks render as flat catalog colour")
	water_fluid = VoxelBlockyFluid.new()
	var water_material := ShaderMaterial.new()
	water_material.shader = WaterShader
	water_fluid.material = water_material
	# A metre spilling over an edge leans down towards the drop, which is what makes a stream
	# running off a bank read as falling rather than as a step.
	water_fluid.dip_when_flowing_down = true
	var library := VoxelBlockyLibrary.new()
	library.bake_tangents = false
	# Index 0 is air. VoxelBlockyModelEmpty is what the mesher expects at the sentinel,
	# so the remaining ids stay aligned with the catalog's constants.
	#
	# It gets a material override like every other slot: an empty model with no override adds
	# a null entry to the library's indexed material list (measured: 3 entries for 2 materials),
	# and the mesher then has a surface index pointing at null.
	var air := VoxelBlockyModelEmpty.new()
	air.set_material_override(0, opaque_material)
	library.add_model(air)
	for id in range(1, VoxelBlockCatalog.MAX_ID + 1):
		library.add_model(_model_for(id))
	if bake:
		library.bake()
	return library

## Translucency is decided by the *tile*, not by the id list the catalog keeps, so a block
## that gets a window or water tile becomes translucent without a second edit.
func _model_for(id: int) -> VoxelBlockyModel:
	if VoxelBlockCatalog.is_water(id):
		return _water_model(id)
	if VoxelBlockCatalog.is_slab(id):
		return _slab_model(id)
	if VoxelBlockCatalog.is_shaped(id):
		return _shaped_model(id)
	# A modelled plant is a mesh model too, but its geometry comes from a Blender export rather
	# than from the shape table. Checked after the shaped ids so a build block can never be
	# mistaken for vegetation, and before the cube fallback so a missing export still draws.
	if Vegetation.has_model(id):
		var planted := _vegetation_model(id)
		if planted != null:
			return planted
	var model := VoxelBlockyModelCube.new()
	model.color = VoxelBlockCatalog.color_of(id)
	# Non-culling: these are see-through or individually shaped, so a shared face must
	# still be emitted or the canopy and crop rows would collapse into holes.
	model.culls_neighbors = not VoxelBlockCatalog.is_see_through(id)
	_assign_tiles(model, id)
	model.set_material_override(0, _material_for(id))
	_apply_collider(model, id)
	return model

## A cube that stops at `VoxelBlockCatalog.slab_height()` instead of the full metre. Used for
## slabs and steps, where the player stands on a lower surface and the block above stays
## empty. `set_height` survives `bake()` (measured), so this is cheaper and more predictable
## than authoring a mesh for the same shape.
func _slab_model(id: int) -> VoxelBlockyModel:
	var model := VoxelBlockyModelCube.new()
	model.color = VoxelBlockCatalog.color_of(id)
	model.culls_neighbors = false
	model.set_height(VoxelBlockCatalog.slab_height(id))
	_assign_tiles(model, id)
	model.set_material_override(0, _material_for(id))
	_apply_collider(model, id)
	return model

## A mesh model, built by `voxel_block_shapes.gd` from the block's shape name. Collision is
## an explicit box list rather than the mesh's trimesh, because a player walking up a ramp
## needs a slope the physics engine can resolve and a trimesh of eight triangles at 1 m is
## both slower and prone to catching a capsule on a seam.
func _shaped_model(id: int) -> VoxelBlockyModel:
	var model := VoxelBlockyModelMesh.new()
	model.color = VoxelBlockCatalog.color_of(id)
	# A shaped block never fills its cell, so its faces must not be culled against a
	# neighbour that would otherwise hide the part standing proud of it.
	model.culls_neighbors = false
	# The material goes on the mesh's surfaces, not through `set_material_override`: a mesh
	# model reads its material slots off the mesh, so an override on the model leaves the
	# library with a null material entry and the block draws as nothing (measured). See
	# `VoxelBlockShapes.Shape.material`.
	var shape := Shapes.build(VoxelBlockCatalog.shape_of(id), id, _material_for(id))
	model.set_mesh(shape.mesh)
	model.set_collision_aabbs(shape.collision)
	model.culls_neighbors = false
	return model

## Water is drawn by the blocks themselves, at the level the id names.
##
## It used to draw nothing: the solved `GeographicWaterMesh` plane was the one water surface,
## because a translucent voxel top and that plane fought for the same depth (the signed-off
## `water-57-near` and `shore-return` failures). Water that flows cannot be a precomputed plane,
## so the plane is gone from the session and these models are the only water drawn.
##
## A source and a falling column are level 8, a full metre less the mesher's lip; flowing water
## is its own level. The transparency index is above every solid block's 0, so a bank's face is
## still drawn behind the water while the water's own face against the bank is culled.
##
## No collider and no collision layer: a body passes through water. An empty box list alone is
## not enough, because a model still reports mesh collision and mask 1 by default (measured).
func _water_model(id: int) -> VoxelBlockyModel:
	var model := VoxelBlockyModelFluid.new()
	model.fluid = water_fluid
	model.level = VoxelBlockCatalog.water_level(id)
	model.transparency_index = 1
	model.set_collision_aabbs([])
	model.set_mesh_collision_enabled(0, false)
	model.set_collision_mask(0)
	return model

## A modelled plant: the Blender asset packed into the cell.
##
## Returns `null` when the export is missing, so the caller can fall back to a cube instead of
## failing the whole world. That fallback is the reason this is not folded into `_model_for`:
## the caller owns the decision to keep going.
##
## ## The block is invisible
##
## A block model sits on its metre's floor, and the ground is smooth: anywhere inside a metre
## column the surface can stand up to half a metre above or below that floor, so plants hung over
## the downhill side of every slope. The block stays — it is what the crosshair hits, what a trunk
## collides with, and what felling and the sync log remove — but it wears an invisible copy of its
## mesh, so collision and raycasts behave exactly as before. `PlantField` draws the real mesh
## (`plant_meshes`) standing on the ground's actual surface.
func _vegetation_model(id: int) -> VoxelBlockyModel:
	var material := _material_for(id)
	var mesh := Vegetation.mesh(id, material)
	if mesh == null or mesh.get_surface_count() == 0:
		return null
	plant_meshes[id] = mesh
	var model := VoxelBlockyModelMesh.new()
	model.color = VoxelBlockCatalog.color_of(id)
	# A trunk or a crop never fills its cell, so a neighbour's face shows through the gap and
	# must not be culled away; leaves are see-through for the same reason.
	model.culls_neighbors = false
	model.set_mesh(_hidden_copy(mesh))
	_apply_collider(model, id)
	return model

## The same geometry with every surface wearing the hidden material.
func _hidden_copy(mesh: ArrayMesh) -> ArrayMesh:
	if _hidden_material == null:
		_hidden_material = ShaderMaterial.new()
		_hidden_material.shader = HiddenShader
	var copy := mesh.duplicate() as ArrayMesh
	for surface in copy.get_surface_count():
		copy.surface_set_material(surface, _hidden_material)
	return copy

## Per-side atlas tiles. Grass is the case that needs three different ones: a grass top, a
## fringed side, and plain dirt underneath.
func _assign_tiles(model: VoxelBlockyModelCube, id: int) -> void:
	var atlas := Tiles.atlas_size()
	model.set_atlas_size_in_tiles(atlas)
	model.set_tile(VoxelBlockyModel.SIDE_POSITIVE_Y, Tiles.tile_of(id, "top"))
	model.set_tile(VoxelBlockyModel.SIDE_NEGATIVE_Y, Tiles.tile_of(id, "bottom"))
	for side in [VoxelBlockyModel.SIDE_POSITIVE_X, VoxelBlockyModel.SIDE_NEGATIVE_X,
			VoxelBlockyModel.SIDE_POSITIVE_Z, VoxelBlockyModel.SIDE_NEGATIVE_Z]:
		model.set_tile(side, Tiles.tile_of(id, "side"))

func _material_for(id: int) -> Material:
	return translucent_material if Tiles.is_translucent(id) else opaque_material

## Collider contract with `VoxelSurface.GROUND_IDS`.
##
## A cube contributes a collision box by default, so anything that is drawn but never stood
## on has to lose its collider here, or the world gets two answers about where the ground
## is: the reader skips the block and reports the soil underneath, while physics still stops
## the player on top of it. Water is the loudest case — without this the sea surface is a
## floor and a player walks on the lake — and crops are the quiet one, turning level ground
## into a metre-high checkerboard `height_at()` never reports.
##
## Slabs are the exception in the other direction: a slab *is* ground, and its collider
## should stop at the slab's top rather than the cell's, which is why the cube's own height
## is used instead of a full box.
##
## Every surface loses its collider, not just the first: a modelled plant is split into up to
## two colour surfaces (`VoxelBlockVegetation._assemble`), and disabling only surface 0 left the
## second one solid, so a body still bumped into wheat, tufts and bushes. The collision mask is
## left alone on purpose: voxel raycasts filter on it, and the crosshair still has to land on a
## plant to cut it.
func _apply_collider(model: VoxelBlockyModel, id: int) -> void:
	if VoxelBlockCatalog.is_passable(id):
		for surface in MESH_SURFACES:
			model.set_mesh_collision_enabled(surface, false)
		if model is VoxelBlockyModelCube:
			(model as VoxelBlockyModelCube).set_collision_aabbs([])

## `true` when every catalog id has a model, the air slot is empty, and every model carries a
## material. The material check is not cosmetic: a model with no override bakes with no
## indexed material and the block silently produces no mesh at all.
static func validate(library: VoxelBlockyLibrary) -> String:
	var models := library.get_models()
	if models.size() < VoxelBlockCatalog.MAX_ID + 1:
		return "方块库模型不足：需要 %d，实际 %d" % [VoxelBlockCatalog.MAX_ID + 1, models.size()]
	if not models[VoxelBlockCatalog.AIR] is VoxelBlockyModelEmpty:
		return "方块库第 0 号必须是空气模型"
	for id in range(1, VoxelBlockCatalog.MAX_ID + 1):
		var model: VoxelBlockyModel = models[id]
		if model == null:
			return "方块库缺少 id %d 的模型" % id
		# A cube carries its material as a model override; a mesh model carries it as the
		# material of its own surfaces. Checking only `get_material_override(0)` failed every
		# shaped id for a reason that was not a defect (measured), so both paths are asked.
		if model is VoxelBlockyModelFluid:
			var fluid := (model as VoxelBlockyModelFluid).fluid
			if fluid == null or fluid.material == null:
				return "水 id %d 没有流体或流体材质：水会画不出来" % id
		elif model is VoxelBlockyModelMesh:
			var shaped := model as VoxelBlockyModelMesh
			var mesh := shaped.get_mesh()
			if mesh == null or mesh.get_surface_count() == 0:
				return "方块 id %d 的网格模型没有网格" % id
			for surface in mesh.get_surface_count():
				if mesh.surface_get_material(surface) == null:
					return "方块 id %d 的网格表面 %d 没有材质：整个方块会画不出来" % [id, surface]
		elif model.get_material_override(0) == null:
			return "方块 id %d 没有材质：整个方块会画不出来" % id
	if library.get_materials().is_empty():
		return "方块库没有索引材质：build_mesh 会返回空网格"
	return ""

## Opaque blocky material with the atlas multiplied by the catalog colour.
##
## `vertex_color_use_as_albedo` is what lets one atlas serve 31 blocks: the atlas carries
## detail near white, the vertex colour carries hue. Without the texture the same material
## still renders, as flat catalog colour.
func _create_material(alpha: float, translucent: bool) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	# Per-vertex shading is the correct mode for a mesh whose vertex colours are the palette;
	# the default per-pixel mode interpolates them across a face, which reads as a gradient on
	# a 1 m block that should be one flat colour.
	material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	# Blocky meshes cannot be relied on to wind consistently around non-culling models.
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.roughness = 0.95
	material.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	if translucent:
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.albedo_color = Color(1, 1, 1, alpha)
		# A translucent surface that casts an opaque shadow reads as solid from outside.
		material.disable_receive_shadows = false
	return material
