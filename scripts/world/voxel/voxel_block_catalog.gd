class_name VoxelBlockCatalog
extends RefCounted
## Authoritative voxel block vocabulary shared by the client mesher, the OSM-to-voxel
## generator and the dedicated server. One voxel is exactly one cubic metre: voxel id
## N occupies [N.x, N.x + 1) metres, so a data block of 32 voxels is a 32 m cube.
##
## Ids are append-only. Persisted chunks store raw ids, so renumbering an existing
## entry silently rewrites every saved world; always add at the end.
##
## Channel 0 carries the block id. Channel 1 (when used) carries an ore-grade byte so
## one mineable block type can express several yields without new ids.

## Editable column of the world: below `MIN_Y` it is bedrock, above `SCAN_CEILING` nothing is
## written. They live in the catalog rather than in the generator because the reducer bounds
## coordinates with them, and the reducer cannot load the generator: `voxel_world_generator.gd`
## extends `VoxelGeneratorScript`, which only exists in builds that carry the godot_voxel
## extension. Pure data belongs here; anything that needs the plugin does not.
const MIN_Y := -24
const SCAN_CEILING := 96

## Value 0 is the mesher's empty/air sentinel and is never written explicitly.
const AIR := 0

## --- terrain solids -------------------------------------------------------
const STONE := 1
const DIRT := 2
const GRASS := 3
const SAND := 4
const GRAVEL := 5
const CLAY := 6
const WATER := 7
const BEDROCK := 8
const SNOW := 9
const ROCK := 10

## --- ruins as excavatable underground bodies ------------------------------
## Concrete/rust/slag replace the old surface rubble decal: the wrecked building is now
## a volume under the ground that must be dug out. Grades differ in yield, not id.
const RUIN_CONCRETE := 11
const RUIN_REBAR := 12
const RUIN_SLAG := 13
const RUBBLE := 14

## --- harvestable ore veins (placed beneath OSM building footprints) --------
const ORE_SCRAP := 15
const ORE_ALLOY := 16
const ORE_PARTS := 17

## --- vegetation ----------------------------------------------------------
## Trunks and crowns are solid so felling is a voxel edit, matching tree regrowth.
const TRUNK := 18
const LEAVES := 19
const CROP_WHEAT := 20
const CROP_RICE := 21
const STUMP := 22
const BUSH := 23

## --- player construction -------------------------------------------------
const BLOCK_FLOOR := 24
const BLOCK_WALL := 25
const BLOCK_WINDOW := 26
const BLOCK_DOOR := 27
const BLOCK_BEAM := 28
## Trampled, sealed ground of built-up land. Distinct from RUBBLE, which is a wreck left on
## the surface, because a paved street must not read as somebody's collapsed house.
const COMPACTED := 29

## Resources each block yields when mined, as {resource: amount}.
## Keys match scripts/simulation inventory keys, so a dig can credit stock directly.
const YIELD := {
	STONE: {"scrap": 0},
	DIRT: {},
	GRASS: {},
	SAND: {},
	GRAVEL: {},
	CLAY: {},
	BEDROCK: {},
	ROCK: {"scrap": 0},
	RUIN_CONCRETE: {"scrap": 1},
	RUIN_REBAR: {"scrap": 2, "parts": 1},
	RUIN_SLAG: {"alloy": 1},
	RUBBLE: {"scrap": 1},
	COMPACTED: {},
	ORE_SCRAP: {"scrap": 2},
	ORE_ALLOY: {"alloy": 1},
	ORE_PARTS: {"parts": 1},
	TRUNK: {"wood": 1},
	LEAVES: {},
	STUMP: {"wood": 1},
	BUSH: {},
	CROP_WHEAT: {"wheat": 1},
	CROP_RICE: {"rice": 1},
}

## Blocks the player may remove. Everything else is scenery or structural filler.
const MINEABLE := [
	DIRT, GRASS, SAND, GRAVEL, CLAY, ROCK, COMPACTED,
	RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE,
	ORE_SCRAP, ORE_ALLOY, ORE_PARTS,
	TRUNK, LEAVES, STUMP, BUSH, CROP_WHEAT, CROP_RICE,
	BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
]

## Blocks that stop the player. Water, leaves and crops do not.
const SOLID := [
	STONE, DIRT, GRASS, SAND, GRAVEL, CLAY, BEDROCK, SNOW, ROCK,
	RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE,
	ORE_SCRAP, ORE_ALLOY, ORE_PARTS,
	TRUNK, STUMP,
	BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
	COMPACTED,
]

