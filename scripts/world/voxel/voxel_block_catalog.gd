class_name VoxelBlockCatalog
extends RefCounted

## Shape names, loaded by path rather than by global class name: the rules process (the Go
## side's Godot worker) has no editor class cache, so a bare `VoxelBlockShapes` reference
## resolves in the assistant's editor and fails at import time in the deployed image. That
## failure has already happened once in this repository with `voxel_mine.gd`.
const VoxelBlockShapes = preload("res://scripts/world/voxel/voxel_block_shapes.gd")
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

## --- harvestable ore veins -------------------------------------------------
## No longer generated since v5 (see `TERRAIN`): alloy and parts now come out of the ruin
## bodies. Kept, with their yields, because ids are append-only and an archive may hold them.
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
## the surface, because a paved street must not read as somebody's collapsed house. No longer
## generated since v5 (built-up land is plain `DIRT`); kept because ids are append-only.
const COMPACTED := 29

## --- shaped build blocks (ids 30+) ---------------------------------------
## Same one metre, same one id, same one ledger entry as every other block: only the geometry
## differs. This is the affordable way to get a silhouette that is not a stack of cubes — the
## alternative, a smaller voxel size, multiplies the ledger, the sync log and the navigation
## grid by 8x for the same freedom. See `voxel_block_shapes.gd`.
const SLAB_STONE := 30
const STAIR_STONE := 31
const RAMP_STONE := 32
const RAIL_METAL := 33
const RIDGE_ROOF := 34
const FRAME_DOOR := 35
const STAIR_WOOD := 36
const RAIL_WOOD := 37

## A harvestable clump of long grass standing one metre proud of a grass plain. The voxel form
## of the old `grass` resource: the drawn grass field below is decoration and cannot be cut,
## so the thing a player actually harvests is a block like any other plant.
##
## Deliberately *not* a tree or crop harvest target. Those two kinds are a protocol (the Go
## validator checks `tree`/`crop` ids and their hit limits), and a third kind would mean a new
## branch on both ends for a handful of herbs. A tuft is mined instead, through the block
## yield table both ends already share.
const GRASS_TUFT := 38

## --- flowing water (ids 39+) ----------------------------------------------
## Water the way a blocky world has it: `WATER` is a *source* (what the generator fills seas,
## rivers and lakes with, and what never moves on its own), and these are the water a source
## spills into. `WATER_FLOW_7` sits next to a source and every further metre sideways is one
## level less, down to `WATER_FLOW_1`; `WATER_FALLING` is a column dropping under water, drawn
## full height and spreading at full strength where it lands. The server's `VoxelWater` decides
## which of them a metre holds; the client only draws what the edit log says.
##
## One id per level rather than a level byte on a second channel: the archive, the sync log, the
## Go mirror and the mesher all already speak one id per metre, and eight ids cost nothing.
const WATER_FLOW_1 := 39
const WATER_FLOW_2 := 40
const WATER_FLOW_3 := 41
const WATER_FLOW_4 := 42
const WATER_FLOW_5 := 43
const WATER_FLOW_6 := 44
const WATER_FLOW_7 := 45
const WATER_FALLING := 46

## --- still water surface (ids 47+) ----------------------------------------
## The top metre of a river or lake that is only partly full, at levels 1..7 of 8. Generated
## water follows the measured terrain, so its surface falls through whole metres along a river;
## drawn with full sources only, every metre it crossed was a one-metre step in the water. These
## share the sources' fluid, and the mesher raises each top corner to the highest level beside it,
## so a column with a partial top and its fuller neighbour meet in a slope instead of a step.
##
## Still, like a source: `VoxelWater` never changes them by themselves, so a river at rest costs
## nothing and does not drain. They are not `is_flowing_water`, and they spread at their own level
## once something opens beside them, the way any water does.
const WATER_SURFACE_1 := 47
const WATER_SURFACE_2 := 48
const WATER_SURFACE_3 := 49
const WATER_SURFACE_4 := 50
const WATER_SURFACE_5 := 51
const WATER_SURFACE_6 := 52
const WATER_SURFACE_7 := 53

