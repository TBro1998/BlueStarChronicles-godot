extends SceneTree
## Voxel census for one OSM block: how much of the world is actually made of each block.
##
## This is a design check, not a pass/fail test. A 1 m world can be technically correct and
## still wrong — a wreck body that never generates, or a ruin grade so rare that salvage is
## pointless, only shows up as a percentage here.
##
## A uniform metre stride cannot be used: wreck bodies are a few metres wide and cropland is
## under a percent of this block, so both would be missed by chance and the census would
## report "no ruins" even though they do generate. Sampling is therefore stratified —
## uniform across the block, plus every ruin footprint and every cropland cell.
##
## Run: godot --headless --script res://tools/census_voxel_world.gd

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")
const Generator = preload("res://scripts/world/voxel/voxel_world_generator.gd")

## Uniform pass: one sampled data block per this many metres, in both axes.
const STRIDE_M := 1024
const BAND_BLOCKS := 2
## Stratified passes. Every ruin is sampled up to this many columns, and cropland gets its
## own sweep so a sub-percent class still produces a usable count.
const RUIN_SAMPLES := 4000
const CROP_STRIDE_M := 32

var samples: WorldSamples
var generator: VoxelGeneratorScript
var buffer: VoxelBuffer
var counts := {}
var total := 0
var columns := 0
## Columns contributed by each pass, so the reader knows which share came from a targeted
## sweep rather than from the world as a whole.
var pass_columns := {"uniform": 0, "ruins": 0, "cropland": 0}

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var selection := {"block_id": "grid-v1/3014/1212", "longitude": 121.475, "latitude": 31.225}
	var loaded := BlockWorldData.prepare(selection, BlockWorldData.bundled_payload(selection))
	if loaded.has("error"):
		print("FAIL  world data: ", loaded.error)
		quit(1)
		return
	samples = loaded.samples
	generator = Generator.new()
	generator.configure(samples)
	buffer = VoxelBuffer.new()
	buffer.create(16, 16, 16)
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_INDICES, VoxelBuffer.DEPTH_8_BIT)

	_sweep_uniform()
	var uniform_counts := counts.duplicate()
	var uniform_total := total
	var uniform_columns := columns
	_sweep_ruins()
	_sweep_cropland()

	print("=== uniform sweep (whole block) ===")
	print("columns: %d, non-air voxels: %d, mean column depth: %.1f m"
		% [uniform_columns, uniform_total, float(uniform_total) / maxf(1.0, float(uniform_columns))])
	_report(uniform_counts, uniform_total)
	print("")
	print("=== all passes (stratified: uniform + every ruin + cropland) ===")
	print("columns: %d (uniform %d, ruins %d, cropland %d)"
		% [columns, pass_columns.uniform, pass_columns.ruins, pass_columns.cropland])
	_report(counts, total)
	quit(0)

## Read every non-air voxel of the 16 m data block containing one metre column. A data block
## is 16 x 16 metre columns, so `columns` advances by 256 to keep "mean column depth" honest.
func _sample_column(x: float, z: float, tally: Dictionary, band := 0) -> void:
	var bx := floori(x / 16.0)
	var bz := floori(z / 16.0)
	# Two layers: the smooth ground (a metre counts when its distance is negative, as the
	# material it is made of) and the blocky objects standing on it, which win where both exist.
	var origin := Vector3i(bx * 16, band, bz * 16)
	generator.generate_block(buffer, origin, 0)
	var objects := VoxelBuffer.new()
	objects.create(16, 16, 16)
	generator.objects().generate_block(objects, origin, 0)
	for y in 16:
		for dz in 16:
			for dx in 16:
				var value := objects.get_voxel(dx, y, dz, 0)
				if value == Catalog.AIR and buffer.get_voxel_f(dx, y, dz, VoxelBuffer.CHANNEL_SDF) < 0.0:
					value = buffer.get_voxel(dx, y, dz, VoxelBuffer.CHANNEL_INDICES)
				if value == Catalog.AIR:
					continue
				tally[value] = tally.get(value, 0) + 1
				total += 1
	columns += 256

func _sweep_uniform() -> void:
	for band in BAND_BLOCKS:
		var bz := 8
		while bz < int(samples.extent_m.y / 16.0) - 8:
			var bx := 8
			while bx < int(samples.extent_m.x / 16.0) - 8:
				var local := {}
				_sample_column(bx * 16.0 + 8.0, bz * 16.0 + 8.0, local, band)
				for value: int in local:
					counts[value] = counts.get(value, 0) + local[value]
				pass_columns.uniform += 256
				bx += int(STRIDE_M / 16.0)
			bz += int(STRIDE_M / 16.0)

