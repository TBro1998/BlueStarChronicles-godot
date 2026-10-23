class_name VoxelBlockShapes
extends RefCounted
## Procedural meshes for the block ids whose shape is not a full cube: stairs and ramps.
##
## The point of these is that nothing else in the world model had to change. A stair is still
## one metre, one voxel id, one `YIELD` entry, one line in `resources.dug` and one entry in
## the Go mirror — only its *geometry* is different. That is what makes shaped blocks
## affordable here: the alternative, a smaller voxel size, would multiply the server ledger,
## the sync log and the navigation grid by 8x for the same visual freedom.
##
## ## Collision is a box list, not the mesh
##
## A ramp made of triangles makes a capsule catch on the seam between two ramps and slide
## down a stair's riser instead of climbing it. So `build()` returns collision as plain
## axis-aligned boxes: a step is one box per tread, a ramp is approximated by three boxes
## rising along its run. Godot's box mover resolves those the way it resolves any block, and
## `VoxelSurface` keeps reporting the same column top it would for a cube.
##
## ## UVs come from the atlas
##
## Each face is unwrapped across the whole tile (0..1) rather than a sub-rectangle, so the
## same near-white detail textures that serve a cube serve a stair. Tile *choice* is still
## per block id through `VoxelBlockTiles`; the library assigns the material and colour.

## Shape names, as stored in the catalog. A block whose shape is `CUBE` never reaches this
## file: the library builds a cube model for it.
const CUBE := "cube"
const SLAB := "slab"
const STAIR := "stair"
const RAMP := "ramp"
const RAIL := "rail"
const RIDGE := "ridge"
const FRAME := "frame"

## Step height of the collision approximation for a ramp, in metres. Three boxes gives a
## climbable slope over one metre without a capsule catching on the seam between them.
const RAMP_STEPS := 3

## Everything `build()` hands back.
class Shape:
	extends RefCounted
	var mesh: ArrayMesh
	## The material the block should wear. `VoxelBlockyModelMesh` reads its material slots off
	## the **mesh**, not off the model: a shaped block whose mesh surfaces carry no material
	## bakes a null entry into the library's indexed material table (measured — every shaped id
	## produced `mats=2 nulls=1`, and the mesher then emitted a surface pointing at null, which
	## draws as nothing). Assigning it on the mesh is the fix; `set_material_override` on the
	## model does not do it for a mesh model.
	var material: Material
	## Boxes the physics engine resolves. `set_collision_aabbs()` takes `AABB` entries and
	## rejects anything else with "Unable to convert array index 0 from Vector3 to AABB"
	## (measured), so the type here is part of the contract, not a convenience.
	var collision: Array[AABB] = []

## Mesh plus collision boxes for one shape name. `id` only selects the detail scale, so two
## different stair materials can look different without a second shape.
static func build(shape: String, id: int, material: Material = null) -> Shape:
	var built := _by_name(shape, id)
	if material != null and built.mesh != null:
		for surface in built.mesh.get_surface_count():
			built.mesh.surface_set_material(surface, material)
	built.material = material
	return built

static func _by_name(shape: String, id: int) -> Shape:
	match shape:
		STAIR: return _stair()
		RAMP: return _ramp()
		RAIL: return _rail()
		RIDGE: return _ridge()
		FRAME: return _frame()
	push_error("VoxelBlockShapes: 未知形状 %s（方块 id %d），退回整格立方体" % [shape, id])
	return _full()

## Solid 1 m cube. Only reached as a fallback, and kept so a typo in the catalog cannot make
## a block disappear from the world.
static func _full() -> Shape:
	var shape := Shape.new()
	var builder := _Builder.new()
	builder.box(Vector3.ZERO, Vector3.ONE)
	shape.mesh = builder.finish()
	shape.collision = [AABB(Vector3.ZERO, Vector3.ONE)]
	return shape