## --- surface ruin remnants (ids 54+) ----------------------------------------
## What a century leaves standing of a building above the ground: a weathered concrete wall and a
## rusted rebar frame. They are blocks of the object layer, written by the generator, so a body can
## walk around them, stand on them and dig them out. They pay nothing: the salvage stays in the
## buried body (`RUIN_BODY`), so a wall standing over it is never a second source of scrap.
const RUIN_WALL := 54
const RUIN_FRAME := 55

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
	# Shaped build blocks pay back like the straight ones: taking your own wall down returns
	# the same nothing that placing it cost, so a build block is never a resource source.
	SLAB_STONE: {}, STAIR_STONE: {}, RAMP_STONE: {}, RAIL_METAL: {},
	RIDGE_ROOF: {}, FRAME_DOOR: {}, STAIR_WOOD: {}, RAIL_WOOD: {},
	TRUNK: {"wood": 1},
	LEAVES: {},
	STUMP: {"wood": 1},
	BUSH: {},
	CROP_WHEAT: {"wheat": 1},
	CROP_RICE: {"rice": 1},
	GRASS_TUFT: {"herbs": 1},
	RUIN_WALL: {},
	RUIN_FRAME: {},
}

## Blocks the player may remove. Everything else is scenery or structural filler.
const MINEABLE := [
	DIRT, GRASS, SAND, GRAVEL, CLAY, ROCK, COMPACTED,
	RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE,
	ORE_SCRAP, ORE_ALLOY, ORE_PARTS,
	TRUNK, LEAVES, STUMP, BUSH, CROP_WHEAT, CROP_RICE, GRASS_TUFT,
	BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
	SLAB_STONE, STAIR_STONE, RAMP_STONE, RAIL_METAL, RIDGE_ROOF, FRAME_DOOR,
	STAIR_WOOD, RAIL_WOOD,
	RUIN_WALL, RUIN_FRAME,
]

## Blocks that stop the player. Water, leaves and crops do not.
const SOLID := [
	STONE, DIRT, GRASS, SAND, GRAVEL, CLAY, BEDROCK, SNOW, ROCK,
	RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE,
	ORE_SCRAP, ORE_ALLOY, ORE_PARTS,
	TRUNK, STUMP,
	BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
	SLAB_STONE, STAIR_STONE, RAMP_STONE, RAIL_METAL, FRAME_DOOR, STAIR_WOOD, RAIL_WOOD,
	COMPACTED,
	RUIN_WALL, RUIN_FRAME,
]

## Ids that are not full cubes. Their model comes from `voxel_block_shapes.gd` (or a lowered
## cube), and `VoxelSurface` still reads their *cell* top, so navigation needs no case for
## them: a stair's cell top is its upper tread.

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
	GRASS_TUFT: Color(0.33, 0.50, 0.24),
	STUMP: Color(0.35, 0.26, 0.17),
	BUSH: Color(0.24, 0.38, 0.20),
	BLOCK_FLOOR: Color(0.55, 0.50, 0.44),
	BLOCK_WALL: Color(0.62, 0.60, 0.56),
	BLOCK_WINDOW: Color(0.55, 0.72, 0.80),
	BLOCK_DOOR: Color(0.40, 0.28, 0.18),
	BLOCK_BEAM: Color(0.34, 0.30, 0.26),
	COMPACTED: Color(0.46, 0.45, 0.43),
	SLAB_STONE: Color(0.52, 0.51, 0.49),
	STAIR_STONE: Color(0.52, 0.51, 0.49),
	RAMP_STONE: Color(0.50, 0.49, 0.47),
	RAIL_METAL: Color(0.48, 0.50, 0.53),
	RIDGE_ROOF: Color(0.42, 0.30, 0.24),
	FRAME_DOOR: Color(0.36, 0.26, 0.18),
	STAIR_WOOD: Color(0.44, 0.31, 0.19),
	RAIL_WOOD: Color(0.40, 0.28, 0.18),
	WATER_FLOW_1: Color(0.16, 0.34, 0.52),
	WATER_FLOW_2: Color(0.16, 0.34, 0.52),
	WATER_FLOW_3: Color(0.16, 0.34, 0.52),
	WATER_FLOW_4: Color(0.16, 0.34, 0.52),
	WATER_FLOW_5: Color(0.16, 0.34, 0.52),
	WATER_FLOW_6: Color(0.16, 0.34, 0.52),
	WATER_FLOW_7: Color(0.16, 0.34, 0.52),
	WATER_FALLING: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_1: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_2: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_3: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_4: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_5: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_6: Color(0.16, 0.34, 0.52),
	WATER_SURFACE_7: Color(0.16, 0.34, 0.52),
	RUIN_WALL: Color(0.50, 0.49, 0.45),
	RUIN_FRAME: Color(0.42, 0.27, 0.19),
}

