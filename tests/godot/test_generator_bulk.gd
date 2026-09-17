class_name TestGeneratorBulk
extends GutTest

func make_samples() -> WorldSamples:
	var samples := WorldSamples.new()
	var result := samples.configure({"revision": "a".repeat(64), "snapshot": {
		"schema_version": 1, "block_id": "grid-v1/3600/1800", "bbox": [0, 0, 0.0003, 0.0003],
		"terrain": {"width": 2, "height": 2, "layout": "north_to_south_row_major_nodes", "values_m": [12, 22, 8, 18]},
		"landcover": {"width": 2, "height": 2, "layout": "north_to_south_row_major_cells", "classes": [10, 50, 30, 60]}, "generation_issues": []}})
	assert_eq(result, OK)
	result = samples.configure_water({"revision": "b".repeat(64), "solution": {
		"base_revision": "a".repeat(64), "block_id": samples.block_id, "solver_version": "game-static-water-v1", "ready": true, "issues": [],
		"grid": {"width": 3, "height": 3, "layout": "north_to_south_row_major_nodes", "signed_distance_m": [10, -3, 10, -4, -8, -4, 10, -3, 10], "surface_m": [14,14,14,14,14,14,14,14,14], "depth_m": [2,2,2,2,2,2,2,2,2]}}})
	assert_eq(result, OK)
	return samples

func reference(samples: WorldSamples, buffer: VoxelBuffer, origin: Vector3i, lod: int, water: bool, surface: bool = false) -> void:
	var size := buffer.get_size()
	var stride := 1 << lod
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_32_BIT)
	if not water:
		buffer.set_channel_depth(VoxelBuffer.CHANNEL_DATA6, VoxelBuffer.DEPTH_32_BIT)
	for z in size.z:
		for x in size.x:
			var column := samples.water_column_at(origin.x + x * stride, origin.z + z * stride)
			var cover := samples.class_at(origin.x + x * stride, origin.z + z * stride)
			for y in size.y:
				var world_y := float(origin.y + y * stride)
				var liquid := maxf(column.x, 0.001) if column.x >= 0 else maxf(column.x, maxf(world_y - column.y, column.z - world_y))
				if water:
					if surface:
						liquid = maxf(column.x, world_y - column.y)
					buffer.set_voxel_f(liquid / stride, x, y, z, VoxelBuffer.CHANNEL_SDF)
				else:
					buffer.set_voxel_f((world_y - column.z) / stride, x, y, z, VoxelBuffer.CHANNEL_SDF)
					buffer.set_voxel(cover, x, y, z, VoxelBuffer.CHANNEL_DATA5)
					buffer.set_voxel_f(liquid / stride, x, y, z, VoxelBuffer.CHANNEL_DATA6)

func test_exact_channels_at_all_lods() -> void:
	var samples := make_samples()
	for mode in ["solid", "water", "surface"]:
		var generator: VoxelGeneratorScript = GeographicVoxelGenerator.new() if mode == "solid" else GeographicWaterGenerator.new()
		if mode == "surface":
			generator.surface_only = true
		assert_eq(generator.configure(samples), OK)
		for lod in 6:
			for origin in [Vector3i(-3, -12, -7), Vector3i(5, 12, 4), Vector3i(40, 80, 50)]:
				var actual := VoxelBuffer.new()
				var expected := VoxelBuffer.new()
				actual.create(7, 9, 5)
				expected.create(7, 9, 5)
				generator._generate_block(actual, origin, lod)
				reference(samples, expected, origin, lod, mode != "solid", mode == "surface")
				for channel in ([VoxelBuffer.CHANNEL_SDF, VoxelBuffer.CHANNEL_DATA5, VoxelBuffer.CHANNEL_DATA6] if mode == "solid" else [VoxelBuffer.CHANNEL_SDF]):
					assert_eq(actual.get_channel_depth(channel), expected.get_channel_depth(channel))
					assert_eq(actual.get_channel_as_byte_array(channel), expected.get_channel_as_byte_array(channel), "%s lod %d channel %d" % [mode, lod, channel])

func test_wider_cover_format_is_preserved() -> void:
	var samples := make_samples()
	var generator := GeographicVoxelGenerator.new()
	assert_eq(generator.configure(samples), OK)
	for depth in [VoxelBuffer.DEPTH_16_BIT, VoxelBuffer.DEPTH_32_BIT, VoxelBuffer.DEPTH_64_BIT]:
		var actual := VoxelBuffer.new()
		var expected := VoxelBuffer.new()
		actual.create(7, 9, 5)
		expected.create(7, 9, 5)
		actual.set_channel_depth(VoxelBuffer.CHANNEL_DATA5, depth)
		expected.set_channel_depth(VoxelBuffer.CHANNEL_DATA5, depth)
		generator._generate_block(actual, Vector3i.ZERO, 2)
		reference(samples, expected, Vector3i.ZERO, 2, false)
		assert_eq(actual.get_channel_depth(VoxelBuffer.CHANNEL_DATA5), depth)
		assert_eq(actual.get_channel_as_byte_array(VoxelBuffer.CHANNEL_DATA5), expected.get_channel_as_byte_array(VoxelBuffer.CHANNEL_DATA5))

func test_generation_benchmark() -> void:
	var samples := make_samples()
	var generator := GeographicVoxelGenerator.new()
	assert_eq(generator.configure(samples), OK)
	var buffer := VoxelBuffer.new()
	buffer.create(18, 18, 18)
	var iterations := 40
	var started := Time.get_ticks_usec()
	for i in iterations:
		reference(samples, buffer, Vector3i(i, 0, i), i % 4, false)
	var reference_us := Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	for i in iterations:
		generator._generate_block(buffer, Vector3i(i, 0, i), i % 4)
	print("GENERATOR_BENCHMARK reference_us=", reference_us, " actual_us=", Time.get_ticks_usec() - started, " blocks=", iterations)
