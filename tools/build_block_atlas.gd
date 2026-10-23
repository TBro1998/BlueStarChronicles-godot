extends SceneTree
## Paints `assets/art/voxel/block_atlas.png` from `VoxelBlockTiles`.
##
## The atlas carries detail only, near white, because hue comes from
## `VoxelBlockCatalog.COLOR` through the mesher's vertex colours. That keeps a recolour a
## catalog edit and lets one lattice pattern serve every ruin grade.
##
## Deterministic by construction: every painter is a pure function of (pixel, tile seed), so
## running this on another machine produces byte-identical output. That matters because the
## atlas is loaded by both the client and the dedicated server image — a rebuild that changed
## the picture would make two ends draw different worlds.
##
## Run: godot --headless -s res://tools/build_block_atlas.gd
##
## Writes:
##   res://assets/art/voxel/block_atlas.png        512 x 512, 16 x 16 tiles of 32 px
##   res://assets/art/voxel/block_atlas.json       slot -> {cell, content} for review

const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")

## Base luminance of the detail map. Below 1.0 so a block never clips when the catalog colour
## is already bright (snow at 0.9), above 0.8 so the detail still shows under a dark colour
## (bedrock at 0.16).
const BASE := 0.94
const RANGE := 0.13

func _init() -> void:
	_build()
	quit()

func _build() -> void:
	var size := Tiles.GRID * Tiles.TILE_PX
	var image := Image.create(size, size, true, Image.FORMAT_RGBA8)
	image.fill(Color.BLACK)
	var report: Dictionary = {}
	var painted := 0
	for slot: String in Tiles.slots():
		var coords := Tiles.cell(slot)
		var content := Tiles.patterns_of(slot)
		var seed := _seed_of(slot)
		_paint_tile(image, coords, str(content[0]), seed)
		if not str(content[1]).is_empty():
			_paint_accent(image, coords, str(content[1]), seed)
		if Tiles.TRANSLUCENT_SLOTS.has(slot):
			_punch_alpha(image, coords, slot)
		report[slot] = {"cell": [coords.x, coords.y], "content": content}
		painted += 1
	var dir := ProjectSettings.globalize_path(Tiles.TEXTURE_PATH.get_base_dir())
	DirAccess.make_dir_recursive_absolute(dir)
	var path := ProjectSettings.globalize_path(Tiles.TEXTURE_PATH)
	var error := image.save_png(path)
	if error != OK:
		push_error("图集写入失败：%s (%d)" % [path, error])
		return
	var json := FileAccess.open(path.get_basename() + ".json", FileAccess.WRITE)
	if json != null:
		json.store_string(JSON.stringify({"grid": Tiles.GRID, "tile_px": Tiles.TILE_PX,
			"atlas_px": size, "slots": report}, "\t"))
		json.close()
	print("ATLAS wrote %s (%dx%d, %d slots, %d tiles painted)" % [path, size, size,
		Tiles.SLOTS.size(), painted])

## Stable per-slot seed so each tile's texture is fixed across runs and machines.
func _seed_of(slot: String) -> int:
	var h := 2166136261
	for byte in slot.to_utf8_buffer():
		h = (h ^ byte) & 0xFFFFFFFF
		h = (h * 16777619) & 0xFFFFFFFF
	return h