## Colour is the mesher's fallback tint, so the world reads correctly before any
## texture atlas exists. Vertex-colour shading keeps the blocky look unambiguous.
const COLOR := {
	STONE: Color(0.44, 0.44, 0.46),
	DIRT: Color(0.38, 0.27, 0.18),
	GRASS: Color(0.26, 0.48, 0.23),
	SAND: Color(0.78, 0.72, 0.52),
	GRAVEL: Color(0.53, 0.51, 0.48),
	CLAY: Color(0.55, 0.42, 0.33),
	WATER: Color(0.16, 0.34, 0.52),
	BEDROCK: Color(0.16, 0.16, 0.18),
	SNOW: Color(0.88, 0.90, 0.93),
	ROCK: Color(0.36, 0.35, 0.34),
	RUIN_CONCRETE: Color(0.60, 0.58, 0.55),
	RUIN_REBAR: Color(0.46, 0.30, 0.22),
	RUIN_SLAG: Color(0.29, 0.29, 0.32),
	RUBBLE: Color(0.50, 0.47, 0.44),
	ORE_SCRAP: Color(0.42, 0.52, 0.58),
	ORE_ALLOY: Color(0.58, 0.54, 0.30),
	ORE_PARTS: Color(0.50, 0.34, 0.52),
	TRUNK: Color(0.31, 0.22, 0.14),
	LEAVES: Color(0.20, 0.42, 0.18),
	CROP_WHEAT: Color(0.74, 0.66, 0.28),
	CROP_RICE: Color(0.62, 0.70, 0.34),
	STUMP: Color(0.35, 0.26, 0.17),
	BUSH: Color(0.24, 0.38, 0.20),
	BLOCK_FLOOR: Color(0.55, 0.50, 0.44),
	BLOCK_WALL: Color(0.62, 0.60, 0.56),
	BLOCK_WINDOW: Color(0.55, 0.72, 0.80),
	BLOCK_DOOR: Color(0.40, 0.28, 0.18),
	BLOCK_BEAM: Color(0.34, 0.30, 0.26),
	COMPACTED: Color(0.46, 0.45, 0.43),
}

## Highest id in use. The blocky library must hold at least this many models, and the
## generator clamps every write against it so a typo cannot index past the mesh table.
const MAX_ID := 29

static func is_mineable(id: int) -> bool:
	return id in MINEABLE

## Blocks a pickaxe may take out of the ground, and pay for. Separate from `MINEABLE`
## because a pickaxe is not an axe: a tree and a crop are harvest targets with their own
## hit counter, and letting a dig also clear them would give two independent rewards for one
## block.
const DIGGABLE := [
	STONE, DIRT, GRASS, SAND, GRAVEL, CLAY, SNOW, ROCK, COMPACTED,
	RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE,
	ORE_SCRAP, ORE_ALLOY, ORE_PARTS,
	BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
]

## Ruin body grades. A mine that takes one of these is also one unit of the buried wreck it
## belongs to, which is what the reducer's ruin deposit and the ledger still count.
const RUIN_BODY := [RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE]

## Blocks a player may place. Terrain ids are deliberately absent: a player who could place
## STONE or WATER could rewrite the map, and the generator would then disagree with the
## archive about what was original.
const PLACEABLE := [BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM]

static func is_diggable(id: int) -> bool:
	return id in DIGGABLE

static func is_ruin_body(id: int) -> bool:
	return id in RUIN_BODY

static func is_placeable(id: int) -> bool:
	return id in PLACEABLE

## Scrap a placed block costs its placer. One price for every build block keeps placement
## out of the economy argument: a wall is not a cheaper wall because it is a window.
const PLACE_COST := {"scrap": 1}

## The one metre of one OSM height sample: the voxel whose cube contains it.
##
## A voxel at y occupies [y, y + 1), so the metre a ground sample falls in is `floori`, and
## its top face sits at `floori(g) + 1`. `roundi` was used here once and it was wrong in a
## way no test caught: it disagreed with `floori` on 49.6% of the columns of this block
## (measured), while everything that reads the world back — placing a crop one metre above
## the soil, walking a trunk up from its base, `VoxelSurface`'s ray, `flatten` — asks
## `floori`. The mismatch silently buried every crop whose roll fired and left one metre of
## every other trunk inside the soil, which made about half the trees unharvestable.
##
## Kept in the catalog rather than in the generator because the harvest layer needs the same
## answer and cannot import the generator: that file extends `VoxelGeneratorScript`, which
## only exists in builds carrying the godot_voxel extension. One rule, one place.
static func surface_of(ground: float) -> int:
	return floori(ground)

