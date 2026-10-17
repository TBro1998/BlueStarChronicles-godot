extends Node3D
## Isolated graphics fixture for the defence works. No identity, backend or save.
##
## Captures one screenshot per defence building at the gameplay eye line, plus a
## roof-down layout shot, then writes a JSON report. The screenshots are evidence
## for a human review: a passing report only says the frames rendered, not that
## the art reads well. Run with:
##   <Godot.exe> --path . res://tools/verify_defense_art.tscn \
##     --rendering-method gl_compatibility -- --capture <directory>
const Defense = preload("res://scripts/art/defense.gd")
const Site = preload("res://scripts/simulation/construction_site.gd")

var site: Site
var camera: Camera3D
var capture_directory := ""
var checks: Array[String] = []
var failures: Array[String] = []
var report := {}


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("This is a graphics fixture; art presence is covered by test_art_defense.gd")
		get_tree().quit(2)
		return
	capture_directory = _argument("--capture")
	if capture_directory.is_empty():
		capture_directory = "user://defense-art-fixture"
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(capture_directory))
	DisplayServer.window_set_size(Vector2i(1280, 720))
	DisplayServer.window_set_title("Defence art | isolated fixture, not normal entry")
	_environment()
	_ground()
	site = Site.new()
	site.name = "DefenceSite"
	add_child(site)
	# Fixed layout: identical to a built plot, one cell apart, so a reviewer can
	# compare the three silhouettes side by side.
	var state := {"schema": 1, "revision": 1, "collision_revision": 1, "buildings": {}}
	var layout := [["barricade", -4, 0], ["bunker", 0, 0], ["sentry", 4, 0],
		["barricade", -4, 4], ["bunker", 0, 4], ["sentry", 4, 4]]
	for index in layout.size():
		var row: Array = layout[index]
		state.buildings["%s%d" % [row[0], index]] = {"type": row[0], "cell": [row[1] + 8, row[2] + 8],
			"rotation": index / 3, "height": 0,
			"status": "completed" if index < 3 else "constructing", "progress": 5 if index < 3 else 2}
	site.install(state, Vector2(8, 8))
	camera = Camera3D.new()
	camera.name = "FixtureCamera"
	camera.fov = 55
	camera.near = 0.05
	camera.far = 120.0
	add_child(camera)
	camera.current = true
	_capture()


func _argument(flag: String) -> String:
	var args := OS.get_cmdline_user_args()
	var index := args.find(flag)
	return args[index + 1] if index >= 0 and index + 1 < args.size() else ""


func _environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("5d7280")
	env.background_energy_multiplier = 0.6
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("9fb4c4")
	env.ambient_light_energy = 0.22
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var world := WorldEnvironment.new()
	world.environment = env
	add_child(world)
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-48, -35, 0)
	sun.light_energy = 1.05
	sun.shadow_enabled = true
	add_child(sun)


func _ground() -> void:
	var body := StaticBody3D.new()
	body.name = "Ground"
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(96, 0.2, 96)
	shape.shape = box
	shape.position.y = -0.1
	body.add_child(shape)
	add_child(body)
	var mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(96, 96)
	mesh.mesh = plane
	mesh.position.y = -0.02
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("3f4a45")
	material.roughness = 1.0
	mesh.material_override = material
	add_child(mesh)