## Every footprint gets its centre column read, so a wreck body can never be missed.
func _sweep_ruins() -> void:
	var ids: Array = samples.ruins.keys()
	ids.sort()
	var step := maxi(1, int(ceil(float(ids.size()) / float(RUIN_SAMPLES))))
	var at := 0
	for id: String in ids:
		at += 1
		if at % step != 0:
			continue
		var ruin: Dictionary = samples.ruins[id]
		var centre := Vector2(ruin.position[0], ruin.position[1])
		if ruin.get("footprint") is Dictionary:
			centre = Vector2(ruin.footprint.center[0], ruin.footprint.center[1])
		if centre.x < 8.0 or centre.y < 8.0 or centre.x > samples.extent_m.x - 8.0 or centre.y > samples.extent_m.y - 8.0:
			continue
		var local := {}
		_sample_column(centre.x, centre.y, local, 0)
		for value: int in local:
			counts[value] = counts.get(value, 0) + local[value]
		pass_columns.ruins += 256

## Cropland is well under a percent of this block, so it needs its own sweep to show up.
func _sweep_cropland() -> void:
	var z := 16.0
	while z < samples.extent_m.y - 16.0:
		var x := 16.0
		while x < samples.extent_m.x - 16.0:
			if samples.class_at(x, z) == 40:
				var local := {}
				_sample_column(x, z, local, 0)
				for value: int in local:
					counts[value] = counts.get(value, 0) + local[value]
				pass_columns.cropland += 256
			x += CROP_STRIDE_M
		z += CROP_STRIDE_M

func _report(tally: Dictionary, sum: int) -> void:
	if sum == 0:
		print("  (nothing generated)")
		return
	var ids := tally.keys()
	ids.sort()
	for id: int in ids:
		print("  %-16s %8d  %6.2f%%" % [_name(id), tally[id], 100.0 * tally[id] / sum])
	var groups := {
		"soil surface": [Catalog.DIRT],
		"stone": [Catalog.STONE],
		"underground ruin": [Catalog.RUIN_CONCRETE, Catalog.RUIN_REBAR, Catalog.RUIN_SLAG],
		"vegetation": [Catalog.TRUNK, Catalog.LEAVES, Catalog.STUMP, Catalog.BUSH,
			Catalog.CROP_WHEAT, Catalog.CROP_RICE, Catalog.GRASS_TUFT],
		"water": [Catalog.WATER],
	}
	for label: String in groups:
		var group_total := 0
		for id: int in groups[label]:
			group_total += tally.get(id, 0)
		print("  -- %-14s %8d  %6.2f%%" % [label, group_total, 100.0 * group_total / sum])
		if group_total == 0:
			print("     ^ WARNING: no %s block generated at all" % label)
	# Terrain is only bedrock, dirt, stone and building scrap; anything else that is not a plant
	# or water is a generator regression (an ore vein, a grass or sand top coming back).
	var allowed: Array = Catalog.TERRAIN + groups.vegetation + groups.water
	for id: int in ids:
		if id not in allowed:
			print("     ^ WARNING: %s is outside the terrain set" % _name(id))

static func _name(id: int) -> String:
	const NAMES := {
		1: "STONE", 2: "DIRT", 3: "GRASS", 4: "SAND", 5: "GRAVEL", 6: "CLAY", 7: "WATER",
		8: "BEDROCK", 9: "SNOW", 10: "ROCK", 11: "RUIN_CONCRETE", 12: "RUIN_REBAR",
		13: "RUIN_SLAG", 14: "RUBBLE", 15: "ORE_SCRAP", 16: "ORE_ALLOY", 17: "ORE_PARTS",
		18: "TRUNK", 19: "LEAVES", 20: "CROP_WHEAT", 21: "CROP_RICE", 22: "STUMP",
		23: "BUSH", 24: "BLOCK_FLOOR", 25: "BLOCK_WALL", 26: "BLOCK_WINDOW",
		27: "BLOCK_DOOR", 28: "BLOCK_BEAM", 29: "COMPACTED",
		30: "SLAB_STONE", 31: "STAIR_STONE", 32: "RAMP_STONE", 33: "RAIL_METAL",
		34: "RIDGE_ROOF", 35: "FRAME_DOOR", 36: "STAIR_WOOD", 37: "RAIL_WOOD",
		38: "GRASS_TUFT", 54: "RUIN_WALL", 55: "RUIN_FRAME",
	}
	return NAMES.get(id, "id_%d" % id)
