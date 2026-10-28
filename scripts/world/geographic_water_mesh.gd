class_name GeographicWaterMesh
extends RefCounted
## The water plane, drawn so that it agrees with the 1 m voxel world it sits in.
##
## ## What was wrong
##
## Two views were signed off as failures by the 2026-10-20 inspection: `water-57-near` showed a
## stair-stepped halo where a block bank met the water plane, and `shore-return` showed a strip
## of water drawn *below* the terrain. Both came from the same decision: the plane interpolated
## the solved field continuously, so it was not on the metre grid in any way.
##
## - Its **height** was the raw solved level (e.g. 0.169 m), while the generator fills WATER up
##   to a whole metre (`VoxelWorldGenerator.water_top`) whose top face is a metre line. The
##   plane sat up to a metre below the blocks over it — `shore-return` exactly.
## - Its **shoreline** crossed the middle of metre cells, while the terrain's edge can only be on
##   metre lines. Where the two met, the block corner and the polygon edge disagreed by the
##   sub-cell remainder, which is the staircase in `water-57-near`.
##
## ## What this file does now
##
## Heights are quantised to the water's top face (`_snap_height`) for every vertex, and every *shoreline* vertex —
## the ones produced by clipping a triangle against the waterline — is snapped to the nearest
## metre line. Interior grid nodes are left where they are, because they are under water and no
## block edge can meet them; snapping them would move the whole plane without fixing anything.
##
## That distinction is what keeps this cheap. Rebuilding the whole plane per metre cell was tried
## and measured: 132 s for one block, then 13.5 s with the solved grid pruning it, against about
## 2 s for the grid triangles this file has always emitted. The metre rebuild is also unnecessary
## once heights are quantised, since a vertex inside water has no edge to misalign.
##
## `shore_vertices` records which vertices were snapped, so the verification can assert the two
## properties separately: every vertex on a metre height, and every shoreline vertex on a metre
## line.
const VERSION := "water-triangles-v3"

var vertices := PackedVector3Array()
var samples: WorldSamples
var grid_size := Vector2i.ZERO
## The solved field this surface was built from. Kept so a caller can ask the same question this
## file asked without paying `water_column_at()` per node.
var _grid_distances: Array = []
var _grid_surfaces: Array = []
var solver_version := ""

## Indices in `vertices` that came from clipping a triangle against the waterline, and were
## therefore snapped to a metre line. Recorded as indices rather than counted so the verification
## can assert the property on exactly the vertices it applies to — checking every vertex of a
## 190k-vertex mesh for "on a metre line" would fail on the interior nodes, which are deliberately
## left where the solved grid put them because no block edge can meet them.
var shore_indices := PackedInt32Array()

## Distinct shoreline positions in the mesh. Not the same number as `shore_indices.size()`: one
## crossing is shared by every triangle of the fan that touches it, so `shore_indices` records one
## entry per *appended vertex* while this counts unique *positions*. The verification checks both
## against the property each one actually asserts.
var shore_vertices := 0
var _shore_positions: Dictionary = {}

func configure(source: WorldSamples, solution: Dictionary) -> Error:
	if samples != null:
		return ERR_ALREADY_IN_USE
	if not source.generation_issues.is_empty() or source.water_revision.is_empty() or solution.get("base_revision") != source.revision or solution.get("block_id") != source.block_id or not solution.get("ready", false):
		return ERR_INVALID_DATA
	var grid: Dictionary = solution.get("grid", {})
	grid_size = Vector2i(int(grid.get("width", 0)), int(grid.get("height", 0)))
	if grid_size.x < 3 or grid_size.y < 3:
		return ERR_INVALID_DATA
	var distances: Array = grid.get("signed_distance_m", [])
	var surfaces: Array = grid.get("surface_m", [])
	if distances.size() != grid_size.x * grid_size.y or surfaces.size() != distances.size():
		return ERR_INVALID_DATA
	samples = source
	_grid_distances = distances
	_grid_surfaces = surfaces
	solver_version = str(solution.get("solver_version", ""))
	shore_vertices = 0
	shore_indices = PackedInt32Array()
	_shore_positions.clear()
	# Each solved cell becomes two triangles, clipped against the waterline. The clipping is what
	# makes the shoreline follow the field rather than the 15.9 m grid, and the snap in
	# `_append_clipped` is what puts the resulting edge on a block face.
	var step := source.extent_m / Vector2(grid_size - Vector2i.ONE)
	for z in grid_size.y - 1:
		for x in grid_size.x - 1:
			var ids := [z * grid_size.x + x, z * grid_size.x + x + 1,
				(z + 1) * grid_size.x + x + 1, (z + 1) * grid_size.x + x]
			var points: Array[Vector3] = []
			var ds: Array[float] = []
			for id: int in ids:
				var node := Vector2(float(id % grid_size.x) * step.x, float(id / grid_size.x) * step.y)
				points.append(Vector3(node.x, _snap_height(source, node), node.y))
				ds.append(float(distances[id]))
			_append_clipped([points[0], points[1], points[2]], [ds[0], ds[1], ds[2]])
			_append_clipped([points[0], points[2], points[3]], [ds[0], ds[2], ds[3]])
	return OK

## Top face of the highest water voxel at one solved level.
##
## The generator writes WATER for every metre up to `VoxelWorldGenerator.water_top()` of the
## column, so the highest water block occupies `[water_top, water_top+1)` and its top face is
## `water_top + 1`. Asking the generator rather than repeating the rule keeps this plane on the
## voxel water, which is dug into the terrain and so follows it rather than a solved level.
static func _snap_height(source: WorldSamples, node: Vector2) -> float:
	var x := clampi(floori(node.x), 0, int(source.extent_m.x) - 1)
	var z := clampi(floori(node.y), 0, int(source.extent_m.y) - 1)
	return float(VoxelWorldGenerator.water_top(source, x, z) + 1)

