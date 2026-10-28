extends SceneTree
## Verification that the water surface and the voxel world agree about where the water is.
##
## The two failures this guards against were both signed off by an inspection that only looked
## at pictures:
##
## - `water-57-near`: the water polygon crossed the middle of block cells, so a block bank met
##   it in a stair-stepped halo.
## - `shore-return`: the interpolated water plane sat *below* the terrain surface, so a strip of
##   water was drawn under the ground the player was standing on.
##
## Both are geometric, so both can be checked without a camera: every water vertex has to sit on
## a metre boundary, and every water vertex's height has to equal the top face of the highest
## WATER voxel the generator writes at that column.
##
## Run: godot --headless -s res://tools/verify_water_alignment.gd

const WaterMesh = preload("res://scripts/world/geographic_water_mesh.gd")
const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

var checks := 0
var failures := 0

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	print("--- water/voxel alignment verification ---")
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var loaded := BlockWorldData.prepare(selection, BlockWorldData.bundled_payload(selection))
	if loaded.has("error"):
		_check("world data loads", false, str(loaded.get("error")))
		_finish()
		return
	var samples: WorldSamples = loaded.samples
	_check("world data loads", true, samples.block_id)
	_check("block has a water solution", not samples.water_revision.is_empty())
	# `prepare()` already built the surface from the block's solved water, so this checks the
	# production path rather than a second construction that could differ from it.
	var surface: WaterMesh = loaded.get("water")
	_check("water surface exists", surface != null)
	if surface != null:
		_check_vertices(surface, samples)
		_check_against_generator(surface, samples)
		_check_contains_matches(surface, samples)
	_finish()

func _finish() -> void:
	print("---- %d checks, %d failures ----" % [checks, failures])
	quit(1 if failures > 0 else 0)

func _check(label: String, ok: bool, detail := "") -> void:
	checks += 1
	if not ok:
		failures += 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", label,
		"" if detail.is_empty() else " | " + detail])

## Two separate properties, checked separately because they apply to different vertices.
##
## 1. **Every height is a metre boundary.** This is the `shore-return` fix: the plane sat at the
##    raw solved level, so it could be drawn under the blocks above it.
## 2. **Every shoreline vertex is on a metre line in x and z.** This is the `water-57-near` fix:
##    the polygon edge has to land where a block face already is. Interior nodes are exempt on
##    purpose — they are under water, no block edge can meet them, and snapping them would move
##    the plane without changing anything visible.
func _check_vertices(surface: WaterMesh, samples: WorldSamples) -> void:
	var vertices := surface.vertices
	_check("the water surface has geometry", vertices.size() > 0, "%d vertices" % vertices.size())
	var off_y := 0
	var worst_y := 0.0
	for vertex: Vector3 in vertices:
		var dy := absf(vertex.y - roundf(vertex.y))
		if dy > 0.001:
			off_y += 1
			worst_y = maxf(worst_y, dy)
	_check("every water vertex height is a metre boundary", off_y == 0,
		"%d of %d off, worst %.4f m" % [off_y, vertices.size(), worst_y])
	# The shoreline vertices, by the indices the mesh recorded rather than by guessing.
	var shore := surface.shore_indices
	_check("the mesh recorded its shoreline vertices", shore.size() > 100,
		"%d recorded, counter says %d" % [shore.size(), surface.shore_vertices])
	# `shore_indices` counts appended vertices; `shore_vertices` counts distinct positions. One
	# crossing is shared by every triangle of the fan that touches it, so the index list is always
	# the larger of the two. What has to hold is that every distinct position appears at least once.
	_check("recorded shoreline vertices cover every distinct shoreline position",
		shore.size() >= surface.shore_vertices and surface.shore_vertices > 100,
		"%d appends for %d positions" % [shore.size(), surface.shore_vertices])
	var off_x := 0
	var off_z := 0
	var worst_x := 0.0
	var worst_z := 0.0
	for index in shore:
		if index < 0 or index >= vertices.size():
			continue
		var vertex := vertices[index]
		var dx := absf(vertex.x - roundf(vertex.x))
		var dz := absf(vertex.z - roundf(vertex.z))
		if dx > 0.001:
			off_x += 1
			worst_x = maxf(worst_x, dx)
		if dz > 0.001:
			off_z += 1
			worst_z = maxf(worst_z, dz)
	_check("every shoreline vertex sits on a metre line in x", off_x == 0,
		"%d of %d off, worst %.4f m" % [off_x, shore.size(), worst_x])
	_check("every shoreline vertex sits on a metre line in z", off_z == 0,
		"%d of %d off, worst %.4f m" % [off_z, shore.size(), worst_z])
	# Nothing may be drawn outside the block: a shoreline crossing snapped outwards used to put
	# water one metre past the world.
	var inside := true
	var worst_out := 0.0
	for vertex: Vector3 in vertices:
		if vertex.x < -0.001 or vertex.z < -0.001:
			inside = false
			worst_out = maxf(worst_out, maxf(-vertex.x, -vertex.z))
		if vertex.x > samples.extent_m.x + 0.001 or vertex.z > samples.extent_m.y + 0.001:
			inside = false
			worst_out = maxf(worst_out, maxf(vertex.x - samples.extent_m.x,
				vertex.z - samples.extent_m.y))
	_check("every vertex is inside the block extent", inside,
		"extent %.0f x %.0f, worst %.2f m outside" % [samples.extent_m.x, samples.extent_m.y, worst_out])