## Stair: the lower half of the cell, with the back half raised to the full metre. The tread
## faces `+Z`, which is the direction `VoxelBlockShapes` treats as "behind" so a player
## walking towards -Z climbs it.
##
## Built from two boxes rather than six triangles so the UVs stay square on every face and
## the collision is exactly the two boxes.
static func _stair() -> Shape:
	var shape := Shape.new()
	var builder := _Builder.new()
	builder.box(Vector3(0, 0, 0), Vector3(1, 0.5, 1))
	builder.box(Vector3(0, 0.5, 0.5), Vector3(1, 1.0, 1))
	shape.mesh = builder.finish()
	shape.collision = [AABB(Vector3(0, 0, 0), Vector3(1, 0.5, 1)),
		AABB(Vector3(0, 0.5, 0.5), Vector3(1, 0.5, 0.5))]
	return shape

## Ramp: a wedge rising from -Z (low) to +Z (high). The mesh is a six-vertex prism; the
## collision is `RAMP_STEPS` boxes of increasing height, so the physics engine sees a
## staircase of boxes rather than a slope it has no support for in a voxel collider.
static func _ramp() -> Shape:
	var shape := Shape.new()
	# Cross-section in the ZY plane: (z, y) = (0, 0), (1, 0), (1, 1) — flush with the floor at
	# -Z and full height at +Z, the same direction the stair's tread faces.
	var x0 := 0.0
	var x1 := 1.0
	var corners := [
		Vector3(x0, 0, 0), Vector3(x1, 0, 0), Vector3(x1, 0, 1), Vector3(x0, 0, 1),
		Vector3(x0, 1, 1), Vector3(x1, 1, 1),
	]
	var builder := _Builder.new()
	# Bottom face.
	builder.quad(corners[0], corners[1], corners[2], corners[3], Vector3.DOWN)
	# Back face (the tall end).
	builder.quad(corners[3], corners[2], corners[5], corners[4], Vector3.UP)
	# Slope.
	builder.quad(corners[0], corners[4], corners[5], corners[1],
		Vector3(0, 0.7071, -0.7071))
	# Two triangular sides.
	builder.triangle(corners[0], corners[3], corners[4], Vector3.LEFT)
	builder.triangle(corners[1], corners[5], corners[2], Vector3.RIGHT)
	shape.mesh = builder.finish()
	# Rising boxes from the low end (z = 0) to the high end (z = 1). Each box spans the whole
	# width and its own slice of the run, so a capsule walking up meets a staircase of boxes
	# that never has a gap.
	for step in RAMP_STEPS:
		var z_low := float(step) / float(RAMP_STEPS)
		var z_high := float(step + 1) / float(RAMP_STEPS)
		var height := z_high
		shape.collision.append(AABB(Vector3(0, 0, z_low), Vector3(1, height, z_high - z_low)))
	return shape

## Rail: a fence post with two crossbars. Draws as an open lattice, so it does not cull
## neighbours.
static func _rail() -> Shape:
	var shape := Shape.new()
	var builder := _Builder.new()
	builder.box(Vector3(0.06, 0, 0.06), Vector3(0.16, 1.0, 0.16))
	builder.box(Vector3(0.9, 0, 0.06), Vector3(1.0, 1.0, 0.16))
	builder.box(Vector3(0.06, 0.72, 0.06), Vector3(1.0, 0.82, 0.16))
	builder.box(Vector3(0.06, 0.34, 0.06), Vector3(1.0, 0.44, 0.16))
	shape.mesh = builder.finish()
	# Only the two posts stop a body; the bars are thin enough to walk past, and a solid row
	# of rails would wall off a rooftop that is meant to be walkable.
	shape.collision = [AABB(Vector3(0.06, 0, 0.06), Vector3(0.10, 1, 0.10)),
		AABB(Vector3(0.90, 0, 0.06), Vector3(0.10, 1, 0.10))]
	return shape