## Highest id in use. The blocky library must hold at least this many models, and the
## generator clamps every write against it so a typo cannot index past the mesh table.
const MAX_ID := 55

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
	# A tuft is cut by hand, not harvested through the tree/crop protocol: it is not a trunk
	# and has no hit counter, so the pickaxe path is the one that pays it.
	GRASS_TUFT,
	BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
	SLAB_STONE, STAIR_STONE, RAMP_STONE, RAIL_METAL, RIDGE_ROOF, FRAME_DOOR,
	STAIR_WOOD, RAIL_WOOD,
	RUIN_WALL, RUIN_FRAME,
]

## Ruin body grades. A mine that takes one of these is also one unit of the buried wreck it
## belongs to, which is what the reducer's ruin deposit and the ledger still count.
const RUIN_BODY := [RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE]

## Blocks a player may place. Terrain ids are deliberately absent: a player who could place
## STONE or WATER could rewrite the map, and the generator would then disagree with the
## archive about what was original.
const PLACEABLE := [BLOCK_FLOOR, BLOCK_WALL, BLOCK_WINDOW, BLOCK_DOOR, BLOCK_BEAM,
	SLAB_STONE, STAIR_STONE, RAMP_STONE, RAIL_METAL, RIDGE_ROOF, FRAME_DOOR,
	STAIR_WOOD, RAIL_WOOD]

static func is_diggable(id: int) -> bool:
	return id in DIGGABLE

static func is_ruin_body(id: int) -> bool:
	return id in RUIN_BODY

static func is_placeable(id: int) -> bool:
	return id in PLACEABLE

## Scrap a placed block costs its placer. One price for every build block keeps placement
## out of the economy argument: a wall is not a cheaper wall because it is a window.
const PLACE_COST := {"scrap": 1}

## The top *solid* metre of a column whose smooth ground stands at `ground` metres.
##
## The ground is a signed distance field sampled at metre centres (`voxel_world_node.gd`): the
## metre whose cube is [y, y + 1) is solid exactly when its centre, y + 0.5, lies below the
## surface. So the highest solid metre is the last one whose centre is under `ground`, and the
## first empty one above it is where a crop, a tuft or a water column starts.
##
## The blocky world answered `floori(ground)` here, because a column top was a whole cube face.
## A smooth surface can stand anywhere inside a metre, so the half-metre centre is the rule now;
## everything that places or finds a block on the natural surface — the generator, the harvest
## layer, the drawn grass — asks this one function so they cannot drift apart again.
##
## Kept in the catalog rather than in the generator because the harvest layer needs the same
## answer and the rules process cannot load the generator (it extends `VoxelGeneratorScript`,
## which only exists in builds carrying the godot_voxel extension). One rule, one place.
static func surface_of(ground: float) -> int:
	return ceili(ground - 0.5) - 1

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

