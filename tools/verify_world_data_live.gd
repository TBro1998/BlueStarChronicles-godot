extends SceneTree
## Internal data API smoke test. Uses BSC_WORLD_TOKEN and BSC_WORLD_URL.
## Add -- --longitude 121.4737 --latitude 31.2304 to submit an online acquisition.
const Client = preload("res://scripts/world/world_data_client.gd")
const Samples = preload("res://scripts/world/world_samples.gd")
const Generator = preload("res://scripts/world/geographic_terrain.gd")

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var client := Client.new()
	root.add_child(client)
	var args := OS.get_cmdline_user_args()
	var lon := ""
	var lat := ""
	var wait_seconds := 1800
	var water_revision := ""
	for i in range(args.size() - 1):
		if args[i] == "--longitude": lon = args[i + 1]
		if args[i] == "--latitude": lat = args[i + 1]
		if args[i] == "--water-revision": water_revision = args[i + 1]
		if args[i] == "--wait-seconds":
			wait_seconds = args[i + 1].to_int() if args[i + 1].is_valid_int() else 0
	if wait_seconds < 1 or wait_seconds > 7200:
		push_error("Wait budget must be between 1 and 7200 seconds")
		quit(1)
		return
	if lon.is_empty() or lat.is_empty():
		var health: Dictionary = await client._request("/health")
		print("World data health: ", health)
		quit(0 if health.get("ok", false) else 1)
		return
	if not lon.is_valid_float() or not lat.is_valid_float():
		push_error("Invalid coordinate arguments")
		quit(1)
		return
	var submitted: Dictionary = await client.request_block(lon.to_float(), lat.to_float())
	if not submitted.get("ok", false):
		push_error(str(submitted))
		quit(1)
		return
	var block_id: String = submitted.data.block_id
	print("Submitted ", block_id)
	var previous_progress := ""
	# This client deadline does not change upstream retry, subdivision or daily budgets.
	var deadline := Time.get_ticks_msec() + wait_seconds * 1000
	while Time.get_ticks_msec() < deadline:
		var status: Dictionary = await client.block_status(block_id)
		if not status.get("ok", false):
			push_error(str(status))
			quit(1)
			return
		var state: String = status.data.state
		var progress := "%s %s %s/%s" % [state, status.data.get("phase", ""),
			status.data.get("completed", 0), status.data.get("total", 0)]
		if progress != previous_progress:
			print("World data: ", progress)
			previous_progress = progress
		if state == "data_ready":
			var response: Dictionary = await client.snapshot(block_id)
			if not response.get("ok", false):
				push_error(str(response))
				quit(1)
				return
			var samples := Samples.new()
			if samples.configure(response.data) != OK:
				push_error("Invalid snapshot samples")
				quit(1)
				return
			var probes: Array[Vector2] = [Vector2.ZERO]
			var water_solution: Dictionary = {}
			print("Loaded revision ", samples.revision, " extent(m)=", samples.extent_m)
			if not water_revision.is_empty():
				var water_response: Dictionary = await client.water_solution(water_revision)
				if not water_response.get("ok", false):
					push_error(str(water_response))
					quit(1)
					return
				var water_error := samples.configure_water(water_response.data)
				if water_response.data.solution.ready:
					if water_error != OK:
						push_error("Invalid derived water inputs")
						quit(1)
						return
					water_solution = water_response.data.solution
					print("Applied water revision ", water_revision)
					var grid: Dictionary = water_response.data.solution.grid
					var seen := {}
					probes.clear()
					for index in grid.body_index.size():
						var body := int(grid.body_index[index])
						if body > 0 and not seen.has(body) and float(grid.signed_distance_m[index]) < 0.0:
							seen[body] = true
							probes.append(Vector2(float(index % int(grid.width)) / (int(grid.width) - 1) * samples.extent_m.x,
								float(index / int(grid.width)) / (int(grid.height) - 1) * samples.extent_m.y))
					if probes.is_empty(): probes.append(Vector2.ZERO)
				elif water_error != ERR_UNAVAILABLE:
					push_error("Unresolved water solution was accepted")
					quit(1)
					return
				else:
					print("Water solution correctly blocked: ", water_response.data.solution.issues)
			var generator := Generator.new()
			var configured := generator.configure(samples)
			if not samples.generation_issues.is_empty():
				if configured != ERR_UNAVAILABLE:
					push_error("Generator accepted unresolved geographic inputs")
					quit(1)
					return
				print("Data loaded; generation correctly refused: ", samples.generation_issues)
			else:
				if configured != OK:
					push_error("Generator configuration failed")
					quit(1)
					return
				for probe in probes:
					if not _verify_grid(samples, generator, probe):
						quit(1)
						return
				if not water_solution.is_empty():
					var surface := GeographicWaterMesh.new()
					if surface.configure(samples, water_solution) != OK or surface.vertices.is_empty():
						push_error("Independent water mesh generation failed")
						quit(1)
						return
					for probe in probes:
						if not surface.contains(Vector3(probe.x, 0, probe.y)):
							push_error("Water mesh misses a locked wet probe")
							quit(1)
							return
				print("Generated and checked ", probes.size(), " geographic heightfield samples; no gameplay admission issued")
			quit(0)
			return
		if state in ["failed", "deferred"]:
			push_error(str(status.data))
			quit(1)
			return
		await create_timer(2.0).timeout
	push_error("Client wait budget exhausted; server task is retained")
	quit(1)

func _verify_grid(samples: Samples, generator: Generator, probe: Vector2) -> bool:
	var x0 := clampi(floori(probe.x / generator.SPACING), 0, generator.size.x - 1)
	var z0 := clampi(floori(probe.y / generator.SPACING), 0, generator.size.y - 1)
	for z in range(z0, mini(z0 + 16, generator.size.y)):
		for x in range(x0, mini(x0 + 16, generator.size.x)):
			if not is_equal_approx(generator.heights[z * generator.size.x + x], samples.ground_at(x * generator.SPACING, z * generator.SPACING)):
				push_error("Height grid differs from source")
				return false
	return true