## Ridge: a roof cap running along X, two sloped faces meeting at the centre. Used to finish
## a wall top so a building silhouette is not a flat line.
static func _ridge() -> Shape:
	var shape := Shape.new()
	var builder := _Builder.new()
	builder.triangle(Vector3(0, 0, 0), Vector3(0, 0.5, 0.5), Vector3(0, 0, 1), Vector3.LEFT)
	builder.triangle(Vector3(1, 0, 0), Vector3(1, 0, 1), Vector3(1, 0.5, 0.5), Vector3.RIGHT)
	builder.quad(Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 0.5, 0.5), Vector3(0, 0.5, 0.5),
		Vector3(0, 0.7071, -0.7071))
	builder.quad(Vector3(0, 0, 1), Vector3(0, 0.5, 0.5), Vector3(1, 0.5, 0.5), Vector3(1, 0, 1),
		Vector3(0, 0.7071, 0.7071))
	shape.mesh = builder.finish()
	# The ridge is roof furniture: it stops nothing, so a player can stand on a roof.
	shape.collision = []
	return shape

## Frame: four posts around an open centre, for a doorway. Collision is the four posts.
static func _frame() -> Shape:
	var shape := Shape.new()
	var builder := _Builder.new()
	builder.box(Vector3(0, 0, 0), Vector3(0.18, 1.0, 0.18))
	builder.box(Vector3(0.82, 0, 0), Vector3(1.0, 1.0, 0.18))
	builder.box(Vector3(0, 0, 0.82), Vector3(0.18, 1.0, 1.0))
	builder.box(Vector3(0.82, 0, 0.82), Vector3(1.0, 1.0, 1.0))
	shape.mesh = builder.finish()
	shape.collision = [AABB(Vector3(0, 0, 0), Vector3(0.18, 1, 0.18)),
		AABB(Vector3(0.82, 0, 0), Vector3(0.18, 1, 0.18)),
		AABB(Vector3(0, 0, 0.82), Vector3(0.18, 1, 0.18)),
		AABB(Vector3(0.82, 0, 0.82), Vector3(0.18, 1, 0.18))]
	return shape

## Accumulates quads and triangles into one ArrayMesh, with UVs unwrapped over each face.
##
## A face's UVs are the whole tile, which is right for these shapes: the tile is a detail
## map, not an image with a specific orientation, so stretching it over a stair's slope reads
## as the same material rather than as a misplaced picture.
class _Builder:
	extends RefCounted
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()

	## Axis-aligned box from `low` to `high`, six quad faces, outward normals.
	func box(low: Vector3, high: Vector3) -> void:
		var p := [
			Vector3(low.x, low.y, low.z), Vector3(high.x, low.y, low.z),
			Vector3(high.x, low.y, high.z), Vector3(low.x, low.y, high.z),
			Vector3(low.x, high.y, low.z), Vector3(high.x, high.y, low.z),
			Vector3(high.x, high.y, high.z), Vector3(low.x, high.y, high.z),
		]
		quad(p[7], p[6], p[5], p[4], Vector3.UP)
		quad(p[0], p[1], p[2], p[3], Vector3.DOWN)
		quad(p[0], p[4], p[5], p[1], Vector3.FORWARD)
		quad(p[2], p[6], p[7], p[3], Vector3.BACK)
		quad(p[3], p[7], p[4], p[0], Vector3.LEFT)
		quad(p[1], p[5], p[6], p[2], Vector3.RIGHT)

	func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3) -> void:
		var base := vertices.size()
		for corner: Vector3 in [a, b, c, d]:
			vertices.append(corner)
			normals.append(normal)
		uvs.append_array(PackedVector2Array([Vector2(0, 1), Vector2(1, 1),
			Vector2(1, 0), Vector2(0, 0)]))
		indices.append_array(PackedInt32Array([base, base + 1, base + 2,
			base, base + 2, base + 3]))

	func triangle(a: Vector3, b: Vector3, c: Vector3, normal: Vector3) -> void:
		var base := vertices.size()
		for corner: Vector3 in [a, b, c]:
			vertices.append(corner)
			normals.append(normal)
		uvs.append_array(PackedVector2Array([Vector2(0, 1), Vector2(1, 1), Vector2(1, 0)]))
		indices.append_array(PackedInt32Array([base, base + 1, base + 2]))

	func finish() -> ArrayMesh:
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		return mesh