## What grows on the dirt, by land-cover code. The cover class no longer *allows* or *forbids*
## a plant; it only makes some more common than others, so a forest still has the odd wheat
## stalk gone wild and a street has a tree pushing through it.
##
## `tree` is the chance per 8 m tree cell; `crop`, `tuft` and `bush` are chances per metre and
## share one roll, so their sum per cover must stay below 1 and a metre carries at most one of
## them. The dominant values are the ones the exclusive lists used to give (tree cover 0.55,
## other wooded classes 0.18, cropland crops 0.1, tufts 0.10, bushes 0.12); every other entry
## is the sparse "can still happen" share. Open water (80) grows nothing: its ground is a bed.
const GROWTH := {
	10: {"tree": 0.55, "crop": 0.003, "tuft": 0.10, "bush": 0.12}, # tree cover
	20: {"tree": 0.18, "crop": 0.003, "tuft": 0.10, "bush": 0.12}, # shrubland
	30: {"tree": 0.18, "crop": 0.005, "tuft": 0.10, "bush": 0.12}, # grassland
	40: {"tree": 0.14, "crop": 0.02, "tuft": 0.08, "bush": 0.16}, # cropland, a century fallow: scrub and saplings, a few feral stalks
	50: {"tree": 0.30, "crop": 0.002, "tuft": 0.10, "bush": 0.22}, # built-up, a century untended: thicket through the streets
	60: {"tree": 0.01, "crop": 0.001, "tuft": 0.02, "bush": 0.01}, # bare / sparse
	70: {"tree": 0.0, "crop": 0.0, "tuft": 0.005, "bush": 0.0}, # snow and ice
	80: {"tree": 0.0, "crop": 0.0, "tuft": 0.0, "bush": 0.0}, # open water
	90: {"tree": 0.18, "crop": 0.01, "tuft": 0.10, "bush": 0.12}, # herbaceous wetland
	95: {"tree": 0.18, "crop": 0.0, "tuft": 0.10, "bush": 0.02}, # mangrove
	100: {"tree": 0.02, "crop": 0.0, "tuft": 0.06, "bush": 0.04}, # moss and lichen
}
## Unlisted codes (no-data) read as grassland, which is what the ground used to default to.
const GROWTH_DEFAULT := 30

## Plant chances (`tree`, `crop`, `tuft`, `bush`) under one land-cover code. Returns the shared
## table entry: read it, never write to it.
static func growth_of(cover: int) -> Dictionary:
	return GROWTH.get(cover, GROWTH[GROWTH_DEFAULT])

static func is_solid(id: int) -> bool:
	return id in SOLID

## Blocks whose faces must still be emitted against a neighbour, because a shared face is
## genuinely visible through them: leaves and crops (a culled canopy collapses into holes) and
## every shape that does not fill its cell.
##
## This is *culling*, not collision. A slab is here because the neighbour's face shows above
## it, but a slab is still solid ground — `SOLID` and this list answer different questions and
## conflating them made every half block fall through (`SLAB_STONE` was listed here and its
## collider was then switched off by the library).
const SEE_THROUGH := [
	LEAVES, CROP_WHEAT, CROP_RICE, BUSH, WATER, GRASS_TUFT,
	SLAB_STONE, STAIR_STONE, RAMP_STONE, RAIL_METAL, RIDGE_ROOF, FRAME_DOOR,
	STAIR_WOOD, RAIL_WOOD,
	WATER_FLOW_1, WATER_FLOW_2, WATER_FLOW_3, WATER_FLOW_4, WATER_FLOW_5, WATER_FLOW_6,
	WATER_FLOW_7, WATER_FALLING,
	WATER_SURFACE_1, WATER_SURFACE_2, WATER_SURFACE_3, WATER_SURFACE_4, WATER_SURFACE_5, WATER_SURFACE_6, WATER_SURFACE_7,
]

## Blocks a body passes through. Separate from `SEE_THROUGH` on purpose: water is both, a
## canopy is see-through and walk-through, but a slab, stair, ramp or a door frame are
## see-through and *solid*.
const PASSABLE := [WATER, LEAVES, CROP_WHEAT, CROP_RICE, BUSH, GRASS_TUFT, RIDGE_ROOF,
	WATER_FLOW_1, WATER_FLOW_2, WATER_FLOW_3, WATER_FLOW_4, WATER_FLOW_5, WATER_FLOW_6,
	WATER_FLOW_7, WATER_FALLING, WATER_SURFACE_1, WATER_SURFACE_2, WATER_SURFACE_3, WATER_SURFACE_4, WATER_SURFACE_5, WATER_SURFACE_6, WATER_SURFACE_7]

