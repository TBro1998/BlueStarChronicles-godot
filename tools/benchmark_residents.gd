extends Node3D
## Diagnostic simulation load only; no admission/production capacity changes.
var results: Array = []

func percentile(values: Array, fraction: float) -> float:
	var ordered := values.duplicate()
	ordered.sort()
	return float(ordered[mini(ordered.size() - 1, int(ceil(ordered.size() * fraction)) - 1)])

func _ready() -> void:
	var prepared := BlockTerrain.prepare()
	if prepared.has("error"):
		push_error(str(prepared.error)); get_tree().quit(1); return
	add_child(prepared.ground.create_server_collision())
	for frame in range(4): await get_tree().physics_frame
	for terrain in [false, true]:
		for count in [1, 3, 16, 64, 128, 256]:
			var sim := FieldSimulation.new()
			if terrain:
				var nav := FieldTerrainNavigation.new()
				if not nav.configure(prepared.samples, prepared.ground, Vector2(prepared.origin.x, prepared.origin.z)):
					get_tree().quit(1); return
				sim.terrain_navigation = nav
				sim.movement_guard = func(from: Vector2, to: Vector2) -> bool:
					var at := nav.world_xz(to)
					if not nav.walkable(at): return false
					var height := nav.samples.ground_at(at.x, at.y)
					var query := PhysicsRayQueryParameters3D.create(Vector3(at.x, height + 16, at.y), Vector3(at.x, height - 16, at.y), 1)
					var hit := get_world_3d().direct_space_state.intersect_ray(query)
					if hit.is_empty() or hit.normal.y < cos(deg_to_rad(30.0)): return false
					var previous := nav.world_xz(from)
					return absf(hit.position.y - nav.samples.ground_at(previous.x, previous.y)) <= from.distance_to(to) * nav.CELL * nav.MAX_SLOPE + 2.0
			add_child(sim)
			sim.stock = 100000
			for i in range(count):
				if sim.spawn(sim.source, 0, "resident-%d" % i) == null:
					get_tree().quit(1); return
			var samples: Array = []
			for tick in range(2400):
				var started := Time.get_ticks_usec()
				sim.step(1.0 / 60.0)
				var cost := (Time.get_ticks_usec() - started) / 1000.0
				if tick >= 120: samples.append(cost)
				if tick % 30 == 0: await get_tree().process_frame
			var result := {"terrain_collision": terrain, "residents": count, "samples": samples.size(),
				"p50_ms": percentile(samples, 0.5), "p95_ms": percentile(samples, 0.95), "p99_ms": percentile(samples, 0.99),
				"max_ms": samples.max(), "accounted": sim.accounted_stock(), "delivered": sim.delivered}
			assert(sim.accounted_stock() == 100000)
			assert(sim.delivered > 0)
			results.append(result)
			print("RESIDENT_BENCH ", JSON.stringify(result))
			sim.queue_free()
			await get_tree().process_frame
	var args := OS.get_cmdline_user_args()
	if args.size() == 1:
		var file := FileAccess.open(args[0], FileAccess.WRITE)
		file.store_string(JSON.stringify({"engine": Engine.get_version_info().string, "scope": "simulation-only; 100000 stock; no network; not online resident capacity", "results": results}, "  "))
	get_tree().quit()
