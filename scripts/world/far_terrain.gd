extends MeshInstance3D
## Terrain the player can see but never reach: the block beyond the voxel draw radius, and a
## ring of real elevation around the block (`surroundings` in the world payload).
##
## Display only. No collider, no navigation, no voxel data: a body is held inside the block by
## `BlockActor`, so nothing ever stands on this surface. Client only, loaded by path, because
## the dedicated server's staged script set has no reason to carry it.
##
## One grid covers both parts. The ring keeps the block's own node spacing and puts the block's
## node (0, 0) at its node `margin_nodes`, so inside the block the heights come from the locked
## snapshot through `WorldSamples` — the same numbers the voxel generator reads — and the ring
## only supplies the nodes past the edge. Without a ring (a bundled payload, a server that could
## not build one) the grid is just the block's and the world ends at its edge as before.

const SHADER := preload("res://scripts/world/far_terrain.gdshader")
const VERSION := "surroundings-v1"
## Voxels are guaranteed drawn to about 144 m around the streaming centre (one LOD level; see
## `VoxelWorldNode.MAX_VIEW_BLOCKS`). Cutting the far surface away a little inside that leaves
## an overlap band where the far surface is below the voxels instead of a gap of sky.
const INNER_RADIUS := 112.0
## Metres the surface is drawn below the source ground. The voxel ground is smooth now and
## stands at the source height itself (`VoxelWorldGenerator.column_height`), or higher on a
## bank; sinking by a whole metre keeps the triangle-versus-bilinear difference between the two
## from poking through in the overlap band.
const SINK := 1.0
## Largest ring accepted, in nodes per side. A 2 km ring around a 257-node block is about 365.
const MAX_SIDE := 1025
## WorldCover class -> colour, in the same terms as `VoxelBlockCatalog` colours so the hand-over
## at the draw radius reads as one surface. The voxel material uses those colours as vertex
## colours *without* sRGB decoding and multiplies them by a near-white greyscale atlas, so the far
## shader does the same: these values go to albedo as they are, times `ATLAS_MEAN`. Every class
## stands on dirt with plants on it, so each entry is `DIRT` shifted towards what grows there.
## Class 0 is "not known": plain dirt. Water is darker than `WATER`: the voxel water is drawn by
## its own translucent shader over a dark bed, and the far surface has neither.
const COLOURS := {
	0: Color(0.38, 0.27, 0.18), 10: Color(0.24, 0.33, 0.17), 20: Color(0.31, 0.31, 0.18),
	30: Color(0.32, 0.35, 0.19), 40: Color(0.46, 0.41, 0.22), 50: Color(0.40, 0.31, 0.22),
	60: Color(0.46, 0.37, 0.25), 70: Color(0.88, 0.90, 0.93), 80: Color(0.10, 0.24, 0.40),
	90: Color(0.26, 0.33, 0.24), 95: Color(0.20, 0.31, 0.20), 100: Color(0.36, 0.38, 0.26),
}
## Linear mean of the dirt atlas tile (`assets/art/voxel/block_atlas.png`, slot 1): what the
## atlas texture multiplies a voxel face's colour by on average.
const ATLAS_MEAN := 0.76
const WATER := 80

## `() -> Vector3`, the voxel streaming centre. Polled each frame so the cut-away disc follows
## exactly what the voxel world draws, not the camera that may be panned away from it.
var centre: Callable
var extent := Vector2.ZERO
## Why the ring was not used, for a run log; empty when it was.
var ring_issue := ""
var _task := -1
var _arrays: Array = []
var _material: ShaderMaterial

## Start building on a worker. Safe to call once; the mesh appears when the arrays are ready.
func start(samples: WorldSamples, ring: Dictionary) -> void:
	extent = samples.extent_m
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_material = ShaderMaterial.new()
	_material.shader = SHADER
	_material.set_shader_parameter("extent", extent)
	_material.set_shader_parameter("inner_radius", INNER_RADIUS)
	_material.set_shader_parameter("atlas_mean", ATLAS_MEAN)
	material_override = _material
	ring_issue = check(samples, ring)
	var used := ring if ring_issue.is_empty() else {}
	_task = WorkerThreadPool.add_task(func() -> void: _arrays = build(samples, used),
		false, "far terrain")

