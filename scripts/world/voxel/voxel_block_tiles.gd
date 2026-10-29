class_name VoxelBlockTiles
extends RefCounted
## Tile table for the block atlas: which 32 px cell of `block_atlas.png` each face of each
## block id draws, and which procedural pattern that cell was painted with.
##
## This file is the single source of truth for both sides of the atlas:
## `tools/build_block_atlas.gd` paints the image from `PATTERNS`, and
## `voxel_block_library.gd` assigns `set_tile()` from `tiles_of()`. Splitting them would let
## the image and the mesher disagree, which looks like every block wearing its neighbour's
## texture and is invisible to any test that only checks "a mesh exists".
##
## ## Why colours are not in the atlas
##
## The atlas carries *detail only* — grain, joints, cracks, speckles, leaf holes — painted
## near white. Hue comes from `VoxelBlockCatalog.COLOR` through vertex colours, which the
## mesher already writes per block. Two reasons:
##
## - A recoloured block is a one-line catalog change, not a re-export.
## - The same lattice, ruin and ore artwork works for every grade, so a new ore id costs one
##   entry here instead of a new tile image.
##
## `ACCENT` tiles are the exception: ore sparkle and glass have to carry their own light and
## dark because a pure detail map gives them nothing to be lit by.
##
## ## Layout
##
## 16 x 16 grid of 32 px tiles = a 512 x 512 texture. Small enough to stay in one mip chain
## and to sit in the texture cache next to the terrain, big enough that 32 blocks x 3 faces
## does not come close to the edge. Ids are looked up; nothing indexes the grid by id.

## Explicit preload for the same reason as in the catalog: no editor class cache in the
## staged images.
const VoxelBlockCatalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

const TILE_PX := 32
const GRID := 16
const TEXTURE_PATH := "res://assets/art/voxel/block_atlas.png"

## Painters available to `tools/build_block_atlas.gd`. A painter must be deterministic: it is
## a pure function of (tile pixel coordinate, tile seed), so rebuilding the atlas on another
## machine produces the same bytes.
const PATTERNS := [
	"flat", "speckle", "grain", "grit", "planks", "bricks", "crack", "grass_top",
	"grass_side", "leaf", "crop_rows", "bark", "rings", "water_ripple", "sparkle",
	"panel", "frame", "strata", "asphalt", "rubble_pile", "ribs", "slag", "snow_crust",
]

## Named slots. Ids are looked up through `tiles_of()`; keep the values stable, they are
## written into the atlas builder's log and read back by the verification tool.
const SLOTS := {
	"stone": 0, "dirt": 1, "grass_top": 2, "grass_side": 3, "sand": 4, "gravel": 5,
	"clay": 6, "water": 7, "bedrock": 8, "snow": 9, "rock": 10, "compacted": 11,
	"concrete": 12, "rebar": 13, "slag": 14, "rubble": 15,
	"ore_scrap": 16, "ore_alloy": 17, "ore_parts": 18,
	"bark": 19, "trunk_top": 20, "leaves": 21, "wheat": 22, "rice": 23, "stump": 24,
	"bush": 25, "grass_tuft": 37,
	"floor": 26, "wall": 27, "window": 28, "door": 29, "beam": 30,
	"slab": 31, "stair": 32, "ramp": 33, "rail": 34, "ridge": 35, "door_frame": 36,
}

## `{slot: [pattern, accent]}`. `accent` is a second pattern painted over the base one, or
## "" for none — ore is stone with flecks in it, rebar is concrete with ribs through it.
const CONTENT := {
	"stone": ["speckle", ""],
	"dirt": ["grain", ""],
	"grass_top": ["grass_top", ""],
	"grass_side": ["grass_side", ""],
	"sand": ["speckle", ""],
	"gravel": ["grit", ""],
	"clay": ["strata", ""],
	"water": ["water_ripple", ""],
	"bedrock": ["asphalt", ""],
	"snow": ["snow_crust", ""],
	"rock": ["crack", ""],
	"compacted": ["asphalt", ""],
	"concrete": ["panel", ""],
	"rebar": ["panel", "ribs"],
	"slag": ["slag", ""],
	"rubble": ["rubble_pile", ""],
	"ore_scrap": ["speckle", "sparkle"],
	"ore_alloy": ["speckle", "sparkle"],
	"ore_parts": ["speckle", "sparkle"],
	"bark": ["bark", ""],
	"trunk_top": ["rings", ""],
	"leaves": ["leaf", ""],
	"wheat": ["crop_rows", ""],
	"rice": ["crop_rows", ""],
	"stump": ["rings", ""],
	"bush": ["leaf", ""],
	"grass_tuft": ["grass_top", ""],
	"floor": ["planks", ""],
	"wall": ["bricks", ""],
	"window": ["panel", "frame"],
	"door": ["planks", "frame"],
	"beam": ["grain", ""],
	"slab": ["panel", ""],
	"stair": ["panel", ""],
	"ramp": ["planks", ""],
	"rail": ["ribs", ""],
	"ridge": ["bricks", ""],
	"door_frame": ["grain", "frame"],
}

