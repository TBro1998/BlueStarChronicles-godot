extends SceneTree
## Headless acceptance for the *authoritative* voxel path: the parts that replaced the
## Terrain3D heightfield when the world became 1 m blocks.
##
## `verify_voxel_world.gd` proves blocks generate, mesh, collide and persist. This proves the
## machinery on top of them agrees with the world it is standing on:
##
##   1. a voxel surface reads the real block top, and does not invent ground outside streaming
##   2. navigation built on that surface finds a route across the terrain it actually has
##   3. digging changes the surface the navigation sees, immediately
##   4. a flatten moves the surface and is reversible
##   5. restore_column puts a column back exactly, which is what the preflight relies on
##   6. a body carrying its own viewer gets collision far outside the main viewer's radius
##
## Run: godot --headless --script res://tools/verify_voxel_terrain.gd

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const WorldNode = preload("res://scripts/world/voxel/voxel_world_node.gd")
const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")
const Stream = preload("res://scripts/world/voxel/voxel_world_stream.gd")

var failures := 0
var checks := 0
var terrain: VoxelWorldNode
var samples: WorldSamples
var surface: VoxelSurface

func _check(label: String, condition: bool, detail := "") -> void:
	checks += 1
	if condition:
		print("PASS  ", label, (" | " + detail) if detail != "" else "")
		return
	failures += 1
	print("FAIL  ", label, (" | " + detail) if detail != "" else "")

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not await _build():
		_finish()
		return
	_check_surface()
	_check_navigation()
	_check_dig()
	_check_flatten()
	await _check_extra_viewer()
	_finish()

func _build() -> bool:
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var payload := BlockWorldData.bundled_payload(selection)
	var loaded := BlockWorldData.prepare(selection, payload)
	_check("bundled block loads", not loaded.has("error"), str(loaded.get("error", "")))
	if loaded.has("error"):
		return false
	samples = loaded.samples
	var generator: VoxelGeneratorScript = Generator.new()
	_check("generator configures", generator.configure(samples) == OK)
	var stream: VoxelStreamScript = Stream.new()
	# A dedicated archive root: this run must not read or write the world a played session
	# uses, or a leftover edit would change what the checks see.
	var error: int = stream.configure(Stream.directory_for("verify-terrain"), samples.block_id, generator)
	_check("stream configures", error == OK, error_string(error))
	terrain = WorldNode.new()
	terrain.name = "VoxelWorld"
	error = terrain.configure(stream, WorldNode.bounds_for(samples), generator)
	_check("terrain configures", error == OK, error_string(error))
	if error != OK:
		return false
	root.add_child(terrain)
	surface = VoxelSurface.new()
	_check("surface binds", surface.bind(terrain, samples))
	# Nothing streams until a viewer is placed; `follow` is the only supported way to do that.
	terrain.follow(_site_centre())
	for i in 400:
		await process_frame
		if terrain.debug_get_mesh_block_count() > 0 and i > 90:
			break
	_check("terrain streams", terrain.debug_get_mesh_block_count() > 0,
		"mesh=%d data=%d" % [terrain.debug_get_mesh_block_count(), terrain.debug_get_data_block_count()])
	return true

## A dry, gentle metres-scale patch near the block centre: the same criterion the deployment
## uses, so the checks run where a field would actually be placed.
func _site_centre() -> Vector3:
	var centre := Vector2(samples.extent_m.x * 0.5, samples.extent_m.y * 0.5)
	for z in range(-96, 97, 32):
		for x in range(-96, 97, 32):
			var at: Vector2 = centre + Vector2(x, z)
			var base := samples.ground_at(at.x, at.y)
			var dry := true
			for offset: Vector2 in [Vector2.ZERO, Vector2(8, 0), Vector2(-8, 0), Vector2(0, 8), Vector2(0, -8)]:
				if samples.water_column_at(at.x + offset.x, at.y + offset.y).x <= 8.0:
					dry = false
				if absf(samples.ground_at(at.x + offset.x, at.y + offset.y) - base) > 0.6:
					dry = false
			if dry:
				return Vector3(at.x, base, at.y)
	return Vector3(centre.x, samples.ground_at(centre.x, centre.y), centre.y)