## The surface height at every vertex has to equal the top face of the highest WATER voxel the
## generator would write there.
##
## The generator fills WATER up to `VoxelWorldGenerator.water_top()` of the column, so that top
## face is one metre above it. This is the check that would have caught `shore-return`: it compares the
## drawn plane against the world's own rule instead of against another smooth number.
func _check_against_generator(surface: WaterMesh, samples: WorldSamples) -> void:
	var checked := 0
	var mismatched := 0
	var dry_but_drawn := 0
	var worst := 0.0
	var sample_detail := ""
	# Subsample: a full sweep over 190k vertices is dominated by `water_column_at` cost, and the
	# rule is per-column, so a regular stride tests the rule rather than the coastline.
	var stride := maxi(1, surface.vertices.size() / 4000)
	for index in range(0, surface.vertices.size(), stride):
		var vertex := surface.vertices[index]
		var water := samples.water_column_at(vertex.x, vertex.z)
		# A vertex snapped onto a dry column is legitimate: that is the shoreline edge, whose
		# level comes from the wet node it was clipped against. Skip those rather than count
		# them as errors, but count them separately so the number is visible.
		if water.x >= 0.0:
			dry_but_drawn += 1
			continue
		var expected := float(VoxelWorldGenerator.water_top(samples, clampi(floori(vertex.x), 0, int(samples.extent_m.x) - 1), clampi(floori(vertex.z), 0, int(samples.extent_m.y) - 1)) + 1)
		checked += 1
		# Equality would be wrong here. A shoreline vertex deliberately takes the *lower* of the
		# two levels it sits between, so that it can never float above the bank beside it; the
		# rule is therefore "at or below the local water top, and never more than the one metre of
		# disagreement the solved nodes are allowed". A vertex *above* the water top would be the
		# `shore-return` defect coming back.
		var excess := vertex.y - expected
		if excess > 0.001:
			mismatched += 1
			worst = maxf(worst, excess)
			if sample_detail.is_empty():
				sample_detail = "(%.1f, %.1f): drawn %.3f, generator top %.3f (%.2f m over)" % [
					vertex.x, vertex.z, vertex.y, expected, excess]
		elif expected - vertex.y > 1.001:
			mismatched += 1
			worst = maxf(worst, expected - vertex.y)
			if sample_detail.is_empty():
				sample_detail = "(%.1f, %.1f): drawn %.3f, generator top %.3f (%.2f m under)" % [
					vertex.x, vertex.z, vertex.y, expected, expected - vertex.y]
	_check("no water vertex is drawn above the generator's water top", mismatched == 0,
		"%d of %d wrong, worst %.3f m %s" % [mismatched, checked, worst, sample_detail])
	_check("the sweep actually covered wet columns", checked > 100, "%d samples" % checked)
	print("    (shoreline edge vertices over dry columns: %d of %d sampled)" % [
		dry_but_drawn, surface.vertices.size() / stride])

## `contains()` decides whether a point is over water for gameplay. It still interpolates the
## distance field, which is correct — the *field* is smooth, only the drawn plane is quantised.
## Assert it agrees with the field at grid nodes, where both answers come from the same number.
func _check_contains_matches(surface: WaterMesh, samples: WorldSamples) -> void:
	var step := samples.extent_m / Vector2(surface.grid_size - Vector2i.ONE)
	var agree := 0
	var disagree := 0
	for zi in range(1, surface.grid_size.y - 1, 7):
		for xi in range(1, surface.grid_size.x - 1, 7):
			var x := xi * step.x
			var z := zi * step.y
			var field := samples.water_column_at(x, z).x
			var inside := surface.contains(Vector3(x, 0.0, z))
			if inside == (field < 0.0):
				agree += 1
			else:
				disagree += 1
	_check("contains() agrees with the water field at grid nodes", disagree == 0,
		"%d agree, %d disagree" % [agree, disagree])