## Deterministic value in [0, 2^31) for one metre-or-cell coordinate.
##
## Replaces GDScript's `hash()` on the generation path, because the generator's output *is*
## the save format: the archive only stores differences from it, and the client predicts
## against it. `hash()` is documented as unstable across Godot versions, so a routine engine
## upgrade could silently shift every ore vein and tree — and every stored diff with it —
## after a patch release. This function is the project's own and cannot change underneath it.
##
## Mixing is the standard integer hash step (multiply, xor-shift, multiply, xor-shift), all
## masked to 31 bits. **No `%`**: an earlier version used `% 2147483647` and made block
## generation 27% slower than the native `hash()` it replaced (measured 1.85 ms -> 2.33 ms
## per 16^3 block), because integer division is the most expensive instruction here and it
## ran once per vein band.
static func stable_value(v: Vector3i) -> int:
	var h := (v.x * 73856093) ^ (v.y * 19349663) ^ (v.z * 83492791)
	h = (h ^ (h >> 15)) & 0x7FFFFFFF
	h = (h * 1103515245 + 12345) & 0x7FFFFFFF
	return (h ^ (h >> 13)) & 0x7FFFFFFF

static func stable_value_2(a: int, b: int) -> int:
	return stable_value(Vector3i(a, b, 0))

## `stable_value` in [0, 1). Callers multiply by a limit or compare against a chance.
static func roll(v: Vector3i) -> float:
	return float(stable_value(v)) / 2147483648.0

## Value in [0, 100) for one horizontal metre: the small-range helper the ruin ore seam and
## the tree rolls use. Cheaper than dividing, and it keeps the call sites readable.
static func percent(v: Vector3i) -> int:
	return stable_value(v) % 100

## Land-cover codes a tree may stand on. Cropland, built-up and open water are excluded.
## 100 (moss/lichen) is excluded on purpose while `soil_from_cover` still maps it to GRASS:
## a moss plain may be grass to walk on without being forest.
const TREE_COVER := [10, 20, 30, 95, 90]
## Land-cover codes that may carry crops or bushes one metre proud of the soil. Cropland is
## the crop case; the rest get bushes at `BUSH_CHANCE`.
const COVER_COVER := [40, 20, 30, 90, 10]

static func is_solid(id: int) -> bool:
	return id in SOLID

static func yield_of(id: int) -> Dictionary:
	return YIELD.get(id, {})

static func color_of(id: int) -> Color:
	return COLOR.get(id, Color.MAGENTA)

## Trunk height in metres for the tree standing on one horizontal metre column. Derived
## from the column coordinate so the same tree regenerates identically on every LOD and
## after a re-load, which mining and regrowth both rely on.
##
## Uses `stable_value`, not `hash()`: a tree's metres are persisted as an archive diff, so a
## hash that changed under an engine upgrade would move every tree and mis-apply every saved
## felling. See `stable_value` for the reasoning.
static func trunk_height(column: Vector2i) -> int:
	return 4 + stable_value(Vector3i(column.x, column.y, 0)) % 4

## Map an OSM building tone plus a depth band to the matching underground ruin grade.
## Taller buildings leave more rebar, so salvage value tracks what used to be there.
##
## `depth` is measured from the top of the body, so depth 1 is the first metre the player
## digs into. Every grade is a ruin block and never RUBBLE, because RUBBLE is also the
## compacted surface of built-up land: reusing it here would make a buried wreck
## indistinguishable from the street above it, both visually and when counting blocks.
static func ruin_block(tone: String, depth: int) -> int:
	match tone:
		"block":
			return RUIN_REBAR if depth <= 3 else RUIN_CONCRETE
		"industrial":
			return RUIN_SLAG if depth <= 2 else RUIN_REBAR
		"minor":
			return RUIN_REBAR if depth <= 2 else RUIN_CONCRETE
	return RUIN_CONCRETE

## Land-cover class (WorldCover 2021 codes, as decoded by WorldSamples) to the block that
## forms the top of the soil column. Vegetation is placed separately on top; this is the
## ground itself, so it must always be a solid soil block, never a plant or water.
static func soil_from_cover(cover: int) -> int:
	match cover:
		10, 95: return GRASS # tree cover / mangrove
		20, 30, 100: return GRASS # shrubland / grassland / moss
		40: return DIRT # cropland
		50: return COMPACTED # built-up
		60: return GRAVEL # bare / sparse
		70: return SNOW
		80: return SAND # lake and river bed; water is filled above it
		90: return CLAY # herbaceous wetland
		_: return GRASS