func _process(_delta: float) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		var built := ArrayMesh.new()
		built.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays)
		mesh = built
		_arrays = []
	if _material != null and centre.is_valid():
		_material.set_shader_parameter("focus", centre.call())

func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1

## Why `ring` cannot be laid over this block, or "" when it can. Checked before building so a
## stale or truncated ring costs the view past the edge and nothing else.
static func check(samples: WorldSamples, ring: Dictionary) -> String:
	if ring.is_empty():
		return "no ring"
	if ring.get("version") != VERSION:
		return "ring version %s" % str(ring.get("version"))
	if ring.get("block_id") != samples.block_id:
		return "ring for another block"
	if ring.get("layout") != "north_to_south_row_major_nodes":
		return "ring layout"
	var grid := samples.height_grid()
	var margin: Variant = ring.get("margin_nodes")
	if not margin is Array or margin.size() != 2:
		return "ring margin"
	var kx := int(margin[0])
	var kz := int(margin[1])
	var width := int(ring.get("width", 0))
	var rows := int(ring.get("height", 0))
	if kx < 0 or kz < 0 or width != grid.x + 2 * kx or rows != grid.y + 2 * kz or width > MAX_SIDE or rows > MAX_SIDE:
		return "ring does not frame the block grid"
	var heights: Variant = ring.get("values_m")
	var classes: Variant = ring.get("classes")
	if not heights is Array or not classes is Array or heights.size() != width * rows or classes.size() != width * rows:
		return "ring size"
	for value in heights:
		if not (value is float or value is int) or not is_finite(float(value)):
			return "ring height"
	return ""

## Vertex, normal, colour and index arrays for the whole grid. Pure: reads `samples` (sealed, so
## safe off the main thread) and `ring`, which must already have passed `check()` or be empty.
static func build(samples: WorldSamples, ring: Dictionary) -> Array:
	var grid := samples.height_grid()
	var kx := 0
	var kz := 0
	if not ring.is_empty():
		kx = int(ring.margin_nodes[0])
		kz = int(ring.margin_nodes[1])
	var width := grid.x + 2 * kx
	var rows := grid.y + 2 * kz
	var step := Vector2(samples.extent_m.x / float(grid.x - 1), samples.extent_m.y / float(grid.y - 1))
	var count := width * rows
	var vertices := PackedVector3Array()
	vertices.resize(count)
	var colours := PackedColorArray()
	colours.resize(count)
	for j in rows:
		for i in width:
			var bi := i - kx
			var bj := j - kz
			var x := float(bi) * step.x
			var z := float(bj) * step.y
			var height: float
			var kind: int
			if bi >= 0 and bj >= 0 and bi < grid.x and bj < grid.y:
				# The block's own ground, water drawn at its surface, as the voxel world has it.
				var column := samples.water_column_at(x, z)
				if column.x < 0.0:
					height = column.y
					kind = WATER
				else:
					height = column.z
					kind = samples.class_at(x, z)
			else:
				height = float(ring.values_m[j * width + i])
				kind = int(ring.classes[j * width + i])
			vertices[j * width + i] = Vector3(x, height - SINK, z)
			colours[j * width + i] = COLOURS.get(kind, COLOURS[0])
	var normals := PackedVector3Array()
	normals.resize(count)
	for j in rows:
		for i in width:
			var east := vertices[j * width + mini(i + 1, width - 1)]
			var west := vertices[j * width + maxi(i - 1, 0)]
			var south := vertices[mini(j + 1, rows - 1) * width + i]
			var north := vertices[maxi(j - 1, 0) * width + i]
			normals[j * width + i] = (south - north).cross(east - west).normalized()
	var indices := PackedInt32Array()
	indices.resize((width - 1) * (rows - 1) * 6)
	var at := 0
	for j in rows - 1:
		for i in width - 1:
			var a := j * width + i
			var b := a + 1
			var c := a + width
			var d := c + 1
			# Clockwise seen from above (+Y), which is Godot's front face.
			indices[at] = a
			indices[at + 1] = b
			indices[at + 2] = c
			indices[at + 3] = b
			indices[at + 4] = d
			indices[at + 5] = c
			at += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colours
	arrays[Mesh.ARRAY_INDEX] = indices
	return arrays