## `{block id: {side: slot}}`, where `side` is `"top"`, `"side"` or `"bottom"`. Ids absent from
## this table fall back to `DEFAULT_SLOT`, so adding a block id without a tile cannot break
## the library — it just looks like stone until someone paints it.
const TILES := {
	VoxelBlockCatalog.STONE: {"top": "stone", "side": "stone", "bottom": "stone"},
	VoxelBlockCatalog.DIRT: {"top": "dirt", "side": "dirt", "bottom": "dirt"},
	VoxelBlockCatalog.GRASS: {"top": "grass_top", "side": "grass_side", "bottom": "dirt"},
	VoxelBlockCatalog.SAND: {"top": "sand", "side": "sand", "bottom": "sand"},
	VoxelBlockCatalog.GRAVEL: {"top": "gravel", "side": "gravel", "bottom": "gravel"},
	VoxelBlockCatalog.CLAY: {"top": "clay", "side": "clay", "bottom": "clay"},
	VoxelBlockCatalog.WATER: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.BEDROCK: {"top": "bedrock", "side": "bedrock", "bottom": "bedrock"},
	VoxelBlockCatalog.SNOW: {"top": "snow", "side": "snow", "bottom": "snow"},
	VoxelBlockCatalog.ROCK: {"top": "rock", "side": "rock", "bottom": "rock"},
	VoxelBlockCatalog.RUIN_CONCRETE: {"top": "concrete", "side": "concrete", "bottom": "concrete"},
	VoxelBlockCatalog.RUIN_REBAR: {"top": "rebar", "side": "rebar", "bottom": "rebar"},
	VoxelBlockCatalog.RUIN_SLAG: {"top": "slag", "side": "slag", "bottom": "slag"},
	VoxelBlockCatalog.RUBBLE: {"top": "rubble", "side": "rubble", "bottom": "rubble"},
	VoxelBlockCatalog.ORE_SCRAP: {"top": "ore_scrap", "side": "ore_scrap", "bottom": "ore_scrap"},
	VoxelBlockCatalog.ORE_ALLOY: {"top": "ore_alloy", "side": "ore_alloy", "bottom": "ore_alloy"},
	VoxelBlockCatalog.ORE_PARTS: {"top": "ore_parts", "side": "ore_parts", "bottom": "ore_parts"},
	VoxelBlockCatalog.TRUNK: {"top": "trunk_top", "side": "bark", "bottom": "trunk_top"},
	VoxelBlockCatalog.LEAVES: {"top": "leaves", "side": "leaves", "bottom": "leaves"},
	VoxelBlockCatalog.CROP_WHEAT: {"top": "wheat", "side": "wheat", "bottom": "wheat"},
	VoxelBlockCatalog.CROP_RICE: {"top": "rice", "side": "rice", "bottom": "rice"},
	VoxelBlockCatalog.STUMP: {"top": "stump", "side": "bark", "bottom": "stump"},
	VoxelBlockCatalog.BUSH: {"top": "bush", "side": "bush", "bottom": "bush"},
	VoxelBlockCatalog.GRASS_TUFT: {"top": "grass_top", "side": "grass_side", "bottom": "dirt"},
	VoxelBlockCatalog.BLOCK_FLOOR: {"top": "floor", "side": "floor", "bottom": "floor"},
	VoxelBlockCatalog.BLOCK_WALL: {"top": "wall", "side": "wall", "bottom": "wall"},
	VoxelBlockCatalog.BLOCK_WINDOW: {"top": "window", "side": "window", "bottom": "window"},
	VoxelBlockCatalog.BLOCK_DOOR: {"top": "door", "side": "door", "bottom": "door"},
	VoxelBlockCatalog.BLOCK_BEAM: {"top": "beam", "side": "beam", "bottom": "beam"},
	VoxelBlockCatalog.COMPACTED: {"top": "compacted", "side": "compacted", "bottom": "compacted"},
	VoxelBlockCatalog.SLAB_STONE: {"top": "slab", "side": "slab", "bottom": "slab"},
	VoxelBlockCatalog.STAIR_STONE: {"top": "stair", "side": "stair", "bottom": "stair"},
	VoxelBlockCatalog.RAMP_STONE: {"top": "ramp", "side": "ramp", "bottom": "ramp"},
	VoxelBlockCatalog.RAIL_METAL: {"top": "rail", "side": "rail", "bottom": "rail"},
	VoxelBlockCatalog.RIDGE_ROOF: {"top": "ridge", "side": "ridge", "bottom": "ridge"},
	VoxelBlockCatalog.FRAME_DOOR: {"top": "door_frame", "side": "door_frame", "bottom": "door_frame"},
	VoxelBlockCatalog.STAIR_WOOD: {"top": "ramp", "side": "ramp", "bottom": "ramp"},
	VoxelBlockCatalog.RAIL_WOOD: {"top": "rail", "side": "rail", "bottom": "rail"},
	# Fluid models draw with the water material and ignore atlas tiles; the slot is here so the
	# flowing ids still read as translucent water to everything that asks the tile table.
	VoxelBlockCatalog.WATER_FLOW_1: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FLOW_2: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FLOW_3: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FLOW_4: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FLOW_5: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FLOW_6: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FLOW_7: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_FALLING: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_1: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_2: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_3: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_4: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_5: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_6: {"top": "water", "side": "water", "bottom": "water"},
	VoxelBlockCatalog.WATER_SURFACE_7: {"top": "water", "side": "water", "bottom": "water"},
	# Surface remnants reuse the buried body's artwork: a wall is concrete, a frame is rebar.
	VoxelBlockCatalog.RUIN_WALL: {"top": "concrete", "side": "concrete", "bottom": "concrete"},
	VoxelBlockCatalog.RUIN_FRAME: {"top": "rebar", "side": "rebar", "bottom": "rebar"},
}