func _check_surface() -> void:
	var centre := _site_centre()
	var height: float = surface.height_at(centre.x, centre.z)
	var osm := samples.ground_at(centre.x, centre.z)
	_check("voxel surface reads a height inside streaming", is_finite(height), "height=%.2f" % height)
	# The ground is smooth: its surface is the OSM height itself, read at the metre's centre while
	# `osm` is sampled at the site point, so a tenth of a metre covers the slope between the two.
	_check("voxel surface matches the OSM surface", absf(height - osm) <= 0.1,
		"voxel=%.2f osm=%.2f" % [height, osm])
	_check("stand_height agrees with height_at inside streaming",
		absf(surface.stand_height(centre.x, centre.z) - height) < 0.001)
	_check("surface caches instead of re-reading", surface.reads == 1, "reads=%d" % surface.reads)
	# Outside the streaming radius the API returns empty, which must never be read as ground.
	var far := centre + Vector3(400.0, 0.0, 0.0)
	_check("far column is not covered", not surface.covers(far.x, far.z))
	_check("far column reports no voxel height", not is_finite(surface.height_at(far.x, far.z)))
	_check("far column falls back to the OSM surface",
		absf(surface.stand_height(far.x, far.z) - VoxelWorldGenerator.column_height(samples, floori(far.x), floori(far.z))) < 0.001)
	_check("uncovered reads are counted", surface.uncovered > 0, "uncovered=%d" % surface.uncovered)
	# The block standing in the top metre is what the surface says it is.
	var top := Vector3i(floori(centre.x), Catalog.surface_of(height), floori(centre.z))
	var block: int = surface.block_at(top)
	_check("surface top is a standable block", VoxelSurface.stands_on(block), "block=%d at %s" % [block, top])

func _check_navigation() -> void:
	var centre := _site_centre()
	var nav := FieldTerrainNavigation.new()
	var started := Time.get_ticks_msec()
	var configured := nav.configure(samples, null, Vector2(centre.x, centre.z), surface)
	_check("navigation configures on voxels", configured, nav.error)
	if not configured:
		return
	print("INFO  nav built in %d ms, %d voxel reads, %d uncovered"
		% [Time.get_ticks_msec() - started, surface.reads, surface.uncovered])
	_check("navigation built its grid from voxels", nav.uses_voxels)
	_check("navigation found a source and a depot", nav.source.x >= 0 and nav.depot.x >= 0,
		"source=%s depot=%s" % [nav.source, nav.depot])
	var path := nav.find_path(nav.source, nav.depot)
	_check("navigation finds a route across real blocks", not path.is_empty(), "cells=%d" % path.size())
	# The route is over ground the voxel world actually has, not over a fallback: every cell
	# on it must be inside streaming.
	var inside := true
	for cell in path:
		var point := nav.world_xz(Vector2(cell))
		if not surface.covers(point.x, point.y):
			inside = false
			break
	_check("the route is inside the streamed area", inside)
	# Ground heights in the grid come from the voxel surface, not from `samples.ground_at`
	# unconditionally: a flattener would not otherwise see its own edit.
	var sample_point := nav.world_xz(Vector2(nav.source))
	_check("navigation height equals the voxel surface there",
		absf(nav.ground_at(sample_point.x, sample_point.y) - surface.stand_height(sample_point.x, sample_point.y)) < 0.001)

func _check_dig() -> void:
	var centre := _site_centre()
	var column := Vector2i(floori(centre.x), floori(centre.z))
	var before: float = surface.height_at(column.x, column.y)
	# Dig the top solid metre. The surface drops by most of a metre: the carve opens that metre and
	# rounds the ground over the one beneath, so the new surface sits just above its centre.
	var at := Vector3i(column.x, Catalog.surface_of(before), column.y)
	var dug: Dictionary = terrain.dig(at)
	_check("dig removes the top block", not dug.is_empty(), str(dug))
	if dug.is_empty():
		return
	surface.refresh()
	var after: float = surface.height_at(column.x, column.y)
	_check("surface drops by most of a metre after a dig", before - after > 0.5 and before - after < 1.5,
		"before=%.2f after=%.2f" % [before, after])
	_check("dug metre is now air", surface.block_at(at) == Catalog.AIR)
	# Put the column back the way the generator made it, the same call a cancelled pad uses.
	terrain.reseed_column(float(column.x), float(column.y), VoxelWorldGenerator.column_height(samples, column.x, column.y))
	surface.refresh()
	_check("reseed returns the surface to its original height",
		absf(surface.height_at(column.x, column.y) - before) < 0.02,
		"height=%.2f before=%.2f" % [surface.height_at(column.x, column.y), before])
	_check("reseed fills the dug metre again", surface.block_at(at) == int(dug.get("block", -1)))

