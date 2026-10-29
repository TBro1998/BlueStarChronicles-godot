package backend

import (
	"strconv"
	"strings"
)

// Per-block mining conservation, and the block table it is checked against.
//
// ## Why the payout table lives here as well
//
// Godot decides what a metre yields (`voxel_block_catalog.gd`), but Go has to be able to
// recompute it from the wire alone, or the "Godot executes, Go validates" split becomes
// "Godot executes, Go trusts". So the ids and yields are mirrored, and the mirror is kept
// honest by a test that compares the two lists (see voxel_test.go).
//
// The ids are append-only on both sides. Renumbering one turns every saved world into a
// different world, so a change is a new id at the end and an entry in both tables.
var voxelYield = map[int64]M{
	1:  {},                       // STONE: diggable, no yield
	2:  {},                       // DIRT
	3:  {},                       // GRASS
	4:  {},                       // SAND
	5:  {},                       // GRAVEL
	6:  {},                       // CLAY
	9:  {},                       // SNOW
	10: {"scrap": 0},             // ROCK
	11: {"scrap": 1},             // RUIN_CONCRETE
	12: {"scrap": 2, "parts": 1}, // RUIN_REBAR
	13: {"alloy": 1},             // RUIN_SLAG
	14: {"scrap": 1},             // RUBBLE
	15: {"scrap": 2},             // ORE_SCRAP
	16: {"alloy": 1},             // ORE_ALLOY
	17: {"parts": 1},             // ORE_PARTS
	24: {},                       // BLOCK_FLOOR, player-built: taken down for nothing
	25: {},                       // BLOCK_WALL
	26: {},                       // BLOCK_WINDOW
	27: {},                       // BLOCK_DOOR
	28: {},                       // BLOCK_BEAM
	29: {},                       // COMPACTED
	// Shaped build blocks (30+). Geometry only: a stair is one metre, one id and one ledger
	// entry like every other block, so it pays back exactly nothing when taken down.
	30: {}, // SLAB_STONE
	31: {}, // STAIR_STONE
	32: {}, // RAMP_STONE
	33: {}, // RAIL_METAL
	34: {}, // RIDGE_ROOF
	35: {}, // FRAME_DOOR
	36: {}, // STAIR_WOOD
	37: {}, // RAIL_WOOD
	// A tuft of long grass, cut by hand. Pays herbs through the same table the pickaxe path
	// uses, so a tuft needs no branch in the harvest protocol.
	38: {"herbs": 1}, // GRASS_TUFT
	// Surface ruin remnants: diggable, worth nothing. The salvage is the buried body.
	54: {}, // RUIN_WALL
	55: {}, // RUIN_FRAME
}

// Blocks a player may place. Mirrors `VoxelBlockCatalog.PLACEABLE`.
var voxelPlaceable = map[int64]bool{
	24: true, 25: true, 26: true, 27: true, 28: true,
	30: true, 31: true, 32: true, 33: true, 34: true, 35: true, 36: true, 37: true,
}

// One world metre: "x:y:z", three integers. Deliberately not a harvest id
// (`tree:tile:tile:slot`), so a mining target can never be mistaken for a felling target.
func voxelID(id string) (x, y, z int64, ok bool) {
	parts := strings.Split(id, ":")
	if len(parts) != 3 {
		return 0, 0, 0, false
	}
	var out [3]int64
	for i, part := range parts {
		value, err := strconv.ParseInt(part, 10, 64)
		if err != nil {
			return 0, 0, 0, false
		}
		out[i] = value
	}
	return out[0], out[1], out[2], true
}

// Whether a metre coordinate is inside the editable column the generator writes within.
// The same limits `VoxelWorldGenerator` uses, so a client cannot name a depth that does not
// exist and have it recorded.
func voxelInBounds(x, y, z int64) bool {
	return y >= -24 && y <= 96 && x > -(1<<22) && x < 1<<22 && z > -(1<<22) && z < 1<<22
}

