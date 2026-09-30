extends SceneTree
## Read-only Godot acceptance for a derived coast snapshot, water and probe JSON.
## -- <base-envelope.json> <water-envelope.json> <probes.json>
## Probes: [{"x_fraction":0.5,"z_fraction":0.5,"sea":true}, ...]
var failures := 0
var checks := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 3:
		push_error("Expected base envelope, water envelope and probes JSON paths")
		quit(2)
		return
	var base: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	var water: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[1]))
	var probes: Array = JSON.parse_string(FileAccess.get_file_as_string(args[2]))
	var samples := WorldSamples.new()
	check(samples.configure(base) == OK, "Load original geographic snapshot")
	check(samples.configure_water(water) == OK, "Apply derived static coast water")
	if failures:
		quit(1)
		return
	var surface := GeographicWaterMesh.new()
	check(surface.configure(samples, water.solution) == OK, "Generate independent clipped water triangles")
	check(not surface.vertices.is_empty(), "Water mesh is nonempty")
	for probe: Dictionary in probes:
		var x := float(probe.x_fraction) * samples.extent_m.x
		var z := float(probe.z_fraction) * samples.extent_m.y
		var column := samples.water_column_at(x, z)
		var wet := bool(probe.sea)
		check((column.x < 0.0) == wet, "Sea/land sample " + str(Vector2(x, z)))
		check(surface.contains(Vector3(x, column.y, z)) == wet, "Mesh sea/land occupancy")
		if wet:
			check(is_zero_approx(column.y), "Game ocean surface at zero metres")
			check(samples.ground_at(x, z) <= minf(samples.height_at(x, z), -1.99), "Procedural seabed never raises source terrain")
		else:
			check(is_equal_approx(samples.ground_at(x, z), samples.height_at(x, z)), "Dry land original height preserved")
	var instance := surface.create_instance()
	check(instance is MeshInstance3D and instance.get_child_count() == 0, "Water has no solid collision children")
	instance.free()
	print("COAST_GODOT_PROOF ", JSON.stringify({"checks": checks, "failures": failures,
		"block_id": samples.block_id, "base_revision": samples.revision,
		"water_revision": samples.water_revision, "water_vertices": surface.vertices.size()}))
	quit(1 if failures else 0)
