class_name GeographicWaterMesh
extends RefCounted
## Clip source-grid triangles at the waterline, preserving dry holes.
const VERSION := "water-triangles-v2"
var vertices := PackedVector3Array()
var samples: WorldSamples
var grid_size := Vector2i.ZERO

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
	var clip := PackedFloat32Array(distances)
	# v2 floods every dry node adjacent to water so the edge tucks under the bank
	# rather than stopping at the mapped shoreline.
	if solution.get("solver_version") == "game-static-water-v2":
		for id in clip.size():
			if clip[id] < 0.0:
				continue
			var x := id % grid_size.x
			var z := id / grid_size.x
			var shore := false
			for dz in range(maxi(z - 1, 0), mini(z + 2, grid_size.y)):
				for dx in range(maxi(x - 1, 0), mini(x + 2, grid_size.x)):
					shore = shore or float(distances[dz * grid_size.x + dx]) < 0.0
			if shore:
				clip[id] = 0.0
	for z in grid_size.y - 1:
		for x in grid_size.x - 1:
			var ids := [z * grid_size.x + x, z * grid_size.x + x + 1, (z + 1) * grid_size.x + x + 1, (z + 1) * grid_size.x + x]
			var points: Array[Vector3] = []
			var ds: Array[float] = []
			for id: int in ids:
				points.append(Vector3(float(id % grid_size.x) / (grid_size.x - 1) * source.extent_m.x, float(surfaces[id]), float(id / grid_size.x) / (grid_size.y - 1) * source.extent_m.y))
				ds.append(clip[id])
			_append_clipped([points[0], points[1], points[2]], [ds[0], ds[1], ds[2]])
			_append_clipped([points[0], points[2], points[3]], [ds[0], ds[2], ds[3]])
	return OK

func _append_clipped(points: Array, distances: Array) -> void:
	var polygon: Array[Vector3] = []
	for index in 3:
		var previous := (index + 2) % 3
		var inside: bool = distances[index] < 0.0
		var was_inside: bool = distances[previous] < 0.0
		if inside != was_inside:
			var t: float = distances[previous] / (distances[previous] - distances[index])
			var crossing: Vector3 = points[previous].lerp(points[index], t)
			# A dry node's level belongs to whichever water is nearest; the edge
			# keeps the level of the water it actually bounds.
			crossing.y = points[index].y if inside else points[previous].y
			polygon.append(crossing)
		if inside:
			polygon.append(points[index])
	for index in range(1, polygon.size() - 1):
		vertices.append_array(PackedVector3Array([polygon[0], polygon[index], polygon[index + 1]]))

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