// Conservation for a melee swing that broke blocks.
//
// The Godot reducer has already refused anything the world did not allow (reach, tool,
// cooldown, an already-mined metre, a full backpack), so what is left to prove here is
// arithmetic: every credited item came from the blocks that were named, the scrap pool paid
// exactly what those blocks paid out, and each metre appears once.
//
// `resources.dug` is the ledger — coordinate → block id, written once per metre. It is what
// stops a replay of the same swing from paying twice: a second write of the same key is a
// conflict rather than an addition.
func validateMineSnapshot(before, state, intent M) {
	targets, ok := intent["melee_targets"].([]any)
	require(ok, "invalid_targets")
	mined := 0
	var minedScrap int64
	credit := map[string]int64{}
	old, next := obj(before["resources"]), obj(state["resources"])
	oldDug, nextDug := obj(old["dug"]), obj(next["dug"])
	pool := n(old["scrap"])
	for _, value := range targets {
		hit := obj(value)
		if str(hit["kind"]) != "voxel" {
			continue
		}
		mined++
		x, y, z, valid := voxelID(str(hit["id"]))
		require(valid && voxelInBounds(x, y, z), "invalid_field_integer")
		block := n(hit["block"])
		yield, diggable := voxelYield[block]
		require(diggable, "block_not_diggable")
		mark := strconv.FormatInt(x, 10) + ":" + strconv.FormatInt(y, 10) + ":" + strconv.FormatInt(z, 10)
		require(!has(oldDug, mark), "block_already_mined")
		require(equal(nextDug[mark], block), "snapshot_scope_conflict")
		for material, amount := range yield {
			paid := n(amount)
			if material == "scrap" {
				// The pool pays what it still holds, and never more than the block is worth.
				if paid > pool {
					paid = pool
				}
				if paid < 0 {
					paid = 0
				}
				pool -= paid
				minedScrap += paid
			}
			if paid > 0 {
				credit[material] += paid
			}
		}
	}
	require(len(nextDug) == len(oldDug)+mined, "snapshot_scope_conflict")
	for key, value := range oldDug {
		require(equal(nextDug[key], value), "snapshot_scope_conflict")
	}
	// Nothing but the ledger and the pool may move in `resources`.
	for key, value := range old {
		if key == "dug" || key == "scrap" {
			continue
		}
		require(equal(next[key], value), "snapshot_scope_conflict")
	}
	for key := range next {
		require(has(old, key) || key == "dug", "snapshot_scope_conflict")
	}
	require(n(next["scrap"]) == pool, "snapshot_scope_conflict")
	oldItems := backpackItems(before, intent)
	nextItems := backpackItems(state, intent)
	for material := range credit {
		require(has(nextItems, material), "snapshot_scope_conflict")
	}
	for material, amount := range oldItems {
		require(n(nextItems[material]) == n(amount)+credit[material], "snapshot_scope_conflict")
	}
	for material, amount := range nextItems {
		require(has(oldItems, material) || credit[material] == n(amount), "snapshot_scope_conflict")
	}
	// A mined metre is a mine: the counters the field batch and the stash ledger use must agree.
	require(n(obj(state["industry"])["mined"]) == n(obj(before["industry"])["mined"])+int64(mined), "snapshot_scope_conflict")
	require(n(obj(state["industry"])["dug_scrap"]) == n(obj(before["industry"])["dug_scrap"])+minedScrap, "snapshot_scope_conflict")
}

// Conservation for one placed build block.
//
// Placing is the mirror image: exactly one new metre in `resources.placed`, exactly one scrap
// out of the actor's own backpack, and nothing else touched. The block id is re-read from the
// wire so a client cannot claim a cheaper block than the one it actually placed.
func validatePlaceSnapshot(before, state, intent M) {
	x, y, z, valid := voxelID(str(intent["target"]))
	require(valid && voxelInBounds(x, y, z), "invalid_field_integer")
	block := n(intent["block"])
	require(voxelPlaceable[block], "block_not_placeable")
	old, next := obj(before["resources"]), obj(state["resources"])
	oldPlaced, nextPlaced := obj(old["placed"]), obj(next["placed"])
	mark := strconv.FormatInt(x, 10) + ":" + strconv.FormatInt(y, 10) + ":" + strconv.FormatInt(z, 10)
	require(!has(oldPlaced, mark), "block_already_placed")
	require(equal(nextPlaced[mark], block), "snapshot_scope_conflict")
	require(len(nextPlaced) == len(oldPlaced)+1, "snapshot_scope_conflict")
	for key, value := range oldPlaced {
		require(equal(nextPlaced[key], value), "snapshot_scope_conflict")
	}
	for key, value := range old {
		if key == "placed" {
			continue
		}
		require(equal(next[key], value), "snapshot_scope_conflict")
	}
	for key := range next {
		require(has(old, key) || key == "placed", "snapshot_scope_conflict")
	}
	oldItems := backpackItems(before, intent)
	nextItems := backpackItems(state, intent)
	for material, amount := range oldItems {
		expected := n(amount)
		if material == "scrap" {
			expected--
		}
		require(n(nextItems[material]) == expected, "snapshot_scope_conflict")
	}
	for material, amount := range nextItems {
		require(has(oldItems, material) || n(amount) == 0, "snapshot_scope_conflict")
	}
}

// The acting player's portable backpack contents.
//
// The backpack lives on the profile in every state shape this service has produced, so this
// is one lookup rather than a campaign/legacy branch: a modern snapshot nests the same
// `industry.players[actor].backpack` under `campaign.assets[actor]` for *stock*, and mining
// credits the portable bag either way.
func backpackItems(state M, intent M) M {
	actor := str(intent["actor"])
	profile := obj(obj(obj(state["industry"])["players"])[actor])
	return obj(profileBackpack(profile)["items"])
}
