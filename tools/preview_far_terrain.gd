extends SceneTree
## Visual check of the far terrain: the block past the voxel draw radius and the 2 km ring of
## real elevation around it, from the viewpoints a player actually has — standing at the block
## edge looking out, the same spot looking back in, and from above the edge.
##
## Run with a renderer, not `--headless`, and give it a ring built by the world-data service
## (`server.world_data.rasters.surroundings`) for the bundled Shanghai block:
##   godot --path . --script tools/preview_far_terrain.gd --resolution 1280x720 -- <ring.json>
## Without a ring path it renders the block alone, which is what a payload without one shows.
##
## The block archive is a throwaway directory, so a preview never touches a played world.

const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")

const OUT := "res://.cache/far-terrain/"
## `Blockfar_view`, read at run time: preloading the session at compile time needs its
## autoloads (`NetworkEvents`), which a `--script` run has not registered yet.
var far_view := 4000.0

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	far_view = load("res://scripts/network/block_session.gd").FAR_VIEW_M
	var loaded := BlockTerrain.prepare()
	assert(not loaded.has("error"), str(loaded))
	var samples: WorldSamples = loaded.samples
	var args := OS.get_cmdline_user_args()
	var ring := {}
	if not args.is_empty():
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
		assert(parsed is Dictionary, "ring is not JSON: " + args[0])
		ring = parsed
	var scene := Node3D.new()
	root.add_child(scene)
	var generator: VoxelGeneratorScript = Generator.new()
	assert(generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	assert(stream.configure(Stream.directory_for("preview-far-terrain"), "preview-far-terrain", generator) == OK)
	var terrain: VoxelWorldNode = WorldNode.new()
	assert(terrain.configure(stream, WorldNode.bounds_for(samples), generator) == OK)
	scene.add_child(terrain)
	var far: Node3D = load("res://scripts/world/far_terrain.gd").new()
	far.centre = func() -> Vector3: return terrain.follow_point
	scene.add_child(far)
	var started := Time.get_ticks_msec()
	far.start(samples, ring)
	print("FAR_TERRAIN ring=", "used" if far.ring_issue.is_empty() else far.ring_issue)
	var camera := Camera3D.new()
	camera.fov = 70.0
	camera.near = 0.15
	camera.far = far_view
	scene.add_child(camera)
	camera.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -25, 0)
	sun.light_energy = 1.3
	scene.add_child(sun)
	# The same environment `BlockSession._build_view` builds, fog included.
	var settings := Environment.new()
	settings.background_mode = Environment.BG_COLOR
	settings.background_color = Color("aac9db")
	settings.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	settings.ambient_light_color = Color.WHITE
	settings.ambient_light_energy = 0.65
	settings.fog_enabled = true
	settings.fog_mode = Environment.FOG_MODE_DEPTH
	settings.fog_light_color = settings.background_color
	settings.fog_density = 1.0
	settings.fog_depth_begin = 400.0
	settings.fog_depth_end = far_view * 0.95
	settings.fog_depth_curve = 1.6
	var environment := WorldEnvironment.new()
	environment.environment = settings
	scene.add_child(environment)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	var middle := samples.extent_m.y * 0.5
	var inside := Vector2(samples.extent_m.x * 0.4, middle)
	# name, standing point, look direction (x, z), eye height above the ground
	var views := [
		["edge-out", Vector2(6.0, middle), Vector2(-1.0, 0.0), 1.65],
		["edge-in", Vector2(6.0, middle), Vector2(1.0, 0.0), 1.65],
		["edge-above", Vector2(40.0, middle), Vector2(-1.0, 0.35), 60.0],
		["inside", inside, Vector2(0.0, -1.0), 1.65],
	]
	while far.mesh == null:
		await process_frame
	print("FAR_TERRAIN built in %d ms, %d vertices" % [Time.get_ticks_msec() - started,
		far.mesh.surface_get_array_len(0)])
	for view: Array in views:
		var at: Vector2 = view[1]
		var ground := VoxelWorldGenerator.column_height(samples, floori(at.x), floori(at.y))
		terrain.follow(Vector3(at.x, ground, at.y))
		# Streaming and meshing run on workers: wait for the column under the camera and for the
		# far mesh, then a little longer for the ring of blocks around it.
		for _attempt in 600:
			await process_frame
			if terrain.covers(Vector3(at.x, ground, at.y)) and terrain.column_top(int(at.x), int(at.y)) > VoxelWorldGenerator.MIN_Y and far.mesh != null:
				break
		await create_timer(2.0).timeout
		var eye := Vector3(at.x, ground + float(view[3]), at.y)
		var direction: Vector2 = view[2]
		camera.position = eye
		camera.look_at(eye + Vector3(direction.x, -0.08 if float(view[3]) < 10.0 else -0.25, direction.y))
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var path: String = OUT + str(view[0]) + ".png"
		root.get_texture().get_image().save_png(path)
		print("PREVIEW_WRITTEN ", path)
	quit()