## Deterministic value in [0, 1) for one pixel of one tile.
func _noise(seed: int, x: int, y: int, salt := 0) -> float:
	var h := (x * 374761393 + y * 668265263 + seed * 2654435761 + salt * 40503) & 0xFFFFFFFF
	h = (h ^ (h >> 13)) & 0xFFFFFFFF
	h = (h * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float(h & 0xFFFFFF) / float(0x1000000)

func _paint_tile(image: Image, cell: Vector2i, pattern: String, seed: int) -> void:
	var origin := cell * Tiles.TILE_PX
	for y in Tiles.TILE_PX:
		for x in Tiles.TILE_PX:
			var value := _sample(pattern, seed, x, y)
			image.set_pixel(origin.x + x, origin.y + y, Color(value, value, value, 1.0))

## The value a painter produces for one pixel. Every branch returns a grey level; colour is
## applied later by the mesher, so a painter must never depend on which block it is for.
func _sample(pattern: String, seed: int, x: int, y: int) -> float:
	var n := _noise(seed, x, y)
	match pattern:
		"flat":
			return BASE
		"speckle":
			# Stone and sand: fine dither plus a few darker mineral grains.
			var grain := _noise(seed, x, y, 1)
			var value := BASE - RANGE * 0.35 * n
			if grain > 0.93:
				value -= RANGE * 0.5
			return value
		"grain":
			# Dirt and timber: horizontal streaks, because both are drawn as layered matter.
			var streak := _noise(seed, x, y / 3, 2)
			return BASE - RANGE * (0.25 + 0.5 * streak) * (0.6 + 0.4 * n)
		"grit":
			# Gravel: coarse clumps rather than fine dither.
			var clump := _noise(seed, x / 3, y / 3, 3)
			return BASE - RANGE * (0.3 + 0.9 * clump)
		"planks":
			var board := (y / 8) % 2
			var seam := 1.0 if y % 8 != 0 else 0.55
			return BASE * seam - RANGE * 0.25 * _noise(seed + board, x / 4, y, 4)
		"bricks":
			var row := y / 8
			var offset := 0 if row % 2 == 0 else 8
			var joint := (x + offset) % 16 == 0 or y % 8 == 0
			return BASE * (0.5 if joint else 1.0) - RANGE * 0.3 * _noise(seed, x, y / 3, 5)
		"crack":
			var veins := absf(sin(float(x) * 0.7 + float(y) * 0.35 + _noise(seed, 0, 0, 6) * 6.0))
			var value := BASE - RANGE * 0.3 * n
			if veins < 0.08:
				value -= RANGE * 0.9
			return value
		"grass_top":
			# Tufts: brighter blades on a darker mat, so a grass top reads as plants from above.
			var blade := _noise(seed, x / 2, y / 2, 7)
			return BASE * (0.82 + 0.35 * blade) - RANGE * 0.2 * n
		"grass_side":
			# Soil with a ragged fringe of grass along the top ~6 px.
			var fringe := 5 + int(_noise(seed, x, 0, 8) * 4.0)
			if y < fringe:
				return BASE * (0.9 + 0.2 * _noise(seed, x / 2, y, 7))
			return BASE - RANGE * (0.4 + 0.5 * _noise(seed, x, y / 3, 2))
		"leaf":
			# Holes are what sells foliage: fully dark pixels the palette turns into gaps.
			var hole := _noise(seed, x / 2, y / 2, 9)
			if hole > 0.78:
				return BASE * 0.45
			return BASE * (0.8 + 0.35 * hole) - RANGE * 0.15 * n
		"crop_rows":
			if x % 6 < 2:
				return BASE * (0.85 + 0.2 * _noise(seed, y / 3, x, 10))
			return BASE * 0.7 - RANGE * 0.25 * n
		"bark":
			# Vertical ridges with deep grooves between them.
			var ridge := _noise(seed, x / 2, y, 11)
			return BASE * (0.7 + 0.4 * ridge) - RANGE * 0.3 * n
		"rings":
			var radius := Vector2(x - 15.5, y - 15.5).length()
			var ring := 1.0 - 0.35 * absf(sin(radius * 0.9))
			return BASE * ring - RANGE * 0.2 * n
		"water_ripple":
			var wave := sin(float(x) * 0.5 + float(y) * 0.3) * 0.5 + 0.5
			return BASE * (0.86 + 0.18 * wave) - RANGE * 0.1 * n
		"sparkle":
			# Ore flecks are painted by _paint_accent, not here.
			return BASE
		"panel":
			# Cast concrete: formwork panel seams on an 11 px pitch.
			var seam := (x % 11 == 0 or y % 11 == 0)
			return BASE * (0.72 if seam else 1.0) - RANGE * 0.25 * _noise(seed, x, y / 2, 12)
		"frame":
			return BASE
		"strata":
			var band := (y / 5) % 3
			return BASE * (0.86 + 0.1 * band) - RANGE * 0.3 * _noise(seed, x, y / 2, 13)
		"asphalt":
			var chip := _noise(seed, x, y, 14)
			return BASE * (0.78 + 0.06 * chip) - RANGE * 0.5 * n
		"rubble_pile":
			var stone := _noise(seed, x / 4, y / 4, 15)
			var edge := _noise(seed, x, y, 16)
			var value := BASE * (0.75 + 0.3 * stone)
			if edge > 0.9:
				value *= 0.6
			return value
		"snow_crust":
			var crust := _noise(seed, x / 2, y / 2, 17)
			return BASE * (0.92 + 0.12 * crust) - RANGE * 0.15 * n
		"ribs":
			return BASE
		"slag":
			# Cooled slag: glossy blobs with dark glassy pits.
			var blob := _noise(seed, x / 3, y / 3, 18)
			if blob > 0.72:
				return BASE * 0.55
			return BASE * (0.85 + 0.2 * blob)
	return BASE

## Second pass painters: things that sit *on* a base texture rather than replacing it.
func _paint_accent(image: Image, cell: Vector2i, pattern: String, seed: int) -> void:
	var origin := cell * Tiles.TILE_PX
	match pattern:
		"sparkle":
			# Six flecks per tile, bright, so an ore vein reads from a few metres away.
			for index in 6:
				var px := int(_noise(seed, index, 0, 20) * Tiles.TILE_PX)
				var py := int(_noise(seed, 0, index, 21) * Tiles.TILE_PX)
				image.set_pixel(origin.x + px, origin.y + py, Color(1.0, 1.0, 1.0, 1.0))
				if px + 1 < Tiles.TILE_PX:
					image.set_pixel(origin.x + px + 1, origin.y + py, Color(0.98, 0.98, 0.98, 1.0))
		"ribs":
			# Rebar mesh showing through broken concrete: four vertical bars.
			for bar in 4:
				var px := 3 + bar * 8
				for y in Tiles.TILE_PX:
					if y < 3 or y > Tiles.TILE_PX - 4:
						continue
					var shade := 1.0 - 0.18 * _noise(seed, bar, y, 22)
					image.set_pixel(origin.x + px, origin.y + y, Color(shade, shade, shade, 1.0))
					image.set_pixel(origin.x + px + 1, origin.y + y, Color(shade * 0.9, shade * 0.9, shade * 0.9, 1.0))
		"frame":
			# Window and door: a dark frame inset one pixel from the tile edge.
			for y in Tiles.TILE_PX:
				for x in Tiles.TILE_PX:
					var edge := x <= 2 or y <= 2 or x >= Tiles.TILE_PX - 3 or y >= Tiles.TILE_PX - 3
					if edge:
						image.set_pixel(origin.x + x, origin.y + y, Color(0.55, 0.55, 0.55, 1.0))
					elif x == 3 or y == 3 or x == Tiles.TILE_PX - 4 or y == Tiles.TILE_PX - 4:
						image.set_pixel(origin.x + x, origin.y + y, Color(0.8, 0.8, 0.8, 1.0))

## A slot that has to read as translucent gets its alpha written here rather than in a
## painter, so the same base texture can serve an opaque and a clear block later.
func _punch_alpha(image: Image, cell: Vector2i, slot: String) -> void:
	var origin := cell * Tiles.TILE_PX
	for y in Tiles.TILE_PX:
		for x in Tiles.TILE_PX:
			var colour := image.get_pixel(origin.x + x, origin.y + y)
			# Water keeps 62% opacity so the bed shows through; glass keeps 55% and lets the
			# frame stay solid, which is what makes a window read as a window.
			var alpha := 0.62 if slot == "water" else 0.55
			var edge := x <= 2 or y <= 2 or x >= Tiles.TILE_PX - 3 or y >= Tiles.TILE_PX - 3
			if edge:
				alpha = 1.0
			colour.a = alpha
			image.set_pixel(origin.x + x, origin.y + y, colour)