## Slots that intentionally share a cell with another slot, so the "one tile per slot" check
## does not call a deliberate reuse a collision. Wood joins stone: a wooden stair and a stone
## stair are the same shape in a different colour, and the colour comes from the catalog, so a
## second near-identical tile image would be waste rather than detail.
const ALIASES := {
	"ramp": "stair",
	"rail": "ribs",
}

## Used by ids with no entry in `TILES`.
const DEFAULT_SLOT := "stone"

## Tiles that read as translucent even though the mesher multiplies them by a solid vertex
## colour: water and window glass. The library gives these a material with alpha, because a
## fully opaque sea hides everything a player is swimming over.
const TRANSLUCENT_SLOTS := ["water", "window"]

## Tile coordinates in the atlas grid for one slot.
static func cell(slot: String) -> Vector2i:
	var index: int = SLOTS.get(slot, SLOTS[DEFAULT_SLOT])
	return Vector2i(index % GRID, index / GRID)

## Atlas size in tiles, as the cube model wants it.
static func atlas_size() -> Vector2i:
	return Vector2i(GRID, GRID)

## Every slot in a fixed order, so the builder and the tests iterate the same list.
static func slots() -> Array[String]:
	var out: Array[String] = []
	for name: String in SLOTS:
		out.append(name)
	out.sort()
	return out

## `{slot: [base pattern, accent pattern]}` for one slot, resolved with defaults.
static func patterns_of(slot: String) -> Array:
	var content: Array = CONTENT.get(slot, CONTENT[DEFAULT_SLOT])
	return content

## Slot for one face of one block. `face` is "top", "side" or "bottom"; anything else is a
## programming error and falls back to "side" rather than crashing a world load.
static func slot_of(id: int, face: String) -> String:
	var entry: Dictionary = TILES.get(id, {})
	var key := face if face in ["top", "side", "bottom"] else "side"
	return str(entry.get(key, entry.get("side", DEFAULT_SLOT)))

## Atlas cell for one face of one block, ready for `VoxelBlockyModelCube.set_tile()`.
static func tile_of(id: int, face: String) -> Vector2i:
	return cell(slot_of(id, face))

static func is_translucent(id: int) -> bool:
	return slot_of(id, "side") in TRANSLUCENT_SLOTS