func _check_flatten() -> void:
	var centre := _site_centre()
	var column := Vector2i(floori(centre.x), floori(centre.z))
	var base: float = surface.height_at(column.x, column.y)
	var radius := 4.0
	var target := base + 1.0
	# Capture every column the flatten will touch *before* it runs. This is exactly what the
	# authority's route preflight does, so the capture is exercised on the real code path.
	var saved := {}
	var span := ceili(radius)
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			if Vector2(dx, dz).length() > radius:
				continue
			var x := column.x + dx
			var z := column.y + dz
			if surface.covers(float(x), float(z)):
				saved[Vector2i(x, z)] = terrain.column_top(float(x), float(z))
	var undo: Array = []
	var changed: int = terrain.flatten(centre, target, radius, false, undo)
	_check("flatten reports the columns it changed", changed > 0, "columns=%d" % changed)
	surface.refresh()
	var raised: float = surface.height_at(column.x, column.y)
	_check("flattened pad reads the target height", absf(raised - target) < 0.05,
		"height=%.2f target=%.2f" % [raised, target])
	# Idempotent: flattening an already flat pad must not report work, or every repeated
	# command would mark blocks dirty and rewrite the archive.
	_check("flattening a flat pad changes nothing", terrain.flatten(centre, target, radius, false) == 0)
	# `fill` only raises: a target below the current surface must not excavate.
	var lowered: int = terrain.flatten(centre, target - 2.0, radius, true)
	surface.refresh()
	_check("fill does not dig below the surface",
		lowered == 0 and absf(surface.height_at(column.x, column.y) - target) < 0.05,
		"columns=%d height=%.2f" % [lowered, surface.height_at(column.x, column.y)])
	# Undo through the same restore the authority's route preflight uses.
	terrain.undo(undo)
	surface.refresh()
	_check("restore_column returns the pad to its original height",
		absf(surface.height_at(column.x, column.y) - base) < 0.05,
		"height=%.2f base=%.2f" % [surface.height_at(column.x, column.y), base])
	var restored := true
	for key: Vector2i in saved:
		if absf(surface.height_at(float(key.x), float(key.y)) - float(saved[key])) > 0.05:
			restored = false
			break
	_check("every restored column matches the height captured before the flatten", restored,
		"columns=%d" % saved.size())
	_check("voxel reads happened", surface.reads > 0, "reads=%d" % surface.reads)

## The server's own viewer sits on the field centre; each player body carries a second one so
## the server never simulates a capsule over ground it has not generated.
func _check_extra_viewer() -> void:
	var centre := _site_centre()
	var far := Vector3(centre.x + 600.0, 0.0, centre.z)
	_check("far point lies outside the main viewer's radius", not terrain.covers(far))
	_check("no collider at the far point before a viewer goes there", not _ground_hit(far))
	var body := Node3D.new()
	root.add_child(body)
	body.global_position = far
	_check("extra viewer attaches", terrain.attach_viewer(body) != null)
	var hit := false
	for i in 600:
		await physics_frame
		if i % 10 == 0 and _ground_hit(far):
			hit = true
			break
	_check("extra viewer streams collision under its body", hit)
	body.queue_free()

func _ground_hit(at: Vector3) -> bool:
	var space := root.get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(
		Vector3(at.x, WorldNode.CEILING_MARGIN, at.z), Vector3(at.x, WorldNode.FLOOR_MARGIN, at.z))
	return not space.intersect_ray(query).is_empty()

func _finish() -> void:
	print("---- voxel terrain verification: %d checks, %d failures ----" % [checks, failures])
	quit(1 if failures > 0 else 0)