static func is_passable(id: int) -> bool:
	return id in PASSABLE

## Every water id, source first. The order is the mesher's level order: index 0 is the source.
const WATERS := [WATER, WATER_FALLING, WATER_FLOW_7, WATER_FLOW_6, WATER_FLOW_5, WATER_FLOW_4,
	WATER_FLOW_3, WATER_FLOW_2, WATER_FLOW_1, WATER_SURFACE_1, WATER_SURFACE_2, WATER_SURFACE_3, WATER_SURFACE_4, WATER_SURFACE_5, WATER_SURFACE_6, WATER_SURFACE_7]
## Strength a water metre spreads with, as levels: a source and a falling column spread at full
## strength (8), a flowing metre at its own level. The metre beside it gets one level less.
const WATER_SOURCE_LEVEL := 8

static func is_water(id: int) -> bool:
	return id == WATER or (id >= WATER_FLOW_1 and id <= WATER_SURFACE_7)

## Water that exists only because a source or a column feeds it: everything but `WATER`.
static func is_flowing_water(id: int) -> bool:
	return id >= WATER_FLOW_1 and id <= WATER_FALLING

## Level of one water metre in 1..8, or 0 for anything that is not water.
static func water_level(id: int) -> int:
	if id == WATER or id == WATER_FALLING:
		return WATER_SOURCE_LEVEL
	if id >= WATER_FLOW_1 and id <= WATER_FLOW_7:
		return id - WATER_FLOW_1 + 1
	if id >= WATER_SURFACE_1 and id <= WATER_SURFACE_7:
		return id - WATER_SURFACE_1 + 1
	return 0

## Still-surface id for a level in 1..7; `WATER` for a full metre, `AIR` for an empty one.
static func surface_block(level: int) -> int:
	if level <= 0:
		return AIR
	if level >= WATER_SOURCE_LEVEL:
		return WATER
	return WATER_SURFACE_1 + level - 1

## Flowing-water id for a level in 1..7, or `AIR` below 1. 8 and above is not a flowing level:
## only a source or a falling column holds a full metre.
static func flow_block(level: int) -> int:
	if level < 1:
		return AIR
	return WATER_FLOW_1 + mini(level, 7) - 1

static func is_see_through(id: int) -> bool:
	return id in SEE_THROUGH

## Shape per id, for the ids that are not a plain full cube. `voxel_block_library.gd` asks this
## before it decides between a cube, a lowered cube and a mesh model.
const SHAPE := {
	SLAB_STONE: VoxelBlockShapes.SLAB,
	STAIR_STONE: VoxelBlockShapes.STAIR,
	RAMP_STONE: VoxelBlockShapes.RAMP,
	RAIL_METAL: VoxelBlockShapes.RAIL,
	RIDGE_ROOF: VoxelBlockShapes.RIDGE,
	FRAME_DOOR: VoxelBlockShapes.FRAME,
	STAIR_WOOD: VoxelBlockShapes.STAIR,
	RAIL_WOOD: VoxelBlockShapes.RAIL,
}

## Shaped ids that deliberately have no collision: roof furniture a player should be able to
## stand on rather than be walled off by. Everything else in `SHAPE` carries boxes.
const SHAPE_PASSABLE := [RIDGE_ROOF]

static func shape_of(id: int) -> String:
	return str(SHAPE.get(id, VoxelBlockShapes.CUBE))

## True when the id needs a generated mesh rather than a cube with a height.
static func is_shaped(id: int) -> bool:
	var shape := shape_of(id)
	return shape != VoxelBlockShapes.CUBE and shape != VoxelBlockShapes.SLAB

## True when the id is a cube that stops short of the metre. Only the slab uses this; the
## stair could have been built from two stacked cubes, but a real mesh gives it a proper
## tread face and one collision box per step instead of two overlapping ones.
static func is_slab(id: int) -> bool:
	return shape_of(id) == VoxelBlockShapes.SLAB

