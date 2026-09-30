extends SceneTree
## Read-only grid/mesh acceptance: -- <base.json> <water.json> <probes.json>
## Probes contain x_fraction, z_fraction and expected surface_m at wet nodes.
var checks := 0
var failures := 0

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
		push_error("Expected base envelope, water envelope and wet-node probes")
		quit(2)
		return
	var base: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	var water: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[1]))
	var probes: Array = JSON.parse_string(FileAccess.get_file_as_string(args[2]))
	var source := WorldSamples.new()
	check(source.configure(base) == OK, "Load locked geographic source")
	check(source.configure_water(water) == OK, "Load variable static-water surface")
	if failures:
		quit(1)
		return
	var surface := GeographicWaterMesh.new()
	check(surface.configure(source, water.solution) == OK, "Generate variable-height water mesh")
	check(not surface.vertices.is_empty(), "Water triangles exist")
	for probe: Dictionary in probes:
		var x := float(probe.x_fraction) * source.extent_m.x
		var z := float(probe.z_fraction) * source.extent_m.y
		var column := source.water_column_at(x, z)
		check(column.x < 0.0 and surface.contains(Vector3(x,column.y,z)), "Wet node present in samples and mesh")
		check(absf(column.y-float(probe.surface_m)) < 0.0001, "Surface matches pinned/derived level within 0.1 mm")
		check(source.ground_at(x,z) <= source.height_at(x,z), "Original terrain is never raised")
	var instance := surface.create_instance()
	check(instance.get_child_count() == 0, "Water mesh adds no solid collision")
	instance.free()
	print("WATER_TRANSITION_PROOF ", JSON.stringify({"checks":checks,"failures":failures,
		"block_id":source.block_id,"water_revision":source.water_revision,
		"vertices":surface.vertices.size()}))
	quit(1 if failures else 0)