func _capture() -> void:
	# The site installs its bodies in install(); global transforms only settle
	# after the tree has processed at least one physics frame.
	await get_tree().process_frame
	await get_tree().physics_frame
	await get_tree().process_frame
	var shots := []
	for id: String in site.bodies:
		var body: Node3D = site.bodies[id]
		# Ids are "<kind><index>", so the prefix is the building kind.
		var kind := "barricade" if id.begins_with("barricade") else ("bunker" if id.begins_with("bunker") else "sentry")
		var building: Dictionary = site.state.buildings[id]
		var label := "%s_%s" % [kind, building.status]
		# Eye line, 3.4m back and 1.55m up: the first-person shoulder height the
		# barricade contract is written against.
		# First-person eye height (1.55m) three metres back: the same line of
		# sight the barricade's clear-shot contract is written for.
		var target := body.position + Vector3(0, 0.35, 0)
		camera.global_position = target + Vector3(2.0, 0.55, 3.1)
		camera.look_at(target, Vector3.UP)
		await _shot("%s_%s" % [label, id])
		shots.append({"id": id, "kind": kind, "status": building.status,
			"art": _art(body) != null, "art_top_m": _art_top(body)})
	# Roof-down layout view over the whole plot: build mode pans, so the shot is
	# framed from the bodies themselves rather than from the world origin.
	var centre := Vector3.ZERO
	for id: String in site.bodies: centre += (site.bodies[id] as Node3D).global_position
	centre /= maxf(1.0, float(site.bodies.size()))
	camera.global_position = centre + Vector3(0, 22, 13)
	camera.look_at(centre, Vector3.UP)
	await _shot("layout")
	var report_file := FileAccess.open(capture_directory.path_join("report.json"), FileAccess.WRITE)
	report = {"scope": "isolated defence art fixture; screenshots require review",
		"renderer": RenderingServer.get_current_rendering_method(),
		"capture_directory": capture_directory, "assets": Defense.manifest().get("assets", {}),
		"buildings": shots, "checks": checks, "failures": failures}
	var ok := not shots.is_empty() and failures.is_empty()
	report["passed"] = ok
	report_file.store_string(JSON.stringify(report, "  "))
	report_file.close()
	print("DEFENCE_ART_FIXTURE ", JSON.stringify({"passed": ok, "failures": failures, "directory": capture_directory}))
	get_tree().quit(0 if ok else 1)


func _art(body: Node3D) -> MeshInstance3D:
	# Defence works keep their mesh on BuildingArt, except the bunker and sentry
	# which own a container (BunkerSlit / SentryMast) so the authority body's
	# first child stays the collider. A construction frame on BuildingArt means
	# the work is unfinished, not that it already renders defence art.
	var id := body.get_meta("building_id", "") as String
	if id.begins_with("barricade"):
		var art := body.get_node_or_null("BuildingArt") as MeshInstance3D
		return art if art != null and art.mesh != null else null
	for path in ["BunkerSlit/Art", "SentryMast/Art"]:
		var art := body.get_node_or_null(path) as MeshInstance3D
		if art == null or art.mesh == null: continue
		if art.mesh.resource_path.contains("/art/defense/"): return art
	return null


func _art_top(body: Node3D) -> float:
	var art := _art(body)
	if art == null: return -1.0
	# Ground-baked art grows upward from its own origin, so the world top is the
	# node origin plus its height in world scale. The body sits 1m above ground.
	var s := art.global_transform.basis.get_scale()
	var top := art.global_position.y + art.mesh.get_aabb().size.y * s.y
	var id := body.get_meta("building_id", "") as String
	print("ART_PROBE ", id, " pos=", art.global_position, " scale=", s, " aabb=", art.mesh.get_aabb().size, " top=", top)
	if id.begins_with("barricade"):
		# Short art under the 1.0m collider: rays from a shoulder pass over it.
		_check(top > 0.3 and top < 1.0, "barricade art stays under the 1m collider top")
	elif id.begins_with("bunker"):
		_check(absf(top - (body.position.y + 1.0)) < 0.06, "bunker art reaches the collider top")
	else:
		_check(top > 2.0, "sentry mast reaches above eye height")
	return snappedf(top, 0.01)


func _check(condition: bool, message: String) -> void:
	checks.append(message)
	if not condition: failures.append(message)


func _shot(name: String) -> void:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var path := capture_directory.path_join(name + ".png")
	var error := image.save_png(path)
	if error != OK: failures.append("screenshot %s: %s" % [name, error_string(error)])
	await get_tree().process_frame