## Height of a lowered cube, as a fraction of the metre. Unused for full cubes.
static func slab_height(id: int) -> float:
	return 0.5 if is_slab(id) else 1.0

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

## What the generator writes into the smooth ground (`VoxelWorldGenerator`): a skin metre on
## top (`skin_of`), dirt, stone, bedrock under `MIN_Y`, and the buried building scrap of a ruin.
## `GRAVEL`, `CLAY`, `COMPACTED` (except as a pad's fill, see `FILL`) and the `ORE_*` ids keep
## their numbers (append-only, and an archive may still hold them) but nothing generates them.
const TERRAIN := [BEDROCK, DIRT, STONE, GRASS, SAND, SNOW, RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG]

## --- smooth ground ----------------------------------------------------------
## The ground is not made of cubes any more. It is a signed distance field (SDF) meshed by
## Transvoxel, and every one of these ids is a *material* of that field rather than a block:
## the metre's shape comes from the distance, its texture and its yield from the id. Plants,
## water and anything a player places stay blocks on a second, blocky layer above it, which is
## why `is_ground` is the question every edit path asks first.
const GROUND := [STONE, DIRT, GRASS, SAND, GRAVEL, CLAY, BEDROCK, SNOW, ROCK,
	RUIN_CONCRETE, RUIN_REBAR, RUIN_SLAG, RUBBLE, ORE_SCRAP, ORE_ALLOY, ORE_PARTS, COMPACTED]

static func is_ground(id: int) -> bool:
	return id in GROUND

## Material a pad or a filled column is made of: trampled, packed ground. It pays nothing when
## dug, like the `BLOCK_FLOOR` filler of the blocky world it replaces, and it reads as worked
## ground rather than as meadow, so a flattened pad loses its grass.
const FILL := COMPACTED

## Distances are clamped to this many metres either side of the surface. Only the zero crossing
## is drawn, so a voxel further away than this carries no information, and clamping lets a block
## of open sky or deep rock compress to one uniform value.
const SDF_LIMIT := 4.0

## One smooth-ground edit travels and is archived as a single integer, next to the block ids the
## blocky layer uses: bit 30 marks it as ground, bits 8..23 carry the distance in 1/256 m and
## bits 0..7 the material. Block ids stay below 256, so the two can never be confused, and the
## sync log, the archive journal and the deferred-edit table keep one integer per metre.
const GROUND_EDIT := 1 << 30
const SDF_STEP := 256.0

static func pack_ground(sdf: float, material: int) -> int:
	var quantised := clampi(roundi(sdf * SDF_STEP), -32767, 32767)
	return GROUND_EDIT | ((quantised + 32768) << 8) | (material & 0xFF)

static func is_ground_edit(value: int) -> bool:
	return value & GROUND_EDIT != 0

static func edit_sdf(value: int) -> float:
	return float(((value >> 8) & 0xFFFF) - 32768) / SDF_STEP

static func edit_material(value: int) -> int:
	return value & 0xFF

## The id a ground edit leaves standing at its metre: the material when the metre ends solid,
## `AIR` when the edit opened it.
static func edit_block(value: int) -> int:
	if not is_ground_edit(value):
		return value
	return edit_material(value) if edit_sdf(value) < 0.0 else AIR

## Material of the top metre of the natural ground: meadow everywhere, sand under water. Land
## cover does not pick it. Cover only decides what grows on top (`VoxelObjectGenerator`,
## `grows_grass`), so there is no farmland or bare-soil ground, and the terrain shader paints
## every dry top as meadow on flat ground and as rock down the steep sides.
static func skin_of(wet: bool) -> int:
	return SAND if wet else GRASS

## Land-cover codes whose dirt grows drawn grass: tree cover, shrubland, grassland, herbaceous
## wetland, mangrove and moss. Cropland, built-up, bare and snow stay bare dirt.
const GRASS_COVER := [10, 20, 30, 90, 95, 100]

static func grows_grass(cover: int) -> bool:
	return cover in GRASS_COVER