## Nearest metre boundary, which is where a block face is.
static func _snap_edge(value: float) -> float:
	return roundf(value)

## Emit one triangle clipped against the waterline field.
##
## The crossing point is where the field says the shore is, so it moves with the coastline rather
## than with the solved grid. Its height keeps the level of the node whose side it is on — a dry
## node's level belongs to whichever water is nearest, so the edge keeps the level of the water it
## actually bounds — and its horizontal position is snapped to a metre line, which is where a
## block face already is.
func _append_clipped(points: Array, distances: Array) -> void:
	var polygon: Array[Vector3] = []
	# Positions that came from a crossing, so the triangle pass below can flag them. Keyed by the
	# snapped position rounded to a tenth of a millimetre: two crossings that land on the same
	# metre line from opposite sides are the same vertex, and `Vector3` keys would compare the
	# interpolated remainder too, letting near-identical crossings through as distinct.
	var crossings: Dictionary = {}
	for index in 3:
		var previous := (index + 2) % 3
		var inside: bool = distances[index] < 0.0
		var was_inside: bool = distances[previous] < 0.0
		if inside != was_inside:
			var t: float = distances[previous] / (distances[previous] - distances[index])
			var crossing: Vector3 = points[previous].lerp(points[index], t)
			# The crossing takes the *lower* of the two levels it interpolates between. Taking the
			# wet side's level made a snapped edge vertex stand up to a metre above the water
			# beside it, because the two solved nodes either side of a shoreline can disagree by
			# that much; the lower one can only ever sit at or under the local water, which is the
			# direction that cannot produce a strip of water floating over the bank.
			# The crossing takes the level of the **wet** node, not the lower of the two. That is
			# the node whose water this edge is the boundary of, so the edge sits at the height of
			# the water it bounds. Taking the lower of the two drew the shoreline up to three
			# metres under the adjacent open water (measured: one sampled vertex at 3.0 m where the
			# generator's top was 6.0 m), which reads as a step down into the bank.
			crossing.y = points[index].y if inside else points[previous].y
			# Snap to the nearest metre line, which is where a block face already is, then clamp
			# into the block. The clamp target is the *floor* of the extent, not the extent: this
			# block is 9516.835 m wide, so clamping to the extent itself rounds a shoreline vertex
			# half a metre past the last metre line and the plane stops being metre-aligned exactly
			# where a player is most likely to stand.
			crossing.x = clampf(_snap_edge(crossing.x), 0.0, floorf(samples.extent_m.x))
			crossing.z = clampf(_snap_edge(crossing.z), 0.0, floorf(samples.extent_m.y))
			# The water follows the terrain now, so the two nodes either side of a shoreline can
			# stand a metre apart; the edge takes the lower of its own column's water top and the
			# wet node's, so it never stands over the water the generator wrote beside it.
			crossing.y = minf(crossing.y, _snap_height(samples, Vector2(crossing.x, crossing.z)))
			var key := _key(crossing)
			crossings[key] = true
			if not _shore_positions.has(key):
				_shore_positions[key] = true
				shore_vertices += 1
			polygon.append(crossing)
		if inside:
			polygon.append(points[index])
	for index in range(1, polygon.size() - 1):
		for corner: Vector3 in [polygon[0], polygon[index], polygon[index + 1]]:
			if crossings.has(_key(corner)):
				shore_indices.append(vertices.size())
			vertices.append(corner)

## Snap-tolerant key for one vertex position. A tenth of a millimetre is far below anything that
## matters on a 1 m block and far above the rounding noise of a lerp between two solved levels.
static func _key(position: Vector3) -> String:
	return "%d:%d:%d" % [roundi(position.x * 10000.0), roundi(position.z * 10000.0),
		roundi(position.y * 10000.0)]

func create_instance() -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = "WaterSurface"
	if vertices.is_empty():
		return instance
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	var normals := PackedVector3Array()
	normals.resize(vertices.size())
	normals.fill(Vector3.UP)
	arrays[Mesh.ARRAY_NORMAL] = normals
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("387e97")
	material.roughness = 0.28
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return instance

func contains(point: Vector3) -> bool:
	if samples == null or point.x < 0 or point.z < 0 or point.x > samples.extent_m.x or point.z > samples.extent_m.y:
		return false
	var cell := Vector2(point.x / samples.extent_m.x * (grid_size.x - 1), point.z / samples.extent_m.y * (grid_size.y - 1))
	var origin := Vector2(floorf(cell.x), floorf(cell.y))
	var uv := cell - origin
	var step := samples.extent_m / Vector2(grid_size - Vector2i.ONE)
	var a := samples.water_column_at(origin.x * step.x, origin.y * step.y).x
	var c := samples.water_column_at((origin.x + 1) * step.x, (origin.y + 1) * step.y).x
	var value: float
	if uv.x >= uv.y:
		var b := samples.water_column_at((origin.x + 1) * step.x, origin.y * step.y).x
		value = a * (1.0 - uv.x) + b * (uv.x - uv.y) + c * uv.y
	else:
		var d := samples.water_column_at(origin.x * step.x, (origin.y + 1) * step.y).x
		value = a * (1.0 - uv.y) + d * (uv.y - uv.x) + c * uv.x
	return value < 0.0
