extends GutTest
## The far terrain lays the block's own height grid and the payload's ring over each other
## without resampling, rejects a ring that does not frame the block, and is display only.

const FarTerrain = preload("res://scripts/world/far_terrain.gd")

var samples: WorldSamples

## 3 x 3 nodes, rising one metre per node from north-west to south-east.
func before_each() -> void:
	samples = WorldSamples.new()
	var envelope := {"revision": "c".repeat(64), "snapshot": {"schema_version": 1, "block_id": "far",
		"bbox": [0, 0, 0.002, 0.002], "terrain": {"layout": "north_to_south_row_major_nodes",
		"width": 3, "height": 3, "values_m": [1, 2, 3, 4, 5, 6, 7, 8, 9]}, "landcover": {
		"layout": "north_to_south_row_major_cells", "width": 1, "height": 1, "classes": [30]}}}
	assert_eq(samples.configure(envelope), OK)

## One node of margin on each side: 5 x 5, heights 100.. and water everywhere outside.
func ring(changes := {}) -> Dictionary:
	var heights := []
	var classes := []
	for index in 25:
		heights.append(100.0 + index)
		classes.append(80)
	var value := {"version": FarTerrain.VERSION, "block_id": "far", "margin_nodes": [1, 1],
		"width": 5, "height": 5, "layout": "north_to_south_row_major_nodes",
		"values_m": heights, "classes": classes}
	value.merge(changes, true)
	return value

func test_ring_that_frames_the_block_is_accepted() -> void:
	assert_eq(FarTerrain.check(samples, ring()), "")

func test_ring_that_does_not_frame_the_block_is_rejected() -> void:
	assert_ne(FarTerrain.check(samples, {}), "")
	assert_ne(FarTerrain.check(samples, ring({"block_id": "elsewhere"})), "", "another block's ring")
	assert_ne(FarTerrain.check(samples, ring({"version": "surroundings-v0"})), "")
	assert_ne(FarTerrain.check(samples, ring({"margin_nodes": [2, 1]})), "", "margin and size disagree")
	assert_ne(FarTerrain.check(samples, ring({"values_m": [1.0]})), "", "truncated heights")
	var broken := ring()
	broken.values_m[3] = "high"
	assert_ne(FarTerrain.check(samples, broken), "", "a height that is not a number")

func test_block_nodes_come_from_the_snapshot_and_ring_nodes_from_the_ring() -> void:
	var arrays := FarTerrain.build(samples, ring())
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var colours: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	assert_eq(vertices.size(), 25)
	var step := samples.extent_m / 2.0
	# Ring node (1, 1) is the block's north-west node, at the origin and at the block's height.
	assert_almost_eq(vertices[6], Vector3(0.0, 1.0 - FarTerrain.SINK, 0.0), Vector3.ONE * 0.001)
	assert_almost_eq(vertices[18], Vector3(2.0 * step.x, 9.0 - FarTerrain.SINK, 2.0 * step.y), Vector3.ONE * 0.001)
	assert_eq(colours[6], FarTerrain.COLOURS[30], "inside, the block's own land cover")
	# Ring node (0, 0) is one block step north-west of it, at the ring's height.
	assert_almost_eq(vertices[0], Vector3(-step.x, 100.0 - FarTerrain.SINK, -step.y), Vector3.ONE * 0.001)
	assert_eq(colours[0], FarTerrain.COLOURS[80])
	assert_eq((arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size(), 4 * 4 * 6)

func test_without_a_ring_the_grid_is_the_block_alone() -> void:
	var arrays := FarTerrain.build(samples, {})
	assert_eq((arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), 9)

func test_triangles_face_up() -> void:
	var flat := ring()
	flat.values_m.fill(0.0)
	var arrays := FarTerrain.build(samples, flat)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	# Godot's front face is clockwise seen from the camera: from above, a -> b -> c turns clockwise
	# exactly when (b - a) x (c - a) points down.
	var a := vertices[indices[0]]
	assert_lt((vertices[indices[1]] - a).cross(vertices[indices[2]] - a).y, 0.0)
	assert_gt((arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array)[0].y, 0.99)

func test_node_draws_only_and_follows_the_streaming_centre() -> void:
	var far: MeshInstance3D = FarTerrain.new()
	far.centre = func() -> Vector3: return Vector3(7, 0, 9)
	add_child_autofree(far)
	far.start(samples, ring())
	assert_eq(far.ring_issue, "")
	for _attempt in 120:
		await wait_process_frames(1)
		if far.mesh != null: break
	assert_not_null(far.mesh)
	assert_eq(far.get_child_count(), 0, "no collider, no body: nothing can stand on it")
	assert_eq(far.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
	var material := far.material_override as ShaderMaterial
	assert_eq(material.get_shader_parameter("focus"), Vector3(7, 0, 9))
	assert_eq(material.get_shader_parameter("extent"), samples.extent_m)

func test_a_bad_ring_costs_only_the_view_past_the_edge() -> void:
	var far: MeshInstance3D = FarTerrain.new()
	add_child_autofree(far)
	far.start(samples, ring({"block_id": "elsewhere"}))
	assert_ne(far.ring_issue, "")
	for _attempt in 120:
		await wait_process_frames(1)
		if far.mesh != null: break
	assert_eq(far.mesh.surface_get_array_len(0), 9, "the block still gets its far view")
