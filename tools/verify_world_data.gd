extends SceneTree
## Headless integration test of the actual Voxel Tools generator, without external APIs.
const Samples = preload("res://scripts/world/world_samples.gd")
const Generator = preload("res://scripts/world/geographic_voxel_generator.gd")
const Client = preload("res://scripts/world/world_data_client.gd")
const WaterGenerator = preload("res://scripts/world/geographic_water_generator.gd")
var failures := 0

func check(condition: bool, label: String) -> void:
	if condition:
		print("[ OK ] ", label)
	else:
		failures += 1
		push_error(label)

func _initialize() -> void:
	var envelope := {"revision": "a".repeat(64), "snapshot": {
		"schema_version": 1, "block_id": "grid-v1/3600/1800", "bbox": [0.0, 0.0, 0.05, 0.05],
		"terrain": {"width": 2, "height": 2, "layout": "north_to_south_row_major_nodes", "values_m": [10.0, 20.0, 30.0, 40.0]},
		"landcover": {"width": 2, "height": 2, "layout": "north_to_south_row_major_cells", "classes": [10, 50, 30, 60]},
		"generation_issues": []}}
	var samples := Samples.new()
	check(samples.configure(envelope) == OK, "Load validated geographic samples")
	check(is_equal_approx(samples.height_at(samples.extent_m.x / 2, samples.extent_m.y / 2), 25.0), "Height interpolation")
	check(samples.class_at(samples.extent_m.x, samples.extent_m.y) == 60, "Categorical nearest sampling")
	check(samples.configure(envelope) == ERR_ALREADY_IN_USE, "Reject mutation after configuration")
	var bad := envelope.duplicate(true)
	bad.snapshot.landcover.classes[0] = 0
	check(Samples.new().configure(bad) == ERR_INVALID_DATA, "NoData is not ocean")
	var wet := envelope.duplicate(true)
	wet.snapshot.generation_issues = ["water_solver_not_implemented"]
	var water := Samples.new()
	water.configure(wet)
	check(Generator.new().configure(water) == ERR_UNAVAILABLE, "Unsolved water blocks cannot generate")
	var generator := Generator.new()
	check(generator.configure(samples) == OK, "Configure voxel generator")
	var buffer := VoxelBuffer.new()
	buffer.create(4, 4, 4)
	generator._generate_block(buffer, Vector3i(0, 8, 0), 0)
	check(buffer.get_voxel_f(0, 0, 0, VoxelBuffer.CHANNEL_SDF) < 0.0, "Below surface is solid")
	check(buffer.get_voxel_f(0, 3, 0, VoxelBuffer.CHANNEL_SDF) > 0.0, "Above surface is air")
	check(buffer.get_voxel(0, 0, 0, VoxelBuffer.CHANNEL_DATA5) == 10, "Landcover preserved in data channel")
	check(buffer.get_voxel_f(0, 0, 0, VoxelBuffer.CHANNEL_DATA6) > 0, "Dry terrain has no liquid")
	var lake_base := wet.duplicate(true)
	lake_base.snapshot.bbox = [0.0, 0.0, 0.0001, 0.0001]
	lake_base.snapshot.terrain.values_m = [10.0, 10.0, 10.0, 10.0]
	var lake_samples := Samples.new()
	check(lake_samples.configure(lake_base) == OK, "Load lake base without altering raw terrain")
	var solution := {"revision": "b".repeat(64), "solution": {
		"solver_version": "inland-water-v1", "base_revision": "a".repeat(64),
		"block_id": lake_samples.block_id, "ready": true, "issues": [],
		"grid": {"width": 3, "height": 3, "layout": "north_to_south_row_major_nodes",
			"signed_distance_m": [-10.0,-10.0,-10.0,-10.0,-10.0,-10.0,-10.0,-10.0,-10.0],
			"surface_m": [10.0,10.0,10.0,10.0,10.0,10.0,10.0,10.0,10.0],
			"depth_m": [2.0,2.0,2.0,2.0,2.0,2.0,2.0,2.0,2.0]}}}
	var wrong := solution.duplicate(true)
	wrong.solution.base_revision = "c".repeat(64)
	check(lake_samples.configure_water(wrong) == ERR_INVALID_DATA, "Reject water for another base revision")
	var unresolved := solution.duplicate(true)
	unresolved.solution.ready = false
	unresolved.solution.issues = [{"code": "water_neighborhood_required"}]
	check(lake_samples.configure_water(unresolved) == ERR_UNAVAILABLE, "Reject unresolved derived water")
	var malformed := solution.duplicate(true)
	malformed.solution.grid.depth_m[0] = -1.0
	check(lake_samples.configure_water(malformed) == ERR_INVALID_DATA, "Reject invalid water depth")
	check(lake_samples.configure_water(solution) == OK, "Apply explicit solved water revision")
	check(is_equal_approx(lake_samples.height_at(5, 5), 10.0) and is_equal_approx(lake_samples.ground_at(5, 5), 8.0), "Carve procedural bed while preserving original elevation")
	var lake_generator := Generator.new()
	check(lake_generator.configure(lake_samples) == OK, "Configure resolved lake generator")
	check(lake_samples.configure_water(solution) == ERR_ALREADY_IN_USE, "Seal water samples before worker use")
	var lake_buffer := VoxelBuffer.new()
	lake_buffer.create(4, 4, 4)
	lake_generator._generate_block(lake_buffer, Vector3i(4, 7, 4), 0)
	check(lake_buffer.get_voxel_f(1, 2, 1, VoxelBuffer.CHANNEL_SDF) > 0.0, "Water volume is not solid terrain")
	check(lake_buffer.get_voxel_f(1, 2, 1, VoxelBuffer.CHANNEL_DATA6) < 0.0, "Separate liquid SDF fills below level and above bed")
	check(lake_samples.water_sdf_at(5, 11, 5) > 0.0 and lake_samples.water_sdf_at(5, 7, 5) > 0.0, "No water above surface or below bed")
	var water_generator := WaterGenerator.new()
	check(water_generator.configure(lake_samples) == OK, "Configure separate water surface generator")
	var surface_buffer := VoxelBuffer.new()
	surface_buffer.create(4, 4, 4)
	water_generator._generate_block(surface_buffer, Vector3i(4, 7, 4), 0)
	check(surface_buffer.get_voxel_f(1, 2, 1, VoxelBuffer.CHANNEL_SDF) < 0.0, "Liquid can be meshed separately from solid terrain")
	check(WaterGenerator.new().configure(water) == ERR_UNAVAILABLE, "Unresolved inputs cannot produce liquid mesh")
	var client := Client.new()
	check(client._valid_id("grid-v1/3600/1800") and not client._valid_id("../../secret"), "Client path validation")
	client.free()
	print("World data checks: ", failures, " failures")
	quit(0 if failures == 0 else 1)
