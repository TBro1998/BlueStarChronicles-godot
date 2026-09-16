extends SceneTree
## Internal data API smoke test. Uses BSC_WORLD_TOKEN and BSC_WORLD_URL.
## Add -- --longitude 121.4737 --latitude 31.2304 to submit an online acquisition.
const Client = preload("res://scripts/world/world_data_client.gd")
const Samples = preload("res://scripts/world/world_samples.gd")
const Generator = preload("res://scripts/world/geographic_voxel_generator.gd")

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var client := Client.new()
	root.add_child(client)
	var args := OS.get_cmdline_user_args()
	var lon := ""
	var lat := ""
	for i in range(args.size() - 1):
		if args[i] == "--longitude": lon = args[i + 1]
		if args[i] == "--latitude": lat = args[i + 1]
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
	# Acquisition is asynchronous and may take minutes. This harness has its own wait budget.
	for attempt in 900:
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
			print("Loaded revision ", samples.revision, " extent(m)=", samples.extent_m)
			if not samples.generation_issues.is_empty():
				print("Data loaded; playable generation blocked: ", samples.generation_issues)
			else:
				var generator := Generator.new()
				generator.configure(samples)
				var buffer := VoxelBuffer.new()
				buffer.create(16, 16, 16)
				var base := floori(samples.height_at(0, 0)) - 8
				generator._generate_block(buffer, Vector3i(0, base, 0), 0)
				print("Generated geographic voxel sample; no gameplay admission issued")
			quit(0)
			return
		if state in ["failed", "deferred"]:
			push_error(str(status.data))
			quit(1)
			return
		await create_timer(2.0).timeout
	push_error("Client wait budget exhausted; server task is retained")
	quit(1)
